import Foundation
import SwiftData
import Testing
import VitalModels

@testable import VitalStride

@Suite("WorkoutSummaryCalculator Tests")
struct WorkoutSummaryCalculatorTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    // MARK: - Fixture Helpers

    private func makeInput(
        id: String = UUID().uuidString,
        source: WorkoutSource = .recorded,
        startOffsetSeconds: TimeInterval = 0,
        durationSeconds: TimeInterval? = 3_600,
        exercises: [WorkoutSummaryExerciseInput]
    ) -> WorkoutSummaryWorkoutInput {
        let start = Self.baseDate.addingTimeInterval(startOffsetSeconds)
        let end = durationSeconds.map { start.addingTimeInterval($0) }
        return WorkoutSummaryWorkoutInput(
            workoutID: id,
            type: .strength,
            source: source,
            startDate: start,
            endDate: end,
            exercises: exercises
        )
    }

    // MARK: - Core Metrics & Edge Cases

    @Test("Computes core duration, volume, working set count, and exercise count for a finished workout")
    func computesCoreMetricsForFinishedWorkout() {
        let bench = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "barbell_bench_press",
            exerciseName: "Barbell Bench Press",
            primaryMuscle: .chest,
            equipment: .barbell,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 40, reps: 10, setType: .warmup, isCompleted: true),
                WorkoutSummarySetInput(order: 1, weightKg: 80, reps: 8, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 2, weightKg: 85, reps: 6, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 3, weightKg: 60, reps: 10, setType: .dropSet, isCompleted: true),
            ]
        )
        let curl = WorkoutSummaryExerciseInput(
            order: 1,
            exerciseID: "dumbbell_curl",
            exerciseName: "Dumbbell Curl",
            primaryMuscle: .arms,
            equipment: .dumbbell,
            sets: [
                WorkoutSummarySetInput(
                    order: 0,
                    weightKg: 14,
                    reps: 10,
                    setType: .working,
                    isCompleted: true,
                    isUnilateral: true,
                    weightRightKg: 16
                ),
            ]
        )
        let workout = makeInput(durationSeconds: 2_700, exercises: [bench, curl])

        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        // Expected volume:
        // Bench working + dropSet: 80*8 + 85*6 + 60*10 = 640 + 510 + 600 = 1750
        // Unilateral curl: 14*10 + 16*10 = 300
        let expectedVolume = 1_750.0 + 300.0
        #expect(snapshot.durationSeconds == 2_700)
        #expect(abs(snapshot.totalWorkingVolumeKg - expectedVolume) < 1e-9)
        #expect(snapshot.workingSetCount == 4)
        #expect(snapshot.exerciseCount == 2)
        #expect(snapshot.heartRateStats == nil)
    }

    @Test("Excludes uncompleted sets when workout is still in progress and clamps negative duration")
    func excludesUncompletedSetsAndClampsNegativeDuration() {
        let bench = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "bench",
            exerciseName: "Bench Press",
            primaryMuscle: .chest,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 8, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 1, weightKg: 90, reps: 5, setType: .working, isCompleted: false),
            ]
        )
        let inProgress = makeInput(durationSeconds: nil, exercises: [bench])
        let inProgressSnapshot = WorkoutSummaryCalculator.compute(workout: inProgress)

        #expect(inProgressSnapshot.durationSeconds == 0)
        #expect(inProgressSnapshot.totalWorkingVolumeKg == 640.0)
        #expect(inProgressSnapshot.workingSetCount == 1)
        #expect(inProgressSnapshot.exerciseCount == 1)

        let negativeDuration = makeInput(durationSeconds: -120, exercises: [bench])
        let negativeSnapshot = WorkoutSummaryCalculator.compute(workout: negativeDuration)
        #expect(negativeSnapshot.durationSeconds == 0)
    }

    @Test("Handles 0-set and warmup-only workouts cleanly with zero NaN or divide-by-zero")
    func handlesEmptyAndWarmupOnlyWorkouts() {
        let emptyWorkout = makeInput(durationSeconds: 300, exercises: [])
        let emptySnapshot = WorkoutSummaryCalculator.compute(workout: emptyWorkout)

        #expect(emptySnapshot.totalWorkingVolumeKg == 0)
        #expect(emptySnapshot.workingSetCount == 0)
        #expect(emptySnapshot.exerciseCount == 0)
        #expect(emptySnapshot.muscleDistribution.isEmpty)
        #expect(emptySnapshot.dominantMuscleGroups.isEmpty)
        #expect(emptySnapshot.newPRs.isEmpty)
        #expect(emptySnapshot.volumeDelta == nil)
        #expect(emptySnapshot.exerciseRecaps.isEmpty)

        let warmupOnly = makeInput(
            durationSeconds: 600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 40, reps: 10, setType: .warmup, isCompleted: true),
                    ]
                ),
            ]
        )
        let warmupSnapshot = WorkoutSummaryCalculator.compute(workout: warmupOnly)

        #expect(warmupSnapshot.totalWorkingVolumeKg == 0)
        #expect(warmupSnapshot.workingSetCount == 0)
        #expect(warmupSnapshot.exerciseCount == 1)
        #expect(warmupSnapshot.muscleDistribution.isEmpty)
        #expect(warmupSnapshot.dominantMuscleGroups.isEmpty)
        #expect(warmupSnapshot.volumeDelta == nil)
        #expect(warmupSnapshot.exerciseRecaps.count == 1)
        #expect(warmupSnapshot.exerciseRecaps[0].completedWorkingSets == 0)
        #expect(warmupSnapshot.exerciseRecaps[0].bestSetWeightKg == nil)
        #expect(warmupSnapshot.exerciseRecaps[0].bestEstimatedOneRepMax == nil)
    }

    @Test("Guards NaN, infinity, and negative weights or reps without corrupting totals")
    func guardsNonFiniteAndNegativeInputs() {
        let exercise = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "deadlift",
            exerciseName: "Deadlift",
            primaryMuscle: .back,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: .nan, reps: 5, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 1, weightKg: .infinity, reps: 5, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 2, weightKg: -100, reps: 5, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 3, weightKg: 100, reps: -4, setType: .working, isCompleted: true),
                WorkoutSummarySetInput(order: 4, weightKg: 100, reps: 5, setType: .working, isCompleted: true),
            ]
        )
        let workout = makeInput(exercises: [exercise])
        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        #expect(snapshot.totalWorkingVolumeKg.isFinite)
        #expect(snapshot.totalWorkingVolumeKg == 500.0)
        #expect(snapshot.workingSetCount == 5)
        let expected1RM = 100.0 * (1.0 + 5.0 / 30.0)
        #expect(abs((snapshot.exerciseRecaps[0].bestEstimatedOneRepMax ?? 0) - expected1RM) < 1e-9)
    }

    // MARK: - Dominant Muscle Groups & Distribution

    @Test("Computes muscle distribution summing to 1.0 and deterministic dominant tie-breaking")
    func computesMuscleDistributionAndTieBreaking() {
        let chest = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "bench",
            exerciseName: "Bench Press",
            primaryMuscle: .chest,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 8),
                WorkoutSummarySetInput(order: 1, weightKg: 80, reps: 8),
            ]
        )
        let back = WorkoutSummaryExerciseInput(
            order: 1,
            exerciseID: "row",
            exerciseName: "Barbell Row",
            primaryMuscle: .back,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 100, reps: 8),
                WorkoutSummarySetInput(order: 1, weightKg: 100, reps: 8),
            ]
        )
        let shoulders = WorkoutSummaryExerciseInput(
            order: 2,
            exerciseID: "ohp",
            exerciseName: "Overhead Press",
            primaryMuscle: .shoulders,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 50, reps: 8),
            ]
        )
        let workout = makeInput(exercises: [chest, back, shoulders])
        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        // Back & Chest tied on 2 sets each; Back wins tie-break on volume (1600 vs 1280).
        #expect(snapshot.muscleDistribution.map(\.muscleGroup) == [.back, .chest, .shoulders])
        #expect(snapshot.dominantMuscleGroups == [.back, .chest])

        let shareSum = snapshot.muscleDistribution.reduce(0.0) { $0 + $1.share }
        #expect(abs(shareSum - 1.0) < 1e-12)
        #expect(abs(snapshot.muscleDistribution[0].share - 0.4) < 1e-12)
        #expect(abs(snapshot.muscleDistribution[1].share - 0.4) < 1e-12)
        #expect(abs(snapshot.muscleDistribution[2].share - 0.2) < 1e-12)
    }

    @Test("Breaks equal set-count and equal volume ties using stable MuscleGroup enum order")
    func breaksFullTiesByStableEnumOrder() {
        let arms = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "curl",
            exerciseName: "Curl",
            primaryMuscle: .arms,
            sets: [WorkoutSummarySetInput(order: 0, weightKg: 20, reps: 10)]
        )
        let chest = WorkoutSummaryExerciseInput(
            order: 1,
            exerciseID: "fly",
            exerciseName: "Fly",
            primaryMuscle: .chest,
            sets: [WorkoutSummarySetInput(order: 0, weightKg: 20, reps: 10)]
        )
        let workout = makeInput(exercises: [arms, chest])
        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        // MuscleGroup.allCases order: chest < back < shoulders < legs < arms < core < fullBody
        #expect(snapshot.muscleDistribution.map(\.muscleGroup) == [.chest, .arms])
        #expect(snapshot.dominantMuscleGroups == [.chest, .arms])
    }

    // MARK: - Historical Estimated-1RM PR Detection

    @Test("Detects estimated-1RM PRs over prior completed workouts and skips first-time exercises")
    func detectsPersonalRecordsAndSkipsFirstTimeExercises() {
        let prior = makeInput(
            id: "prior-1",
            startOffsetSeconds: -86_400 * 3,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5), // 1RM = 93.333...
                    ]
                ),
                WorkoutSummaryExerciseInput(
                    order: 1,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 100, reps: 5), // 1RM = 116.666...
                    ]
                ),
            ]
        )

        let current = makeInput(
            id: "current",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 85, reps: 5), // 1RM = 99.166... (+5.833)
                    ]
                ),
                WorkoutSummaryExerciseInput(
                    order: 1,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 110, reps: 5), // 1RM = 128.333... (+11.666)
                    ]
                ),
                WorkoutSummaryExerciseInput(
                    order: 2,
                    exerciseID: "first_time_row",
                    exerciseName: "Pendlay Row",
                    primaryMuscle: .back,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 70, reps: 8),
                    ]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: current,
            priorCompletedWorkouts: [prior]
        )

        // Ordered by highest deltaKg descending: squat (+11.666) then bench (+5.833).
        // First-time exercise is excluded.
        #expect(snapshot.newPRs.count == 2)
        #expect(snapshot.newPRs[0].exerciseID == "squat")
        #expect(snapshot.newPRs[0].isFirstRecord == false)
        #expect(abs(snapshot.newPRs[0].deltaKg - (110.0 - 100.0) * (1.0 + 5.0 / 30.0)) < 1e-6)

        #expect(snapshot.newPRs[1].exerciseID == "bench")
        #expect(snapshot.newPRs[1].isFirstRecord == false)
        #expect(abs(snapshot.newPRs[1].deltaKg - (85.0 - 80.0) * (1.0 + 5.0 / 30.0)) < 1e-6)

        // Recap rows reflect matching prDeltaKg and nil for non-PR / first-time exercises.
        #expect(snapshot.exerciseRecaps.count == 3)
        #expect(abs((snapshot.exerciseRecaps[0].prDeltaKg ?? 0) - snapshot.newPRs[1].deltaKg) < 1e-6)
        #expect(abs((snapshot.exerciseRecaps[1].prDeltaKg ?? 0) - snapshot.newPRs[0].deltaKg) < 1e-6)
        #expect(snapshot.exerciseRecaps[2].prDeltaKg == nil)
    }

    @Test("Excludes self, unfinished, future, and HealthKit mirror workouts from PR baseline")
    func excludesInvalidPriorWorkoutsFromPRDetection() {
        let validPrior = makeInput(
            id: "prior-valid",
            startOffsetSeconds: -86_400 * 5,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5)]
                ),
            ]
        )
        let unfinishedHigher = makeInput(
            id: "prior-unfinished",
            startOffsetSeconds: -86_400 * 2,
            durationSeconds: nil,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 140, reps: 5)]
                ),
            ]
        )
        let futureHigher = makeInput(
            id: "future",
            startOffsetSeconds: 86_400,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 150, reps: 5)]
                ),
            ]
        )
        let healthKitMirror = makeInput(
            id: "hk-mirror",
            source: .healthkit,
            startOffsetSeconds: -86_400,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 160, reps: 5)]
                ),
            ]
        )
        let current = makeInput(
            id: "current",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 90, reps: 5)]
                ),
            ]
        )

        let prs = WorkoutSummaryCalculator.detectPersonalRecords(
            workout: current,
            priorCompletedWorkouts: [validPrior, unfinishedHigher, futureHigher, healthKitMirror, current]
        )

        #expect(prs.count == 1)
        #expect(prs[0].exerciseID == "bench")
        #expect(abs(prs[0].previousBest1RM - 80.0 * (1.0 + 5.0 / 30.0)) < 1e-6)
        #expect(abs(prs[0].currentBest1RM - 90.0 * (1.0 + 5.0 / 30.0)) < 1e-6)
    }

    @Test("Ignores equal 1RM, warmup sets, drop sets, and >12 rep sets for PR detection")
    func enforcesOneRepMaxCandidateRules() {
        let prior = makeInput(
            id: "prior",
            startOffsetSeconds: -86_400,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5)]
                ),
            ]
        )
        let current = makeInput(
            id: "current",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 120, reps: 5, setType: .warmup),
                        WorkoutSummarySetInput(order: 1, weightKg: 120, reps: 5, setType: .dropSet),
                        WorkoutSummarySetInput(order: 2, weightKg: 80, reps: 15, setType: .working),
                        WorkoutSummarySetInput(order: 3, weightKg: 80, reps: 5, setType: .working),
                    ]
                ),
            ]
        )

        let prs = WorkoutSummaryCalculator.detectPersonalRecords(
            workout: current,
            priorCompletedWorkouts: [prior]
        )
        #expect(prs.isEmpty)
    }

    // MARK: - Previous Comparable Session Volume Delta

    @Test("Computes volume delta against most recent prior workout sharing primary dominant muscle")
    func computesComparableSessionVolumeDelta() {
        let olderChest = makeInput(
            id: "older-chest",
            startOffsetSeconds: -86_400 * 10,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 60, reps: 10)] // 600
                ),
            ]
        )
        let recentChest = makeInput(
            id: "recent-chest",
            startOffsetSeconds: -86_400 * 4,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 10)] // 800
                ),
            ]
        )
        let moreRecentLegs = makeInput(
            id: "recent-legs",
            startOffsetSeconds: -86_400 * 1,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 100, reps: 10)] // 1000
                ),
            ]
        )
        let currentChest = makeInput(
            id: "current-chest",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 90, reps: 10)] // 900
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: currentChest,
            priorCompletedWorkouts: [olderChest, moreRecentLegs, recentChest]
        )

        #expect(snapshot.volumeDelta != nil)
        #expect(snapshot.volumeDelta?.comparableMuscleGroup == .chest)
        #expect(snapshot.volumeDelta?.previousWorkoutStartDate == recentChest.startDate)
        #expect(snapshot.volumeDelta?.previousVolumeKg == 800.0)
        #expect(snapshot.volumeDelta?.deltaKg == 100.0)
    }

    @Test("Returns nil volumeDelta when no prior workout matches primary dominant muscle")
    func returnsNilVolumeDeltaWhenNoComparablePriorSession() {
        let priorLegs = makeInput(
            id: "prior-legs",
            startOffsetSeconds: -86_400 * 2,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 100, reps: 8)]
                ),
            ]
        )
        let currentChest = makeInput(
            id: "current-chest",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 8)]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: currentChest,
            priorCompletedWorkouts: [priorLegs]
        )
        #expect(snapshot.volumeDelta == nil)
    }

    // MARK: - Exercise Recaps & Heart Rate Pass-Through

    @Test("Orders exercise recaps by WorkoutExercise.order and marks bodyweight-only exercises")
    func ordersRecapsAndMarksBodyweightOnly() {
        let pushUp = WorkoutSummaryExerciseInput(
            order: 2,
            exerciseID: "push_up",
            exerciseName: "Push-Up",
            primaryMuscle: .chest,
            equipment: .bodyweight,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 0, reps: 15),
                WorkoutSummarySetInput(order: 1, weightKg: 0, reps: 20),
            ]
        )
        let weightedDip = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "dip",
            exerciseName: "Dip",
            primaryMuscle: .chest,
            equipment: .bodyweight,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 15, reps: 10),
            ]
        )
        let hrStats = WorkoutHeartRateStats(
            averageHeartRate: 138,
            maxHeartRate: 168,
            zoneDistribution: nil,
            heartRateRecovery1Min: 31
        )
        let workout = makeInput(exercises: [pushUp, weightedDip])
        let snapshot = WorkoutSummaryCalculator.compute(
            workout: workout,
            heartRateStats: hrStats
        )

        #expect(snapshot.exerciseRecaps.map(\.order) == [0, 2])
        #expect(snapshot.exerciseRecaps[0].exerciseID == "dip")
        #expect(snapshot.exerciseRecaps[0].isBodyweightOnly == false)
        #expect(snapshot.exerciseRecaps[0].bestSetWeightKg == 15)
        #expect(snapshot.exerciseRecaps[0].bestSetReps == 10)

        #expect(snapshot.exerciseRecaps[1].exerciseID == "push_up")
        #expect(snapshot.exerciseRecaps[1].isBodyweightOnly == true)
        #expect(snapshot.exerciseRecaps[1].bestSetWeightKg == 0)
        #expect(snapshot.exerciseRecaps[1].bestSetReps == 20)
        #expect(snapshot.exerciseRecaps[1].bestEstimatedOneRepMax == nil)

        #expect(snapshot.heartRateStats == hrStats)
    }

    // MARK: - SwiftData Round-Trip Parity

    @Test("SwiftData Workout entry point matches overallWorkingVolume, completedWorkingSetCount, and PR detection")
    @MainActor
    func swiftDataEntryPointMatchesModelCalculations() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let bench = Exercise(
            nameEn: "Barbell Bench Press",
            nameZh: "Barbell Bench Press",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "barbell_bench_press"
        )
        let pullUp = Exercise(
            nameEn: "Pull-Up",
            nameZh: "Pull-Up",
            muscleGroup: .back,
            equipment: .bodyweight,
            presetId: "pull_up"
        )
        context.insert(bench)
        context.insert(pullUp)

        let priorStart = Self.baseDate.addingTimeInterval(-86_400 * 3)
        let priorWorkout = Workout(
            type: .strength,
            startDate: priorStart,
            endDate: priorStart.addingTimeInterval(2_400)
        )
        let priorBench = WorkoutExercise(order: 0, exercise: bench, sets: [
            ExerciseSet(order: 0, weight: 80, reps: 5, setType: .working, isCompleted: true),
        ])
        priorBench.workout = priorWorkout
        priorWorkout.exercises = [priorBench]
        context.insert(priorWorkout)

        let currentStart = Self.baseDate
        let currentWorkout = Workout(
            type: .strength,
            startDate: currentStart,
            endDate: currentStart.addingTimeInterval(3_000)
        )
        let currentBench = WorkoutExercise(order: 0, exercise: bench, sets: [
            ExerciseSet(order: 0, weight: 40, reps: 10, setType: .warmup, isCompleted: true),
            ExerciseSet(order: 1, weight: 90, reps: 5, setType: .working, isCompleted: true),
        ])
        let currentPullUp = WorkoutExercise(order: 1, exercise: pullUp, sets: [
            ExerciseSet(order: 0, weight: 0, reps: 12, setType: .working, isCompleted: true),
        ])
        currentBench.workout = currentWorkout
        currentPullUp.workout = currentWorkout
        currentWorkout.exercises = [currentBench, currentPullUp]
        context.insert(currentWorkout)
        try context.save()

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: currentWorkout,
            priorCompletedWorkouts: [priorWorkout, currentWorkout]
        )

        #expect(snapshot.totalWorkingVolumeKg == currentWorkout.overallWorkingVolume)
        #expect(snapshot.workingSetCount == currentWorkout.completedWorkingSetCount)
        #expect(snapshot.durationSeconds == 3_000)
        #expect(snapshot.newPRs.count == 1)
        #expect(snapshot.newPRs[0].exerciseID == "preset:barbell_bench_press")
        #expect(abs(snapshot.newPRs[0].currentBest1RM - (currentBench.bestEstimatedOneRepMax ?? 0)) < 1e-9)
        #expect(snapshot.volumeDelta?.previousVolumeKg == priorWorkout.overallWorkingVolume)
        #expect(snapshot.exerciseRecaps.count == 2)
        #expect(snapshot.exerciseRecaps[1].isBodyweightOnly == true)
        #expect(snapshot.muscleShares == snapshot.muscleDistribution)
    }

    // MARK: - Round 1 Review Hardening Tests

    @Test("Nil Exercise relationship stays in core volume and working set totals without muscle or PR attribution")
    @MainActor
    func preservesNilExerciseSetsInCoreTotals() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let bench = Exercise(
            nameEn: "Bench Press",
            nameZh: "Bench Press",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "bench_press"
        )
        context.insert(bench)

        let start = Self.baseDate
        let workout = Workout(
            type: .strength,
            startDate: start,
            endDate: start.addingTimeInterval(1_800)
        )
        let resolvedRow = WorkoutExercise(order: 0, exercise: bench, sets: [
            ExerciseSet(order: 0, weight: 80, reps: 10, setType: .working, isCompleted: true),
        ])
        let orphanRow = WorkoutExercise(order: 1, exercise: nil, sets: [
            ExerciseSet(order: 0, weight: 50, reps: 10, setType: .working, isCompleted: true),
            ExerciseSet(order: 1, weight: 20, reps: 10, setType: .warmup, isCompleted: true),
        ])
        resolvedRow.workout = workout
        orphanRow.workout = workout
        workout.exercises = [resolvedRow, orphanRow]
        context.insert(workout)
        try context.save()

        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        // Core totals match Workout.overallWorkingVolume (800 + 500 = 1300) and completedWorkingSetCount (2).
        #expect(snapshot.totalWorkingVolumeKg == workout.overallWorkingVolume)
        #expect(snapshot.workingSetCount == workout.completedWorkingSetCount)
        #expect(snapshot.totalWorkingVolumeKg == 1_300.0)
        #expect(snapshot.workingSetCount == 2)
        // Unresolved row is omitted from muscleShares, PRs, and recaps.
        #expect(snapshot.exerciseRecaps.count == 1)
        #expect(snapshot.muscleShares.count == 1)
        #expect(snapshot.muscleShares[0].muscleGroup == .chest)
        #expect(snapshot.muscleShares[0].workingSetCount == 1)
        #expect(snapshot.newPRs.isEmpty)
    }

    @Test("Custom exercises use persistent identity: same-named customs do not merge, renamed custom retains PR history")
    @MainActor
    func customExerciseIdentityDoesNotMergeAndSurvivesRename() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let customA = Exercise(
            nameEn: "My Press",
            nameZh: "My Press",
            muscleGroup: .chest,
            equipment: .dumbbell,
            isCustom: true
        )
        let customB = Exercise(
            nameEn: "My Press",
            nameZh: "My Press",
            muscleGroup: .chest,
            equipment: .dumbbell,
            isCustom: true
        )
        context.insert(customA)
        context.insert(customB)

        let priorStart = Self.baseDate.addingTimeInterval(-86_400 * 3)
        let priorWorkout = Workout(
            type: .strength,
            startDate: priorStart,
            endDate: priorStart.addingTimeInterval(2_400)
        )
        let priorRowA = WorkoutExercise(order: 0, exercise: customA, sets: [
            ExerciseSet(order: 0, weight: 60, reps: 5, setType: .working, isCompleted: true),
        ])
        priorRowA.workout = priorWorkout
        priorWorkout.exercises = [priorRowA]
        context.insert(priorWorkout)
        try context.save()

        // Rename customA before the second workout; it must still match priorRowA.
        customA.nameEn = "Incline My Press"
        customA.nameZh = "Incline My Press"

        let currentStart = Self.baseDate
        let currentWorkout = Workout(
            type: .strength,
            startDate: currentStart,
            endDate: currentStart.addingTimeInterval(2_400)
        )
        let currentRowA = WorkoutExercise(order: 0, exercise: customA, sets: [
            ExerciseSet(order: 0, weight: 70, reps: 5, setType: .working, isCompleted: true),
        ])
        // customB has the original name "My Press" and heavier weight, but zero prior history.
        let currentRowB = WorkoutExercise(order: 1, exercise: customB, sets: [
            ExerciseSet(order: 0, weight: 90, reps: 5, setType: .working, isCompleted: true),
        ])
        currentRowA.workout = currentWorkout
        currentRowB.workout = currentWorkout
        currentWorkout.exercises = [currentRowA, currentRowB]
        context.insert(currentWorkout)
        try context.save()

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: currentWorkout,
            priorCompletedWorkouts: [priorWorkout]
        )

        #expect(snapshot.newPRs.count == 1)
        #expect(snapshot.newPRs[0].exerciseID == WorkoutSummaryCalculator.resolvedExerciseID(for: customA))
        #expect(snapshot.newPRs[0].exerciseName == "Incline My Press")
        #expect(snapshot.exerciseRecaps[0].prDeltaKg != nil)
        #expect(snapshot.exerciseRecaps[1].prDeltaKg == nil)
    }

    @Test("1RM policy evaluates unilateral right-side progression and excludes assisted and uncompleted sets")
    func enforcesUnilateralRightSideAndAssistedOneRMExclusions() {
        let prior = makeInput(
            id: "prior-1rm",
            startOffsetSeconds: -86_400 * 2,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "db_row",
                    exerciseName: "Single-Arm Row",
                    primaryMuscle: .back,
                    equipment: .dumbbell,
                    sets: [
                        WorkoutSummarySetInput(
                            order: 0,
                            weightKg: 24,
                            reps: 8,
                            setType: .working,
                            isCompleted: true,
                            isUnilateral: true,
                            weightRightKg: 24
                        ),
                    ]
                ),
                WorkoutSummaryExerciseInput(
                    order: 1,
                    exerciseID: "assisted_pullup",
                    exerciseName: "Assisted Pull-Up",
                    primaryMuscle: .back,
                    equipment: .assisted,
                    sets: [
                        WorkoutSummarySetInput(
                            order: 0,
                            weightKg: 30,
                            reps: 8,
                            setType: .working,
                            isCompleted: true,
                            isAssisted: true
                        ),
                    ]
                ),
            ]
        )

        // Right side progresses from 24 kg -> 30 kg while left stays at 24 kg.
        // Assisted pull-up increases assistance weight 30 -> 45 kg and must NOT trigger a PR.
        let current = makeInput(
            id: "current-1rm",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "db_row",
                    exerciseName: "Single-Arm Row",
                    primaryMuscle: .back,
                    equipment: .dumbbell,
                    sets: [
                        WorkoutSummarySetInput(
                            order: 0,
                            weightKg: 24,
                            reps: 8,
                            setType: .working,
                            isCompleted: true,
                            isUnilateral: true,
                            weightRightKg: 30
                        ),
                    ]
                ),
                WorkoutSummaryExerciseInput(
                    order: 1,
                    exerciseID: "assisted_pullup",
                    exerciseName: "Assisted Pull-Up",
                    primaryMuscle: .back,
                    equipment: .assisted,
                    sets: [
                        WorkoutSummarySetInput(
                            order: 0,
                            weightKg: 45,
                            reps: 8,
                            setType: .working,
                            isCompleted: true,
                            isAssisted: true
                        ),
                    ]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: current,
            priorCompletedWorkouts: [prior]
        )

        #expect(snapshot.newPRs.count == 1)
        #expect(snapshot.newPRs[0].exerciseID == "db_row")
        let expectedCurrent1RM = 30.0 * (1.0 + 8.0 / 30.0)
        let expectedPrior1RM = 24.0 * (1.0 + 8.0 / 30.0)
        #expect(abs(snapshot.newPRs[0].currentBest1RM - expectedCurrent1RM) < 1e-9)
        #expect(abs(snapshot.newPRs[0].deltaKg - (expectedCurrent1RM - expectedPrior1RM)) < 1e-9)
        #expect(snapshot.exerciseRecaps[1].bestEstimatedOneRepMax == nil)
        #expect(snapshot.exerciseRecaps[1].prDeltaKg == nil)

        // Uncompleted set on an in-progress workout must also be excluded from 1RM PRs.
        let inProgress = makeInput(
            id: "in-progress-1rm",
            startOffsetSeconds: 0,
            durationSeconds: nil,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "db_row",
                    exerciseName: "Single-Arm Row",
                    primaryMuscle: .back,
                    equipment: .dumbbell,
                    sets: [
                        WorkoutSummarySetInput(
                            order: 0,
                            weightKg: 40,
                            reps: 8,
                            setType: .working,
                            isCompleted: false
                        ),
                    ]
                ),
            ]
        )
        let inProgressPRs = WorkoutSummaryCalculator.detectPersonalRecords(
            workout: inProgress,
            priorCompletedWorkouts: [prior]
        )
        #expect(inProgressPRs.isEmpty)
    }

    @Test("Strict chronology excludes overlapping prior workouts ending after current.startDate and equal-start sessions")
    func enforcesStrictPriorChronologyBoundary() {
        let validPrior = makeInput(
            id: "valid-prior",
            startOffsetSeconds: -7_200,
            durationSeconds: 3_600, // ends at -3600 <= 0
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5)] // vol = 400
                ),
            ]
        )
        // Started earlier (-1800) but ended AFTER current.startDate (+900) — must be excluded.
        let overlappingPrior = makeInput(
            id: "overlapping-prior",
            startOffsetSeconds: -1_800,
            durationSeconds: 2_700,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 140, reps: 5)] // vol = 700
                ),
            ]
        )
        // Equal startDate (0) ending earlier than current — must still be excluded.
        let equalStartSession = makeInput(
            id: "equal-start",
            startOffsetSeconds: 0,
            durationSeconds: 600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 150, reps: 5)]
                ),
            ]
        )
        let current = makeInput(
            id: "current",
            startOffsetSeconds: 0,
            durationSeconds: 3_600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 90, reps: 5)] // vol = 450
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: current,
            priorCompletedWorkouts: [overlappingPrior, equalStartSession, validPrior]
        )

        #expect(snapshot.newPRs.count == 1)
        #expect(abs(snapshot.newPRs[0].previousBest1RM - 80.0 * (1.0 + 5.0 / 30.0)) < 1e-6)
        #expect(snapshot.volumeDelta?.previousVolumeKg == 400.0)
        #expect(snapshot.volumeDelta?.deltaKg == 50.0)
    }

    @Test("Deterministic strict-weak-ordering tie-breakers hold regardless of input order")
    func maintainsDeterministicOrderingRegardlessOfInputOrder() {
        let priorA = makeInput(
            id: "prior-a",
            startOffsetSeconds: -7_200,
            durationSeconds: 3_600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5)] // vol = 400
                ),
            ]
        )
        let priorB = makeInput(
            id: "prior-b",
            startOffsetSeconds: -7_200,
            durationSeconds: 3_600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 70, reps: 5)] // vol = 350
                ),
            ]
        )
        let current = makeInput(
            id: "current",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 90, reps: 5)]
                ),
            ]
        )

        let forward = WorkoutSummaryCalculator.compute(workout: current, priorCompletedWorkouts: [priorA, priorB])
        let reversed = WorkoutSummaryCalculator.compute(workout: current, priorCompletedWorkouts: [priorB, priorA])

        // Identical timestamps deterministically select "prior-a" over "prior-b" via workoutID tiebreaker.
        #expect(forward == reversed)
        #expect(forward.volumeDelta?.previousVolumeKg == 400.0)
    }

    @Test("Guards extreme finite weights against overflow to Infinity or NaN delta")
    func guardsExtremeFiniteValuesAgainstOverflow() {
        let prior = makeInput(
            id: "prior-huge",
            startOffsetSeconds: -86_400,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "huge",
                    exerciseName: "Huge Lift",
                    primaryMuscle: .legs,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: Double.greatestFiniteMagnitude, reps: 10),
                    ]
                ),
            ]
        )
        let current = makeInput(
            id: "current-huge",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "huge",
                    exerciseName: "Huge Lift",
                    primaryMuscle: .legs,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: Double.greatestFiniteMagnitude, reps: 10),
                        WorkoutSummarySetInput(order: 1, weightKg: 100, reps: 5),
                    ]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(workout: current, priorCompletedWorkouts: [prior])

        #expect(snapshot.totalWorkingVolumeKg.isFinite)
        #expect(!snapshot.totalWorkingVolumeKg.isNaN)
        #expect(snapshot.totalWorkingVolumeKg == 500.0)
        if let delta = snapshot.volumeDelta {
            #expect(delta.deltaKg.isFinite)
            #expect(!delta.deltaKg.isNaN)
        }
    }

    @Test("Unilateral bodyweight classification checks both sides and normalizes nil primary load")
    func classifiesUnilateralBodyweightUsingBothSides() {
        let unilateralRightLoaded = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "pistol_squat",
            exerciseName: "Pistol Squat",
            primaryMuscle: .legs,
            equipment: .bodyweight,
            sets: [
                WorkoutSummarySetInput(
                    order: 0,
                    weightKg: nil,
                    reps: 8,
                    isUnilateral: true,
                    weightRightKg: 12
                ),
            ]
        )
        let pureBodyweightNilLoad = WorkoutSummaryExerciseInput(
            order: 1,
            exerciseID: "air_squat",
            exerciseName: "Air Squat",
            primaryMuscle: .legs,
            equipment: .bodyweight,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: nil, reps: 15),
            ]
        )
        let workout = makeInput(exercises: [unilateralRightLoaded, pureBodyweightNilLoad])
        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        #expect(snapshot.exerciseRecaps[0].isBodyweightOnly == false)
        #expect(snapshot.exerciseRecaps[0].bestSetWeightKg == 12)
        #expect(snapshot.exerciseRecaps[1].isBodyweightOnly == true)
        #expect(snapshot.exerciseRecaps[1].bestSetWeightKg == 0)
    }

    @Test("Attaches prDeltaKg only to the winning duplicate row and normalizes whitespace in exerciseID")
    func attributesPRDeltaOnlyToWinningDuplicateRowWithWhitespaceID() {
        let prior = makeInput(
            id: "prior-dup",
            startOffsetSeconds: -86_400,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "  bench_press  ",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5)]
                ),
            ]
        )
        let current = makeInput(
            id: "current-dup",
            startOffsetSeconds: 0,
            exercises: [
                WorkoutSummaryExerciseInput(
                    rowID: "row-lower",
                    order: 0,
                    exerciseID: "bench_press",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 85, reps: 5)]
                ),
                WorkoutSummaryExerciseInput(
                    rowID: "row-winner",
                    order: 1,
                    exerciseID: " bench_press\n",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [WorkoutSummarySetInput(order: 0, weightKg: 95, reps: 5)]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: current,
            priorCompletedWorkouts: [prior]
        )

        #expect(snapshot.newPRs.count == 1)
        #expect(snapshot.newPRs[0].exerciseID == "bench_press")
        #expect(snapshot.exerciseRecaps.count == 2)
        #expect(snapshot.exerciseRecaps[0].prDeltaKg == nil)
        #expect(snapshot.exerciseRecaps[1].prDeltaKg != nil)
        #expect(abs((snapshot.exerciseRecaps[1].prDeltaKg ?? 0) - snapshot.newPRs[0].deltaKg) < 1e-9)
    }

    // MARK: - Round 2 Surgical Regression Tests

    @Test("Unchecked working set in a finished workout never sets a PR or recap 1RM while core volume remains intact")
    func excludesUncheckedSetsFromOneRMAndPRsInFinishedWorkout() {
        let prior = makeInput(
            id: "prior-finished",
            startOffsetSeconds: -86_400,
            durationSeconds: 3_600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 80, reps: 5, isCompleted: true),
                        WorkoutSummarySetInput(order: 1, weightKg: 140, reps: 5, isCompleted: false),
                    ]
                ),
            ]
        )
        let current = makeInput(
            id: "current-finished",
            startOffsetSeconds: 0,
            durationSeconds: 3_600,
            exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "bench",
                    exerciseName: "Bench Press",
                    primaryMuscle: .chest,
                    sets: [
                        WorkoutSummarySetInput(order: 0, weightKg: 85, reps: 5, isCompleted: true),
                        WorkoutSummarySetInput(order: 1, weightKg: 120, reps: 5, isCompleted: false),
                    ]
                ),
            ]
        )

        let snapshot = WorkoutSummaryCalculator.compute(
            workout: current,
            priorCompletedWorkouts: [prior]
        )

        // Core totals preserve finished-workout overallWorkingVolume semantics (85*5 + 120*5 = 1025).
        #expect(snapshot.totalWorkingVolumeKg == 1_025.0)
        #expect(snapshot.workingSetCount == 2)
        // 1RM and PR only consider isCompleted == true (85 vs 80, ignoring unchecked 120 and 140).
        let expectedCurrent1RM = 85.0 * (1.0 + 5.0 / 30.0)
        let expectedPrior1RM = 80.0 * (1.0 + 5.0 / 30.0)
        #expect(abs((snapshot.exerciseRecaps[0].bestEstimatedOneRepMax ?? 0) - expectedCurrent1RM) < 1e-9)
        #expect(snapshot.newPRs.count == 1)
        #expect(abs(snapshot.newPRs[0].currentBest1RM - expectedCurrent1RM) < 1e-9)
        #expect(abs(snapshot.newPRs[0].previousBest1RM - expectedPrior1RM) < 1e-9)
    }

    @Test("Best-set ranking uses actual exercise equipment and does not Epley-rank .assisted exercises")
    func bestSetRankingRespectsAssistedExerciseEquipment() {
        // Set A: 40 kg x 5 (higher Epley 1RM = 46.67 if mistakenly treated as .barbell)
        // Set B: 42 kg x 2 (higher raw weight = 42, lower Epley 1RM = 44.80)
        // With .assisted equipment, 1RM is 0 for both, so best-set falls back to raw weight (42 kg x 2).
        let assisted = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "assisted_dip",
            exerciseName: "Assisted Dip",
            primaryMuscle: .chest,
            equipment: .assisted,
            sets: [
                WorkoutSummarySetInput(order: 0, weightKg: 40, reps: 5, isCompleted: true),
                WorkoutSummarySetInput(order: 1, weightKg: 42, reps: 2, isCompleted: true),
            ]
        )
        let workout = makeInput(exercises: [assisted])
        let snapshot = WorkoutSummaryCalculator.compute(workout: workout)

        #expect(snapshot.exerciseRecaps[0].bestEstimatedOneRepMax == nil)
        #expect(snapshot.exerciseRecaps[0].bestSetWeightKg == 42)
        #expect(snapshot.exerciseRecaps[0].bestSetReps == 2)
    }

    @Test("Explicit NaN, Infinity, or negative unilateral right weight contributes 0 instead of duplicating left weight")
    func distinguishesInvalidRightWeightFromAbsentOnUnilateralSet() {
        for invalidWeight in [Double.nan, Double.infinity, -1.0] {
            let invalidRight = WorkoutSummaryExerciseInput(
                order: 0,
                exerciseID: "db_press",
                exerciseName: "Single-Arm Press",
                primaryMuscle: .shoulders,
                equipment: .dumbbell,
                sets: [
                    WorkoutSummarySetInput(
                        order: 0,
                        weightKg: 20,
                        reps: 5,
                        isUnilateral: true,
                        weightRightKg: invalidWeight
                    ),
                ]
            )
            let invalidSnapshot = WorkoutSummaryCalculator.compute(
                workout: makeInput(exercises: [invalidRight])
            )
            #expect(invalidSnapshot.totalWorkingVolumeKg == 100.0)
        }

        let absentRight = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "db_row",
            exerciseName: "Single-Arm Row",
            primaryMuscle: .back,
            equipment: .dumbbell,
            sets: [
                WorkoutSummarySetInput(
                    order: 0,
                    weightKg: 20,
                    reps: 5,
                    isUnilateral: true,
                    weightRightKg: nil
                ),
            ]
        )

        let absentSnapshot = WorkoutSummaryCalculator.compute(workout: makeInput(exercises: [absentRight]))
        #expect(absentSnapshot.totalWorkingVolumeKg == 200.0)
    }

    @Test("Exact finite lexicographic ordering is invariant to reversed close weights and very large finite values")
    func maintainsExactOrderingForCloseAndLargeFiniteValues() {
        let setA = WorkoutSummarySetInput(order: 0, weightKg: 100.0, reps: 5, isCompleted: true)
        let setB = WorkoutSummarySetInput(order: 1, weightKg: 100.000001, reps: 5, isCompleted: true)

        let forward = WorkoutSummaryCalculator.compute(
            workout: makeInput(exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [setA, setB]
                ),
            ])
        )
        let reversed = WorkoutSummaryCalculator.compute(
            workout: makeInput(exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "squat",
                    exerciseName: "Back Squat",
                    primaryMuscle: .legs,
                    sets: [setB, setA]
                ),
            ])
        )

        #expect(forward.exerciseRecaps[0].bestSetWeightKg == 100.000001)
        #expect(reversed.exerciseRecaps[0].bestSetWeightKg == 100.000001)

        // Very large finite values must not overflow comparator keys or collapse distinct values.
        let hugeBase = 1e305
        let hugeHigher = 1.0001e305
        let chestHuge = WorkoutSummaryExerciseInput(
            order: 0,
            exerciseID: "huge_chest",
            exerciseName: "Huge Chest",
            primaryMuscle: .chest,
            sets: [WorkoutSummarySetInput(order: 0, weightKg: hugeBase, reps: 1, isCompleted: true)]
        )
        let backHuge = WorkoutSummaryExerciseInput(
            order: 1,
            exerciseID: "huge_back",
            exerciseName: "Huge Back",
            primaryMuscle: .back,
            sets: [WorkoutSummarySetInput(order: 0, weightKg: hugeHigher, reps: 1, isCompleted: true)]
        )
        let hugeForward = WorkoutSummaryCalculator.compute(workout: makeInput(exercises: [chestHuge, backHuge]))
        let hugeReversed = WorkoutSummaryCalculator.compute(workout: makeInput(exercises: [backHuge, chestHuge]))

        #expect(hugeForward.totalWorkingVolumeKg.isFinite)
        #expect(hugeReversed.totalWorkingVolumeKg.isFinite)
        #expect(hugeForward.muscleShares.map(\.muscleGroup) == [.back, .chest])
        #expect(hugeReversed.muscleShares.map(\.muscleGroup) == [.back, .chest])

        let hugeSetLow = WorkoutSummarySetInput(order: 0, weightKg: hugeBase, reps: 1, isCompleted: true)
        let hugeSetHigh = WorkoutSummarySetInput(order: 1, weightKg: hugeHigher, reps: 1, isCompleted: true)
        let hugeBestForward = WorkoutSummaryCalculator.compute(
            workout: makeInput(exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "huge_lift",
                    exerciseName: "Huge Lift",
                    primaryMuscle: .legs,
                    sets: [hugeSetLow, hugeSetHigh]
                ),
            ])
        )
        let hugeBestReversed = WorkoutSummaryCalculator.compute(
            workout: makeInput(exercises: [
                WorkoutSummaryExerciseInput(
                    order: 0,
                    exerciseID: "huge_lift",
                    exerciseName: "Huge Lift",
                    primaryMuscle: .legs,
                    sets: [hugeSetHigh, hugeSetLow]
                ),
            ])
        )
        #expect(hugeBestForward.exerciseRecaps[0].bestSetWeightKg == hugeHigher)
        #expect(hugeBestReversed.exerciseRecaps[0].bestSetWeightKg == hugeHigher)
    }
}
