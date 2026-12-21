import Foundation
import Testing
@testable import HealthKitService

@Suite("TrainingPerformanceAnalyticsCalculator")
struct TrainingPerformanceAnalyticsCalculatorTests {
    private let calculator = TrainingPerformanceAnalyticsCalculator()

    private func makeCalendar(identifier: String = "UTC", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 10,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func addDays(_ offset: Int, to date: Date, calendar: Calendar) throws -> Date {
        try #require(calendar.date(byAdding: .day, value: offset, to: date))
    }

    private func makeWorkout(
        id: UUID = UUID(),
        startDate: Date,
        durationMinutes: Double = 60,
        healthKitUUID: UUID? = nil,
        exercises: [StrengthExerciseAnalyticsInput]
    ) -> StrengthWorkoutAnalyticsInput {
        StrengthWorkoutAnalyticsInput(
            id: id,
            startDate: startDate,
            endDate: startDate.addingTimeInterval(durationMinutes * 60),
            healthKitUUID: healthKitUUID,
            exercises: exercises
        )
    }

    private func makeSimpleStrengthWorkout(
        startDate: Date,
        exerciseID: String = "bench",
        displayName: String = "Bench Press",
        muscleGroup: String = "chest",
        weightKg: Double = 80,
        reps: Int = 8,
        setCount: Int = 4,
        rpe: Double = 8.0,
        healthKitUUID: UUID? = nil
    ) -> StrengthWorkoutAnalyticsInput {
        let sets = (0..<setCount).map { _ in
            StrengthSetAnalyticsInput(
                setKind: .working,
                isCompleted: true,
                weightKg: weightKg,
                reps: reps,
                rpe: rpe
            )
        }
        return makeWorkout(
            startDate: startDate,
            durationMinutes: 60,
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

    // MARK: - Filtering & Set Rules

    @Test("Excludes warmup, incomplete sets, future endDate (including same-day future), and non-finite values")
    func filtersInvalidSetsAndFutureSessions() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 12, minute: 0, calendar: calendar)

        let validWorkout = makeWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, minute: 0, calendar: calendar),
            durationMinutes: 60,
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "squat",
                    displayName: "Back Squat",
                    muscleGroupRawValue: "legs",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .warmup, isCompleted: true, weightKg: 60, reps: 10),
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: false, weightKg: 100, reps: 5),
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 100, reps: 5, rpe: 8),
                        StrengthSetAnalyticsInput(setKind: .dropSet, isCompleted: true, weightKg: 80, reps: 8, rpe: 9),
                        StrengthSetAnalyticsInput(setKind: .pyramid, isCompleted: true, weightKg: .nan, reps: 6, rpe: .infinity),
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: .infinity, reps: 5)
                    ]
                )
            ]
        )

        // Same-day session whose endDate is after asOf must be excluded
        let sameDayFutureEndWorkout = makeWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 11, minute: 30, calendar: calendar),
            durationMinutes: 60,
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "bench",
                    displayName: "Bench Press",
                    muscleGroupRawValue: "chest",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 100, reps: 5)
                    ]
                )
            ]
        )

        // Future-day workout must be excluded
        let futureDayWorkout = makeSimpleStrengthWorkout(
            startDate: try addDays(2, to: asOf, calendar: calendar),
            weightKg: 120,
            reps: 5
        )

        // Invalid duration (endDate <= startDate) must be excluded
        let zeroDurationWorkout = StrengthWorkoutAnalyticsInput(
            id: UUID(),
            startDate: makeDate(year: 2026, month: 6, day: 14, hour: 10, calendar: calendar),
            endDate: makeDate(year: 2026, month: 6, day: 14, hour: 10, calendar: calendar),
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "row",
                    displayName: "Barbell Row",
                    muscleGroupRawValue: "back",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 70, reps: 8)
                    ]
                )
            ]
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: [validWorkout, sameDayFutureEndWorkout, futureDayWorkout, zeroDurationWorkout],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.totalWindowWorkouts == 1)
        // 4 completed non-warmup sets: 100x5, 80x8, NaN, Inf (only first two contribute finite volume)
        #expect(snapshot.totalWindowWorkingSets == 4)
        #expect(abs(snapshot.totalWindowVolumeKg - (500.0 + 640.0)) < 0.001)
        #expect(snapshot.exerciseOneRMProgressions.count == 1)
        #expect(snapshot.exerciseOneRMProgressions.first?.exerciseID == "squat")
    }

    @Test("Assisted sets count for working sets and muscle balance, but contribute 0 volume and no 1RM")
    func assistedSetsCountSetsOnlyNotVolumeOrOneRM() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)

        let workout = makeWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "assisted-pullup",
                    displayName: "Assisted Pull-Up",
                    muscleGroupRawValue: "back",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, isAssisted: true, weightKg: 25, reps: 8),
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, isAssisted: true, weightKg: 20, reps: 10)
                    ]
                )
            ]
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: [workout],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.totalWindowWorkingSets == 2)
        #expect(snapshot.totalWindowVolumeKg == 0)
        #expect(snapshot.exerciseOneRMProgressions.isEmpty)
        #expect(snapshot.muscleGroupBalance.count == 1)
        #expect(snapshot.muscleGroupBalance.first?.muscleGroupRawValue == "back")
        #expect(snapshot.muscleGroupBalance.first?.workingSetCount == 2)
        #expect(snapshot.muscleGroupBalance.first?.volumeKg == 0)
    }

    @Test("Unilateral sets sum both sides for volume, count as 1 working set, and take max single-side 1RM")
    func unilateralVolumeSetCountAndOneRM() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)

        let workout = makeWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "db-row",
                    displayName: "Single-Arm DB Row",
                    muscleGroupRawValue: "back",
                    sets: [
                        // Both sides logged: 20*10 + 24*8 = 392 kg, 1 working set, 1RM = max(Epley(20,10), Epley(24,8))
                        StrengthSetAnalyticsInput(
                            setKind: .working,
                            isCompleted: true,
                            isUnilateral: true,
                            weightKg: 20,
                            reps: 10,
                            secondaryWeightKg: 24,
                            secondaryReps: 8
                        ),
                        // Only one side logged: must NOT double blindly (18*10 = 180 kg)
                        StrengthSetAnalyticsInput(
                            setKind: .working,
                            isCompleted: true,
                            isUnilateral: true,
                            weightKg: 18,
                            reps: 10
                        )
                    ]
                )
            ]
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: [workout],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.totalWindowWorkingSets == 2)
        #expect(abs(snapshot.totalWindowVolumeKg - (392.0 + 180.0)) < 0.001)

        let progression = try #require(snapshot.exerciseOneRMProgressions.first)
        let expectedLeft = 20.0 * (1.0 + 10.0 / 30.0)
        let expectedRight = 24.0 * (1.0 + 8.0 / 30.0)
        #expect(abs(progression.latestEstimatedOneRMKg - max(expectedLeft, expectedRight)) < 0.001)
    }

    // MARK: - Epley 1RM Rules

    @Test("Epley 1RM enforces 1...12 reps, keeps 1-rep exact, takes daily max, and sorts by distinct session count")
    func epleyOneRMBoundsDailyMaxAndSorting() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 20, hour: 18, calendar: calendar)

        #expect(TrainingPerformanceAnalyticsCalculator.estimatedOneRepMax(weightKg: 100, reps: 1) == 100.0)
        #expect(TrainingPerformanceAnalyticsCalculator.estimatedOneRepMax(weightKg: 100, reps: 12) == 140.0)
        #expect(TrainingPerformanceAnalyticsCalculator.estimatedOneRepMax(weightKg: 100, reps: 13) == nil)
        #expect(TrainingPerformanceAnalyticsCalculator.estimatedOneRepMax(weightKg: 100, reps: 0) == nil)
        #expect(TrainingPerformanceAnalyticsCalculator.estimatedOneRepMax(weightKg: .nan, reps: 5) == nil)

        let day1 = makeDate(year: 2026, month: 6, day: 10, hour: 9, calendar: calendar)
        let day1Afternoon = makeDate(year: 2026, month: 6, day: 10, hour: 16, calendar: calendar)
        let day2 = makeDate(year: 2026, month: 6, day: 14, hour: 9, calendar: calendar)
        let day3 = makeDate(year: 2026, month: 6, day: 18, hour: 9, calendar: calendar)

        // Squat: 3 distinct sessions (two on day1 + one on day2), reps == 13 ignored
        let squatW1 = makeWorkout(
            startDate: day1,
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "squat",
                    displayName: "Squat",
                    muscleGroupRawValue: "legs",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 100, reps: 5),
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 150, reps: 13)
                    ]
                )
            ]
        )
        let squatW2 = makeWorkout(
            startDate: day1Afternoon,
            exercises: [
                StrengthExerciseAnalyticsInput(
                    exerciseID: "squat",
                    displayName: "Squat",
                    muscleGroupRawValue: "legs",
                    sets: [
                        StrengthSetAnalyticsInput(setKind: .working, isCompleted: true, weightKg: 120, reps: 5)
                    ]
                )
            ]
        )
        let squatW3 = makeSimpleStrengthWorkout(
            startDate: day2,
            exerciseID: "squat",
            displayName: "Squat",
            muscleGroup: "legs",
            weightKg: 130,
            reps: 1,
            setCount: 1
        )

        // Bench: 1 session on day3 (more recent, fewer sessions -> must rank below squat)
        let benchW1 = makeSimpleStrengthWorkout(
            startDate: day3,
            exerciseID: "bench",
            displayName: "Bench Press",
            muscleGroup: "chest",
            weightKg: 100,
            reps: 5,
            setCount: 1
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: [benchW1, squatW1, squatW2, squatW3],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.exerciseOneRMProgressions.map(\.exerciseID) == ["squat", "bench"])
        let squat = try #require(snapshot.exerciseOneRMProgressions.first)
        #expect(squat.qualifiedSessionCount == 3)
        // Two workouts on day1 collapsed to 1 daily max point, plus day2 = 2 points
        #expect(squat.points.count == 2)
        #expect(abs(squat.points[0].estimatedOneRMKg - 140.0) < 0.001)
        #expect(squat.points[0].workoutID == squatW2.id)
        #expect(abs(squat.points[1].estimatedOneRMKg - 130.0) < 0.001)
    }

    // MARK: - Window Slots & Daily Slots

    @Test("Produces exact 4W/12W/6M/1Y weekly slots (preserving empty weeks and partial current week) plus 7 daily slots")
    func producesExactWindowSlotsAndSevenDaySlots() {
        let calendar = makeCalendar()
        // Wednesday, 2026-06-17 -> partial week when firstWeekday = Monday (2)
        let asOf = makeDate(year: 2026, month: 6, day: 17, hour: 15, calendar: calendar)

        let workout = makeSimpleStrengthWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 16, hour: 9, calendar: calendar),
            weightKg: 100,
            reps: 10,
            setCount: 3
        )

        for window in TrainingAnalyticsWindow.allCases {
            let snapshot = calculator.analyze(
                strengthWorkouts: [workout],
                window: window,
                asOf: asOf,
                calendar: calendar
            )
            #expect(snapshot.weeklyBuckets.count == window.weekCount)
            #expect(snapshot.lastSevenDaysVolume.count == 7)
            #expect(snapshot.weeklyBuckets.last?.isCurrentPartialWeek == true)
            #expect(snapshot.weeklyBuckets.dropLast().allSatisfy { $0.volumeKg == 0 && !$0.isCurrentPartialWeek })
            #expect(snapshot.weeklyBuckets.last?.volumeKg == 3000.0)
        }
    }

    // MARK: - Warmup, Deduplication & HR Coverage Separation

    @Test("126-day warmup builds CTL before window start, preserves local strength workout with healthKitUUID, and separates HR-verified TRIMP from durationEstimate")
    func warmupDeduplicationAndHeartRateCoverage() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)

        let mirroredHKID = UUID()
        var strengthWorkouts: [StrengthWorkoutAnalyticsInput] = []
        // Seed 90 days of strength training prior to 4W window so 126-day warmup pre-populates CTL
        for dayOffset in stride(from: -110, through: -2, by: 3) {
            let start = try addDays(dayOffset, to: makeDate(year: 2026, month: 6, day: 15, hour: 8, calendar: calendar), calendar: calendar)
            let hkID: UUID? = (dayOffset == -2) ? mirroredHKID : nil
            strengthWorkouts.append(
                makeSimpleStrengthWorkout(startDate: start, weightKg: 80, reps: 8, setCount: 5, rpe: 8, healthKitUUID: hkID)
            )
        }

        let mirroredStart = try addDays(-2, to: makeDate(year: 2026, month: 6, day: 15, hour: 8, calendar: calendar), calendar: calendar)
        let mirroredHKWorkout = HealthKitWorkoutLoadInput(
            id: mirroredHKID,
            activityType: .traditionalStrengthTraining,
            startDate: mirroredStart,
            endDate: mirroredStart.addingTimeInterval(3600),
            duration: 3600,
            averageHeartRate: 130,
            hasVerifiedHeartRateCoverage: true
        )

        let verifiedRunStart = try addDays(-1, to: makeDate(year: 2026, month: 6, day: 15, hour: 7, calendar: calendar), calendar: calendar)
        let verifiedHRRun = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: verifiedRunStart,
            endDate: verifiedRunStart.addingTimeInterval(2400),
            duration: 2400,
            averageHeartRate: 155,
            hasVerifiedHeartRateCoverage: true
        )

        let unverifiedRideStart = makeDate(year: 2026, month: 6, day: 15, hour: 7, calendar: calendar)
        let unverifiedHRRide = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .cycling,
            startDate: unverifiedRideStart,
            endDate: unverifiedRideStart.addingTimeInterval(1800),
            duration: 1800,
            averageHeartRate: 145,
            hasVerifiedHeartRateCoverage: false
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: strengthWorkouts,
            healthWorkouts: [mirroredHKWorkout, verifiedHRRun, unverifiedHRRide],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        // Local strength workout carrying healthKitUUID must NOT be dropped
        let mirroredDay = calendar.startOfDay(for: mirroredStart)
        let mirroredDaySlot = try #require(snapshot.lastSevenDaysVolume.first { $0.dayDate == mirroredDay })
        #expect(mirroredDaySlot.workoutCount == 1)
        #expect(mirroredDaySlot.volumeKg == 3200.0)

        // Mirrored HK workout was deduplicated
        #expect(snapshot.loadSummary.deduplicatedHealthWorkoutCount == 1)
        #expect(snapshot.hasHealthKitContribution == true)

        // Verified HR run contributes to Banister TRIMP; unverified HR ride goes to durationEstimate (NOT TRIMP)
        let expectedTRIMP = TrainingLoadCalculator().trimp(
            duration: 2400,
            averageHeartRate: 155,
            restingHeartRate: 60,
            maximumHeartRate: 190
        )
        #expect(abs(snapshot.loadSummary.totalBanisterTRIMP - expectedTRIMP) < 0.001)
        #expect(abs(snapshot.loadSummary.totalDurationEstimateLoad - (30.0 * 0.75)) < 0.001)
        #expect(snapshot.loadSummary.totalStrengthSessionRPE > 0)

        // Warmup pre-populated CTL before the first week of the 4W window
        let firstWindowPoint = try #require(snapshot.loadSummary.dailyTrajectory.first)
        #expect(firstWindowPoint.chronicTrainingLoad > 1.0)
    }

    // MARK: - ACWR 42-Day Gate & Inclusive Thresholds

    @Test("ACWR is nil on day 41 from first positive load and non-nil on day 42 when CTL > 0.001")
    func acwrRequiresFortyTwoCalendarDays() throws {
        let calendar = makeCalendar()
        let firstDay = makeDate(year: 2026, month: 5, day: 1, hour: 9, calendar: calendar)

        // Seed regular sessions starting on firstDay
        var workouts: [StrengthWorkoutAnalyticsInput] = []
        for dayOffset in stride(from: 0, through: 45, by: 2) {
            let start = try addDays(dayOffset, to: firstDay, calendar: calendar)
            workouts.append(makeSimpleStrengthWorkout(startDate: start, weightKg: 80, reps: 8, setCount: 4, rpe: 8))
        }

        // Day 41 inclusive (firstDay + 40 days): elapsed == 41 -> ACWR must be nil
        let day41AsOf = try addDays(40, to: makeDate(year: 2026, month: 5, day: 1, hour: 18, calendar: calendar), calendar: calendar)
        let snapshotDay41 = calculator.analyze(
            strengthWorkouts: workouts,
            window: .twelveWeeks,
            asOf: day41AsOf,
            calendar: calendar
        )
        #expect(snapshotDay41.loadSummary.baselineDaysElapsed == 41)
        #expect(snapshotDay41.loadSummary.acuteChronicWorkloadRatio == nil)
        #expect(snapshotDay41.loadSummary.acwrStatus == .baselineBuilding)

        // Day 42 inclusive (firstDay + 41 days): elapsed == 42 and CTL > 0.001 -> ACWR must be non-nil
        let day42AsOf = try addDays(41, to: makeDate(year: 2026, month: 5, day: 1, hour: 18, calendar: calendar), calendar: calendar)
        let snapshotDay42 = calculator.analyze(
            strengthWorkouts: workouts,
            window: .twelveWeeks,
            asOf: day42AsOf,
            calendar: calendar
        )
        #expect(snapshotDay42.loadSummary.baselineDaysElapsed == 42)
        #expect(snapshotDay42.loadSummary.chronicTrainingLoad > TrainingPerformanceAnalyticsCalculator.minimumCTLForACWR)
        #expect(snapshotDay42.loadSummary.acuteChronicWorkloadRatio != nil)
        #expect(snapshotDay42.loadSummary.acwrStatus != .baselineBuilding)
    }

    @Test("ACWR sweet spot thresholds are inclusive at 0.8 and 1.3")
    func acwrSweetSpotInclusiveThresholds() {
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(nil) == .baselineBuilding)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(.nan) == .baselineBuilding)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(0.7999) == .underloaded)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(0.8) == .sweetSpot)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(1.05) == .sweetSpot)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(1.3) == .sweetSpot)
        #expect(TrainingPerformanceAnalyticsCalculator.classifyACWR(1.3001) == .highLoad)
    }

    // MARK: - Local-Only Mode

    @Test("Local-only mode runs cleanly with empty healthWorkouts and sets hasHealthKitContribution to false")
    func localOnlyModeRunsCleanly() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)

        let workouts = [
            makeSimpleStrengthWorkout(
                startDate: try addDays(-7, to: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar), calendar: calendar),
                weightKg: 90,
                reps: 6,
                setCount: 4
            ),
            makeSimpleStrengthWorkout(
                startDate: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
                weightKg: 95,
                reps: 6,
                setCount: 4
            )
        ]

        let snapshot = calculator.analyze(
            strengthWorkouts: workouts,
            healthWorkouts: [],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.hasHealthKitContribution == false)
        #expect(snapshot.loadSummary.totalBanisterTRIMP == 0)
        #expect(snapshot.loadSummary.totalDurationEstimateLoad == 0)
        #expect(snapshot.loadSummary.hasDurationEstimatedHealthKitLoad == false)
        #expect(snapshot.loadSummary.totalStrengthSessionRPE > 0)
        #expect(snapshot.totalWindowWorkouts == 2)
        #expect(snapshot.totalWindowWorkingSets == 8)
        #expect(snapshot.currentWeekVolumeKg == 95.0 * 6.0 * 4.0)
        #expect(snapshot.previousWeekVolumeKg == 90.0 * 6.0 * 4.0)
    }

    @Test("Duration-estimated HealthKit workout occurring only in the 126-day EWMA warmup still sets hasDurationEstimatedHealthKitLoad")
    func warmupOnlyDurationEstimateSetsDisclosureFlag() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)
        // 4W window covers ~28 days; place a duration-estimated HK workout 60 days prior (inside 126d warmup, outside 4W display window).
        let warmupWorkoutStart = try addDays(-60, to: makeDate(year: 2026, month: 6, day: 15, hour: 8, calendar: calendar), calendar: calendar)
        let warmupRun = HealthKitWorkoutLoadInput(
            id: UUID(),
            activityType: .running,
            startDate: warmupWorkoutStart,
            endDate: warmupWorkoutStart.addingTimeInterval(3600),
            duration: 3600,
            averageHeartRate: nil,
            hasVerifiedHeartRateCoverage: false
        )
        let recentStrength = makeSimpleStrengthWorkout(
            startDate: makeDate(year: 2026, month: 6, day: 14, hour: 9, calendar: calendar),
            weightKg: 80,
            reps: 8,
            setCount: 3
        )

        let snapshot = calculator.analyze(
            strengthWorkouts: [recentStrength],
            healthWorkouts: [warmupRun],
            window: .fourWeeks,
            asOf: asOf,
            calendar: calendar
        )

        #expect(snapshot.hasHealthKitContribution == true)
        #expect(snapshot.loadSummary.totalDurationEstimateLoad == 0)
        #expect(snapshot.loadSummary.hasDurationEstimatedHealthKitLoad == true)
    }
}
