import BodyHighlighter
import Foundation
import HealthKitService
import SwiftData
import Testing
@testable import VitalStride
import VitalModels

@Suite("Workout Summary Flow & Integration")
@MainActor
struct WorkoutSummaryFlowTests {
    private struct SimulatedFetchError: Error {}
    private struct SimulatedSaveError: Error {}

    @MainActor
    private final class AsyncGate {
        struct TimeoutError: Error, CustomStringConvertible {
            let timeout: Duration
            var description: String { "AsyncGate timed out after \(timeout)" }
        }
        enum WaitOutcome: Equatable {
            case opened
            case cancelled
            case timedOut
        }
        private var isOpen = false
        private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

        @discardableResult
        func waitRecordingTimeout(timeout: Duration = .seconds(2)) async -> WaitOutcome {
            do {
                try await wait(timeout: timeout)
                return .opened
            } catch is CancellationError {
                return .cancelled
            } catch {
                Issue.record("AsyncGate timed out after \(timeout)")
                return .timedOut
            }
        }

        func wait(timeout: Duration = .seconds(2)) async throws {
            if isOpen { return }
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if isOpen {
                        continuation.resume()
                        return
                    }
                    waiters[waiterID] = continuation
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: timeout)
                        self?.failWaiter(id: waiterID, error: TimeoutError(timeout: timeout))
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.failWaiter(id: waiterID, error: CancellationError())
                }
            }
        }

        private func failWaiter(id: UUID, error: any Error) {
            guard let continuation = waiters.removeValue(forKey: id) else { return }
            continuation.resume(throwing: error)
        }

        func open() {
            guard !isOpen else { return }
            isOpen = true
            let pending = Array(waiters.values)
            waiters.removeAll()
            for waiter in pending {
                waiter.resume()
            }
        }
    }

    @MainActor
    private final class GatedLiveActivityManager: RestLiveActivityManaging {
        struct ActivityUpdate: Equatable {
            let activityToken: Int
            let totalDuration: TimeInterval
        }

        private(set) var startedDurations: [TimeInterval] = []
        private(set) var startedActivityTokens: [Int] = []
        private(set) var updates: [ActivityUpdate] = []
        private(set) var endReasons: [RestLiveActivityEndReason] = []
        private var startGates: [TimeInterval: AsyncGate] = [:]
        private var startEnteredGates: [TimeInterval: AsyncGate] = [:]
        private var updateRecordedGates: [TimeInterval: AsyncGate] = [:]
        private var endEnteredGate: AsyncGate?
        private var endReleaseGate: AsyncGate?
        private var nextActivityToken = 0
        private var currentActivityToken: Int?

        func gateStart(forDuration duration: TimeInterval, entered: AsyncGate, release: AsyncGate) {
            startEnteredGates[duration] = entered
            startGates[duration] = release
        }

        func gateUpdate(forDuration duration: TimeInterval, recorded: AsyncGate) {
            updateRecordedGates[duration] = recorded
        }

        func gateEnd(entered: AsyncGate, release: AsyncGate) {
            endEnteredGate = entered
            endReleaseGate = release
        }

        func startActivity(totalDuration: TimeInterval, endDate: Date) async {
            startEnteredGates[totalDuration]?.open()
            if let release = startGates[totalDuration] {
                await release.waitRecordingTimeout()
            }
            nextActivityToken += 1
            currentActivityToken = nextActivityToken
            startedActivityTokens.append(nextActivityToken)
            startedDurations.append(totalDuration)
        }

        func updateActivity(endDate: Date, totalDuration: TimeInterval) async {
            updates.append(
                ActivityUpdate(
                    activityToken: currentActivityToken ?? -1,
                    totalDuration: totalDuration
                )
            )
            updateRecordedGates[totalDuration]?.open()
        }

        func endActivity(reason: RestLiveActivityEndReason) async {
            endEnteredGate?.open()
            if let release = endReleaseGate {
                await release.waitRecordingTimeout()
            }
            currentActivityToken = nil
            endReasons.append(reason)
        }
    }

    @MainActor
    private final class RecordingLiveActivityManager: RestLiveActivityManaging {
        private(set) var endReasons: [RestLiveActivityEndReason] = []
        private(set) var startCompletedCount = 0
        private let delayNanoseconds: UInt64
        private let startDelayNanoseconds: UInt64

        init(delayNanoseconds: UInt64 = 10_000_000, startDelayNanoseconds: UInt64 = 0) {
            self.delayNanoseconds = delayNanoseconds
            self.startDelayNanoseconds = startDelayNanoseconds
        }

        func startActivity(totalDuration: TimeInterval, endDate: Date) async {
            if startDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: startDelayNanoseconds)
            }
            startCompletedCount += 1
        }
        func updateActivity(endDate: Date, totalDuration: TimeInterval) async {}
        func endActivity(reason: RestLiveActivityEndReason) async {
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            endReasons.append(reason)
        }
    }

    private struct NoOpNotificationScheduler: RestNotificationScheduling {
        func scheduleRestComplete(afterSeconds seconds: TimeInterval) async {}
        func cancelPendingRestNotification() {}
    }

    private actor RecordingWatchSessionManager: WorkoutSessionManaging {
        private(set) var endCalls: [Bool] = []
        private(set) var pushedSnapshots: [WorkoutStateSnapshot] = []
        private let returnedUUID: String?
        private let endDelayNanoseconds: UInt64
        private let endEnteredGate: AsyncGate?
        private let endReleaseGate: AsyncGate?

        init(
            returnedUUID: String? = "watch-hk-uuid-123",
            endDelayNanoseconds: UInt64 = 0,
            endEnteredGate: AsyncGate? = nil,
            endReleaseGate: AsyncGate? = nil
        ) {
            self.returnedUUID = returnedUUID
            self.endDelayNanoseconds = endDelayNanoseconds
            self.endEnteredGate = endEnteredGate
            self.endReleaseGate = endReleaseGate
        }

        func startSession() async throws {}
        @discardableResult
        func endSession(save: Bool) async -> String? {
            if let endEnteredGate {
                await endEnteredGate.open()
            }
            if let endReleaseGate {
                await endReleaseGate.waitRecordingTimeout()
            }
            if endDelayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: endDelayNanoseconds)
            }
            endCalls.append(save)
            return returnedUUID
        }
        func observeLiveWorkoutHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
            AsyncStream { $0.finish() }
        }
        func observeConnectionState() async -> AsyncStream<WatchConnectionState> {
            AsyncStream { $0.finish() }
        }
        func updateWorkoutState(_ snapshot: WorkoutStateSnapshot) async {
            pushedSnapshots.append(snapshot)
        }
        func updateWatchScreenConfig(_ config: WatchScreenConfig) async {}
        func observeSetCompleted() async -> AsyncStream<SetCompletedEvent> {
            AsyncStream { $0.finish() }
        }
        func observeInboundWorkoutState() async -> AsyncStream<WorkoutStateSnapshot> {
            AsyncStream { $0.finish() }
        }
        func observeInboundWatchScreenConfig() async -> AsyncStream<WatchScreenConfig> {
            AsyncStream { $0.finish() }
        }
        func observeLocalHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
            AsyncStream { $0.finish() }
        }
        func pauseSession() async {}
        func resumeSession() async {}
    }

    // MARK: - Helpers

    private func makeTestContext() throws -> ModelContext {
        let container = try ModelContainerConfiguration.makeTestContainer()
        return ModelContext(container)
    }

    private func insertStrengthWorkout(
        in context: ModelContext,
        startDate: Date,
        endDate: Date?,
        exerciseName: String = "Barbell Bench Press",
        presetId: String = "barbell_bench_press",
        muscleGroup: MuscleGroup = .chest,
        equipment: Equipment = .barbell,
        weightKg: Double = 80,
        reps: Int = 8,
        setCount: Int = 3
    ) throws -> Workout {
        let exercise = Exercise(
            nameEn: exerciseName,
            nameZh: exerciseName,
            muscleGroup: muscleGroup,
            equipment: equipment,
            isCustom: false,
            presetId: presetId
        )
        context.insert(exercise)

        let workoutExercise = WorkoutExercise(order: 0, exercise: exercise)
        var sets: [ExerciseSet] = []
        for index in 0..<setCount {
            let item = ExerciseSet(
                order: index,
                weight: weightKg,
                reps: reps,
                setType: .working,
                isCompleted: true
            )
            item.workoutExercise = workoutExercise
            context.insert(item)
            sets.append(item)
        }
        workoutExercise.sets = sets

        let workout = Workout(
            type: .strength,
            startDate: startDate,
            endDate: endDate,
            exercises: [workoutExercise]
        )
        workoutExercise.workout = workout
        context.insert(workoutExercise)
        context.insert(workout)
        try context.save()
        return workout
    }

    // MARK: - 1. Finish Seam & Orphan-Free Persistence

    @Test("Persisting workout.finish() before presenting summary eliminates orphan eligibility and clears on Done")
    func finishSeamOrphanFreeAndDoneCleanup() throws {
        let context = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let startDate = Date(timeIntervalSince1970: 1_770_000_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: nil,
            weightKg: 82.5,
            reps: 8,
            setCount: 4
        )

        coordinator.resume(workout, using: context)
        #expect(coordinator.hasActiveWorkout)
        #expect(!coordinator.isPresentingSummary)

        // Simulate the finish seam: finish + persist before computing & presenting summary.
        let finishDate = startDate.addingTimeInterval(3120)
        workout.finish(at: finishDate)
        try context.save()

        let unfinishedDescriptor = FetchDescriptor<Workout>(
            predicate: #Predicate<Workout> { candidate in
                candidate.endDate == nil
            }
        )
        let remainingOrphans = try context.fetch(unfinishedDescriptor)
        #expect(remainingOrphans.isEmpty)

        let snapshot = ActiveWorkoutCoordinator.buildCompletedSummarySnapshot(
            for: workout,
            using: context,
            heartRateStats: nil
        )
        coordinator.presentCompletedSummary(snapshot, activeCaloriesKcal: 342)

        #expect(coordinator.isPresentingSummary)
        #expect(coordinator.completedSummarySnapshot == snapshot)
        #expect(coordinator.completedSummaryActiveCaloriesKcal == 342)
        #expect(snapshot.workingSetCount == 4)
        #expect(snapshot.totalWorkingVolumeKg == 2640)

        // Tapping Done invokes clearCompletedOrDiscardedSession().
        coordinator.clearCompletedOrDiscardedSession()
        #expect(!coordinator.hasActiveWorkout)
        #expect(!coordinator.isPresentingSummary)
        #expect(coordinator.completedSummarySnapshot == nil)
        #expect(coordinator.completedSummaryActiveCaloriesKcal == nil)
        #expect(!coordinator.isPresentedFullScreen)
    }

    @Test("Discarding an active workout never transitions to summary screen")
    func discardWorkoutSkipsSummary() throws {
        let context = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: Date(timeIntervalSince1970: 1_770_010_000),
            endDate: nil
        )

        coordinator.resume(workout, using: context)
        coordinator.discardActiveWorkout(using: context)

        #expect(!coordinator.hasActiveWorkout)
        #expect(!coordinator.isPresentingSummary)
        #expect(coordinator.completedSummarySnapshot == nil)
    }

    @Test("Summary snapshot falls back gracefully when historical workout query throws")
    func historicalQueryFailureFallsBackGracefully() throws {
        let context = try makeTestContext()
        let startDate = Date(timeIntervalSince1970: 1_770_020_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(1800),
            weightKg: 70,
            reps: 10,
            setCount: 3
        )

        let snapshot = ActiveWorkoutCoordinator.buildCompletedSummarySnapshot(
            for: workout,
            using: context,
            heartRateStats: nil,
            fetchPriorWorkouts: { _ in
                throw SimulatedFetchError()
            }
        )

        #expect(snapshot.workingSetCount == 3)
        #expect(snapshot.totalWorkingVolumeKg == 2100)
        #expect(snapshot.newPRs.isEmpty)
        #expect(snapshot.volumeDelta == nil)
        #expect(snapshot.heartRateStats == nil)
    }

    // MARK: - 2. Save-as-Template Controller & Persistence

    @Test("Template save controller validates empty name, persists via WorkoutTemplateBuilder, and blocks duplicates")
    func templateSaveSuccessAndDuplicatePrevention() throws {
        let context = try makeTestContext()
        let startDate = Date(timeIntervalSince1970: 1_770_030_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(2400),
            exerciseName: "Incline DB Press",
            presetId: "incline_db_press",
            muscleGroup: .chest,
            weightKg: 30,
            reps: 10,
            setCount: 4
        )

        let controller = WorkoutSummaryTemplateSaveController(defaultName: "   ")
        #expect(!controller.canConfirmSave)
        #expect(!controller.confirmSave { _ in })

        controller.presentSheet(prefillName: "Chest Strength")
        #expect(controller.isSheetPresented)
        #expect(controller.draftName == "Chest Strength")
        #expect(controller.canConfirmSave)

        let saved = controller.confirmSave { trimmedName in
            _ = try WorkoutTemplateBuilder.saveAsTemplate(
                from: workout,
                name: trimmedName,
                context: context
            )
        }
        #expect(saved)
        #expect(controller.isSaved)
        #expect(!controller.isSheetPresented)
        #expect(controller.errorMessage == nil)
        #expect(!controller.canConfirmSave)

        let templates = try context.fetch(FetchDescriptor<WorkoutTemplate>())
        #expect(templates.count == 1)
        #expect(templates.first?.name == "Chest Strength")
        #expect(templates.first?.exercises?.count == 1)
        #expect(templates.first?.exercises?.first?.targetSets == 4)

        // Second save attempt is blocked so duplicates cannot be created.
        controller.presentSheet(prefillName: "Chest Strength")
        #expect(!controller.isSheetPresented)
        let secondAttempt = controller.confirmSave { trimmedName in
            _ = try WorkoutTemplateBuilder.saveAsTemplate(
                from: workout,
                name: trimmedName,
                context: context
            )
        }
        #expect(!secondAttempt)
        #expect(try context.fetch(FetchDescriptor<WorkoutTemplate>()).count == 1)
    }

    @Test("Template save controller surfaces retryable inline error on persistence failure")
    func templateSaveErrorIsRetryable() {
        let controller = WorkoutSummaryTemplateSaveController(defaultName: "Upper Push")
        controller.presentSheet(prefillName: "Upper Push")

        let failed = controller.confirmSave { _ in
            throw SimulatedSaveError()
        }
        #expect(!failed)
        #expect(!controller.isSaved)
        #expect(controller.isSheetPresented)
        #expect(controller.errorMessage != nil)
        #expect(controller.canConfirmSave)

        var savedName: String?
        let retried = controller.confirmSave { name in
            savedName = name
        }
        #expect(retried)
        #expect(savedName == "Upper Push")
        #expect(controller.isSaved)
        #expect(controller.errorMessage == nil)
    }

    // MARK: - 3. Muscle-Group-to-BodyHighlighter Mapping

    @Test("Every VitalStride MuscleGroup maps to valid BodyHighlighter slugs and 3-step intensity scale")
    func muscleGroupMappingAndIntensityScale() {
        for group in MuscleGroup.allCases {
            let slugs = WorkoutAnatomyHeatmapMapper.slugs(for: group)
            #expect(!slugs.isEmpty)
        }

        let shares = [
            WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 9, volumeKg: 4200, share: 0.50),
            WorkoutSummaryMuscleShare(muscleGroup: .shoulders, workingSetCount: 5, volumeKg: 2100, share: 0.28),
            WorkoutSummaryMuscleShare(muscleGroup: .arms, workingSetCount: 4, volumeKg: 1400, share: 0.22),
        ]
        let highlights = WorkoutAnatomyHeatmapMapper.highlights(from: shares)
        #expect(highlights.count == 3)
        #expect(highlights[0].muscleGroup == .chest)
        #expect(highlights[0].intensity == 3)
        #expect(highlights[0].slugs.contains(.pectoralis_major))
        #expect(highlights[1].muscleGroup == .shoulders)
        #expect(highlights[1].intensity == 2)
        #expect(highlights[2].muscleGroup == .arms)
        #expect(highlights[2].intensity == 1)

        // Approved v01 minimal 2-muscle fixture: 56% / 44% -> strictly 3 / 2.
        let twoMuscleShares = [
            WorkoutSummaryMuscleShare(muscleGroup: .back, workingSetCount: 9, volumeKg: 4600, share: 0.56),
            WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 7, volumeKg: 3360, share: 0.44),
        ]
        let twoMuscleHighlights = WorkoutAnatomyHeatmapMapper.highlights(from: twoMuscleShares)
        #expect(twoMuscleHighlights.map(\.intensity) == [3, 2])

        // Empty or zero-set shares degrade cleanly to empty highlights.
        #expect(WorkoutAnatomyHeatmapMapper.highlights(from: []).isEmpty)
        let zeroShares = [
            WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 0, volumeKg: 0, share: 0),
        ]
        #expect(WorkoutAnatomyHeatmapMapper.highlights(from: zeroShares).isEmpty)
    }

    // MARK: - 4. Zero-PR / Zero-HR Graceful Degradation & Formatting

    @Test("Formatter handles empty dominant muscles, kg/lb conversion, duration, and bodyweight recaps")
    func formatterGracefulDegradationAndUnits() {
        let fallbackTitle = WorkoutSummaryFormatter.autoDerivedTitle(for: [])
        #expect(!fallbackTitle.isEmpty)

        let singleTitle = WorkoutSummaryFormatter.autoDerivedTitle(for: [.chest])
        #expect(!singleTitle.isEmpty)
        #expect(singleTitle != fallbackTitle)

        let dualTitle = WorkoutSummaryFormatter.autoDerivedTitle(for: [.chest, .shoulders])
        #expect(!dualTitle.isEmpty)
        #expect(dualTitle != singleTitle)

        #expect(WorkoutSummaryFormatter.formattedVolume(1000, unit: .kg).hasSuffix("kg"))
        #expect(WorkoutSummaryFormatter.formattedVolume(1000, unit: .lb).hasSuffix("lb"))
        #expect(WorkoutSummaryFormatter.formattedDuration(3134) == "52:14")
        #expect(WorkoutSummaryFormatter.formattedDuration(3725) == "1:02:05")

        let bodyweightRecap = WorkoutSummaryExerciseRecap(
            order: 0,
            exerciseID: "preset:dip",
            exerciseName: "Parallel Bar Dip",
            primaryMuscle: .arms,
            completedWorkingSets: 4,
            bestSetWeightKg: nil,
            bestSetReps: 12,
            bestEstimatedOneRepMax: nil,
            isBodyweightOnly: true,
            prDeltaKg: nil
        )
        let bodyweightText = WorkoutSummaryFormatter.formattedExerciseRecapSummary(
            bodyweightRecap,
            unit: .kg
        )
        #expect(bodyweightText.contains("12"))

        let peakOnly = WorkoutSummaryFormatter.formattedHeartRatePeakDetail(
            maxHeartRate: 162,
            activeCaloriesKcal: nil
        )
        #expect(peakOnly.contains("162"))
        #expect(!peakOnly.contains("kcal"))

        let peakWithCalories = WorkoutSummaryFormatter.formattedHeartRatePeakDetail(
            maxHeartRate: 162,
            activeCaloriesKcal: 342
        )
        #expect(peakWithCalories.contains("162"))
        #expect(peakWithCalories.contains("342"))
    }

    #if !os(macOS)
    @Test("Coordinator captures live Watch HR samples for summary fallback and resets on cleanup")
    func coordinatorLiveHeartRateCaptureAndReset() {
        let coordinator = ActiveWorkoutCoordinator()
        #expect(coordinator.capturedSessionHeartRateStats() == nil)

        coordinator.recordLiveHeartRateSample(120)
        coordinator.recordLiveHeartRateSample(136)
        coordinator.recordLiveHeartRateSample(162)
        coordinator.recordLiveHeartRateSample(-5)
        coordinator.recordLiveHeartRateSample(.nan)

        let captured = coordinator.capturedSessionHeartRateStats()
        #expect(captured?.averageHeartRate == 139)
        #expect(captured?.maxHeartRate == 162)

        coordinator.clearCompletedOrDiscardedSession()
        #expect(coordinator.capturedSessionHeartRateStats() == nil)
    }
    #endif

    // MARK: - 5. Round 1 Regression Tests (Findings 1–7)

    @Test("Failed finish save restores uncommitted endDate and incomplete sets without rolling back unrelated edits")
    func failedFinishSaveRestoresOnlyFinishFields() throws {
        let context = try makeTestContext()
        let startDate = Date(timeIntervalSince1970: 1_770_040_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: nil,
            weightKg: 80,
            reps: 8,
            setCount: 2
        )
        let secondSet = try #require(workout.exercises?.first?.sets?.first(where: { $0.order == 1 }))
        secondSet.isCompleted = false
        try context.save()

        // Unrelated unsaved edit in the same context must NOT be rolled back.
        secondSet.reps = 12

        let committed = ActiveWorkoutCoordinator.commitWorkoutFinish(
            workout: workout,
            at: startDate.addingTimeInterval(1800),
            in: context,
            saveContext: { _ in throw SimulatedSaveError() }
        )

        #expect(!committed)
        #expect(workout.endDate == nil)
        #expect(!secondSet.isCompleted)
        #expect(secondSet.reps == 12)
    }

    @Test("Summary opens immediately with base snapshot, enriches in-place, and never revives after Done")
    func immediateSummaryAndSessionScopedAsyncEnrichment() throws {
        let context = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let startDate = Date(timeIntervalSince1970: 1_770_050_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(2400),
            weightKg: 90,
            reps: 8,
            setCount: 3
        )
        coordinator.resume(workout, using: context)
        let workoutID = workout.persistentModelID

        let baseSnapshot = WorkoutSummaryCalculator.compute(
            workout: workout,
            priorCompletedWorkouts: [],
            heartRateStats: nil
        )
        let sessionToken = coordinator.presentCompletedSummary(baseSnapshot, for: workoutID)
        #expect(coordinator.isPresentingSummary)
        #expect(coordinator.completedSummarySnapshot?.heartRateStats == nil)

        // Valid in-place enrichment for the active session succeeds.
        let enrichedSnapshot = WorkoutSummaryCalculator.compute(
            workout: workout,
            priorCompletedWorkouts: [],
            heartRateStats: WorkoutHeartRateStats(averageHeartRate: 132, maxHeartRate: 165, zoneDistribution: nil)
        )
        let applied = coordinator.applyEnrichedSummaryIfActive(
            enrichedSnapshot,
            activeCaloriesKcal: 295,
            expectedWorkoutID: workoutID,
            expectedSessionToken: sessionToken
        )
        #expect(applied)
        #expect(coordinator.completedSummarySnapshot?.heartRateStats?.averageHeartRate == 132)
        #expect(coordinator.completedSummaryActiveCaloriesKcal == 295)

        // User taps Done -> late enrichment MUST NOT revive the dismissed summary.
        coordinator.clearCompletedOrDiscardedSession()
        #expect(!coordinator.isPresentingSummary)
        let lateApplied = coordinator.applyEnrichedSummaryIfActive(
            enrichedSnapshot,
            activeCaloriesKcal: 400,
            expectedWorkoutID: workoutID,
            expectedSessionToken: sessionToken
        )
        #expect(!lateApplied)
        #expect(!coordinator.isPresentingSummary)
        #expect(coordinator.completedSummarySnapshot == nil)
    }

    #if !os(macOS)
    @Test("Watch termination runs idempotently across both healthKitUUID == nil and healthKitUUID != nil branches")
    func idempotentWatchTerminationAcrossFinishBranches() async throws {
        let context = try makeTestContext()
        let startDate = Date(timeIntervalSince1970: 1_770_060_000)

        // Branch A: healthKitUUID == nil -> ends Watch session with save: true exactly once.
        let workoutNilHK = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(1500)
        )
        let coordinatorA = ActiveWorkoutCoordinator()
        let managerA = RecordingWatchSessionManager(returnedUUID: "watch-uuid-a")
        coordinatorA.attachWatchSessionManagerForTesting(managerA)
        let firstUUID = await coordinatorA.endWatchSessionIdempotently(
            for: workoutNilHK.persistentModelID,
            save: true
        )
        let duplicateUUID = await coordinatorA.endWatchSessionIdempotently(
            for: workoutNilHK.persistentModelID,
            save: true,
            manager: managerA
        )
        #expect(firstUUID == "watch-uuid-a")
        #expect(duplicateUUID == nil)
        #expect(await managerA.endCalls == [true])

        // Branch B: healthKitUUID != nil -> still terminates Watch session (with save: false) exactly once.
        let workoutExistingHK = try insertStrengthWorkout(
            in: context,
            startDate: startDate.addingTimeInterval(3600),
            endDate: startDate.addingTimeInterval(5100)
        )
        workoutExistingHK.healthKitUUID = "existing-hk-uuid"
        let coordinatorB = ActiveWorkoutCoordinator()
        let managerB = RecordingWatchSessionManager(returnedUUID: nil)
        coordinatorB.attachWatchSessionManagerForTesting(managerB)
        _ = await coordinatorB.endWatchSessionIdempotently(
            for: workoutExistingHK.persistentModelID,
            save: false
        )
        _ = await coordinatorB.endWatchSessionIdempotently(
            for: workoutExistingHK.persistentModelID,
            save: false,
            manager: managerB
        )
        #expect(await managerB.endCalls == [false])
    }
    #endif

    @Test("RestTimerController suppresses new rest starts during finish and awaits Live Activity termination")
    func restTimerSuppressionAndAwaitedLiveActivityTermination() async {
        let liveActivityManager = RecordingLiveActivityManager()
        let controller = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: liveActivityManager
        )
        controller.startRest(duration: 90)
        #expect(controller.phase == .resting)

        await controller.cancelRestForWorkoutEndAndAwait()
        #expect(controller.phase == .idle)
        #expect(controller.isSuppressedForWorkoutEnd)
        #expect(liveActivityManager.endReasons == [.workoutEnded])

        // Late set completion during finish must NOT restart rest timer.
        controller.startRest(duration: 60)
        #expect(controller.phase == .idle)
        #expect(controller.restEndDate == nil)

        // Resetting suppression (e.g. failed finish save or new workout) allows rest starts again.
        controller.resetWorkoutEndSuppression()
        controller.startRest(duration: 45)
        #expect(controller.phase == .resting)
    }

    @Test("validatedWorkoutInterval returns nil when endDate <= startDate and never traps")
    func validatedWorkoutIntervalGuardsInvertedDates() {
        let start = Date(timeIntervalSince1970: 1_770_070_000)
        #expect(ActiveWorkoutCoordinator.validatedWorkoutInterval(startDate: start, endDate: nil) == nil)
        #expect(ActiveWorkoutCoordinator.validatedWorkoutInterval(startDate: start, endDate: start) == nil)
        #expect(
            ActiveWorkoutCoordinator.validatedWorkoutInterval(
                startDate: start,
                endDate: start.addingTimeInterval(-120)
            ) == nil
        )
        let valid = ActiveWorkoutCoordinator.validatedWorkoutInterval(
            startDate: start,
            endDate: start.addingTimeInterval(600)
        )
        #expect(valid?.duration == 600)
    }

    @Test("Failed WorkoutTemplateBuilder.saveAsTemplate cleans up inserted rows so retry leaves exactly 1 template")
    func failedTemplateSaveCleansUpInsertedRowsBeforeRetry() throws {
        let context = try makeTestContext()
        let startDate = Date(timeIntervalSince1970: 1_770_080_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(2000),
            exerciseName: "Barbell Row",
            presetId: "barbell_row",
            muscleGroup: .back,
            weightKg: 70,
            reps: 8,
            setCount: 4
        )

        #expect(throws: SimulatedSaveError.self) {
            _ = try WorkoutTemplateBuilder.saveAsTemplate(
                from: workout,
                name: "Back Day",
                context: context,
                saveContext: { _ in throw SimulatedSaveError() }
            )
        }

        // Even after a subsequent save, failed template & child rows must NOT persist.
        try context.save()
        #expect(try context.fetch(FetchDescriptor<WorkoutTemplate>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<TemplateExercise>()).isEmpty)

        // Retry succeeds and leaves strictly 1 template with 1 exercise.
        let saved = try WorkoutTemplateBuilder.saveAsTemplate(
            from: workout,
            name: "Back Day",
            context: context
        )
        #expect(saved.name == "Back Day")
        #expect(try context.fetch(FetchDescriptor<WorkoutTemplate>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<TemplateExercise>()).count == 1)
    }

    #if os(iOS)
    @Test("Bundled swift-body-highlighter MIT LICENSE resource is present in iOS app bundle")
    func bundledBodyHighlighterLicenseExists() throws {
        let text = try #require(
            BundledLicenseDetailView.loadLicenseText(
                resourceName: "swift-body-highlighter-MIT",
                bundle: Bundle.main
            )
        )
        #expect(text.contains("MIT License"))
        #expect(text.contains("Copyright (c) 2025 gossamr"))
    }
    #endif

    // MARK: - 6. Round 2 Regression Tests

    @Test("Production presentSummaryAndStartEnrichment awaits Live Activity, enriches in-place, and prevents late revival after Done")
    func productionEnrichmentPathAppliesWithoutSelfCancellation() async throws {
        let context = try makeTestContext()
        let liveActivityManager = RecordingLiveActivityManager(delayNanoseconds: 15_000_000)
        let restTimer = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: liveActivityManager
        )
        let coordinator = ActiveWorkoutCoordinator(restTimer: restTimer)
        let startDate = Date(timeIntervalSince1970: 1_770_090_000)
        let prior = try insertStrengthWorkout(
            in: context,
            startDate: startDate.addingTimeInterval(-86_400),
            endDate: startDate.addingTimeInterval(-84_600),
            weightKg: 70,
            reps: 8,
            setCount: 3
        )
        _ = prior
        let current = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(2400),
            weightKg: 90,
            reps: 8,
            setCount: 3
        )
        coordinator.resume(current, using: context)
        coordinator.isFinishingWorkout = true
        restTimer.startRest(duration: 90)
        restTimer.beginFinishingSuppression()
        let workoutID = current.persistentModelID
        let workoutInput = WorkoutSummaryCalculator.makeInput(from: current)
        let container = context.container

        let baseSnapshot = WorkoutSummaryCalculator.compute(
            workout: workoutInput,
            priorCompletedWorkouts: [],
            heartRateStats: nil
        )
        // Real production entry point: awaits Live Activity termination BEFORE showing summary,
        // then runs cancellable off-main history enrichment without self-cancelling.
        let sessionToken = try #require(
            await coordinator.presentSummaryAndStartEnrichment(
                baseSnapshot: baseSnapshot,
                for: workoutID
            ) { token in
                let priorInputs = await WorkoutSummaryHistoryReader.fetchPriorCompletedWorkoutInputsOffMain(
                    modelContainer: container,
                    excluding: workoutID,
                    before: workoutInput.startDate
                )
                guard !Task.isCancelled else { return }
                let enriched = WorkoutSummaryCalculator.compute(
                    workout: workoutInput,
                    priorCompletedWorkouts: priorInputs,
                    heartRateStats: nil
                )
                coordinator.applyEnrichedSummaryIfActive(
                    enriched,
                    expectedWorkoutID: workoutID,
                    expectedSessionToken: token
                )
            }
        )
        // Live Activity end was awaited BEFORE presentSummaryAndStartEnrichment returned.
        #expect(liveActivityManager.endReasons == [.workoutEnded])
        #expect(coordinator.isPresentingSummary)

        // Wait briefly for off-main enrichment to apply in-place.
        for _ in 0..<40 where coordinator.completedSummarySnapshot?.newPRs.isEmpty == true {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.completedSummarySnapshot?.newPRs.count == 1)
        #expect(coordinator.completedSummarySnapshot?.volumeDelta != nil)

        // User taps Done -> late enrichment completion must NEVER revive the dismissed summary.
        coordinator.clearCompletedOrDiscardedSession()
        let lateApplied = coordinator.applyEnrichedSummaryIfActive(
            baseSnapshot,
            activeCaloriesKcal: 300,
            expectedWorkoutID: workoutID,
            expectedSessionToken: sessionToken
        )
        #expect(!lateApplied)
        #expect(!coordinator.isPresentingSummary)
    }

    @Test("Tapping Done cancels in-flight enrichment registered via presentSummaryAndStartEnrichment")
    func doneCancelsInFlightEnrichmentAndBlocksLateMutation() async throws {
        let context = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let startDate = Date(timeIntervalSince1970: 1_770_095_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(1800)
        )
        coordinator.resume(workout, using: context)
        coordinator.isFinishingWorkout = true
        let workoutID = workout.persistentModelID
        let baseSnapshot = WorkoutSummaryCalculator.compute(workout: workout, priorCompletedWorkouts: [])

        let enrichmentStarted = AsyncGate()
        let enrichmentRelease = AsyncGate()
        let enrichmentCompleted = AsyncGate()
        var observedCancellation = false
        _ = await coordinator.presentSummaryAndStartEnrichment(
            baseSnapshot: baseSnapshot,
            for: workoutID
        ) { token in
            enrichmentStarted.open()
            let outcome = await enrichmentRelease.waitRecordingTimeout(timeout: .seconds(2))
            #expect(outcome != .timedOut)
            if Task.isCancelled {
                observedCancellation = true
            }
            coordinator.applyEnrichedSummaryIfActive(
                baseSnapshot,
                activeCaloriesKcal: 420,
                expectedWorkoutID: workoutID,
                expectedSessionToken: token
            )
            enrichmentCompleted.open()
        }
        try await enrichmentStarted.wait(timeout: .seconds(2))
        coordinator.clearCompletedOrDiscardedSession()
        enrichmentRelease.open()
        try await enrichmentCompleted.wait(timeout: .seconds(2))
        #expect(observedCancellation)
        #expect(!coordinator.isPresentingSummary)
        #expect(coordinator.completedSummaryActiveCaloriesKcal == nil)
    }

    #if !os(macOS)
    @Test("Delayed endWatchSessionIdempotently from finished workout never clears newer workout's sessionManager")
    func oldWatchTerminationNeverClobbersNewWorkoutSessionManager() async throws {
        let context = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let startDate = Date(timeIntervalSince1970: 1_770_100_000)
        let oldWorkout = try insertStrengthWorkout(
            in: context,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(1800)
        )
        coordinator.resume(oldWorkout, using: context)
        let endEntered = AsyncGate()
        let endRelease = AsyncGate()
        let oldManager = RecordingWatchSessionManager(
            returnedUUID: nil,
            endEnteredGate: endEntered,
            endReleaseGate: endRelease
        )
        coordinator.attachWatchSessionManagerForTesting(oldManager)
        let oldID = oldWorkout.persistentModelID
        let oldWatchUUID = coordinator.watchBridgeState.workoutUUID(for: oldWorkout)

        let endOldTask = Task { @MainActor in
            await coordinator.endWatchSessionIdempotently(
                for: oldID,
                watchWorkoutUUID: oldWatchUUID,
                save: false,
                manager: oldManager
            )
        }

        // Handshake deterministically on old termination entering endSession before swapping workouts.
        try await endEntered.wait(timeout: .seconds(2))
        coordinator.clearCompletedOrDiscardedSession()
        let newWorkout = try insertStrengthWorkout(
            in: context,
            startDate: startDate.addingTimeInterval(3600),
            endDate: nil
        )
        coordinator.resume(newWorkout, using: context)
        let newManager = RecordingWatchSessionManager(returnedUUID: "new-watch-uuid")
        coordinator.attachWatchSessionManagerForTesting(newManager)

        endRelease.open()
        _ = await endOldTask.value
        #expect(coordinator.sessionManager != nil)
        #expect(await oldManager.endCalls == [false])
        #expect(await newManager.endCalls.isEmpty)
    }
    #endif

    @Test("Coalesced Live Activity shutdown joins in-flight start and skip tasks without duplicate end reasons")
    func beginFinishingSuppressionPreservesInFlightLiveActivityForAwaitedShutdown() async throws {
        let liveActivityManager = GatedLiveActivityManager()
        let startEntered = AsyncGate()
        let startRelease = AsyncGate()
        liveActivityManager.gateStart(forDuration: 90, entered: startEntered, release: startRelease)
        let controller = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: liveActivityManager
        )
        controller.startRest(duration: 90)
        try await startEntered.wait(timeout: .seconds(2))
        controller.beginFinishingSuppression()
        controller.startRest(duration: 30)
        #expect(controller.phase == .resting)

        let finishStarted = AsyncGate()
        let finishTask = Task { @MainActor in
            finishStarted.open()
            await controller.cancelRestForWorkoutEndAndAwait()
        }
        try await finishStarted.wait(timeout: .seconds(2))
        startRelease.open()
        await finishTask.value
        #expect(controller.phase == .idle)
        #expect(liveActivityManager.startedDurations == [90])
        #expect(liveActivityManager.endReasons == [.workoutEnded])

        // Racing skipRest() with cancelRestForWorkoutEndAndAwait() joins the skip task cleanly
        // without issuing duplicate endActivity transitions.
        let skipManager = RecordingLiveActivityManager(delayNanoseconds: 20_000_000)
        let skipController = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: skipManager
        )
        skipController.startRest(duration: 60)
        skipController.skipRest()
        await skipController.cancelRestForWorkoutEndAndAwait()
        #expect(skipManager.endReasons.count == 1)
    }

    @Test("Queued skip-A followed by start-B preserves B Live Activity ownership for finish shutdown")
    func queuedSkipAFollowedByStartBEndsRestBLiveActivityOnFinish() async throws {
        let gatedManager = GatedLiveActivityManager()
        let restBEntered = AsyncGate()
        let restBRelease = AsyncGate()
        gatedManager.gateStart(forDuration: 90, entered: restBEntered, release: restBRelease)

        let controller = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: gatedManager
        )

        // Rest A starts and is immediately skipped, then Rest B starts before skip-A drains.
        controller.startRest(duration: 60)
        controller.skipRest()
        controller.startRest(duration: 90)

        // Wait deterministically until Rest B's serialized startActivity is executing.
        try await restBEntered.wait(timeout: .seconds(2))

        let finishEntered = AsyncGate()
        let finishTask = Task { @MainActor in
            finishEntered.open()
            await controller.cancelRestForWorkoutEndAndAwait()
        }
        try await finishEntered.wait(timeout: .seconds(2))
        restBRelease.open()
        await finishTask.value

        #expect(controller.phase == .idle)
        #expect(gatedManager.startedDurations == [90])
        #expect(gatedManager.endReasons == [.skipped, .workoutEnded])
    }

    @Test("Queued skip-A followed by start-B and adjust-B starts B with adjusted duration and ends on finish")
    func queuedSkipAStartBAdjustBStartsBWithAdjustedTimingAndEndsOnFinish() async throws {
        let gatedManager = GatedLiveActivityManager()
        let restAEntered = AsyncGate()
        let restARelease = AsyncGate()
        let skipAEntered = AsyncGate()
        let skipARelease = AsyncGate()
        let restBEntered = AsyncGate()
        let restBRelease = AsyncGate()
        let restBUpdateRecorded = AsyncGate()
        gatedManager.gateStart(forDuration: 60, entered: restAEntered, release: restARelease)
        gatedManager.gateEnd(entered: skipAEntered, release: skipARelease)
        gatedManager.gateStart(forDuration: 105, entered: restBEntered, release: restBRelease)
        gatedManager.gateUpdate(forDuration: 120, recorded: restBUpdateRecorded)

        let controller = RestTimerController(
            notificationScheduler: NoOpNotificationScheduler(),
            liveActivityManager: gatedManager
        )

        // Handshake on Rest A actually starting before skipping A.
        controller.startRest(duration: 60)
        try await restAEntered.wait(timeout: .seconds(2))
        restARelease.open()
        controller.skipRest()
        try await skipAEntered.wait(timeout: .seconds(2))

        // While skip-A is suspended, Rest B starts (90s) and is adjusted by +15s (105s).
        // Serialized adjust must never target Rest A's active token (1).
        controller.startRest(duration: 90)
        controller.adjustRest(by: 15)
        #expect(gatedManager.updates.isEmpty)

        // Release skip-A so B's queued start runs with B's adjusted 105s duration.
        skipARelease.open()
        try await restBEntered.wait(timeout: .seconds(2))
        restBRelease.open()

        // Adjust B again (+15s -> 120s) and verify the serialized update targets B's token (2), never A (1).
        controller.adjustRest(by: 15)
        try await restBUpdateRecorded.wait(timeout: .seconds(2))

        let finishEntered = AsyncGate()
        let finishTask = Task { @MainActor in
            finishEntered.open()
            await controller.cancelRestForWorkoutEndAndAwait()
        }
        try await finishEntered.wait(timeout: .seconds(2))
        await finishTask.value

        #expect(controller.phase == .idle)
        #expect(gatedManager.startedDurations == [60, 105])
        #expect(gatedManager.startedActivityTokens == [1, 2])
        #expect(gatedManager.updates == [
            GatedLiveActivityManager.ActivityUpdate(activityToken: 2, totalDuration: 120)
        ])
        #expect(gatedManager.endReasons == [.skipped, .workoutEnded])
    }

    @Test("Production makeBaseSummarySnapshot omits live HR for zero-length and inverted workout intervals")
    func invertedIntervalOmitsLiveHRAndMissingEnergyAttributionReturnsNil() async throws {
        let context = try makeTestContext()
        let start = Date(timeIntervalSince1970: 1_770_110_000)
        let workout = try insertStrengthWorkout(
            in: context,
            startDate: start,
            endDate: start
        )
        let workoutInput = WorkoutSummaryCalculator.makeInput(from: workout)
        let liveHR = WorkoutHeartRateStats(averageHeartRate: 144, maxHeartRate: 162, zoneDistribution: nil)

        let zeroLength = ActiveWorkoutCoordinator.makeBaseSummarySnapshot(
            workoutInput: workoutInput,
            startDate: start,
            endDate: start,
            capturedLiveHeartRateStats: liveHR
        )
        #expect(zeroLength.validInterval == nil)
        #expect(zeroLength.effectiveLiveHeartRateStats == nil)
        #expect(zeroLength.snapshot.heartRateStats == nil)

        let inverted = ActiveWorkoutCoordinator.makeBaseSummarySnapshot(
            workoutInput: workoutInput,
            startDate: start,
            endDate: start.addingTimeInterval(-30),
            capturedLiveHeartRateStats: liveHR
        )
        #expect(inverted.validInterval == nil)
        #expect(inverted.effectiveLiveHeartRateStats == nil)
        #expect(inverted.snapshot.heartRateStats == nil)

        let valid = ActiveWorkoutCoordinator.makeBaseSummarySnapshot(
            workoutInput: workoutInput,
            startDate: start,
            endDate: start.addingTimeInterval(900),
            capturedLiveHeartRateStats: liveHR
        )
        #expect(valid.validInterval?.duration == 900)
        #expect(valid.snapshot.heartRateStats == liveHR)
    }
}
