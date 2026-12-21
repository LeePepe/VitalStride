import Foundation
import HealthKitService
import SwiftData
import Testing
import VitalModels
@testable import VitalStride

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
            nameZh: "卧推",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "preset_bench"
        )
        let assistedPullup = Exercise(
            nameEn: "Assisted Pull-Up",
            nameZh: "辅助引体向上",
            muscleGroup: .back,
            equipment: .assisted,
            presetId: "preset_assisted_pullup"
        )
        let dbRow = Exercise(
            nameEn: "Single-Arm Row",
            nameZh: "单臂划船",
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
            accessVerifier: { false },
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
            accessVerifier: { true },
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
                accessVerifier: { true },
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
            accessVerifier: { false },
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
}
