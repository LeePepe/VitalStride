import Foundation
import HealthKitService
import Observation
import os
import SwiftData
import TelemetryKit
import VitalModels
import VitalUI

private let logger = Logger(subsystem: "com.vitalstride", category: "ActiveWorkoutCoordinator")

private struct CoordinatorNoOpRestNotificationScheduler: RestNotificationScheduling {
    func scheduleRestComplete(afterSeconds seconds: TimeInterval) async {}
    func cancelPendingRestNotification() {}
}

private struct CoordinatorNoOpRestLiveActivityManager: RestLiveActivityManaging {
    func startActivity(totalDuration: TimeInterval, endDate: Date) async {}
    func updateActivity(endDate: Date, totalDuration: TimeInterval) async {}
    func endActivity(reason: RestLiveActivityEndReason) async {}
}

@ModelActor
actor WorkoutSummaryHistoryReader {
    func fetchPriorCompletedWorkoutInputs(
        excluding workoutID: PersistentIdentifier,
        before startDate: Date
    ) -> [WorkoutSummaryWorkoutInput] {
        guard !Task.isCancelled else { return [] }
        let descriptor = FetchDescriptor<Workout>(
            predicate: #Predicate<Workout> { candidate in
                candidate.endDate != nil && candidate.startDate < startDate
            }
        )
        do {
            try Task.checkCancellation()
            let workouts = try modelContext.fetch(descriptor)
            var inputs: [WorkoutSummaryWorkoutInput] = []
            inputs.reserveCapacity(workouts.count)
            for candidate in workouts {
                try Task.checkCancellation()
                guard candidate.persistentModelID != workoutID else { continue }
                inputs.append(WorkoutSummaryCalculator.makeInput(from: candidate))
            }
            return inputs
        } catch is CancellationError {
            return []
        } catch {
            logger.error("Failed to fetch prior completed workouts in background reader; continuing without history")
            return []
        }
    }

    /// Nonisolated off-MainActor reader that propagates parent task cancellation
    /// directly into the detached history read.
    nonisolated static func fetchPriorCompletedWorkoutInputsOffMain(
        modelContainer: ModelContainer,
        excluding workoutID: PersistentIdentifier,
        before startDate: Date
    ) async -> [WorkoutSummaryWorkoutInput] {
        let detachedTask = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [WorkoutSummaryWorkoutInput]() }
            let reader = WorkoutSummaryHistoryReader(modelContainer: modelContainer)
            return await reader.fetchPriorCompletedWorkoutInputs(
                excluding: workoutID,
                before: startDate
            )
        }
        return await withTaskCancellationHandler {
            await detachedTask.value
        } onCancel: {
            detachedTask.cancel()
        }
    }
}

/// Root-owned coordinator for an active strength workout session.
///
/// Hoisted to `ContentView` and injected into `@Environment` so minimizing
/// `ActiveWorkoutView` preserves 100% of active session state:
/// - SwiftData `Workout` & `startTime`
/// - `RestTimerController` (including active countdown + Live Activity)
/// - `SetDeletionUndoController` & `RestCompletedPresenter`
/// - Apple Watch `WorkoutSessionManaging` lifecycle, HR stream, and set sync
@MainActor
@Observable
final class ActiveWorkoutCoordinator {
    // MARK: - Presentation & Session State

    private(set) var workout: Workout?
    private(set) var startTime: Date = Date()
    var isPresentedFullScreen: Bool = false
    var showingStartOptions: Bool = false
    var pendingStartConfirmationSource: WorkoutStartSource?
    var showingDuplicateSessionAlert: Bool = false

    // MARK: - Hoisted Active Workout UI State

    var selectedExerciseID: PersistentIdentifier?
    var focusedSetID: PersistentIdentifier?
    var inlineRestExerciseID: PersistentIdentifier?
    var isFinishingWorkout: Bool = false
    private(set) var completedSummarySnapshot: WorkoutSummarySnapshot?
    private(set) var completedSummaryActiveCaloriesKcal: Int?
    private(set) var summaryWorkoutID: PersistentIdentifier?
    private(set) var summarySessionToken: UUID?
    private var summaryEnrichmentTask: Task<Void, Never>?
    private var terminatedWatchWorkoutIDs: Set<PersistentIdentifier> = []

    // MARK: - Hoisted Controllers

    let restTimer: RestTimerController
    let undoController: SetDeletionUndoController
    let restCompletedPresenter: RestCompletedPresenter

    /// Marks whether root `ContentView` owns `.task` execution for Watch
    /// observers and `restTimer.handleTimerTask()`. Standalone previews that
    /// instantiate `ActiveWorkoutView` directly leave this `false` and run
    /// those tasks locally.
    var isRootManaged: Bool = false

    // MARK: - Watch Session & Heart Rate Continuity

    #if !os(macOS)
    private(set) var sessionManager: (any WorkoutSessionManaging)?
    private var activeWatchWorkoutID: PersistentIdentifier?
    let watchBridgeState = ActiveWorkoutWatchBridgeState()
    private(set) var currentHeartRate: Double?
    private(set) var heartRateReceivedAt: Date?
    var hrConnectionState: WatchConnectionState = .unsupported
    private(set) var receivedHRSampleCount: Int = 0
    private(set) var userMaxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    private var sessionHRSum: Double = 0
    private var sessionHRCount: Int = 0
    private var sessionHRMax: Double = 0
    #endif

    // MARK: - Derived State

    var hasActiveWorkout: Bool {
        workout != nil
    }

    var isPresentingSummary: Bool {
        completedSummarySnapshot != nil
    }

    var isExpanded: Bool {
        isPresentedFullScreen
    }

    var hasMinimizedWorkout: Bool {
        workout != nil && !isPresentedFullScreen
    }

    var sortedExercises: [WorkoutExercise] {
        (workout?.exercises ?? []).sorted { $0.order < $1.order }
    }

    var completedSetCount: Int {
        (workout?.exercises ?? []).reduce(0) { partial, exercise in
            partial + (exercise.sets ?? []).filter(\.isCompleted).count
        }
    }

    var totalSetCount: Int {
        (workout?.exercises ?? []).reduce(0) { $0 + ($1.sets?.count ?? 0) }
    }

    /// Title displayed on `MiniWorkoutBar`: active exercise name, first
    /// exercise name, or localized default strength workout title.
    var miniBarDisplayTitle: String {
        let ordered = sortedExercises
        if let selectedID = selectedExerciseID,
           let selected = ordered.first(where: { $0.persistentModelID == selectedID }),
           let name = selected.exercise?.localizedName,
           !name.isEmpty {
            return name
        }
        if let firstName = ordered.first?.exercise?.localizedName, !firstName.isEmpty {
            return firstName
        }
        return String(
            localized: "mini_workout_bar.default_title",
            defaultValue: "Strength Workout",
            comment: "Default title on mini workout bar when no exercise is added yet"
        )
    }

    static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    // MARK: - Initialization

    init(
        restTimer: RestTimerController? = nil,
        undoController: SetDeletionUndoController = SetDeletionUndoController(),
        restCompletedPresenter: RestCompletedPresenter = RestCompletedPresenter()
    ) {
        if let restTimer {
            self.restTimer = restTimer
        } else if Self.isRunningUnderXCTest {
            self.restTimer = RestTimerController(
                notificationScheduler: CoordinatorNoOpRestNotificationScheduler(),
                liveActivityManager: CoordinatorNoOpRestLiveActivityManager()
            )
        } else {
            self.restTimer = RestTimerController()
        }
        self.undoController = undoController
        self.restCompletedPresenter = restCompletedPresenter
    }

    #if !os(macOS)
    func attachWatchSessionManagerForTesting(_ manager: (any WorkoutSessionManaging)?) {
        sessionManager = manager
        activeWatchWorkoutID = manager == nil ? nil : workout?.persistentModelID
    }
    #endif

    // MARK: - Session Lifecycle & Duplicate-Session Guard

    /// Entry point for "+" FAB or "Start Workout" CTAs.
    /// When no workout is active, opens the start-options sheet.
    /// When a workout is already active, triggers the explicit duplicate-session
    /// confirmation alert instead of silently creating a second unfinished session.
    func requestStartWorkoutTrigger() {
        if workout != nil {
            pendingStartConfirmationSource = nil
            showingDuplicateSessionAlert = true
        } else {
            showingStartOptions = true
        }
    }

    /// Starts or resumes a workout from `source`.
    /// If a different workout is already active, records `pendingStartConfirmationSource`
    /// and presents the duplicate-session guard without inserting a duplicate record.
    func start(
        source: WorkoutStartSource,
        using modelContext: ModelContext,
        now: Date = Date()
    ) {
        if let existingActive = workout {
            if case .resume(let requested) = source,
               requested.persistentModelID == existingActive.persistentModelID {
                expand()
                return
            }
            pendingStartConfirmationSource = source
            showingDuplicateSessionAlert = true
            return
        }

        resolveAndActivate(source: source, using: modelContext, now: now)
    }

    /// Routes crash-recovery resume directly into the root coordinator.
    func resume(
        _ existingWorkout: Workout,
        using modelContext: ModelContext
    ) {
        start(source: .resume(existingWorkout), using: modelContext)
    }

    /// Resolves and attaches an active workout if none is currently loaded.
    /// Used by standalone `ActiveWorkoutView` previews/tests that bypass
    /// `ContentView`'s start sheet.
    func ensureWorkoutResolved(
        source: WorkoutStartSource,
        using modelContext: ModelContext,
        now: Date = Date()
    ) {
        guard workout == nil else { return }
        resolveAndActivate(source: source, using: modelContext, now: now, presentFullScreen: isPresentedFullScreen)
    }

    /// Collapses the full-screen workout into `MiniWorkoutBar` without altering
    /// `AppNavigation.selectedTab` or tearing down timers / Watch session state.
    func minimize() {
        guard workout != nil else { return }
        isPresentedFullScreen = false
        logger.info("Active workout minimized")
    }

    /// Re-expands the minimized active workout into full-screen presentation.
    func expand() {
        guard workout != nil else { return }
        showingDuplicateSessionAlert = false
        pendingStartConfirmationSource = nil
        isPresentedFullScreen = true
        logger.info("Active workout expanded")
    }

    /// User selected "Resume Current Workout" from the duplicate-session guard.
    func confirmResumeExistingWorkout() {
        pendingStartConfirmationSource = nil
        showingDuplicateSessionAlert = false
        expand()
    }

    /// User selected "Cancel" from the duplicate-session guard.
    func cancelDuplicateStartConfirmation() {
        pendingStartConfirmationSource = nil
        showingDuplicateSessionAlert = false
    }

    /// User selected "Discard & Start New" from the duplicate-session guard.
    /// Cleanly discards the active workout (ending Watch session & timers) and
    /// either starts the queued `pendingStartConfirmationSource` or opens
    /// `StartWorkoutView`.
    func discardCurrentAndStartNew(
        using modelContext: ModelContext,
        now: Date = Date()
    ) {
        let queuedSource = pendingStartConfirmationSource
        pendingStartConfirmationSource = nil
        showingDuplicateSessionAlert = false

        discardActiveWorkout(using: modelContext)

        if let queuedSource {
            resolveAndActivate(source: queuedSource, using: modelContext, now: now)
        } else {
            showingStartOptions = true
        }
    }

    /// Discards the currently active workout, cancels timers, ends Watch session,
    /// deletes the unfinished SwiftData `Workout`, and clears coordinator state.
    func discardActiveWorkout(using modelContext: ModelContext) {
        guard !isFinishingWorkout else { return }
        restTimer.cancelRestForWorkoutEnd()
        undoController.clear()
        restCompletedPresenter.dismiss()

        #if !os(macOS)
        if let manager = sessionManager {
            let discardedWorkout = workout
            let discardedWatchUUID = discardedWorkout.map { watchBridgeState.workoutUUID(for: $0) }
            Task {
                await manager.endSession(workoutID: discardedWatchUUID, save: false)
            }
        }
        #endif

        if let activeWorkout = workout {
            modelContext.delete(activeWorkout)
            do {
                try modelContext.save()
            } catch {
                logger.error("Failed to persist discarded workout: \(error.localizedDescription, privacy: .private)")
            }
        }
        TelemetryService.shared.trackNonisolated(.workoutDiscarded)
        clearCompletedOrDiscardedSession()
    }

    /// Clears all session references once a workout has been finished or discarded.
    func clearCompletedOrDiscardedSession() {
        summaryEnrichmentTask?.cancel()
        summaryEnrichmentTask = nil
        restTimer.cancelRestForWorkoutEnd()
        undoController.clear()
        restCompletedPresenter.dismiss()
        workout = nil
        selectedExerciseID = nil
        focusedSetID = nil
        inlineRestExerciseID = nil
        isPresentedFullScreen = false
        isFinishingWorkout = false
        completedSummarySnapshot = nil
        completedSummaryActiveCaloriesKcal = nil
        summaryWorkoutID = nil
        summarySessionToken = nil
        terminatedWatchWorkoutIDs.removeAll()
        pendingStartConfirmationSource = nil
        showingDuplicateSessionAlert = false
        #if !os(macOS)
        sessionManager = nil
        activeWatchWorkoutID = nil
        currentHeartRate = nil
        heartRateReceivedAt = nil
        hrConnectionState = .unsupported
        receivedHRSampleCount = 0
        sessionHRSum = 0
        sessionHRCount = 0
        sessionHRMax = 0
        #endif
    }

    /// Safely persists `workout.finish(at:)` and restores only the uncommitted finish fields
    /// (`endDate` and newly-marked sets) on failure — never calling shared `modelContext.rollback()`.
    @discardableResult
    static func commitWorkoutFinish(
        workout: Workout,
        at finishDate: Date,
        in modelContext: ModelContext,
        saveContext: (ModelContext) throws -> Void = { try $0.save() }
    ) -> Bool {
        let previousEndDate = workout.endDate
        var previouslyIncompleteSets: [ExerciseSet] = []
        for exercise in (workout.exercises ?? []) {
            for item in (exercise.sets ?? []) where !item.isCompleted {
                previouslyIncompleteSets.append(item)
            }
        }
        workout.finish(at: finishDate)
        do {
            try saveContext(modelContext)
            return true
        } catch {
            workout.endDate = previousEndDate
            for item in previouslyIncompleteSets {
                item.isCompleted = false
            }
            logger.error("Failed to persist finished workout; restored uncommitted finish fields")
            return false
        }
    }

    /// Validated interval helper — returns `nil` when `endDate <= startDate` so callers
    /// never trap `DateInterval(start:end:)` with `NSInvalidArgumentException`.
    static func validatedWorkoutInterval(startDate: Date, endDate: Date?) -> DateInterval? {
        guard let endDate, endDate > startDate else { return nil }
        return DateInterval(start: startDate, end: endDate)
    }

    /// Production base-snapshot builder: validates `[startDate, endDate]` once and
    /// omits live HR stats whenever the interval is zero-length or inverted (`endDate <= startDate`).
    static func makeBaseSummarySnapshot(
        workoutInput: WorkoutSummaryWorkoutInput,
        startDate: Date,
        endDate: Date?,
        capturedLiveHeartRateStats: WorkoutHeartRateStats?
    ) -> (snapshot: WorkoutSummarySnapshot, validInterval: DateInterval?, effectiveLiveHeartRateStats: WorkoutHeartRateStats?) {
        let validInterval = validatedWorkoutInterval(startDate: startDate, endDate: endDate)
        let effectiveLiveHR = validInterval != nil ? capturedLiveHeartRateStats : nil
        let snapshot = WorkoutSummaryCalculator.compute(
            workout: workoutInput,
            priorCompletedWorkouts: [],
            heartRateStats: effectiveLiveHR
        )
        return (snapshot, validInterval, effectiveLiveHR)
    }

    /// Transitions the active workout container into the post-finish summary view.
    /// Called only after `workout.finish()` has already been persisted to SwiftData
    /// so crash recovery can never resurrect the completed workout as an orphan.
    @discardableResult
    func presentCompletedSummary(
        _ snapshot: WorkoutSummarySnapshot,
        for workoutID: PersistentIdentifier? = nil,
        activeCaloriesKcal: Int? = nil
    ) -> UUID {
        summaryEnrichmentTask?.cancel()
        summaryEnrichmentTask = nil
        let token = UUID()
        summarySessionToken = token
        summaryWorkoutID = workoutID ?? workout?.persistentModelID
        completedSummarySnapshot = snapshot
        completedSummaryActiveCaloriesKcal = activeCaloriesKcal
        return token
    }

    /// Applies an asynchronous summary enrichment only if the same workout summary
    /// session is still active (never revives a dismissed summary after Done).
    @discardableResult
    func applyEnrichedSummaryIfActive(
        _ snapshot: WorkoutSummarySnapshot,
        activeCaloriesKcal: Int? = nil,
        expectedWorkoutID: PersistentIdentifier,
        expectedSessionToken: UUID
    ) -> Bool {
        guard completedSummarySnapshot != nil,
              summaryWorkoutID == expectedWorkoutID,
              summarySessionToken == expectedSessionToken else {
            return false
        }
        completedSummarySnapshot = snapshot
        if let activeCaloriesKcal {
            completedSummaryActiveCaloriesKcal = activeCaloriesKcal
        }
        return true
    }

    func registerSummaryEnrichmentTask(_ task: Task<Void, Never>) {
        summaryEnrichmentTask?.cancel()
        summaryEnrichmentTask = task
    }

    /// Production summary presentation + session-scoped cancellable enrichment entry point:
    /// awaits Live Activity termination first, presents the base snapshot immediately, and
    /// then registers a cancellable enrichment task that updates the rendered snapshot in-place
    /// only if the same summary session is still active.
    func presentSummaryAndStartEnrichment(
        baseSnapshot: WorkoutSummarySnapshot,
        for workoutID: PersistentIdentifier,
        enrich: @escaping @MainActor (UUID) async -> Void
    ) async -> UUID? {
        await restTimer.cancelRestForWorkoutEndAndAwait()
        guard isFinishingWorkout, workout?.persistentModelID == workoutID else {
            return nil
        }
        let sessionToken = presentCompletedSummary(baseSnapshot, for: workoutID)
        let task = Task { @MainActor [weak self] in
            guard self != nil, !Task.isCancelled else { return }
            await enrich(sessionToken)
        }
        registerSummaryEnrichmentTask(task)
        return sessionToken
    }

    #if !os(macOS)
    /// Idempotently terminates the paired Watch workout session for `workoutID` across
    /// every finish branch, passing `watchWorkoutUUID` so a delayed termination on the
    /// shared `PhoneWorkoutSessionManager` actor never deactivates a newer workout's session.
    @discardableResult
    func endWatchSessionIdempotently(
        for workoutID: PersistentIdentifier,
        watchWorkoutUUID: UUID? = nil,
        save: Bool,
        manager: (any WorkoutSessionManaging)? = nil
    ) async -> String? {
        guard !terminatedWatchWorkoutIDs.contains(workoutID) else { return nil }
        terminatedWatchWorkoutIDs.insert(workoutID)
        let targetManager = manager ?? sessionManager
        if activeWatchWorkoutID == workoutID {
            sessionManager = nil
            activeWatchWorkoutID = nil
        }
        let sessionUUID = await targetManager?.endSession(workoutID: watchWorkoutUUID, save: save)
        if activeWatchWorkoutID == workoutID {
            sessionManager = nil
            activeWatchWorkoutID = nil
        }
        return sessionUUID
    }
    #endif

    /// Builds a completed summary snapshot from a persisted `Workout`, falling back
    /// gracefully to an empty prior-workout list if the historical query fails.
    static func buildCompletedSummarySnapshot(
        for workout: Workout,
        using modelContext: ModelContext,
        heartRateStats: WorkoutHeartRateStats? = nil,
        fetchPriorWorkouts: ((ModelContext) throws -> [Workout])? = nil
    ) -> WorkoutSummarySnapshot {
        let priorCompletedWorkouts: [Workout]
        do {
            if let fetchPriorWorkouts {
                priorCompletedWorkouts = try fetchPriorWorkouts(modelContext)
            } else {
                let descriptor = FetchDescriptor<Workout>(
                    predicate: #Predicate<Workout> { candidate in
                        candidate.endDate != nil
                    }
                )
                priorCompletedWorkouts = try modelContext.fetch(descriptor)
            }
        } catch {
            logger.error("Failed to fetch prior completed workouts for summary; continuing without history")
            priorCompletedWorkouts = []
        }
        return WorkoutSummaryCalculator.compute(
            workout: workout,
            priorCompletedWorkouts: priorCompletedWorkouts,
            heartRateStats: heartRateStats
        )
    }

    #if !os(macOS)
    func recordLiveHeartRateSample(_ bpm: Double) {
        guard bpm.isFinite, bpm > 0, bpm <= 300 else { return }
        sessionHRSum += bpm
        sessionHRCount += 1
        sessionHRMax = max(sessionHRMax, bpm)
    }

    func capturedSessionHeartRateStats() -> WorkoutHeartRateStats? {
        guard sessionHRCount > 0, sessionHRSum.isFinite, sessionHRMax.isFinite else {
            return nil
        }
        let average = Int((sessionHRSum / Double(sessionHRCount)).rounded())
        let maximum = Int(sessionHRMax.rounded())
        guard average > 0, maximum > 0 else { return nil }
        return WorkoutHeartRateStats(
            averageHeartRate: average,
            maxHeartRate: maximum,
            zoneDistribution: nil
        )
    }
    #endif

    /// Handles rest-timer phase transitions regardless of whether
    /// `ActiveWorkoutView` is currently expanded or minimized.
    func handleRestPhaseChange(_ phase: RestPhase, isFocusMode: Bool = false) {
        if phase == .completed {
            HapticManager.trigger(.restCompleted)
            restCompletedPresenter.captureCompleted()
            if isFocusMode, let workout {
                focusedSetID = WorkoutDualModeEngine
                    .nextIncompleteStep(after: focusedSetID, in: workout)?
                    .set.persistentModelID
            }
        } else if phase == .resting, restCompletedPresenter.isBuffered {
            restCompletedPresenter.dismiss()
        }
    }

    // MARK: - Internal Session Activation

    private func resolveAndActivate(
        source: WorkoutStartSource,
        using modelContext: ModelContext,
        now: Date,
        presentFullScreen: Bool = true
    ) {
        let result = WorkoutResolver.resolve(
            source: source,
            startTime: now,
            using: modelContext
        )
        workout = result.workout
        startTime = result.startTime
        let ordered = (result.workout.exercises ?? []).sorted { $0.order < $1.order }
        selectedExerciseID = ordered
            .first(where: { ($0.sets ?? []).contains(where: { !$0.isCompleted }) })?
            .persistentModelID
            ?? ordered.last?.persistentModelID
        focusedSetID = nil
        inlineRestExerciseID = nil
        isFinishingWorkout = false
        restTimer.resetWorkoutEndSuppression()
        summaryEnrichmentTask?.cancel()
        summaryEnrichmentTask = nil
        completedSummarySnapshot = nil
        completedSummaryActiveCaloriesKcal = nil
        summaryWorkoutID = nil
        summarySessionToken = nil
        terminatedWatchWorkoutIDs.removeAll()
        isPresentedFullScreen = presentFullScreen
        #if !os(macOS)
        sessionHRSum = 0
        sessionHRCount = 0
        sessionHRMax = 0
        #endif

        if case .resume = source {
            let exerciseCount = result.workout.exercises?.count ?? 0
            let setCount = result.workout.exercises?.reduce(0) { $0 + ($1.sets?.count ?? 0) } ?? 0
            logger.info("Workout resumed: exerciseCount=\(exerciseCount), setCount=\(setCount)")
        }

        TelemetryService.shared.trackNonisolated(
            .workoutStarted(source: TelemetryHelpers.sourceIdentifier(source))
        )
    }

    // MARK: - Watch Session & Heart Rate Observers

    #if !os(macOS)
    var heartRateDisplayState: HeartRateDisplayState {
        HeartRateStateResolver.resolve(
            connection: hrConnectionState,
            lastValue: currentHeartRate,
            lastTimestamp: heartRateReceivedAt,
            now: Date(),
            freshnessLimit: HeartRateStateResolver.defaultFreshnessLimit
        )
    }

    func prepareWatchSessionIfNeeded(healthKitService: HealthKitService) {
        userMaxHeartRate = healthKitService.resolveUserMaxHeartRate()
        guard !Self.isRunningUnderXCTest, sessionManager == nil else { return }
        sessionManager = healthKitService.makeWorkoutSessionManager()
        activeWatchWorkoutID = workout?.persistentModelID
        pushWatchWorkoutStateIfNeeded()
    }

    func runWatchWorkoutObservers(healthKitService: HealthKitService) async {
        guard workout != nil, !Self.isRunningUnderXCTest else { return }
        let manager: any WorkoutSessionManaging
        if let existing = sessionManager {
            manager = existing
            if activeWatchWorkoutID == nil {
                activeWatchWorkoutID = workout?.persistentModelID
            }
        } else {
            let created = healthKitService.makeWorkoutSessionManager()
            sessionManager = created
            activeWatchWorkoutID = workout?.persistentModelID
            manager = created
        }

        try? await healthKitService.requestAuthorization()
        userMaxHeartRate = healthKitService.resolveUserMaxHeartRate()
        let watchWorkoutUUID = workout.map { watchBridgeState.workoutUUID(for: $0) }
        try? await manager.startSession(workoutID: watchWorkoutUUID)
        TelemetryService.shared.trackNonisolated(
            .watchHeartRateStreamEvent(event: "session_started", sampleCount: 0)
        )
        if let diag = await manager.watchConnectivityDiagnosticsSummary(),
           let id = TelemetryIdentifier(validating: diag) {
            TelemetryService.shared.trackNonisolated(.watchConnectionChanged(state: id))
        }
        Task {
            let started = await healthKitService.startWatchAppForStrengthWorkout()
            TelemetryService.shared.trackNonisolated(
                .watchHeartRateStreamEvent(
                    event: started ? "hk_start_watch_app_success" : "hk_start_watch_app_failed",
                    sampleCount: 0
                )
            )
        }
        pushWatchWorkoutStateIfNeeded()

        async let connectionTask: Void = observeHeartRateConnection(using: manager)
        async let heartRateTask: Void = observeHeartRate(using: manager, healthKitService: healthKitService)
        async let setCompletedTask: Void = observeWatchSetCompleted(using: manager)
        async let stalenessTask: Void = monitorHeartRateStaleness()
        _ = await (connectionTask, heartRateTask, setCompletedTask, stalenessTask)
    }

    func pushWatchWorkoutStateIfNeeded() {
        guard let workout, let manager = sessionManager else { return }
        let activeRestEndDate: Date? = restTimer.phase == .resting ? restTimer.restEndDate : nil
        let snapshot = watchBridgeState.makeSnapshot(
            for: workout,
            selectedExerciseID: selectedExerciseID,
            startTime: startTime,
            now: Date(),
            restEndsAt: activeRestEndDate
        )
        Task {
            await manager.updateWorkoutState(snapshot)
        }
    }

    private func observeHeartRate(
        using manager: any WorkoutSessionManaging,
        healthKitService: HealthKitService
    ) async {
        async let liveTask: Void = observeLiveWatchHeartRate(using: manager)
        async let passiveTask: Void = observePassiveHealthKitHeartRate(healthKitService: healthKitService)
        _ = await (liveTask, passiveTask)
    }

    private func observeLiveWatchHeartRate(using manager: any WorkoutSessionManaging) async {
        let stream = await manager.observeLiveWorkoutHeartRate()
        await HeartRateStreamAdapter.consumeLiveHeartRate(
            stream,
            setValue: { [weak self] newValue in
                guard let self else { return }
                self.currentHeartRate = newValue
                if let newValue {
                    self.recordLiveHeartRateSample(newValue)
                    self.receivedHRSampleCount += 1
                    if self.receivedHRSampleCount == 1 {
                        TelemetryService.shared.trackNonisolated(
                            .watchHeartRateStreamEvent(event: "first_sample", sampleCount: 1)
                        )
                    }
                }
            },
            setTimestamp: { [weak self] timestamp in
                self?.heartRateReceivedAt = timestamp
            }
        )
    }

    private func observePassiveHealthKitHeartRate(healthKitService: HealthKitService) async {
        for await dataPoint in healthKitService.observeHeartRate() {
            let age = Date().timeIntervalSince(dataPoint.startDate)
            guard age <= HeartRateStateResolver.defaultFreshnessLimit else { continue }
            guard dataPoint.value.isFinite, dataPoint.value > 0, dataPoint.value <= 300 else { continue }
            currentHeartRate = dataPoint.value
            heartRateReceivedAt = dataPoint.startDate
            recordLiveHeartRateSample(dataPoint.value)
            receivedHRSampleCount += 1
            if receivedHRSampleCount == 1 {
                TelemetryService.shared.trackNonisolated(
                    .watchHeartRateStreamEvent(event: "passive_hk_first_sample", sampleCount: 1)
                )
            }
        }
    }

    private func observeHeartRateConnection(using manager: any WorkoutSessionManaging) async {
        let stream = await manager.observeConnectionState()
        await HeartRateStreamAdapter.consumeConnectionState(
            stream,
            setConnection: { [weak self] newState in
                guard let self else { return }
                let changed = self.hrConnectionState != newState
                self.hrConnectionState = newState
                if changed {
                    TelemetryService.shared.trackNonisolated(
                        .watchConnectionChanged(state: TelemetryHelpers.watchConnectionStateIdentifier(newState))
                    )
                    Task {
                        if let diag = await manager.watchConnectivityDiagnosticsSummary(),
                           let id = TelemetryIdentifier(validating: diag) {
                            TelemetryService.shared.trackNonisolated(.watchConnectionChanged(state: id))
                        }
                    }
                }
            },
            setValue: { [weak self] newValue in
                self?.currentHeartRate = newValue
            },
            setTimestamp: { [weak self] timestamp in
                self?.heartRateReceivedAt = timestamp
            }
        )
    }

    private func observeWatchSetCompleted(using manager: any WorkoutSessionManaging) async {
        let stream = await manager.observeSetCompleted()
        for await event in stream {
            handleWatchSetCompleted(event)
        }
    }

    func handleWatchSetCompleted(_ event: SetCompletedEvent) {
        guard let workout else { return }
        if let applied = watchBridgeState.applyWatchSetCompleted(
            event,
            in: workout,
            selectedExerciseID: selectedExerciseID
        ) {
            HapticManager.trigger(.setCompleted)
            restTimer.startRest(
                duration: applied.completedSet.restDuration ?? applied.completedSet.setType.defaultRestDuration
            )
            selectedExerciseID = WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(
                in: applied.exercise,
                workout: workout
            )
            TelemetryService.shared.trackNonisolated(
                .setCompleted(exerciseName: TelemetryHelpers.exerciseIdentifier(applied.exercise.exercise))
            )
            TelemetryService.shared.trackNonisolated(
                .watchSetCompletedReceived(status: "applied")
            )
            pushWatchWorkoutStateIfNeeded()
        } else {
            TelemetryService.shared.trackNonisolated(
                .watchSetCompletedReceived(status: "ignored_not_found")
            )
        }
    }

    private func monitorHeartRateStaleness() async {
        let freshnessLimit = HeartRateStateResolver.defaultFreshnessLimit
        let checkInterval: Duration = .seconds(5)
        while !Task.isCancelled {
            try? await Task.sleep(for: checkInterval)
            if let receivedAt = heartRateReceivedAt,
               Date().timeIntervalSince(receivedAt) > freshnessLimit {
                currentHeartRate = nil
                heartRateReceivedAt = nil
                TelemetryService.shared.trackNonisolated(
                    .watchHeartRateStreamEvent(
                        event: "stale_timeout",
                        sampleCount: receivedHRSampleCount
                    )
                )
            }
        }
    }
    #endif
}
