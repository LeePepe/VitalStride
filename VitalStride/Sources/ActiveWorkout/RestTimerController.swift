import Foundation
import os
import TelemetryKit

private let logger = Logger(subsystem: "com.vitalstride", category: "RestTimer")

enum RestPhase {
    case idle
    case resting
    case completed
}

@MainActor
@Observable
final class RestTimerController {
    private(set) var restEndDate: Date?
    private(set) var restTotalDuration: TimeInterval?
    private(set) var phase: RestPhase = .idle
    private(set) var isSuppressedForWorkoutEnd: Bool = false

    let completedDisplayDuration: TimeInterval
    private let notificationScheduler: any RestNotificationScheduling
    private let liveActivityManager: any RestLiveActivityManaging
    private let telemetry: TelemetryService
    private var restGeneration = 0
    private var liveActivityStartTask: Task<Void, Never>?

    init(
        completedDisplayDuration: TimeInterval = 2,
        notificationScheduler: any RestNotificationScheduling = RestNotificationScheduler(),
        liveActivityManager: any RestLiveActivityManaging = RestLiveActivityManager(),
        telemetry: TelemetryService = .shared
    ) {
        self.completedDisplayDuration = completedDisplayDuration
        self.notificationScheduler = notificationScheduler
        self.liveActivityManager = liveActivityManager
        self.telemetry = telemetry
    }

    func startRest(duration: TimeInterval = 60) {
        guard !isSuppressedForWorkoutEnd else { return }
        restGeneration += 1
        let generation = restGeneration
        let endDate = Date().addingTimeInterval(duration)
        restEndDate = endDate
        restTotalDuration = duration
        phase = .resting
        Task {
            await notificationScheduler.scheduleRestComplete(afterSeconds: duration)
            if restGeneration != generation {
                notificationScheduler.cancelPendingRestNotification()
            }
        }
        liveActivityStartTask?.cancel()
        liveActivityStartTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.restGeneration == generation, self.phase == .resting else {
                return
            }
            await self.liveActivityManager.startActivity(
                totalDuration: duration,
                endDate: endDate
            )
            if Task.isCancelled || self.restGeneration != generation || self.phase != .resting {
                guard self.phase != .resting else { return }
                await self.liveActivityManager.endActivity(
                    reason: self.phase == .completed ? .completed : .skipped
                )
            }
        }
        telemetry.trackNonisolated(
            .restTimerStarted(durationSeconds: max(0, Int(duration)))
        )
    }

    func adjustRest(by seconds: TimeInterval) {
        guard phase == .resting, let currentEnd = restEndDate else { return }
        let newEnd = currentEnd.addingTimeInterval(seconds)
        restEndDate = newEnd
        let newTotal = max(0, (restTotalDuration ?? 0) + seconds)
        restTotalDuration = newTotal
        let remaining = newEnd.timeIntervalSinceNow
        if remaining > 0 {
            restGeneration += 1
            let generation = restGeneration
            Task {
                await notificationScheduler.scheduleRestComplete(
                    afterSeconds: remaining
                )
                if restGeneration != generation {
                    notificationScheduler.cancelPendingRestNotification()
                }
            }
            Task { [weak self] in
                guard let self, self.restGeneration == generation, self.phase == .resting else { return }
                await self.liveActivityManager.updateActivity(
                    endDate: newEnd,
                    totalDuration: newTotal
                )
            }
            logger.info(
                "rest_notification_rescheduled remaining=\(Int(remaining), privacy: .public)"
            )
        } else {
            restGeneration += 1
            notificationScheduler.cancelPendingRestNotification()
            logger.info("rest_notification_cancelled reason=adjust_expired")
        }
    }

    func skipRest() {
        restGeneration += 1
        liveActivityStartTask?.cancel()
        liveActivityStartTask = nil
        let wasResting = phase == .resting
        restEndDate = nil
        restTotalDuration = nil
        phase = .idle
        notificationScheduler.cancelPendingRestNotification()
        Task {
            await liveActivityManager.endActivity(reason: .skipped)
        }
        logger.info("rest_notification_cancelled reason=skip")
        if wasResting {
            telemetry.trackNonisolated(.restTimerSkipped)
        }
    }

    func cancelRestForWorkoutEnd() {
        isSuppressedForWorkoutEnd = true
        restGeneration += 1
        liveActivityStartTask?.cancel()
        liveActivityStartTask = nil
        notificationScheduler.cancelPendingRestNotification()
        let hadRestState = phase == .resting || restEndDate != nil
        restEndDate = nil
        restTotalDuration = nil
        phase = .idle
        if hadRestState {
            Task {
                await liveActivityManager.endActivity(reason: .workoutEnded)
            }
            logger.info("rest_notification_cancelled reason=workout_ended")
        }
    }

    /// Suppresses new rest starts immediately and awaits Live Activity termination
    /// completion so the post-finish summary never opens while a rest Live Activity
    /// is still active or racing to start.
    func cancelRestForWorkoutEndAndAwait() async {
        isSuppressedForWorkoutEnd = true
        restGeneration += 1
        let pendingStart = liveActivityStartTask
        liveActivityStartTask?.cancel()
        liveActivityStartTask = nil
        notificationScheduler.cancelPendingRestNotification()
        let hadRestState = phase == .resting || restEndDate != nil || pendingStart != nil
        restEndDate = nil
        restTotalDuration = nil
        phase = .idle
        if let pendingStart {
            await pendingStart.value
        }
        if hadRestState {
            await liveActivityManager.endActivity(reason: .workoutEnded)
            logger.info("rest_notification_cancelled reason=workout_ended")
        }
    }

    /// Suppresses new rest timer starts while `finishWorkout()` persists to SwiftData,
    /// keeping any active or in-flight Live Activity handle intact so
    /// `cancelRestForWorkoutEndAndAwait()` can join and terminate it cleanly.
    func beginFinishingSuppression() {
        isSuppressedForWorkoutEnd = true
    }

    func resetWorkoutEndSuppression() {
        isSuppressedForWorkoutEnd = false
    }

    func dismissCompleted() {
        guard phase == .completed else { return }
        restEndDate = nil
        restTotalDuration = nil
        phase = .idle
    }

    func handleTimerTask() async {
        guard let restEnd = restEndDate, phase == .resting else { return }
        let remaining = restEnd.timeIntervalSinceNow
        if remaining > 0 {
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch { return }
        }
        guard restEndDate == restEnd else { return }
        restGeneration += 1
        liveActivityStartTask?.cancel()
        liveActivityStartTask = nil
        phase = .completed
        await liveActivityManager.endActivity(reason: .completed)
        telemetry.trackNonisolated(.restTimerCompleted)
        do {
            try await Task.sleep(for: .seconds(completedDisplayDuration))
        } catch { return }
        guard restEndDate == restEnd, phase == .completed else { return }
        restEndDate = nil
        restTotalDuration = nil
        phase = .idle
    }
}
