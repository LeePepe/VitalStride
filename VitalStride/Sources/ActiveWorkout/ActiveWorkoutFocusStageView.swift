// swiftlint:disable no_hardcoded_chinese
import DesignKit
import Foundation
import HealthKitService
import os
import SwiftData
import SwiftUI
import VitalModels
import VitalUI

private let focusStageLogger = Logger(subsystem: "com.vitalstride", category: "ActiveWorkoutFocusStage")

#if canImport(UIKit) && !os(macOS)
import UIKit
#endif

enum FocusStageLayoutVariant: String, CaseIterable, Identifiable, Sendable {
    case v01MinimalGiantChrono

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01MinimalGiantChrono: "V01"
        }
    }
}

enum FocusPetPhase: String, CaseIterable, Sendable {
    case warmup
    case lifting
    case resting
    case completed

    var title: String {
        switch self {
        case .warmup:
            String(
                localized: "active_workout.focus_phase.warmup",
                defaultValue: "🔥 Warmup · Activate target muscles",
                comment: "Focus mode warmup phase banner"
            )
        case .lifting:
            String(
                localized: "active_workout.focus_phase.lifting",
                defaultValue: "💪 Working set · Controlled tempo",
                comment: "Focus mode working set phase banner"
            )
        case .resting:
            String(
                localized: "active_workout.focus_phase.resting",
                defaultValue: "🫧 Rest & recover · Steady breathing",
                comment: "Focus mode rest recovery phase banner"
            )
        case .completed:
            String(
                localized: "active_workout.focus_phase.completed",
                defaultValue: "🏆 All sets done · Nice work!",
                comment: "Focus mode all sets completed banner"
            )
        }
    }
}

struct HeartRateCadenceResolver: Sendable {
    static let defaultCadenceBPM = 136

    static func bpm(from heartRateText: String) -> Int? {
        let components = heartRateText.split { !$0.isNumber }
        return components
            .compactMap { Int($0) }
            .first(where: { (40...240).contains($0) })
    }

    static func frameRate(for bpm: Int) -> Double {
        switch bpm {
        case ..<92:
            5
        case 92...136:
            5 + Double(bpm - 92) / 44 * 5
        default:
            10 + Double(min(bpm, 172) - 136) / 36 * 8
        }
    }

    static func speedLabel(for bpm: Int) -> String {
        switch bpm {
        case ..<105:
            String(
                localized: "active_workout.focus_cadence.easy",
                defaultValue: "1.2x Easy cadence",
                comment: "Focus sprite easy cadence label"
            )
        case 105...148:
            String(
                localized: "active_workout.focus_cadence.fat_burn",
                defaultValue: "2.1x Fat-burn cadence",
                comment: "Focus sprite fat-burn cadence label"
            )
        default:
            String(
                localized: "active_workout.focus_cadence.sprint",
                defaultValue: "2.9x Max sprint",
                comment: "Focus sprite sprint cadence label"
            )
        }
    }

    static func resolvedBPM(liveText: String, simulatedBPM: Int) -> Int {
        bpm(from: liveText) ?? simulatedBPM
    }

    static func resolvedLiveZone(
        liveZone: WorkoutHeartRateZone?,
        liveText: String,
        maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    ) -> WorkoutHeartRateZone? {
        if let liveZone {
            return liveZone
        }
        guard let parsedBPM = bpm(from: liveText) else {
            return nil
        }
        return HeartRateZoneDisplay.resolveZone(forBPM: parsedBPM, maxHeartRate: maxHeartRate)
    }
}

@MainActor
enum FocusStageSetActions {
    enum FocusDeleteOutcome: Equatable {
        case blocked
        case requiresConfirmation(CascadeDeletionRequest)
        case deleted
        case persistFailed
    }

    static func canDelete(step: FocusStep) -> Bool {
        canDelete(exerciseSet: step.set, in: step.exercise)
    }

    static func canDelete(exerciseSet: ExerciseSet, in workoutExercise: WorkoutExercise) -> Bool {
        let totalCount = (workoutExercise.sets ?? []).count
        let deletionCount = WorkoutSetTree.deletionTargets(for: exerciseSet, in: workoutExercise).count
        return totalCount - deletionCount >= 1
    }

    @discardableResult
    static func addMainSet(
        in workoutExercise: WorkoutExercise,
        selectedExerciseID: Binding<PersistentIdentifier?>? = nil,
        using modelContext: ModelContext,
        save: ((ModelContext) throws -> Void)? = nil,
        onStateChanged: () -> Void = {}
    ) -> ExerciseSet? {
        let priorOrders = WorkoutDualModeEngine.orderedSets(in: workoutExercise).map { ($0, $0.order) }
        let inserted = ActiveExerciseSection.insertAppendedMainSet(
            in: workoutExercise,
            using: modelContext
        )
        workoutExercise.sets = priorOrders.map(\.0) + [inserted]
        do {
            try (save ?? { try $0.save() })(modelContext)
        } catch {
            focusStageLogger.error(
                "Failed to persist focus main-set insertion: \(error.localizedDescription, privacy: .private)"
            )
            inserted.workoutExercise = nil
            modelContext.delete(inserted)
            for (set, priorOrder) in priorOrders {
                set.order = priorOrder
            }
            workoutExercise.sets = priorOrders.map(\.0)
            modelContext.processPendingChanges()
            return nil
        }
        selectedExerciseID?.wrappedValue = workoutExercise.persistentModelID
        onStateChanged()
        return inserted
    }

    @discardableResult
    static func addSubSet(
        for step: FocusStep,
        type: SetType,
        selectedExerciseID: Binding<PersistentIdentifier?>? = nil,
        using modelContext: ModelContext,
        save: ((ModelContext) throws -> Void)? = nil,
        onStateChanged: () -> Void = {}
    ) -> ExerciseSet? {
        let priorOrders = WorkoutDualModeEngine.orderedSets(in: step.exercise).map { ($0, $0.order) }
        let inserted = WorkoutDualModeEngine.insertSubSet(
            after: step.set,
            type: type,
            in: step.exercise,
            using: modelContext
        )
        do {
            try (save ?? { try $0.save() })(modelContext)
        } catch {
            focusStageLogger.error(
                "Failed to persist focus sub-set insertion: \(error.localizedDescription, privacy: .private)"
            )
            inserted.workoutExercise = nil
            modelContext.delete(inserted)
            for (set, priorOrder) in priorOrders {
                set.order = priorOrder
            }
            step.exercise.sets = priorOrders.map(\.0)
            modelContext.processPendingChanges()
            return nil
        }
        selectedExerciseID?.wrappedValue = step.exercise.persistentModelID
        onStateChanged()
        return inserted
    }

    static func requestDelete(
        step: FocusStep,
        in workout: Workout,
        undoController: SetDeletionUndoController,
        using modelContext: ModelContext,
        focusedSetID: inout PersistentIdentifier?,
        selectedExerciseID: inout PersistentIdentifier?,
        save: ((ModelContext) throws -> Void)? = nil,
        onSetDeleted: () -> Void = {}
    ) -> FocusDeleteOutcome {
        var localFocus = focusedSetID
        var localSelectedExercise = selectedExerciseID
        let outcome = requestDelete(
            step: step,
            in: workout,
            undoController: undoController,
            using: modelContext,
            focusedSetID: Binding(get: { localFocus }, set: { localFocus = $0 }),
            selectedExerciseID: Binding(get: { localSelectedExercise }, set: { localSelectedExercise = $0 }),
            save: save,
            onSetDeleted: {
                focusedSetID = localFocus
                selectedExerciseID = localSelectedExercise
                onSetDeleted()
            }
        )
        focusedSetID = localFocus
        selectedExerciseID = localSelectedExercise
        return outcome
    }

    static func requestDelete(
        step: FocusStep,
        in workout: Workout,
        undoController: SetDeletionUndoController,
        using modelContext: ModelContext,
        focusedSetID: Binding<PersistentIdentifier?>,
        selectedExerciseID: Binding<PersistentIdentifier?>,
        save: ((ModelContext) throws -> Void)? = nil,
        onSetDeleted: () -> Void = {}
    ) -> FocusDeleteOutcome {
        guard canDelete(step: step) else { return .blocked }
        switch SetDeletionPolicy.intent(for: step.set, in: step.exercise) {
        case .confirm(let childCount, let kind):
            return .requiresConfirmation(
                CascadeDeletionRequest(
                    exerciseSet: step.set,
                    setNumber: step.mainSetNumber + 1,
                    childCount: childCount,
                    childKind: kind
                )
            )
        case .immediate:
            let didPersist = performDelete(
                exerciseSet: step.set,
                in: step.exercise,
                workout: workout,
                setNumber: step.mainSetNumber + 1,
                undoController: undoController,
                using: modelContext,
                focusedSetID: focusedSetID,
                selectedExerciseID: selectedExerciseID,
                save: save,
                onSetDeleted: onSetDeleted
            )
            return didPersist ? .deleted : .persistFailed
        }
    }

    @discardableResult
    static func performDelete(
        exerciseSet: ExerciseSet,
        in workoutExercise: WorkoutExercise,
        workout: Workout,
        setNumber: Int,
        undoController: SetDeletionUndoController,
        using modelContext: ModelContext,
        focusedSetID: inout PersistentIdentifier?,
        selectedExerciseID: inout PersistentIdentifier?,
        save: ((ModelContext) throws -> Void)? = nil,
        onSetDeleted: () -> Void = {}
    ) -> Bool {
        var localFocus = focusedSetID
        var localSelectedExercise = selectedExerciseID
        let didPersist = performDelete(
            exerciseSet: exerciseSet,
            in: workoutExercise,
            workout: workout,
            setNumber: setNumber,
            undoController: undoController,
            using: modelContext,
            focusedSetID: Binding(get: { localFocus }, set: { localFocus = $0 }),
            selectedExerciseID: Binding(get: { localSelectedExercise }, set: { localSelectedExercise = $0 }),
            save: save,
            onSetDeleted: {
                focusedSetID = localFocus
                selectedExerciseID = localSelectedExercise
                onSetDeleted()
            }
        )
        focusedSetID = localFocus
        selectedExerciseID = localSelectedExercise
        return didPersist
    }

    @discardableResult
    static func performDelete(
        exerciseSet: ExerciseSet,
        in workoutExercise: WorkoutExercise,
        workout: Workout,
        setNumber: Int,
        undoController: SetDeletionUndoController,
        using modelContext: ModelContext,
        focusedSetID: Binding<PersistentIdentifier?>,
        selectedExerciseID: Binding<PersistentIdentifier?>,
        save: ((ModelContext) throws -> Void)? = nil,
        onSetDeleted: () -> Void = {}
    ) -> Bool {
        let orderedSets = WorkoutDualModeEngine.orderedSets(in: workoutExercise)
        let priorOrders = orderedSets.map { ($0, $0.order) }
        let targets = WorkoutSetTree.deletionTargets(for: exerciseSet, in: workoutExercise)
        let targetIDs = Set(targets.map(\.persistentModelID))
        let snapshots = SetDeletionUndo.snapshots(for: targets, in: workoutExercise)
        let isSubSet = exerciseSet.setType.isSubSet
        let setType = exerciseSet.setType

        let deletedIndices = Set(orderedSets.indices.filter {
            targetIDs.contains(orderedSets[$0].persistentModelID)
        })
        let nextSetFocusTarget = SetDeletionFocusTarget.focusIndexAfterDeletion(
            deleting: deletedIndices,
            isSubSet: orderedSets.map { $0.setType.isSubSet }
        ).map { orderedSets[$0].persistentModelID }

        guard orderedSets.contains(where: { $0.persistentModelID == exerciseSet.persistentModelID }),
              orderedSets.count - targets.count >= 1 else {
            return false
        }

        modelContext.processPendingChanges()
        let existingUndoManager = modelContext.undoManager
        let activeUndoManager = existingUndoManager ?? UndoManager()
        let savedGroupsByEvent = activeUndoManager.groupsByEvent
        if existingUndoManager == nil {
            modelContext.undoManager = activeUndoManager
        }
        let didPersistDelete: Bool = {
            let baseGroupingLevel = activeUndoManager.groupingLevel
            activeUndoManager.groupsByEvent = false
            defer {
                while activeUndoManager.groupingLevel > baseGroupingLevel {
                    activeUndoManager.endUndoGrouping()
                }
                activeUndoManager.groupsByEvent = savedGroupsByEvent
                if existingUndoManager == nil {
                    modelContext.undoManager = nil
                }
            }

            activeUndoManager.beginUndoGrouping()
            let didStageDelete = WorkoutSetManager.deleteSet(
                exerciseSet,
                from: workoutExercise,
                using: modelContext
            )
            if didStageDelete {
                modelContext.processPendingChanges()
            }
            while activeUndoManager.groupingLevel > baseGroupingLevel {
                activeUndoManager.endUndoGrouping()
            }
            guard didStageDelete else {
                if activeUndoManager.canUndo {
                    activeUndoManager.undoNestedGroup()
                }
                return false
            }

            do {
                try (save ?? { try $0.save() })(modelContext)
                return true
            } catch {
                focusStageLogger.error(
                    "Failed to persist focus set deletion: \(error.localizedDescription, privacy: .private)"
                )
                if activeUndoManager.canUndo {
                    activeUndoManager.undoNestedGroup()
                    modelContext.processPendingChanges()
                }
                activeUndoManager.disableUndoRegistration()
                defer { activeUndoManager.enableUndoRegistration() }
                for (set, priorOrder) in priorOrders {
                    if set.workoutExercise !== workoutExercise {
                        set.workoutExercise = workoutExercise
                    }
                    if set.order != priorOrder {
                        set.order = priorOrder
                    }
                }
                workoutExercise.sets = priorOrders.map(\.0)
                modelContext.processPendingChanges()
                return false
            }
        }()

        guard didPersistDelete else {
            return false
        }

        workoutExercise.sets = orderedSets.filter { !targetIDs.contains($0.persistentModelID) }
        undoController.record(
            snapshots: snapshots,
            workoutExercise: workoutExercise,
            message: SetDeletionPolicy.undoMessage(
                setNumber: setNumber,
                setType: setType,
                isSubSet: isSubSet
            ),
            announcement: SetDeletionPolicy.deletionAnnouncement(
                setNumber: setNumber,
                setType: setType,
                isSubSet: isSubSet
            )
        )

        if let nextSetFocusTarget {
            focusedSetID.wrappedValue = nextSetFocusTarget
            selectedExerciseID.wrappedValue = workoutExercise.persistentModelID
        } else {
            let fallback = WorkoutDualModeEngine.syncCursor(
                selectedExerciseID: workoutExercise.persistentModelID,
                selectedSetID: nil,
                in: workout
            )
            focusedSetID.wrappedValue = fallback?.set.persistentModelID
            selectedExerciseID.wrappedValue = fallback?.exercise.persistentModelID
        }
        onSetDeleted()
        return true
    }
}

struct ActiveWorkoutFocusStageView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if DEBUG
    @State private var simulatedBPM = HeartRateCadenceResolver.defaultCadenceBPM
    #endif
    @State private var pendingCascadeDeletion: CascadeDeletionRequest?
    @State private var showingPersistenceError = false
    @Bindable var workout: Workout
    @Binding var focusedSetID: PersistentIdentifier?
    @Binding var selectedExerciseID: PersistentIdentifier?
    @Bindable var restTimer: RestTimerController
    let weightUnit: WeightUnit
    let heartRateText: String
    var liveHeartRateZone: WorkoutHeartRateZone?
    var maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    var canPresentWatchGuide: Bool = false
    var onTapHeartRateGuide: (() -> Void)?
    var onMinimize: (() -> Void)?
    let layoutVariant: FocusStageLayoutVariant
    let undoController: SetDeletionUndoController
    let onAddExercise: () -> Void
    let onAddSet: () -> Void
    var onSetDeleted: () -> Void = {}
    var onStateChanged: () -> Void = {}
    let onReplace: () -> Void
    let onOutline: () -> Void
    let onFinish: () -> Void

    private var step: FocusStep? {
        WorkoutDualModeEngine.syncCursor(
            selectedExerciseID: selectedExerciseID,
            selectedSetID: focusedSetID,
            in: workout
        )
    }

    var body: some View {
        let current = step
        let isCompleted = WorkoutDualModeEngine.focusSteps(in: workout).allSatisfy(\.set.isCompleted)
        let mode: FocusStageMode = isCompleted ? .allCompleted : (restTimer.phase == .resting ? .restRecovery : .activeSet)
        let palette = FocusAtmosphereTheme.resolve(
            muscleGroup: current?.exercise.exercise?.muscleGroup,
            stageMode: mode
        )
        let phase = FocusPetPhase.resolve(step: current, isCompleted: isCompleted, restPhase: restTimer.phase)
        let resolvedLiveZone = HeartRateCadenceResolver.resolvedLiveZone(
            liveZone: liveHeartRateZone,
            liveText: heartRateText,
            maxHeartRate: maxHeartRate
        )

        ZStack(alignment: .top) {
            atmosphereBackground(palette: palette)
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    if let current, !isCompleted {
                        FocusStageHeader(
                            step: current,
                            workout: workout,
                            palette: palette,
                            heartRateText: heartRateText,
                            liveHeartRateZone: resolvedLiveZone,
                            canPresentWatchGuide: canPresentWatchGuide,
                            onTapHeartRateGuide: onTapHeartRateGuide,
                            onMinimize: onMinimize,
                            onOutline: onOutline,
                            canDeleteSet: FocusStageSetActions.canDelete(step: current),
                            onAddSubSet: { type in
                                var inserted: ExerciseSet?
                                withAnimation(reduceMotion ? .linear(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.85)) {
                                    inserted = FocusStageSetActions.addSubSet(
                                        for: current,
                                        type: type,
                                        selectedExerciseID: $selectedExerciseID,
                                        using: modelContext,
                                        onStateChanged: onStateChanged
                                    )
                                }
                                if inserted == nil {
                                    showingPersistenceError = true
                                }
                            },
                            onDeleteSet: {
                                requestDelete(for: current)
                            },
                            onStateChanged: {
                                selectedExerciseID = current.exercise.persistentModelID
                                onStateChanged()
                            }
                        )
                        focusHeroCard(current: current, phase: phase, palette: palette, resolvedLiveZone: resolvedLiveZone)
                    } else {
                        if let onMinimize {
                            HStack {
                                Button(action: onMinimize) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.down")
                                            .font(.caption.weight(.bold))
                                        Text(
                                            String(
                                                localized: "active_workout.minimize",
                                                defaultValue: "Minimize",
                                                comment: "Minimize active workout into floating mini bar"
                                            )
                                        )
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(workoutSecondaryGroupedBackground.opacity(0.85), in: Capsule())
                                    .padding(.vertical, 6)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    String(
                                        localized: "active_workout.minimize.a11y",
                                        defaultValue: "Minimize workout",
                                        comment: "VoiceOver label for top-left minimize workout button"
                                    )
                                )
                                .accessibilityIdentifier("activeWorkout.minimizeButton")
                                Spacer(minLength: 0)
                            }
                        }
                        focusCompletedCard(palette: palette, resolvedLiveZone: resolvedLiveZone)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.horizontal)
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84),
            value: restTimer.phase == .resting
        )
        .confirmationDialog(
            pendingCascadeDeletion.map { SetDeletionPolicy.confirmTitle(setNumber: $0.setNumber) } ?? "",
            isPresented: cascadeConfirmationPresented,
            titleVisibility: .visible,
            presenting: pendingCascadeDeletion
        ) { request in
            Button(
                String(localized: "删除", comment: "Delete confirmation button"),
                role: .destructive
            ) {
                confirmCascadeDelete(request)
            }
            Button(String(localized: "取消", comment: "Cancel confirmation button"), role: .cancel) {}
        } message: { request in
            Text(SetDeletionPolicy.confirmMessage(
                childCount: request.childCount,
                kind: request.childKind
            ))
        }
        .alert(
            String(
                localized: "active_workout.persistence_error.title",
                defaultValue: "Unable to Save Set",
                comment: "Alert title when saving a focus set mutation fails"
            ),
            isPresented: $showingPersistenceError
        ) {
            Button(String(localized: "好", comment: "OK"), role: .cancel) {}
        } message: {
            Text(
                String(
                    localized: "active_workout.persistence_error.message",
                    defaultValue: "Please try again.",
                    comment: "Alert message when saving a focus set mutation fails"
                )
            )
        }
    }

    private var cascadeConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingCascadeDeletion != nil },
            set: { newValue in
                if !newValue { pendingCascadeDeletion = nil }
            }
        )
    }

    @ViewBuilder
    private func focusHeroCard(
        current: FocusStep,
        phase: FocusPetPhase,
        palette: FocusAtmosphereTheme,
        resolvedLiveZone: WorkoutHeartRateZone?
    ) -> some View {
        let onFocusStep: (PersistentIdentifier?) -> Void = { nextSetID in
            focusedSetID = nextSetID
            if let nextSetID,
               let nextStep = WorkoutDualModeEngine.focusSteps(in: workout).first(where: { $0.set.persistentModelID == nextSetID }) {
                selectedExerciseID = nextStep.exercise.persistentModelID
            }
        }
        let onExerciseStateChanged: () -> Void = {
            selectedExerciseID = current.exercise.persistentModelID
            onStateChanged()
        }
        #if DEBUG
        FocusHeroCard(
            step: current,
            phase: phase,
            palette: palette,
            layoutVariant: layoutVariant,
            weightUnit: weightUnit,
            heartRateText: heartRateText,
            liveHeartRateZone: resolvedLiveZone,
            simulatedBPM: $simulatedBPM,
            restTimer: restTimer,
            onFocus: onFocusStep,
            onAddSet: onAddSet,
            onStateChanged: onExerciseStateChanged,
            onPersistenceError: { showingPersistenceError = true }
        )
        #else
        FocusHeroCard(
            step: current,
            phase: phase,
            palette: palette,
            layoutVariant: layoutVariant,
            weightUnit: weightUnit,
            heartRateText: heartRateText,
            liveHeartRateZone: resolvedLiveZone,
            restTimer: restTimer,
            onFocus: onFocusStep,
            onAddSet: onAddSet,
            onStateChanged: onExerciseStateChanged,
            onPersistenceError: { showingPersistenceError = true }
        )
        #endif
    }

    @ViewBuilder
    private func focusCompletedCard(
        palette: FocusAtmosphereTheme,
        resolvedLiveZone: WorkoutHeartRateZone?
    ) -> some View {
        #if DEBUG
        FocusCompletedCard(
            layoutVariant: layoutVariant,
            palette: palette,
            heartRateText: heartRateText,
            liveHeartRateZone: resolvedLiveZone,
            simulatedBPM: $simulatedBPM,
            onFinish: onFinish
        )
        #else
        FocusCompletedCard(
            layoutVariant: layoutVariant,
            palette: palette,
            heartRateText: heartRateText,
            liveHeartRateZone: resolvedLiveZone,
            onFinish: onFinish
        )
        #endif
    }

    private func requestDelete(for targetStep: FocusStep) {
        var outcome: FocusStageSetActions.FocusDeleteOutcome = .blocked
        withAnimation(reduceMotion ? .linear(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.85)) {
            outcome = FocusStageSetActions.requestDelete(
                step: targetStep,
                in: workout,
                undoController: undoController,
                using: modelContext,
                focusedSetID: $focusedSetID,
                selectedExerciseID: $selectedExerciseID,
                onSetDeleted: onSetDeleted
            )
        }
        switch outcome {
        case .blocked:
            pendingCascadeDeletion = nil
        case .requiresConfirmation(let request):
            pendingCascadeDeletion = request
        case .deleted:
            pendingCascadeDeletion = nil
        case .persistFailed:
            pendingCascadeDeletion = nil
            showingPersistenceError = true
        }
    }

    private func confirmCascadeDelete(_ request: CascadeDeletionRequest) {
        guard let workoutExercise = request.exerciseSet.workoutExercise else {
            pendingCascadeDeletion = nil
            return
        }
        let wasDeletable = FocusStageSetActions.canDelete(exerciseSet: request.exerciseSet, in: workoutExercise)
        var didDelete = false
        withAnimation(reduceMotion ? .linear(duration: 0.12) : .spring(response: 0.30, dampingFraction: 0.85)) {
            didDelete = FocusStageSetActions.performDelete(
                exerciseSet: request.exerciseSet,
                in: workoutExercise,
                workout: workout,
                setNumber: request.setNumber,
                undoController: undoController,
                using: modelContext,
                focusedSetID: $focusedSetID,
                selectedExerciseID: $selectedExerciseID,
                onSetDeleted: onSetDeleted
            )
        }
        pendingCascadeDeletion = nil
        if !didDelete && wasDeletable {
            showingPersistenceError = true
        }
    }

    @ViewBuilder
    private func atmosphereBackground(palette: FocusAtmosphereTheme) -> some View {
        if reduceTransparency {
            Color(uiColor: .systemGroupedBackground)
        } else {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                LinearGradient(
                    colors: [
                        palette.primaryTint.opacity(0.24),
                        palette.secondaryTint.opacity(0.10),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
                RadialGradient(
                    colors: [
                        palette.secondaryTint.opacity(0.18),
                        Color.clear
                    ],
                    center: .topTrailing,
                    startRadius: 16,
                    endRadius: 320
                )
            }
        }
    }
}

private struct FocusStageHeader: View {
    @Environment(\.theme) private var theme
    let step: FocusStep
    let workout: Workout
    let palette: FocusAtmosphereTheme
    let heartRateText: String
    let liveHeartRateZone: WorkoutHeartRateZone?
    let canPresentWatchGuide: Bool
    let onTapHeartRateGuide: (() -> Void)?
    let onMinimize: (() -> Void)?
    let onOutline: () -> Void
    let canDeleteSet: Bool
    let onAddSubSet: (SetType) -> Void
    let onDeleteSet: () -> Void
    let onStateChanged: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                if let onMinimize {
                    Button(action: onMinimize) {
                        Image(systemName: "chevron.down")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(theme.foreground)
                            .frame(width: 34, height: 34)
                            .background(workoutSecondaryGroupedBackground.opacity(0.85), in: Circle())
                            .padding(5)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        String(
                            localized: "active_workout.minimize.a11y",
                            defaultValue: "Minimize workout",
                            comment: "VoiceOver label for top-left minimize workout button"
                        )
                    )
                    .accessibilityIdentifier("activeWorkout.minimizeButton")
                }

                Button(action: onOutline) {
                    HStack(spacing: 4) {
                        Text(String(localized: "动作 \(step.exerciseIndex + 1) / \(workout.exercises?.count ?? 0) ▾", comment: "Exercise position and outline trigger"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        workoutSecondaryGroupedBackground.opacity(0.85),
                        in: Capsule()
                    )
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    TimelineView(.periodic(from: workout.startDate, by: 1)) { context in
                        Text("⏱ \(elapsedText(at: context.date))")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text("·")
                    headerHeartRateView
                    let menuAvailability = SetRow.setTypeMenuAvailability(for: step.set.setType)
                    Menu {
                        Button(String(localized: "设为热身组", comment: "Set warmup menu item")) {
                            step.set.setType = .warmup
                            onStateChanged()
                        }
                            .disabled(!menuAvailability.canSetWarmup)
                        Button(String(localized: "设为正式组", comment: "Set working menu item")) {
                            step.set.setType = .working
                            onStateChanged()
                        }
                            .disabled(!menuAvailability.canSetWorking)
                        Button(String(localized: "+ 追加递减组", comment: "Add drop set menu item")) {
                            onAddSubSet(.dropSet)
                        }
                            .disabled(!menuAvailability.canAddDropSet)
                        Button(String(localized: "+ 追加金字塔组", comment: "Add pyramid set menu item")) {
                            onAddSubSet(.pyramid)
                        }
                            .disabled(!menuAvailability.canAddPyramidSet)
                        if canDeleteSet {
                            Divider()
                            Button(
                                String(
                                    localized: "active_workout.focus_menu.delete_current_set",
                                    defaultValue: "Delete current set",
                                    comment: "Delete current set menu item in focus mode"
                                ),
                                role: .destructive
                            ) {
                                onDeleteSet()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(String(localized: "当前组操作菜单", comment: "Focus set actions menu"))
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(step.exercise.exercise?.localizedName ?? String(localized: "动作", comment: "Exercise"))
                    .font(.title.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(String(localized: "第 \(step.mainSetNumber + 1) / \(step.totalSetsInExercise) 组", comment: "Set position"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    setKindTag
                }
            }
        }
    }

    @ViewBuilder
    private var headerHeartRateView: some View {
        let content = HStack(alignment: .center, spacing: 4) {
            Image(systemName: "heart.fill")
                .font(.caption2)
                .foregroundStyle(liveHeartRateZone != nil ? theme.heartAlert : Color.secondary)
                .accessibilityHidden(true)
            Text(heartRateText)
                .foregroundStyle(liveHeartRateZone != nil ? Color.primary : Color.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if let liveHeartRateZone {
                HeartRateZoneBadge(zone: liveHeartRateZone, isCompact: true)
            }
        }
        if canPresentWatchGuide, let onTapHeartRateGuide, liveHeartRateZone == nil {
            Button(action: onTapHeartRateGuide) {
                content
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "心率", comment: "Heart rate a11y label"))
            .accessibilityValue(heartRateText)
            .accessibilityHint(
                String(
                    localized: "watch_guide.a11y.open_hint",
                    defaultValue: "Double-tap to view Apple Watch connection and install guide",
                    comment: "VoiceOver hint on disconnected/awaiting heart rate capsule"
                )
            )
        } else {
            content
        }
    }

    @ViewBuilder
    private var setKindTag: some View {
        if step.set.setType == .dropSet {
            Text(String(localized: "↳ 递减组", comment: "Drop set subtitle"))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.purple)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if step.set.setType == .pyramid {
            Text(String(localized: "↳ 金字塔组", comment: "Pyramid set subtitle"))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.teal)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if step.set.setType == .warmup {
            Text(String(localized: "热身组", comment: "Warmup set subtitle"))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Text(String(localized: "正式组", comment: "Working set subtitle"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryTint)
        }
    }

    private func elapsedText(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(workout.startDate)))
        return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }
}

extension FocusPetPhase {
    static func resolve(step: FocusStep?, isCompleted: Bool, restPhase: RestPhase) -> FocusPetPhase {
        if isCompleted || step == nil { return .completed }
        if restPhase == .resting { return .resting }
        return step?.set.setType == .warmup ? .warmup : .lifting
    }
}

private struct FocusHeroCard: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let step: FocusStep
    let phase: FocusPetPhase
    let palette: FocusAtmosphereTheme
    let layoutVariant: FocusStageLayoutVariant
    let weightUnit: WeightUnit
    let heartRateText: String
    let liveHeartRateZone: WorkoutHeartRateZone?
    #if DEBUG
    @Binding var simulatedBPM: Int
    #endif
    @Bindable var restTimer: RestTimerController
    let onFocus: (PersistentIdentifier?) -> Void
    let onAddSet: () -> Void
    let onStateChanged: () -> Void
    let onPersistenceError: () -> Void

    private var workout: Workout? { step.exercise.workout }
    private var next: FocusStep? {
        workout.flatMap {
            WorkoutDualModeEngine.nextIncompleteStep(after: step.set.persistentModelID, in: $0)
        }
    }
    private var liveBPM: Int? { HeartRateCadenceResolver.bpm(from: heartRateText) }
    private var effectiveBPM: Int {
        #if DEBUG
        HeartRateCadenceResolver.resolvedBPM(liveText: heartRateText, simulatedBPM: simulatedBPM)
        #else
        liveBPM ?? HeartRateCadenceResolver.defaultCadenceBPM
        #endif
    }
    var body: some View {
        VStack(spacing: 14) {
            phaseBadge
            #if DEBUG
            HeartRateCadenceSelector(
                simulatedBPM: $simulatedBPM,
                liveBPM: liveBPM,
                liveZone: liveHeartRateZone,
                effectiveBPM: effectiveBPM,
                palette: palette
            )
            #else
            HeartRateCadenceSelector(
                liveBPM: liveBPM,
                liveZone: liveHeartRateZone,
                effectiveBPM: effectiveBPM
            )
            #endif

            ZStack {
                RunningCatSpriteView(
                    variant: layoutVariant,
                    phase: phase,
                    bpm: effectiveBPM,
                    reduceMotion: reduceMotion
                )
                .frame(height: 236)

                if phase == .resting {
                    FocusRestCountdownRing(restTimer: restTimer, palette: palette)
                        .frame(width: 226, height: 226)
                }
            }
            .frame(maxWidth: .infinity)

            if phase == .resting {
                restQuickActions
            }
            progressRail
            referenceLine
            inputModules
            completeButton
            nextSetCaption
        }
        .padding(14)
    }

    private var restQuickActions: some View {
        HStack(spacing: 8) {
            restActionButton("−10s") { restTimer.adjustRest(by: -10) }
            restActionButton(String(localized: "跳过", comment: "Skip rest"), prominent: true) { restTimer.skipRest() }
            restActionButton("+10s") { restTimer.adjustRest(by: 10) }
        }
    }

    private func restActionButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(prominent ? .white : palette.primaryTint)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(
                    prominent ? palette.primaryTint : palette.primaryTint.opacity(0.14),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private var phaseBadge: some View {
        let exerciseTitle = step.exercise.exercise?.localizedName ?? String(
            localized: "active_workout.exercise_fallback",
            defaultValue: "Exercise",
            comment: "Fallback exercise title when exercise relation is nil"
        )
        return VStack(spacing: 5) {
            Text(phase.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryTint)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(
                String(
                    localized: "active_workout.focus_phase.set_summary",
                    defaultValue: "Set \(step.mainSetNumber + 1)/\(step.totalSetsInExercise) · \(exerciseTitle)",
                    comment: "Focus stage current set summary"
                )
            )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.primaryTint.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var inputModules: some View {
        if step.set.isUnilateral {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    tactileModule(title: "L · \(weightUnit.rawValue.uppercased())", value: step.set.weight, field: .weight)
                    tactileModule(title: "R · \(weightUnit.rawValue.uppercased())", value: step.set.weightRight ?? step.set.weight, field: .weightRight)
                }
                tactileModule(title: String(localized: "次数 · REPS", comment: "Reps module header"), value: Double(step.set.reps), field: .reps)
            }
        } else {
            HStack(spacing: 10) {
                tactileModule(
                    title: String(localized: "重量 · \(weightUnit.rawValue.uppercased())", comment: "Weight module header"),
                    value: step.set.weight,
                    field: .weight
                )
                tactileModule(
                    title: String(localized: "次数 · REPS", comment: "Reps module header"),
                    value: Double(step.set.reps),
                    field: .reps
                )
            }
        }
    }

    private func tactileModule(title: String, value: Double, field: SetField) -> some View {
        FocusTactileModule(
            title: title,
            value: WorkoutDualModeEngine.displayWeight(value, unit: field == .reps ? .kg : weightUnit),
            field: field,
            step: step,
            unit: weightUnit,
            palette: palette,
            onAddSet: onAddSet,
            onStateChanged: onStateChanged,
            onPersistenceError: onPersistenceError
        )
    }

    private var completeButton: some View {
        Button {
            let targetNext = next?.set.persistentModelID
            applyHintIfNeeded()
            step.set.isCompleted = true
            HapticManager.trigger(.setCompleted)
            restTimer.startRest(duration: step.set.restDuration ?? step.set.setType.defaultRestDuration)
            if let targetNext { onFocus(targetNext) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.headline.weight(.bold))
                Text(String(localized: "active_workout.complete_set", defaultValue: "完成本组", comment: "Complete current set"))
                    .font(.title3.weight(.bold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(
                LinearGradient(colors: [palette.primaryTint, palette.secondaryTint], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: step.set.isCompleted)
    }

    @ViewBuilder
    private var nextSetCaption: some View {
        if let next {
            let nextWeight = display(WorkoutDualModeEngine.displayWeight(next.set.weight, unit: weightUnit))
            Text(String(localized: "下一组：第 \(next.mainSetNumber + 1) 组 · \(nextWeight) \(weightUnit.rawValue) × \(next.set.reps)", comment: "Up next caption"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var progressRail: some View {
        let currentWorkout = workout ?? step.exercise.workout ?? Workout(type: .strength, startDate: Date(), exercises: [])
        let exerciseSteps = WorkoutDualModeEngine.focusSteps(for: step.exercise, in: currentWorkout)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(exerciseSteps, id: \.set.persistentModelID) { item in
                    Button { onFocus(item.set.persistentModelID) } label: {
                        Text(item.set.isCompleted ? "✓" : (item.set.persistentModelID == step.set.persistentModelID ? "●" : "○"))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(item.set.isCompleted ? .green : (item.set.persistentModelID == step.set.persistentModelID ? palette.primaryTint : .secondary))
                            .frame(minWidth: 36, minHeight: 36)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button(action: onAddSet) {
                    Image(systemName: "plus")
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "添加一组", comment: "Add set"))
            }
            .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var referenceLine: some View {
        let previous = workout.flatMap {
            PreviousSetLookup.previousMainSet(currentWorkout: $0, exercise: step.exercise.exercise, mainSetIndex: step.mainSetNumber, in: modelContext)
        }
        let advice = workout.flatMap {
            WorkoutDualModeEngine.computeExerciseProgressionAdvice(for: step.exercise, in: $0, using: modelContext)
        }
        return HStack(spacing: 8) {
            if let previous {
                Button {
                    WorkoutDualModeEngine.applyPreviousSet(previous, to: step.set)
                } label: {
                    Text(String(localized: "上次 \(display(WorkoutDualModeEngine.displayWeight(previous.weight, unit: weightUnit))) \(weightUnit.rawValue) × \(previous.reps)", comment: "Previous set reference"))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if let advice {
                Button {
                    WorkoutDualModeEngine.applyProgressionAdvice(advice, to: step.set)
                } label: {
                    Text("· ✨ \(display(WorkoutDualModeEngine.displayWeight(advice.suggestedWeight, unit: weightUnit))) \(weightUnit.rawValue) × \(advice.suggestedReps)")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(palette.primaryTint)
                }
                .buttonStyle(.plain)
            }
            if previous == nil, advice == nil {
                Text(String(localized: "准备开始本组", comment: "No previous set reference"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .center)
    }

    private func applyHintIfNeeded() {
        guard step.set.weight == 0 || step.set.reps == 0 else { return }
        if let workout, let previous = PreviousSetLookup.previousMainSet(currentWorkout: workout, exercise: step.exercise.exercise, mainSetIndex: step.mainSetNumber, in: modelContext) {
            if step.set.weight == 0 { step.set.weight = previous.weight }
            if step.set.isUnilateral, step.set.weightRight == nil || step.set.weightRight == 0 { step.set.weightRight = previous.weightRight ?? previous.weight }
            if step.set.reps == 0 { step.set.reps = previous.reps }
        }
        if let workout, let advice = WorkoutDualModeEngine.computeExerciseProgressionAdvice(for: step.exercise, in: workout, using: modelContext) {
            if step.set.weight == 0 { step.set.weight = advice.suggestedWeight }
            if step.set.isUnilateral, step.set.weightRight == nil || step.set.weightRight == 0 { step.set.weightRight = step.set.weight }
            if step.set.reps == 0 { step.set.reps = advice.suggestedReps }
        }
    }

    private func display(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(format: "%.1f", value)
    }
}

private struct FocusCompletedCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let layoutVariant: FocusStageLayoutVariant
    let palette: FocusAtmosphereTheme
    let heartRateText: String
    let liveHeartRateZone: WorkoutHeartRateZone?
    #if DEBUG
    @Binding var simulatedBPM: Int
    #endif
    let onFinish: () -> Void

    private var liveBPM: Int? { HeartRateCadenceResolver.bpm(from: heartRateText) }
    private var effectiveBPM: Int {
        #if DEBUG
        HeartRateCadenceResolver.resolvedBPM(liveText: heartRateText, simulatedBPM: simulatedBPM)
        #else
        liveBPM ?? HeartRateCadenceResolver.defaultCadenceBPM
        #endif
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(FocusPetPhase.completed.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(palette.primaryTint)
            #if DEBUG
            HeartRateCadenceSelector(
                simulatedBPM: $simulatedBPM,
                liveBPM: liveBPM,
                liveZone: liveHeartRateZone,
                effectiveBPM: effectiveBPM,
                palette: palette
            )
            #else
            HeartRateCadenceSelector(
                liveBPM: liveBPM,
                liveZone: liveHeartRateZone,
                effectiveBPM: effectiveBPM
            )
            #endif
            RunningCatSpriteView(
                variant: layoutVariant,
                phase: .completed,
                bpm: effectiveBPM,
                reduceMotion: reduceMotion
            )
            .frame(height: 270)
            Button(action: onFinish) {
                Text(String(localized: "active_workout.finish", defaultValue: "完成训练", comment: "Finish workout"))
                    .font(.headline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(18)
    }
}

struct HeartRateCadenceSelector: View {
    static let slotMinHeight: CGFloat = 32

    @Environment(\.theme) private var theme
    #if DEBUG
    @Binding var simulatedBPM: Int
    #endif
    let liveBPM: Int?
    let liveZone: WorkoutHeartRateZone?
    let effectiveBPM: Int
    #if DEBUG
    let palette: FocusAtmosphereTheme
    var showsDebugPresets: Bool = true
    #endif

    private var cadenceAccessibilityLabel: String {
        let speedLabel = HeartRateCadenceResolver.speedLabel(for: effectiveBPM)
        return String(
            localized: "active_workout.focus_cadence.a11y",
            defaultValue: "Heart rate cadence \(effectiveBPM) BPM · \(speedLabel)",
            comment: "VoiceOver label for focus stage heart rate cadence readout"
        )
    }

    var body: some View {
        #if DEBUG
        if showsDebugPresets {
            HStack(alignment: .center, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach([92, 136, 172], id: \.self) { bpm in
                            Button {
                                simulatedBPM = bpm
                            } label: {
                                Text("♥ \(bpm) \(Self.presetBadgeTitle(for: bpm))")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(effectiveBPM == bpm ? palette.primaryTint : .secondary)
                                    .padding(.horizontal, 7)
                                    .frame(minHeight: Self.slotMinHeight)
                                    .background(
                                        effectiveBPM == bpm ? palette.primaryTint.opacity(0.16) : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(liveBPM != nil)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let liveBPM {
                    liveHeartRateReadout(bpm: liveBPM)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Self.slotMinHeight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(cadenceAccessibilityLabel)
        } else {
            releaseCadenceSlot
        }
        #else
        releaseCadenceSlot
        #endif
    }

    @ViewBuilder
    private var releaseCadenceSlot: some View {
        if let liveBPM {
            HStack(alignment: .center, spacing: 8) {
                Spacer(minLength: 0)
                liveHeartRateReadout(bpm: liveBPM)
            }
            .frame(maxWidth: .infinity, minHeight: Self.slotMinHeight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(cadenceAccessibilityLabel)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: Self.slotMinHeight, maxHeight: Self.slotMinHeight)
                .accessibilityHidden(true)
        }
    }

    private func liveHeartRateReadout(bpm: Int) -> some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: "heart.fill")
                .font(.caption2)
                .foregroundStyle(theme.heartAlert)
                .accessibilityHidden(true)
            Text("\(bpm)")
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if let liveZone {
                HeartRateZoneBadge(zone: liveZone, isCompact: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    #if DEBUG
    private static func presetBadgeTitle(for bpm: Int) -> String {
        switch bpm {
        case 92:
            String(
                localized: "active_workout.focus_cadence.preset_easy",
                defaultValue: "Easy",
                comment: "Debug focus cadence preset 92 BPM label"
            )
        case 136:
            String(
                localized: "active_workout.focus_cadence.preset_fat_burn",
                defaultValue: "Burn",
                comment: "Debug focus cadence preset 136 BPM label"
            )
        default:
            String(
                localized: "active_workout.focus_cadence.preset_sprint",
                defaultValue: "Sprint",
                comment: "Debug focus cadence preset 172 BPM label"
            )
        }
    }
    #endif
}

private struct FocusRestCountdownRing: View {
    @Bindable var restTimer: RestTimerController
    let palette: FocusAtmosphereTheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let total = max(1, restTimer.restTotalDuration ?? 1)
            let remaining = max(0, Int((restTimer.restEndDate ?? context.date).timeIntervalSince(context.date)))
            let progress = min(1, max(0, Double(remaining) / total))
            ZStack {
                Circle().stroke(palette.secondaryTint.opacity(0.16), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(palette.primaryTint, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
                        .font(.system(size: 24, weight: .heavy, design: .rounded).monospacedDigit())
                    Text(
                        String(
                            localized: "active_workout.focus_rest.recover",
                            defaultValue: "Recover",
                            comment: "Focus rest countdown ring subtitle"
                        )
                    )
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .allowsHitTesting(false)
        }
    }
}

struct RunningCatSpriteView: View {
    let variant: FocusStageLayoutVariant
    let phase: FocusPetPhase
    let bpm: Int
    let reduceMotion: Bool

    private var isRunning: Bool {
        phase == .warmup || phase == .lifting
    }

    private var playbackFrameRate: Double {
        isRunning ? HeartRateCadenceResolver.frameRate(for: bpm) : 2
    }

    private var frameCount: Int {
        isRunning ? 5 : 2
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 3600 : 1 / playbackFrameRate)) { context in
            let frame = reduceMotion
                ? 0
                : Int(context.date.timeIntervalSinceReferenceDate * playbackFrameRate) % frameCount
            Image(spriteName(for: frame))
                .resizable()
                .renderingMode(.template)
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 180)
                .foregroundStyle(.primary)
                .accessibilityLabel(String(localized: "心率同步跑动小猫", comment: "Heart-rate synchronized running cat sprite"))
                .accessibilityValue(String(localized: "\(Int(playbackFrameRate.rounded())) FPS", comment: "Sprite playback rate"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func spriteName(for frame: Int) -> String {
        isRunning ? "cat_run_\(frame)" : "cat_rest_\(frame)"
    }
}

private struct FocusTactileModule: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text: String
    @State private var focusRequestID = 0
    @State private var isFocused = false
    @State private var stepTrigger = 0

    let title: String
    let value: Double
    let field: SetField
    let step: FocusStep
    let unit: WeightUnit
    let palette: FocusAtmosphereTheme
    let onAddSet: () -> Void
    let onStateChanged: () -> Void
    let onPersistenceError: () -> Void

    init(
        title: String,
        value: Double,
        field: SetField,
        step: FocusStep,
        unit: WeightUnit,
        palette: FocusAtmosphereTheme,
        onAddSet: @escaping () -> Void,
        onStateChanged: @escaping () -> Void,
        onPersistenceError: @escaping () -> Void = {}
    ) {
        let initialText = value == 0
            ? ""
            : (value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(format: "%.1f", value))
        _text = State(initialValue: initialText)
        self.title = title
        self.value = value
        self.field = field
        self.step = step
        self.unit = unit
        self.palette = palette
        self.onAddSet = onAddSet
        self.onStateChanged = onStateChanged
        self.onPersistenceError = onPersistenceError
    }

    private var displayHeroString: String {
        if !text.isEmpty { return text }
        return "0"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(spacing: 12) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(palette.primaryTint)

            ZStack {
                Text(displayHeroString)
                    .font(.system(size: 52, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(text.isEmpty ? Color.secondary.opacity(0.45) : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(reduceMotion ? .opacity : .numericText())
                    .allowsHitTesting(false)

                #if canImport(UIKit) && !os(macOS)
                let input = SelectAllTextField(
                    placeholder: "",
                    text: $text,
                    keyboardType: field.isDecimalEnabled ? .decimalPad : .numberPad,
                    font: .systemFont(ofSize: 44, weight: .bold),
                    useCustomKeyboard: true,
                    field: field,
                    exercise: step.exercise.exercise,
                    setType: step.set.setType,
                    onLeftAction: handleLeftAction,
                    onFocusChange: { newField in
                        isFocused = (newField == field)
                    }
                )
                WorkoutSetInput(
                    input,
                    theme: theme,
                    focusRequestID: focusRequestID,
                    textColor: .clear
                )
                .frame(maxWidth: .infinity, minHeight: 64)
                .contentShape(Rectangle())
                .onTapGesture {
                    focusRequestID &+= 1
                }
                .onChange(of: text) { _, newValue in
                    applyEditedText(newValue)
                }
                #else
                TextField("0", text: $text)
                    .multilineTextAlignment(.center)
                    .opacity(0.02)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .onChange(of: text) { _, newValue in
                        applyEditedText(newValue)
                    }
                #endif
            }
            .frame(maxWidth: .infinity, minHeight: 68)

            HStack(spacing: 8) {
                let delta = field == .reps ? "1" : (unit == .lb ? "5" : "2.5")
                let stepField: FocusSetStepper.Field = field == .reps
                    ? .reps
                    : (field == .weightRight ? .weightRight : .weight)
                stepperButton("−\(delta)") {
                    FocusSetStepper.adjust(stepField, by: -1, unit: unit, set: step.set)
                    stepTrigger &+= 1
                    syncFromModel()
                }
                stepperButton("+\(delta)") {
                    FocusSetStepper.adjust(stepField, by: 1, unit: unit, set: step.set)
                    stepTrigger &+= 1
                    syncFromModel()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(palette.primaryTint.opacity(0.10), in: shape)
        .overlay {
            shape.strokeBorder(
                isFocused ? palette.primaryTint : palette.primaryTint.opacity(0.25),
                lineWidth: isFocused ? 2 : 1.5
            )
        }
        .sensoryFeedback(.selection, trigger: stepTrigger)
        .onChange(of: value) { _, _ in
            if !isFocused {
                syncFromModel()
            }
        }
        .onChange(of: step.set.persistentModelID) { _, _ in
            syncFromModel()
        }
    }

    private func stepperButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(palette.primaryTint)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(
                    palette.primaryTint.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func applyEditedText(_ raw: String) {
        if field == .reps {
            let filtered = raw.filter(\.isNumber)
            if filtered != raw { text = filtered }
            step.set.reps = Int(filtered) ?? 0
        } else {
            let number = Double(raw) ?? 0
            let kg = unit == .lb ? number / 2.20462 : number
            if field == .weightRight {
                step.set.weightRight = max(0, kg)
            } else {
                step.set.weight = max(0, kg)
            }
        }
    }

    private func handleLeftAction(_ action: LeftKeyAction) {
        switch action {
        case .toggleUnilateral:
            SetRow.toggleExerciseWeightMode(from: step.set)
            onStateChanged()
        case .setWarmup:
            step.set.setType = step.set.setType == .warmup ? .working : .warmup
            onStateChanged()
        case .addDropSet:
            if FocusStageSetActions.addSubSet(
                for: step,
                type: .dropSet,
                using: modelContext,
                onStateChanged: onStateChanged
            ) == nil {
                onPersistenceError()
            }
        case .addSet:
            onAddSet()
        case .toggleWeightUnit:
            UserDefaults.standard.set((unit == .kg ? WeightUnit.lb : .kg).rawValue, forKey: "weightUnit")
        case .copyToNext:
            if let workout = step.exercise.workout,
               let next = WorkoutDualModeEngine.nextIncompleteStep(after: step.set.persistentModelID, in: workout) {
                next.set.weight = step.set.weight
                next.set.weightRight = step.set.weightRight
                next.set.reps = step.set.reps
                onStateChanged()
            }
        case .applyAISuggestion:
            if let workout = step.exercise.workout,
               let advice = WorkoutDualModeEngine.computeExerciseProgressionAdvice(for: step.exercise, in: workout, using: modelContext) {
                WorkoutDualModeEngine.applyProgressionAdvice(advice, to: step.set)
                syncFromModel()
                onStateChanged()
            }
        }
    }

    private func syncFromModel() {
        if field == .reps {
            text = step.set.reps == 0 ? "" : "\(step.set.reps)"
        } else {
            let kg = field == .weightRight ? (step.set.weightRight ?? step.set.weight) : step.set.weight
            let disp = WorkoutDualModeEngine.displayWeight(kg, unit: unit)
            text = disp == 0 ? "" : (disp.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(disp)) : String(format: "%.1f", disp))
        }
    }
}
