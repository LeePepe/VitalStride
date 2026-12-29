import BodyHighlighter
import Foundation
import SwiftData
import Testing
@testable import VitalStride
import VitalModels

@Suite("Workout Summary Flow & Integration")
@MainActor
struct WorkoutSummaryFlowTests {
    private struct SimulatedFetchError: Error {}
    private struct SimulatedSaveError: Error {}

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
            WorkoutSummaryMuscleShare(muscleGroup: .arms, workingSetCount: 3, volumeKg: 1100, share: 0.17),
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
}
