// Undo-after-delete controller + bottom-snackbar arbitration (MY-1420 / MY-1422).
//
// Deletion is immediate and real (see `DeletedSetSnapshot` for why a deferred
// delete is not an option). This controller holds the snapshot that makes it
// reversible for `SetUndoTiming.window`, and decides which of the two bottom
// snackbars — undo vs rest timer — is on screen, since only one may be.
//
// The expiry timer lives here rather than in `SnackbarModifier`'s
// `.autoDismiss` mode on purpose: consecutive deletes must *replace* the
// pending undo and restart the full window. `.autoDismiss` only (re)schedules
// when `isPresented` or `mode` changes, and neither changes when one pending
// delete replaces another, so the second undo would inherit the remainder of
// the first one's countdown.

import Foundation
import Observation
import os
import SwiftData
import VitalModels

private let setDeletionUndoLogger = Logger(subsystem: "com.vitalstride", category: "SetDeletionUndo")

/// How long a delete stays undoable. Longer than the 3s DesignKit default:
/// during a set the user's eyes leave the screen (rack, bar, mirror), so a
/// standard toast expires before it is ever read.
enum SetUndoTiming {
    static let window: TimeInterval = 5
}

/// A delete that is still reversible.
struct PendingSetDeletion: Identifiable {
    let id = UUID()
    let snapshots: [DeletedSetSnapshot]
    let workoutExercise: WorkoutExercise
    /// Snackbar body, e.g. "已删除第 2 组递减".
    let message: String
}

/// Which bottom snackbar wins when both want the slot.
///
/// Undo outranks rest: it is the only one with a deadline the user cannot
/// recover from, and deleting a stray sub-set during rest is exactly when the
/// two collide. Rest is not cancelled — it stays live underneath and comes
/// back once the undo window closes (a resting countdown is wall-clock, so it
/// resumes showing the real remaining time, never a stale one).
enum BottomSnackbarSlot: Equatable {
    case none
    case undo
    case rest

    static func resolve(hasPendingUndo: Bool, restPhase: RestPhase) -> BottomSnackbarSlot {
        if hasPendingUndo { return .undo }
        return restPhase == .idle ? .none : .rest
    }
}

/// A VoiceOver announcement paired with a unique identity.
///
/// The message alone cannot drive `onChange`: deleting two drop-set sub-sets
/// of set 2 in a row produces byte-identical text, so the second assignment
/// would not register as a change and the second delete would go unannounced.
/// `id` makes every announcement distinct even when the words repeat.
struct SetDeletionAnnouncement: Equatable {
    let id: Int
    let message: String
}

/// Outcome of attempting to restore a pending set deletion.
enum SetDeletionUndoOutcome: Equatable, Sendable {
    case restored
    case nothingPending
    case parentUnavailable
    case saveFailed
}

@MainActor
@Observable
final class SetDeletionUndoController {
    private(set) var pending: PendingSetDeletion?
    /// Posted for VoiceOver after a delete; the deleted row took focus with it
    /// and the snackbar is deliberately non-modal, so the announcement is the
    /// only channel that tells a screen-reader user undo exists.
    private(set) var lastAnnouncement: SetDeletionAnnouncement?

    private let window: TimeInterval
    private var expiryTask: Task<Void, Never>?
    /// Monotonic counter backing `SetDeletionAnnouncement.id`.
    private var announcementCounter = 0

    init(window: TimeInterval = SetUndoTiming.window) {
        self.window = window
    }

    var hasPendingUndo: Bool { pending != nil }

    func slot(restPhase: RestPhase) -> BottomSnackbarSlot {
        BottomSnackbarSlot.resolve(hasPendingUndo: hasPendingUndo, restPhase: restPhase)
    }

    /// Registers a completed deletion as undoable. Replaces any still-pending
    /// undo — the earlier delete becomes final — and restarts the window.
    func record(
        snapshots: [DeletedSetSnapshot],
        workoutExercise: WorkoutExercise,
        message: String,
        announcement: String
    ) {
        guard !snapshots.isEmpty else { return }
        pending = PendingSetDeletion(
            snapshots: snapshots,
            workoutExercise: workoutExercise,
            message: message
        )
        announcementCounter += 1
        lastAnnouncement = SetDeletionAnnouncement(id: announcementCounter, message: announcement)
        startExpiry()
    }

    /// Re-inserts the pending snapshot. Returns `.nothingPending` when nothing
    /// is pending, `.parentUnavailable` when the snapshot's parent exercise no
    /// longer exists, `.saveFailed` when persisting throws (reverting only the
    /// restored rows without rolling back unrelated dirty context edits and
    /// keeping the pending undo retryable), or `.restored` on clean commit.
    ///
    /// The parent check is the second half of the fix for "delete a set, then
    /// delete its whole exercise inside the undo window, then tap 撤销":
    /// `ActiveWorkoutView.deleteExercise` proactively clears a matching undo,
    /// and this guard makes the invariant hold even if some future caller
    /// forgets to. Without it, `restore` would attach fresh `ExerciseSet`
    /// rows to a deleted `WorkoutExercise` — orphaned data at best, a
    /// SwiftData runtime failure at worst.
    @discardableResult
    func undo(
        using modelContext: ModelContext,
        save: ((ModelContext) throws -> Void)? = nil
    ) -> SetDeletionUndoOutcome {
        guard let pending else { return .nothingPending }
        guard Self.canRestore(into: pending.workoutExercise) else {
            clear()
            return .parentUnavailable
        }
        let priorOrders = (pending.workoutExercise.sets ?? [])
            .sorted { $0.order < $1.order }
            .map { ($0, $0.order) }
        let restored = SetDeletionUndo.restore(
            pending.snapshots,
            into: pending.workoutExercise,
            using: modelContext
        )
        do {
            try (save ?? { try $0.save() })(modelContext)
        } catch {
            setDeletionUndoLogger.error(
                "Failed to persist set deletion undo: \(error.localizedDescription, privacy: .private)"
            )
            for set in restored {
                set.workoutExercise = nil
                modelContext.delete(set)
            }
            for (set, priorOrder) in priorOrders {
                set.order = priorOrder
            }
            pending.workoutExercise.sets = priorOrders.map(\.0)
            modelContext.processPendingChanges()
            startExpiry()
            return .saveFailed
        }
        pending.workoutExercise.sets = (priorOrders.map(\.0) + restored)
            .sorted { $0.order < $1.order }
        clear()
        return .restored
    }

    /// Whether `workoutExercise` is still a live insertable parent.
    ///
    /// `isDeleted` covers a delete staged in the context; a nil `modelContext`
    /// covers one already flushed, where the object is detached entirely.
    /// Static + nonisolated so tests can assert the predicate directly.
    nonisolated static func canRestore(into workoutExercise: WorkoutExercise) -> Bool {
        !workoutExercise.isDeleted && workoutExercise.modelContext != nil
    }

    /// Drops a pending undo whose parent exercise is the one being deleted.
    /// Called by `ActiveWorkoutView.deleteExercise` before the delete lands,
    /// so the snackbar disappears together with the rows it refers to instead
    /// of offering an undo that can no longer be honored.
    func clearIfPending(for workoutExercise: WorkoutExercise) {
        guard let pending else { return }
        guard pending.workoutExercise.persistentModelID == workoutExercise.persistentModelID else {
            return
        }
        clear()
    }

    /// Closes the window without restoring — expiry, manual dismissal, or the
    /// workout ending.
    ///
    /// Note there is deliberately no `isPresented` binding on this type: the
    /// bottom snackbar is shared with the rest timer, so presentation is
    /// arbitrated in one place (`ActiveWorkoutView.bottomSnackbarPresented`).
    /// A second binding here would be an entry point that bypasses that
    /// arbitration and could dismiss the undo while the rest snackbar is the
    /// one actually on screen.
    func clear() {
        expiryTask?.cancel()
        expiryTask = nil
        pending = nil
        lastAnnouncement = nil
    }

    private func startExpiry() {
        expiryTask?.cancel()
        let duration = window
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.expiryTask = nil
            self?.pending = nil
            self?.lastAnnouncement = nil
        }
    }
}
