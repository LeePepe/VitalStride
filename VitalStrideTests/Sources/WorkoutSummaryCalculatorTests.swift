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
        #expect(snapshot.newPRs[0].exerciseID == "barbell_bench_press")
        #expect(abs(snapshot.newPRs[0].currentBest1RM - (currentBench.bestEstimatedOneRepMax ?? 0)) < 1e-9)
        #expect(snapshot.volumeDelta?.previousVolumeKg == priorWorkout.overallWorkingVolume)
        #expect(snapshot.exerciseRecaps.count == 2)
        #expect(snapshot.exerciseRecaps[1].isBodyweightOnly == true)
    }
}
