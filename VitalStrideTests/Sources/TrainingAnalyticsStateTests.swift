import Foundation
import HealthKit
import HealthKitService
import SwiftData
import SwiftUI
import Testing
import VitalModels
@testable import VitalStride
#if canImport(UIKit)
import DesignKit
import UIKit
#endif

@Suite("TrainingAnalyticsState & TrainingAnalyticsWorkoutReader")
@MainActor
struct TrainingAnalyticsStateTests {
    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 10,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Workout.self,
            WorkoutExercise.self,
            ExerciseSet.self,
            Exercise.self,
            WorkoutTemplate.self,
            TemplateExercise.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func makeStrengthInput(
        startDate: Date,
        exerciseID: String = "bench",
        displayName: String = "Bench Press",
        muscleGroup: String = MuscleGroup.chest.rawValue,
        weightKg: Double = 80,
        reps: Int = 8,
        setCount: Int = 4,
        healthKitUUID: UUID? = nil
    ) -> StrengthWorkoutAnalyticsInput {
        let sets = (0..<setCount).map { _ in
            StrengthSetAnalyticsInput(
                setKind: .working,
                isCompleted: true,
                weightKg: weightKg,
                reps: reps,
                rpe: 8.0
            )
        }
        return StrengthWorkoutAnalyticsInput(
            id: UUID(),
            startDate: startDate,
            endDate: startDate.addingTimeInterval(3600),
            healthKitUUID: healthKitUUID,
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: exerciseID,
                    displayName: displayName,
                    muscleGroupRawValue: muscleGroup,
                    sets: sets
                )
            ]
        )
    }

    // MARK: - Background SwiftData Reader Tests

    @Test("TrainingAnalyticsWorkoutReader preserves local workouts with healthKitUUID, excludes source == .healthkit, and maps warmup/incomplete/assisted/unilateral")
    func readerMapsLocalWorkoutsAndExcludesHealthKitMirrors() async throws {
        let calendar = makeCalendar()
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)

        let bench = Exercise(
            nameEn: "Bench Press",
            nameZh: "Bench Press",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "preset_bench"
        )
        let assistedPullup = Exercise(
            nameEn: "Assisted Pull-Up",
            nameZh: "Assisted Pull-Up",
            muscleGroup: .back,
            equipment: .assisted,
            presetId: "preset_assisted_pullup"
        )
        let dbRow = Exercise(
            nameEn: "Single-Arm Row",
            nameZh: "Single-Arm Row",
            muscleGroup: .back,
            equipment: .dumbbell,
            presetId: "preset_db_row"
        )
        context.insert(bench)
        context.insert(assistedPullup)
        context.insert(dbRow)

        let day1 = makeDate(year: 2026, month: 6, day: 10, hour: 9, calendar: calendar)
        let hkMirroredID = UUID()

        // 1. Local recorded workout carrying a healthKitUUID (MUST be preserved!)
        let localWithHKUUID = Workout(
            type: .strength,
            startDate: day1,
            endDate: day1.addingTimeInterval(3600),
            source: .recorded,
            healthKitUUID: hkMirroredID.uuidString
        )
        let benchWE = WorkoutExercise(
            order: 0,
            exercise: bench,
            sets: [
                ExerciseSet(order: 0, weight: 40, reps: 10, setType: .warmup, isCompleted: true),
                ExerciseSet(order: 1, weight: 80, reps: 8, setType: .working, isCompleted: true, rpe: 8),
                ExerciseSet(order: 2, weight: 80, reps: 8, setType: .working, isCompleted: false, rpe: 8)
            ]
        )
        let assistedWE = WorkoutExercise(
            order: 1,
            exercise: assistedPullup,
            sets: [
                ExerciseSet(order: 0, weight: 25, reps: 10, setType: .working, isCompleted: true)
            ]
        )
        let unilateralWE = WorkoutExercise(
            order: 2,
            exercise: dbRow,
            sets: [
                ExerciseSet(
                    order: 0,
                    weight: 20,
                    reps: 10,
                    setType: .working,
                    isCompleted: true,
                    isUnilateral: true,
                    weightRight: 22
                )
            ]
        )
        localWithHKUUID.exercises = [benchWE, assistedWE, unilateralWE]
        context.insert(localWithHKUUID)

        // 2. Pure HealthKit mirror workout (source == .healthkit -> MUST be excluded!)
        let hkMirror = Workout(
            type: .strength,
            startDate: day1.addingTimeInterval(7200),
            endDate: day1.addingTimeInterval(10_800),
            source: .healthkit,
            healthKitUUID: UUID().uuidString
        )
        context.insert(hkMirror)
        try context.save()

        let reader = TrainingAnalyticsWorkoutReader(modelContainer: container)
        let fetched = try await reader.fetchStrengthWorkouts(
            from: day1.addingTimeInterval(-86_400),
            through: day1.addingTimeInterval(86_400)
        )

        #expect(fetched.count == 1)
        let mapped = try #require(fetched.first)
        #expect(mapped.healthKitUUID == hkMirroredID)
        #expect(mapped.exercises.count == 3)
        #expect(mapped.exercises[0].sets[0].setKind == .warmup)
        #expect(mapped.exercises[0].sets[1].isCompleted == true)
        #expect(mapped.exercises[0].sets[2].isCompleted == false)
        #expect(mapped.exercises[1].sets[0].isAssisted == true)
        #expect(mapped.exercises[2].sets[0].isUnilateral == true)
        #expect(mapped.exercises[2].sets[0].secondaryWeightKg == 22)
    }

    // MARK: - Local-Only Mode & Revocation Race Guard

    @Test("Local-only mode renders full strength metrics when HealthKit access is denied or fails")
    func localOnlyModeWorksWithoutHealthKit() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)
        let workout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
            weightKg: 100,
            reps: 5,
            setCount: 4,
            healthKitUUID: UUID()
        )

        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)
        await state.loadWithFetchers(
            localFetcher: { _, _ in [workout] },
            healthFetcher: { _ in throw URLError(.notConnectedToInternet) },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        let snapshot = try #require(state.snapshot)
        #expect(snapshot.hasHealthKitContribution == false)
        #expect(state.isHealthKitBlended == false)
        #expect(snapshot.currentWeekVolumeKg == 2000.0)
        #expect(snapshot.totalWindowWorkingSets == 4)
        #expect(snapshot.exerciseOneRMProgressions.count == 1)
    }

    @Test("Revocation immediately strips HealthKit blend while keeping local strength metrics and drops late blended responses")
    func revocationDropsLateHealthKitBlendAndPreservesLocalMetrics() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)
        let localWorkout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
            weightKg: 90,
            reps: 8,
            setCount: 4
        )
        let cardioRun = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: makeDate(year: 2026, month: 6, day: 14, hour: 8, calendar: calendar),
            endDate: makeDate(year: 2026, month: 6, day: 14, hour: 9, calendar: calendar),
            duration: 3600,
            averageHeartRate: 155,
            hasVerifiedHeartRateCoverage: true
        )

        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)
        var epoch: UInt64 = 1

        // Initial blended load succeeds
        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: { _ in [cardioRun] },
            coordinatorEpoch: { epoch },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.isHealthKitBlended == true)
        #expect(state.snapshot?.hasHealthKitContribution == true)

        // Start a slow blended load, then revoke mid-flight before HK returns
        let loadTask = Task {
            await state.loadWithFetchers(
                localFetcher: { _, _ in [localWorkout] },
                healthFetcher: { _ in
                    try await Task.sleep(for: .milliseconds(100))
                    return [cardioRun]
                },
                coordinatorEpoch: { epoch },
                window: .fourWeeks,
                asOf: asOf,
                calendar: calendar
            )
        }

        try await Task.sleep(for: .milliseconds(25))
        epoch = 2
        state.handleHealthKitRevocation(newEpoch: epoch)

        // Synchronous local fallback active immediately
        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot?.hasHealthKitContribution == false)
        #expect(state.snapshot?.currentWeekVolumeKg == 2880.0)

        await loadTask.value

        // Late HK blend must be discarded by generation + epoch guard
        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot?.hasHealthKitContribution == false)
        #expect(state.snapshot?.currentWeekVolumeKg == 2880.0)
    }

    // MARK: - Window Switching, Week Selection & Formatting

    @Test("Window switching, week selection, exercise switching, and kg/lb formatting behave deterministically")
    func windowSelectionAndFormattingContracts() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let week1Workout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 8, hour: 9, calendar: calendar),
            exerciseID: "squat",
            displayName: "Back Squat",
            muscleGroup: MuscleGroup.legs.rawValue,
            weightKg: 120,
            reps: 5,
            setCount: 3
        )
        let week2Workout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            exerciseID: "bench",
            displayName: "Bench Press",
            muscleGroup: MuscleGroup.chest.rawValue,
            weightKg: 80,
            reps: 8,
            setCount: 4
        )

        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)
        await state.loadWithFetchers(
            localFetcher: { _, _ in [week1Workout, week2Workout] },
            healthFetcher: nil,
            window: .twelveWeeks,
            asOf: asOf,
            calendar: calendar
        )

        let snapshot = try #require(state.snapshot)
        #expect(snapshot.weeklyBuckets.count == 12)

        // Select previous week -> muscle balance updates to legs
        let previousWeek = snapshot.weeklyBuckets[snapshot.weeklyBuckets.count - 2]
        state.selectWeek(previousWeek.weekStartDate)
        #expect(state.selectedWeekBucket?.weekStartDate == previousWeek.weekStartDate)
        #expect(state.selectedWeekMuscleGroupBalance.map(\.muscleGroupRawValue) == [MuscleGroup.legs.rawValue])

        // Switch 1RM exercise
        state.selectExercise("squat")
        #expect(state.selectedExerciseProgression?.exerciseID == "squat")

        // Volume fixed to kg/t; 1RM respects kg/lb
        #expect(TrainingAnalyticsFormatter.volume(850) == "850 kg")
        #expect(TrainingAnalyticsFormatter.volume(1_500) == "1.5 t")
        #expect(TrainingAnalyticsFormatter.oneRepMax(100, unit: .kg) == "100.0 kg")
        #expect(TrainingAnalyticsFormatter.oneRepMax(100, unit: .lb) == "220.5 lb")
    }

    // MARK: - Review Finding Regression Tests

    @Test("Same-epoch authorization change notification does not permanently lock out HealthKit blend recovery")
    func sameEpochRevocationAllowsSubsequentReauthorizationRecovery() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let localWorkout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            weightKg: 80,
            reps: 8,
            setCount: 3
        )
        let hkRun = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: makeDate(year: 2026, month: 6, day: 17, hour: 7, calendar: calendar),
            endDate: makeDate(year: 2026, month: 6, day: 17, hour: 7, calendar: calendar).addingTimeInterval(2400),
            duration: 2400,
            averageHeartRate: nil,
            hasVerifiedHeartRateCoverage: false
        )

        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)
        let globalEpoch: UInt64 = 0

        // Receive `.healthKitAuthorizationChanged` with unchanged global epoch (0)
        state.handleHealthKitRevocation(newEpoch: globalEpoch)
        #expect(state.localRevocationEpoch == 1)
        #expect(state.globalRevocationEpoch == 0)

        // Re-authorized load with the same global epoch (0) must succeed and blend HealthKit!
        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: { _ in [hkRun] },
            coordinatorEpoch: { globalEpoch },
            isPurgeInFlight: { false },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(state.isHealthKitBlended == true)
        #expect(state.snapshot?.hasHealthKitContribution == true)
    }

    @Test("Silent revocation returning empty HealthKit workouts strips blended state, triggers comparable disappearance, and keeps local strength data")
    func silentRevocationEmptyWorkoutResultStripsBlendAndPreservesLocal() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let localWorkout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            weightKg: 90,
            reps: 5,
            setCount: 4
        )
        let hkRun = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: makeDate(year: 2026, month: 6, day: 17, hour: 7, calendar: calendar),
            endDate: makeDate(year: 2026, month: 6, day: 17, hour: 7, calendar: calendar).addingTimeInterval(2400),
            duration: 2400,
            averageHeartRate: nil,
            hasVerifiedHeartRateCoverage: false
        )

        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)
        var disappearanceTriggered = false

        // Initial load observes HealthKit workout and blends
        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: { _ in [hkRun] },
            coordinatorEpoch: { 0 },
            isPurgeInFlight: { false },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.isHealthKitBlended == true)
        #expect(state.snapshot?.hasHealthKitContribution == true)
        #expect(state.lastObservedHealthWorkoutDayStart != nil)

        // Silent revocation: prompt status would still be `.unnecessary`, but fresh HK query returns []
        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: { _ in [] },
            coordinatorEpoch: { 0 },
            isPurgeInFlight: { false },
            onComparableWorkoutDisappearance: { disappearanceTriggered = true },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        // Must immediately revert to local-only, report comparable disappearance, and retain local strength metrics
        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot?.hasHealthKitContribution == false)
        #expect(state.snapshot?.currentWeekVolumeKg == 1800.0)
        #expect(disappearanceTriggered == true)
        #expect(state.lastObservedHealthWorkoutDayStart == nil)

        // Also blocked whenever purge is in flight
        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: { _ in [hkRun] },
            coordinatorEpoch: { 0 },
            isPurgeInFlight: { true },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot?.hasHealthKitContribution == false)
    }

    @Test("Selecting an 8-week-old historical week in 12W window preserves exact weekly muscle group balance")
    func historicalWeekOlderThanFourWeeksRetainsMuscleGroupBalance() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        // 8 weeks before June 18, 2026 -> April 23, 2026
        let eightWeeksAgo = try #require(calendar.date(byAdding: .weekOfYear, value: -8, to: asOf))
        let historicalWorkout = makeStrengthInput(
            startDate: eightWeeksAgo,
            exerciseID: "barbell_row",
            displayName: "Barbell Row",
            muscleGroup: MuscleGroup.back.rawValue,
            weightKg: 70,
            reps: 10,
            setCount: 5
        )
        let currentWorkout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            exerciseID: "bench",
            displayName: "Bench Press",
            muscleGroup: MuscleGroup.chest.rawValue,
            weightKg: 80,
            reps: 8,
            setCount: 4
        )

        let state = TrainingAnalyticsState(selectedWindow: .twelveWeeks)
        await state.loadWithFetchers(
            localFetcher: { _, _ in [historicalWorkout, currentWorkout] },
            healthFetcher: nil,
            window: .twelveWeeks,
            asOf: asOf,
            calendar: calendar
        )

        let snapshot = try #require(state.snapshot)
        let historicalBucket = try #require(
            snapshot.weeklyBuckets.first(where: { $0.workingSetCount == 5 })
        )
        state.selectWeek(historicalBucket.weekStartDate)

        #expect(state.selectedWeekMuscleGroupBalance.count == 1)
        #expect(state.selectedWeekMuscleGroupBalance.first?.muscleGroupRawValue == MuscleGroup.back.rawValue)
        #expect(state.selectedWeekMuscleGroupBalance.first?.workingSetCount == 5)
    }

    @Test("Unilateral set with nil weightRight inherits primary left weight when reps > 0")
    func unilateralSetWithNilRightWeightInheritsPrimaryWeight() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let exercise = Exercise(
            nameEn: "Single-Arm Dumbbell Curl",
            nameZh: "Single-Arm Dumbbell Curl",
            muscleGroup: .arms,
            equipment: .dumbbell,
            presetId: "preset_db_curl"
        )
        context.insert(exercise)

        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let workout = Workout(
            type: .strength,
            startDate: start,
            endDate: start.addingTimeInterval(1800),
            source: .recorded
        )
        let we = WorkoutExercise(
            order: 0,
            exercise: exercise,
            sets: [
                ExerciseSet(
                    order: 0,
                    weight: 15,
                    reps: 10,
                    setType: .working,
                    isCompleted: true,
                    isUnilateral: true,
                    weightRight: nil
                ),
                ExerciseSet(
                    order: 1,
                    weight: 15,
                    reps: 10,
                    setType: .working,
                    isCompleted: true,
                    isUnilateral: true,
                    weightRight: 12.5
                )
            ]
        )
        workout.exercises = [we]
        context.insert(workout)
        try context.save()

        let converted = try #require(TrainingAnalyticsWorkoutReader.convert(workout: workout))
        let sets = converted.exercises[0].sets
        #expect(sets[0].secondaryWeightKg == 15)
        #expect(sets[0].secondaryReps == 10)
        #expect(sets[1].secondaryWeightKg == 12.5)
        #expect(sets[1].secondaryReps == 10)
    }

    @Test("TrainingVolumeChart.matchingBucket routes Saturday and Sunday taps to the containing week")
    func volumeChartTapMatchesContainingCalendarWeek() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 21, hour: 18, calendar: calendar)
        let snapshot = TrainingPerformanceAnalyticsCalculator().analyze(
            strengthWorkouts: [],
            healthWorkouts: [],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(snapshot.weeklyBuckets.count == 4)

        let secondWeek = snapshot.weeklyBuckets[1]
        // Saturday (day + 5) and Sunday (day + 6) of secondWeek must map to secondWeek, not thirdWeek!
        let saturday = try #require(calendar.date(byAdding: .day, value: 5, to: secondWeek.weekStartDate))
        let sundayLate = try #require(calendar.date(byAdding: .day, value: 6, to: secondWeek.weekStartDate))
            .addingTimeInterval(23 * 3600)

        let satMatch = TrainingVolumeChart.matchingBucket(
            for: saturday,
            in: snapshot.weeklyBuckets,
            calendar: calendar
        )
        let sunMatch = TrainingVolumeChart.matchingBucket(
            for: sundayLate,
            in: snapshot.weeklyBuckets,
            calendar: calendar
        )

        #expect(satMatch?.weekStartDate == secondWeek.weekStartDate)
        #expect(sunMatch?.weekStartDate == secondWeek.weekStartDate)
    }

    @Test("OverviewView.workoutRevisionToken changes when set weight/completion is edited with unchanged workout count")
    func overviewWorkoutRevisionTokenDetectsInPlaceEdits() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let exercise = Exercise(
            nameEn: "Bench Press",
            nameZh: "Bench Press",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "preset_bench"
        )
        context.insert(exercise)

        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let set = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working, isCompleted: true)
        let workout = Workout(
            type: .strength,
            startDate: start,
            endDate: start.addingTimeInterval(3600),
            source: .recorded
        )
        workout.exercises = [WorkoutExercise(order: 0, exercise: exercise, sets: [set])]
        context.insert(workout)
        try context.save()

        let tokenBefore = OverviewView.workoutRevisionToken(for: [workout])
        set.weight = 85
        let tokenAfterWeightEdit = OverviewView.workoutRevisionToken(for: [workout])
        #expect(tokenBefore != tokenAfterWeightEdit)

        set.setType = .warmup
        let tokenAfterSetTypeEdit = OverviewView.workoutRevisionToken(for: [workout])
        #expect(tokenAfterWeightEdit != tokenAfterSetTypeEdit)

        set.rpe = 8
        let tokenAfterRPEEdit = OverviewView.workoutRevisionToken(for: [workout])
        #expect(tokenAfterSetTypeEdit != tokenAfterRPEEdit)
    }

    @Test("Production load triggers HealthRevocationCoordinator global purge and notifies external handlers on comparable HealthKit workout disappearance")
    func productionLoadTriggersGlobalPurgeOnComparableWorkoutDisappearance() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)

        let exercise = Exercise(
            nameEn: "Bench Press",
            nameZh: "Bench Press",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "preset_bench_prod"
        )
        context.insert(exercise)
        let localStart = makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar)
        let localWorkout = Workout(
            type: .strength,
            startDate: localStart,
            endDate: localStart.addingTimeInterval(3600),
            source: .recorded
        )
        localWorkout.exercises = [
            WorkoutExercise(
                order: 0,
                exercise: exercise,
                sets: [
                    ExerciseSet(order: 0, weight: 80, reps: 10, setType: .working, isCompleted: true)
                ]
            )
        ]
        context.insert(localWorkout)
        try context.save()

        let hkRunStart = makeDate(year: 2026, month: 6, day: 17, hour: 7, calendar: calendar)
        let hkRun = HKWorkout(
            activityType: .running,
            start: hkRunStart,
            end: hkRunStart.addingTimeInterval(2400)
        )
        let mockStore = MockHealthStore()
        mockStore.queryResults[HKWorkoutType.workoutType()] = AnchoredQueryResult(
            samples: [hkRun],
            deletedObjectUUIDs: [],
            newAnchor: nil
        )
        let service = HealthKitService(
            healthStore: mockStore,
            deviceIdentifier: "test-training-comparable-\(UUID().uuidString)"
        )
        let suiteName = "TrainingComparablePurgeTests.\(UUID().uuidString)"
        let cache = HealthDataCache(
            dataProvider: service,
            workoutProvider: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "training-comparable"
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)

        var externalWillPurgeEpochs: [UInt64] = []
        var externalDidPurgeCount = 0
        let willToken = coordinator.registerWillPurgeHandler { epoch in
            externalWillPurgeEpochs.append(epoch)
            state.handleHealthKitRevocation(newEpoch: epoch)
        }
        let didToken = coordinator.registerHandler { _ in
            externalDidPurgeCount += 1
        }
        defer {
            coordinator.unregisterHandler(willToken)
            coordinator.unregisterHandler(didToken)
        }

        // 1. Initial production load observes HK workout and blends
        await state.load(
            container: container,
            service: service,
            cache: cache,
            coordinator: coordinator,
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.isHealthKitBlended == true)
        #expect(state.snapshot?.hasHealthKitContribution == true)
        #expect(state.lastObservedHealthWorkoutDayStart != nil)
        #expect(coordinator.revocationEpoch == 0)

        // 2. Silent revocation: HK workout query now returns empty on the comparable window
        mockStore.queryResults[HKWorkoutType.workoutType()] = AnchoredQueryResult(
            samples: [],
            deletedObjectUUIDs: [],
            newAnchor: nil
        )
        await state.load(
            container: container,
            service: service,
            cache: cache,
            coordinator: coordinator,
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        // Global revocation purge must have fired, notifying external handlers (e.g., macOS HolisticDashboard)
        // while TrainingAnalyticsState stays on intact local strength metrics.
        #expect(coordinator.revocationEpoch == 1)
        #expect(externalWillPurgeEpochs == [1])
        #expect(externalDidPurgeCount == 1)
        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot?.hasHealthKitContribution == false)
        #expect(state.snapshot?.currentWeekVolumeKg == 800.0)
    }

    @Test("HK-only snapshot masks revoked HealthKit data before await even when cached local workouts are empty and local fetch fails")
    @MainActor
    func hkOnlySnapshotMasksBeforeAwaitWhenLocalFetchFails() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let hkWorkout = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 7, calendar: calendar),
            endDate: makeDate(year: 2026, month: 6, day: 16, hour: 8, calendar: calendar),
            duration: 3600,
            averageHeartRate: 152,
            hasVerifiedHeartRateCoverage: true
        )
        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)

        await state.loadWithFetchers(
            localFetcher: { _, _ in [] },
            healthFetcher: { _ in [hkWorkout] },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.isHealthKitBlended == true)
        #expect(state.snapshot?.hasHealthKitContribution == true)

        await state.loadWithFetchers(
            localFetcher: { _, _ in
                throw NSError(domain: "TrainingHKRevokeLocalFail", code: 2)
            },
            healthFetcher: { _ in [] },
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(state.isHealthKitBlended == false)
        #expect(state.snapshot == nil)
        #expect(state.loadState == .error)
        #expect(state.failedWindow == .fourWeeks)
        #expect(state.isRefreshing == false)
    }

    @Test("SWR window switch keeps populated snapshot visible without flashing .loading and preserves data on fetch failure")
    @MainActor
    func swrWindowSwitchPreservesSnapshotWithoutLoadingFlashAndHandlesError() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let localWorkout = makeStrengthInput(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            weightKg: 100,
            reps: 10
        )
        let state = TrainingAnalyticsState(selectedWindow: .fourWeeks)

        await state.loadWithFetchers(
            localFetcher: { _, _ in [localWorkout] },
            healthFetcher: nil,
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.snapshot != nil)
        #expect(state.failedWindow == nil)

        actor FetchGate {
            private var entered = false
            private var enteredContinuation: CheckedContinuation<Void, Never>?
            private var released = false
            private var releaseContinuation: CheckedContinuation<Void, Never>?

            func markEnteredAndWaitForRelease() async {
                entered = true
                enteredContinuation?.resume()
                enteredContinuation = nil
                if released { return }
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }

            func waitUntilEntered() async {
                if entered { return }
                await withCheckedContinuation { continuation in
                    enteredContinuation = continuation
                }
            }

            func release() {
                released = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let gate = FetchGate()
        let reloadTask = Task {
            await state.loadWithFetchers(
                localFetcher: { _, _ in
                    await gate.markEnteredAndWaitForRelease()
                    throw NSError(domain: "TrainingSWRTest", code: 1)
                },
                healthFetcher: nil,
                window: .twelveWeeks,
                asOf: asOf,
                calendar: calendar
            )
        }
        await gate.waitUntilEntered()
        #expect(state.isRefreshing == true)
        #expect(state.loadState != .loading)
        #expect(state.snapshot != nil)

        await gate.release()
        await reloadTask.value
        #expect(state.snapshot != nil)
        #expect(state.failedWindow == .twelveWeeks)
        #expect(state.isRefreshing == false)
    }

    @Test("Deterministic 7-day cadence & volume axis labels respect injected now without wall-clock drift")
    func deterministicCadenceAndVolumeAxisLabels() {
        let calendar = makeCalendar()
        let day18 = makeDate(year: 2026, month: 6, day: 18, hour: 18, calendar: calendar)
        let day19 = makeDate(year: 2026, month: 6, day: 19, hour: 9, calendar: calendar)
        let day15 = makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar)

        let todayLabel = TrainingAnalyticsFormatter.cadenceDayLabel(
            for: day18,
            asOf: day18,
            now: day18,
            calendar: calendar
        )
        let postMidnightLabel = TrainingAnalyticsFormatter.cadenceDayLabel(
            for: day18,
            asOf: day18,
            now: day19,
            calendar: calendar
        )
        #expect(todayLabel != postMidnightLabel)
        #expect(!postMidnightLabel.isEmpty)

        let calculator = TrainingPerformanceAnalyticsCalculator()
        let snapshot = calculator.analyze(
            strengthWorkouts: [makeStrengthInput(startDate: day15, weightKg: 80, reps: 10)],
            healthWorkouts: [],
            window: .fourWeeks,
            asOf: day18,
            calendar: calendar
        )
        let sameDayAxis = TrainingAnalyticsFormatter.volumeAxisLabels(
            buckets: snapshot.weeklyBuckets,
            asOf: day18,
            now: day18,
            calendar: calendar
        )
        let nextDayAxis = TrainingAnalyticsFormatter.volumeAxisLabels(
            buckets: snapshot.weeklyBuckets,
            asOf: day18,
            now: day19,
            calendar: calendar
        )
        #expect(!sameDayAxis.start.isEmpty)
        #expect(sameDayAxis.end != nextDayAxis.end)
    }

    @Test("6M and 1Y windows use progressively tighter adaptive bar spacing without clutter")
    func adaptiveVolumeBarDensityForLongWindows() {
        let fourW = TrainingAnalyticsFormatter.adaptiveVolumeBarMetrics(bucketCount: 4)
        let twelveW = TrainingAnalyticsFormatter.adaptiveVolumeBarMetrics(bucketCount: 12)
        let sixM = TrainingAnalyticsFormatter.adaptiveVolumeBarMetrics(bucketCount: 26)
        let oneY = TrainingAnalyticsFormatter.adaptiveVolumeBarMetrics(bucketCount: 52)

        #expect(fourW.spacing > twelveW.spacing)
        #expect(twelveW.spacing > sixM.spacing)
        #expect(sixM.spacing > oneY.spacing)
        #expect(oneY.spacing > 0)
    }

    @Test("Shared TrainingAnalyticsState.workoutRevisionToken matches OverviewView and detects in-place mutations for macOS & iOS")
    func sharedWorkoutRevisionTokenDetectsMutations() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let exercise = Exercise(
            nameEn: "Barbell Bench Press",
            nameZh: "Barbell Bench Press",
            muscleGroup: .legs,
            equipment: .barbell,
            presetId: "preset_squat_mac"
        )
        context.insert(exercise)

        let start = Date(timeIntervalSince1970: 1_750_100_000)
        let set = ExerciseSet(order: 0, weight: 100, reps: 5, setType: .working, isCompleted: true)
        let workout = Workout(
            type: .strength,
            startDate: start,
            endDate: start.addingTimeInterval(2400),
            source: .recorded
        )
        workout.exercises = [WorkoutExercise(order: 0, exercise: exercise, sets: [set])]
        context.insert(workout)
        try context.save()

        let initial = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(initial == OverviewView.workoutRevisionToken(for: [workout]))

        set.reps = 6
        let afterRepsEdit = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(initial != afterRepsEdit)

        exercise.muscleGroup = .back
        let afterMuscleEdit = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(afterRepsEdit != afterMuscleEdit)

        let replacementExercise = Exercise(
            nameEn: "Incline Dumbbell Press",
            nameZh: "Incline Dumbbell Press",
            muscleGroup: .back,
            equipment: .barbell,
            presetId: "preset_front_squat_mac"
        )
        context.insert(replacementExercise)
        workout.exercises?.first?.exercise = replacementExercise
        let afterExerciseSwap = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(afterMuscleEdit != afterExerciseSwap)

        workout.healthKitUUID = UUID().uuidString
        let afterHealthKitUUIDEdit = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(afterExerciseSwap != afterHealthKitUUIDEdit)

        workout.source = .healthkit
        let afterSourceEdit = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(afterHealthKitUUIDEdit != afterSourceEdit)

        workout.type = .running
        let afterTypeEdit = TrainingAnalyticsState.workoutRevisionToken(for: [workout])
        #expect(afterSourceEdit != afterTypeEdit)
    }

    #if canImport(UIKit)
    @Test("TrainingRetryControl and 1RM exercise selector chips satisfy >= 44x44pt 5-point UIWindow.hitTest on iOS")
    @MainActor
    func retryControlAndOneRMChipsPassFivePointUIWindowHitTest() throws {
        var retryTrigger: UInt64 = 0
        let retryControl = TrainingRetryControl(
            title: "Retry",
            accessibilityIdentifier: "test_training_retry",
            style: .bordered,
            retryTrigger: Binding(
                get: { retryTrigger },
                set: { retryTrigger = $0 }
            )
        )
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)

        let retryHost = UIHostingController(rootView: retryControl)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = retryHost
        window.makeKeyAndVisible()
        retryHost.view.frame = window.bounds
        retryHost.view.setNeedsLayout()
        retryHost.view.layoutIfNeeded()

        func findControl(in view: UIView, identifier: String) -> UIView? {
            if view.accessibilityIdentifier == identifier { return view }
            for subview in view.subviews {
                if let found = findControl(in: subview, identifier: identifier) {
                    return found
                }
            }
            return nil
        }

        let retryButton = try #require(findControl(in: window, identifier: "test_training_retry"))
        let frameInWindow = retryButton.convert(retryButton.bounds, to: window)
        #expect(frameInWindow.width >= 44)
        #expect(frameInWindow.height >= 44)

        let inset: CGFloat = 4
        let retryFivePoints = [
            CGPoint(x: frameInWindow.midX, y: frameInWindow.midY),
            CGPoint(x: frameInWindow.minX + inset, y: frameInWindow.minY + inset),
            CGPoint(x: frameInWindow.maxX - inset, y: frameInWindow.minY + inset),
            CGPoint(x: frameInWindow.minX + inset, y: frameInWindow.maxY - inset),
            CGPoint(x: frameInWindow.maxX - inset, y: frameInWindow.maxY - inset)
        ]
        for point in retryFivePoints {
            let hit = window.hitTest(point, with: nil)
            #expect(hit != nil)
            #expect(hit === retryButton || hit?.isDescendant(of: retryButton) == true)
        }
        (retryButton as? UIButton)?.sendActions(for: .touchUpInside)
        #expect(retryTrigger == 1)

        let state = TrainingAnalyticsState.previewPopulated(window: .twelveWeeks)
        let progressions = try #require(state.snapshot?.exerciseOneRMProgressions)
        #expect(progressions.count >= 2)
        let targetProgression = progressions[1]
        var selectedIDs: [String] = []

        let oneRMHost = UIHostingController(
            rootView: TrainingOneRMChart(
                progressions: progressions,
                selectedExerciseID: state.selectedExerciseID,
                weightUnit: .kg,
                onSelectExercise: { exerciseID in
                    selectedIDs.append(exerciseID)
                    state.selectExercise(exerciseID)
                }
            )
            .padding()
            .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
        )
        window.rootViewController = oneRMHost
        oneRMHost.view.frame = window.bounds
        oneRMHost.view.setNeedsLayout()
        oneRMHost.view.layoutIfNeeded()

        let chipView = try #require(findControl(in: window, identifier: "training_onerm_chip_\(targetProgression.exerciseID)"))
        let chipButton = try #require(chipView as? UIButton)
        let chipFrame = chipButton.convert(chipButton.bounds, to: window)
        #expect(chipFrame.width >= 44)
        #expect(chipFrame.height >= 44)

        let chipFivePoints = [
            CGPoint(x: chipFrame.midX, y: chipFrame.midY),
            CGPoint(x: chipFrame.minX + inset, y: chipFrame.minY + inset),
            CGPoint(x: chipFrame.maxX - inset, y: chipFrame.minY + inset),
            CGPoint(x: chipFrame.minX + inset, y: chipFrame.maxY - inset),
            CGPoint(x: chipFrame.maxX - inset, y: chipFrame.maxY - inset)
        ]
        for point in chipFivePoints {
            let hit = window.hitTest(point, with: nil)
            #expect(hit != nil)
            #expect(hit === chipButton || hit?.isDescendant(of: chipButton) == true)
        }

        chipButton.sendActions(for: .touchUpInside)
        #expect(selectedIDs == [targetProgression.exerciseID])
        #expect(state.selectedExerciseID == targetProgression.exerciseID)
    }
    #endif
}
