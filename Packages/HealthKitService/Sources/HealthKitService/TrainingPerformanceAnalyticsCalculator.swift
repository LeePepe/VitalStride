import Foundation
import VitalModels

// MARK: - Input Models

public enum StrengthSetKind: String, Sendable, Equatable, CaseIterable {
    case warmup
    case working
    case dropSet
    case pyramid
}

public struct StrengthSetAnalyticsInput: Sendable, Equatable {
    public let setKind: StrengthSetKind
    public let isCompleted: Bool
    public let isAssisted: Bool
    public let isUnilateral: Bool
    public let weightKg: Double?
    public let reps: Int?
    public let secondaryWeightKg: Double?
    public let secondaryReps: Int?
    public let rpe: Double?

    public init(
        setKind: StrengthSetKind,
        isCompleted: Bool,
        isAssisted: Bool = false,
        isUnilateral: Bool = false,
        weightKg: Double?,
        reps: Int?,
        secondaryWeightKg: Double? = nil,
        secondaryReps: Int? = nil,
        rpe: Double? = nil
    ) {
        self.setKind = setKind
        self.isCompleted = isCompleted
        self.isAssisted = isAssisted
        self.isUnilateral = isUnilateral
        self.weightKg = weightKg
        self.reps = reps
        self.secondaryWeightKg = secondaryWeightKg
        self.secondaryReps = secondaryReps
        self.rpe = rpe
    }
}

public struct StrengthExerciseAnalyticsInput: Sendable, Equatable {
    public let exerciseID: String
    public let displayName: String
    public let muscleGroupRawValue: String
    public let sets: [StrengthSetAnalyticsInput]

    public init(
        exerciseID: String,
        displayName: String,
        muscleGroupRawValue: String,
        sets: [StrengthSetAnalyticsInput]
    ) {
        self.exerciseID = exerciseID
        self.displayName = displayName
        self.muscleGroupRawValue = muscleGroupRawValue
        self.sets = sets
    }
}

public struct StrengthWorkoutAnalyticsInput: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let startDate: Date
    public let endDate: Date
    public let healthKitUUID: UUID?
    public let exercises: [StrengthExerciseAnalyticsInput]

    public init(
        id: UUID,
        startDate: Date,
        endDate: Date,
        healthKitUUID: UUID? = nil,
        exercises: [StrengthExerciseAnalyticsInput]
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.healthKitUUID = healthKitUUID
        self.exercises = exercises
    }
}

public struct HealthKitWorkoutLoadInput: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let activityType: WorkoutActivityType
    public let startDate: Date
    public let endDate: Date
    public let duration: TimeInterval
    public let averageHeartRate: Double?
    public let hasVerifiedHeartRateCoverage: Bool

    public init(
        id: UUID,
        activityType: WorkoutActivityType,
        startDate: Date,
        endDate: Date,
        duration: TimeInterval,
        averageHeartRate: Double? = nil,
        hasVerifiedHeartRateCoverage: Bool = false
    ) {
        self.id = id
        self.activityType = activityType
        self.startDate = startDate
        self.endDate = endDate
        self.duration = duration
        self.averageHeartRate = averageHeartRate
        self.hasVerifiedHeartRateCoverage = hasVerifiedHeartRateCoverage
    }

    public init(
        record: HealthWorkoutRecord,
        hasVerifiedHeartRateCoverage: Bool = false
    ) {
        let resolvedAverageHR: Double? = if let avgHR = record.averageHeartRate, avgHR > 0 {
            Double(avgHR)
        } else {
            nil
        }
        self.init(
            id: record.id,
            activityType: record.activityType,
            startDate: record.startDate,
            endDate: record.endDate,
            duration: record.duration,
            averageHeartRate: resolvedAverageHR,
            hasVerifiedHeartRateCoverage: hasVerifiedHeartRateCoverage && resolvedAverageHR != nil
        )
    }
}

// MARK: - Output Models

public enum TrainingAnalyticsWindow: Int, Sendable, Equatable, CaseIterable, Identifiable {
    case fourWeeks = 4
    case twelveWeeks = 12
    case sixMonths = 26
    case oneYear = 52

    public var id: Int { rawValue }
    public var weekCount: Int { rawValue }
}

public enum TrainingLoadSourceKind: String, Sendable, Equatable, CaseIterable {
    case banisterTRIMP
    case strengthSessionRPE
    case durationEstimate
}

public enum ACWRStatus: String, Sendable, Equatable, CaseIterable {
    case baselineBuilding
    case underloaded
    case sweetSpot
    case highLoad
}

public struct DailyVolumeSlot: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let volumeKg: Double
    public let workingSetCount: Int
    public let workoutCount: Int

    public init(
        dayDate: Date,
        volumeKg: Double,
        workingSetCount: Int,
        workoutCount: Int
    ) {
        self.dayDate = dayDate
        self.volumeKg = volumeKg
        self.workingSetCount = workingSetCount
        self.workoutCount = workoutCount
    }
}

public struct TrainingWeekBucket: Identifiable, Sendable, Equatable {
    public var id: Date { weekStartDate }
    public let weekStartDate: Date
    public let weekEndDate: Date
    public let isCurrentPartialWeek: Bool
    public let volumeKg: Double
    public let workoutCount: Int
    public let workingSetCount: Int
    public let activeDaysCount: Int
    public let totalDurationSeconds: TimeInterval
    public let totalLoad: Double
    public let banisterTRIMPLoad: Double
    public let strengthSessionRPELoad: Double
    public let durationEstimateLoad: Double
    public let endOfWeekATL: Double
    public let endOfWeekCTL: Double
    public let endOfWeekTSB: Double
    public let endOfWeekACWR: Double?
    public let muscleGroupBalance: [MuscleGroupBalanceItem]

    public init(
        weekStartDate: Date,
        weekEndDate: Date,
        isCurrentPartialWeek: Bool,
        volumeKg: Double,
        workoutCount: Int,
        workingSetCount: Int,
        activeDaysCount: Int,
        totalDurationSeconds: TimeInterval,
        totalLoad: Double,
        banisterTRIMPLoad: Double,
        strengthSessionRPELoad: Double,
        durationEstimateLoad: Double,
        endOfWeekATL: Double,
        endOfWeekCTL: Double,
        endOfWeekTSB: Double,
        endOfWeekACWR: Double?,
        muscleGroupBalance: [MuscleGroupBalanceItem] = []
    ) {
        self.weekStartDate = weekStartDate
        self.weekEndDate = weekEndDate
        self.isCurrentPartialWeek = isCurrentPartialWeek
        self.volumeKg = volumeKg
        self.workoutCount = workoutCount
        self.workingSetCount = workingSetCount
        self.activeDaysCount = activeDaysCount
        self.totalDurationSeconds = totalDurationSeconds
        self.totalLoad = totalLoad
        self.banisterTRIMPLoad = banisterTRIMPLoad
        self.strengthSessionRPELoad = strengthSessionRPELoad
        self.durationEstimateLoad = durationEstimateLoad
        self.endOfWeekATL = endOfWeekATL
        self.endOfWeekCTL = endOfWeekCTL
        self.endOfWeekTSB = endOfWeekTSB
        self.endOfWeekACWR = endOfWeekACWR
        self.muscleGroupBalance = muscleGroupBalance
    }
}

public struct MuscleGroupBalanceItem: Identifiable, Sendable, Equatable {
    public var id: String { muscleGroupRawValue }
    public let muscleGroupRawValue: String
    public let workingSetCount: Int
    public let volumeKg: Double
    public let setShare: Double
    public let volumeShare: Double

    public init(
        muscleGroupRawValue: String,
        workingSetCount: Int,
        volumeKg: Double,
        setShare: Double,
        volumeShare: Double
    ) {
        self.muscleGroupRawValue = muscleGroupRawValue
        self.workingSetCount = workingSetCount
        self.volumeKg = volumeKg
        self.setShare = setShare
        self.volumeShare = volumeShare
    }
}

public struct ExerciseOneRMPoint: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let estimatedOneRMKg: Double
    public let workoutID: UUID

    public init(
        dayDate: Date,
        estimatedOneRMKg: Double,
        workoutID: UUID
    ) {
        self.dayDate = dayDate
        self.estimatedOneRMKg = estimatedOneRMKg
        self.workoutID = workoutID
    }
}

public struct ExerciseOneRMProgression: Identifiable, Sendable, Equatable {
    public var id: String { exerciseID }
    public let exerciseID: String
    public let displayName: String
    public let muscleGroupRawValue: String
    public let qualifiedSessionCount: Int
    public let latestEstimatedOneRMKg: Double
    public let peakEstimatedOneRMKg: Double
    public let deltaFromFirstKg: Double
    public let points: [ExerciseOneRMPoint]

    public init(
        exerciseID: String,
        displayName: String,
        muscleGroupRawValue: String,
        qualifiedSessionCount: Int,
        latestEstimatedOneRMKg: Double,
        peakEstimatedOneRMKg: Double,
        deltaFromFirstKg: Double,
        points: [ExerciseOneRMPoint]
    ) {
        self.exerciseID = exerciseID
        self.displayName = displayName
        self.muscleGroupRawValue = muscleGroupRawValue
        self.qualifiedSessionCount = qualifiedSessionCount
        self.latestEstimatedOneRMKg = latestEstimatedOneRMKg
        self.peakEstimatedOneRMKg = peakEstimatedOneRMKg
        self.deltaFromFirstKg = deltaFromFirstKg
        self.points = points
    }
}

public struct TrainingLoadDailyAnalyticsPoint: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let dailyLoad: Double
    public let banisterTRIMPLoad: Double
    public let strengthSessionRPELoad: Double
    public let durationEstimateLoad: Double
    public let acuteTrainingLoad: Double
    public let chronicTrainingLoad: Double
    public let trainingStressBalance: Double
    public let acuteChronicWorkloadRatio: Double?

    public init(
        dayDate: Date,
        dailyLoad: Double,
        banisterTRIMPLoad: Double,
        strengthSessionRPELoad: Double,
        durationEstimateLoad: Double,
        acuteTrainingLoad: Double,
        chronicTrainingLoad: Double,
        trainingStressBalance: Double,
        acuteChronicWorkloadRatio: Double?
    ) {
        self.dayDate = dayDate
        self.dailyLoad = dailyLoad
        self.banisterTRIMPLoad = banisterTRIMPLoad
        self.strengthSessionRPELoad = strengthSessionRPELoad
        self.durationEstimateLoad = durationEstimateLoad
        self.acuteTrainingLoad = acuteTrainingLoad
        self.chronicTrainingLoad = chronicTrainingLoad
        self.trainingStressBalance = trainingStressBalance
        self.acuteChronicWorkloadRatio = acuteChronicWorkloadRatio
    }
}

public struct TrainingLoadAnalyticsSummary: Sendable, Equatable {
    public let acuteTrainingLoad: Double
    public let chronicTrainingLoad: Double
    public let trainingStressBalance: Double
    public let acuteChronicWorkloadRatio: Double?
    public let acwrStatus: ACWRStatus
    public let baselineDaysElapsed: Int
    public let minimumACWRBaselineDays: Int
    public let atlDelta7d: Double
    public let ctlDelta7d: Double
    public let tsbDelta7d: Double
    public let totalBanisterTRIMP: Double
    public let totalStrengthSessionRPE: Double
    public let totalDurationEstimateLoad: Double
    public let hasDurationEstimatedHealthKitLoad: Bool
    public let deduplicatedHealthWorkoutCount: Int
    public let dailyTrajectory: [TrainingLoadDailyAnalyticsPoint]

    public init(
        acuteTrainingLoad: Double,
        chronicTrainingLoad: Double,
        trainingStressBalance: Double,
        acuteChronicWorkloadRatio: Double?,
        acwrStatus: ACWRStatus,
        baselineDaysElapsed: Int,
        minimumACWRBaselineDays: Int = TrainingPerformanceAnalyticsCalculator.minimumACWRBaselineDays,
        atlDelta7d: Double,
        ctlDelta7d: Double,
        tsbDelta7d: Double,
        totalBanisterTRIMP: Double,
        totalStrengthSessionRPE: Double,
        totalDurationEstimateLoad: Double,
        hasDurationEstimatedHealthKitLoad: Bool = false,
        deduplicatedHealthWorkoutCount: Int,
        dailyTrajectory: [TrainingLoadDailyAnalyticsPoint]
    ) {
        self.acuteTrainingLoad = acuteTrainingLoad
        self.chronicTrainingLoad = chronicTrainingLoad
        self.trainingStressBalance = trainingStressBalance
        self.acuteChronicWorkloadRatio = acuteChronicWorkloadRatio
        self.acwrStatus = acwrStatus
        self.baselineDaysElapsed = baselineDaysElapsed
        self.minimumACWRBaselineDays = minimumACWRBaselineDays
        self.atlDelta7d = atlDelta7d
        self.ctlDelta7d = ctlDelta7d
        self.tsbDelta7d = tsbDelta7d
        self.totalBanisterTRIMP = totalBanisterTRIMP
        self.totalStrengthSessionRPE = totalStrengthSessionRPE
        self.totalDurationEstimateLoad = totalDurationEstimateLoad
        self.hasDurationEstimatedHealthKitLoad = hasDurationEstimatedHealthKitLoad
        self.deduplicatedHealthWorkoutCount = deduplicatedHealthWorkoutCount
        self.dailyTrajectory = dailyTrajectory
    }
}

public struct TrainingPerformanceAnalyticsSnapshot: Sendable, Equatable {
    public let window: TrainingAnalyticsWindow
    public let asOf: Date
    public let windowStartDate: Date
    public let windowEndDate: Date
    public let warmupStartDate: Date
    public let hasHealthKitContribution: Bool
    public let weeklyBuckets: [TrainingWeekBucket]
    public let lastSevenDaysVolume: [DailyVolumeSlot]
    public let currentWeekVolumeKg: Double
    public let previousWeekVolumeKg: Double
    public let totalWindowVolumeKg: Double
    public let totalWindowWorkouts: Int
    public let totalWindowWorkingSets: Int
    public let muscleGroupBalance: [MuscleGroupBalanceItem]
    public let exerciseOneRMProgressions: [ExerciseOneRMProgression]
    public let loadSummary: TrainingLoadAnalyticsSummary

    public init(
        window: TrainingAnalyticsWindow,
        asOf: Date,
        windowStartDate: Date,
        windowEndDate: Date,
        warmupStartDate: Date,
        hasHealthKitContribution: Bool,
        weeklyBuckets: [TrainingWeekBucket],
        lastSevenDaysVolume: [DailyVolumeSlot],
        currentWeekVolumeKg: Double,
        previousWeekVolumeKg: Double,
        totalWindowVolumeKg: Double,
        totalWindowWorkouts: Int,
        totalWindowWorkingSets: Int,
        muscleGroupBalance: [MuscleGroupBalanceItem],
        exerciseOneRMProgressions: [ExerciseOneRMProgression],
        loadSummary: TrainingLoadAnalyticsSummary
    ) {
        self.window = window
        self.asOf = asOf
        self.windowStartDate = windowStartDate
        self.windowEndDate = windowEndDate
        self.warmupStartDate = warmupStartDate
        self.hasHealthKitContribution = hasHealthKitContribution
        self.weeklyBuckets = weeklyBuckets
        self.lastSevenDaysVolume = lastSevenDaysVolume
        self.currentWeekVolumeKg = currentWeekVolumeKg
        self.previousWeekVolumeKg = previousWeekVolumeKg
        self.totalWindowVolumeKg = totalWindowVolumeKg
        self.totalWindowWorkouts = totalWindowWorkouts
        self.totalWindowWorkingSets = totalWindowWorkingSets
        self.muscleGroupBalance = muscleGroupBalance
        self.exerciseOneRMProgressions = exerciseOneRMProgressions
        self.loadSummary = loadSummary
    }
}

// MARK: - Calculator

public struct TrainingPerformanceAnalyticsCalculator: Sendable {
    public static let warmupDays: Int = 126
    public static let minimumACWRBaselineDays: Int = 42
    public static let minimumCTLForACWR: Double = 0.001
    public static let acwrSweetSpotLowerBound: Double = 0.8
    public static let acwrSweetSpotUpperBound: Double = 1.3
    public static let oneRMMinimumReps: Int = 1
    public static let oneRMMaximumReps: Int = 12
    public static let defaultEstimatedRestingHeartRate: Double = 60
    public static let defaultEstimatedMaximumHeartRate: Double = 190
    public static let durationEstimateLoadPerMinute: Double = 0.75
    public static let overviewDailySlotCount: Int = 7

    private let loadCalculator: TrainingLoadCalculator

    public init(loadCalculator: TrainingLoadCalculator = TrainingLoadCalculator()) {
        self.loadCalculator = loadCalculator
    }

    // MARK: - Public API

    public func analyze(
        strengthWorkouts: [StrengthWorkoutAnalyticsInput],
        healthWorkouts: [HealthKitWorkoutLoadInput] = [],
        window: TrainingAnalyticsWindow = .twelveWeeks,
        asOf: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> TrainingPerformanceAnalyticsSnapshot {
        let todayStart = calendar.startOfDay(for: asOf)
        let weekSlotStarts = makeWeekStarts(weekCount: window.weekCount, asOf: asOf, calendar: calendar)
        let windowStartDate = weekSlotStarts.first ?? todayStart
        let warmupStartDate = calendar.date(byAdding: .day, value: -Self.warmupDays, to: windowStartDate) ?? windowStartDate
        let sevenDayStarts = makeRecentDayStarts(dayCount: Self.overviewDailySlotCount, todayStart: todayStart, calendar: calendar)

        let validStrengthWorkouts = strengthWorkouts.filter { workout in
            isValidCompletedSession(startDate: workout.startDate, endDate: workout.endDate, asOf: asOf)
        }
        let validHealthWorkouts = healthWorkouts.filter { workout in
            isValidCompletedSession(startDate: workout.startDate, endDate: workout.endDate, asOf: asOf)
        }

        let deduplicatedHealth = deduplicateHealthWorkouts(
            validHealthWorkouts,
            against: validStrengthWorkouts
        )

        let strengthMetricsByID = evaluateStrengthWorkouts(validStrengthWorkouts)
        let loadEvents = buildLoadEvents(
            strengthWorkouts: validStrengthWorkouts,
            strengthMetricsByID: strengthMetricsByID,
            healthWorkouts: deduplicatedHealth.kept
        )

        let hasHealthKitContribution = loadEvents.contains { event in
            event.fromHealthKit && event.load > 0
        }

        let loadComputation = computeLoadSummary(
            events: loadEvents,
            windowStartDate: windowStartDate,
            warmupStartDate: warmupStartDate,
            todayStart: todayStart,
            deduplicatedHealthWorkoutCount: deduplicatedHealth.deduplicatedCount,
            calendar: calendar
        )

        let windowStrengthWorkouts = validStrengthWorkouts.filter { workout in
            let sessionDay = calendar.startOfDay(for: workout.startDate)
            return sessionDay >= windowStartDate && sessionDay <= todayStart
        }

        let weeklyBuckets = buildWeeklyBuckets(
            weekSlotStarts: weekSlotStarts,
            todayStart: todayStart,
            windowStrengthWorkouts: windowStrengthWorkouts,
            strengthMetricsByID: strengthMetricsByID,
            loadEvents: loadEvents,
            dailyPointByDay: loadComputation.dailyPointByDay,
            calendar: calendar
        )

        let lastSevenDaysVolume = buildDailyVolumeSlots(
            dayStarts: sevenDayStarts,
            strengthWorkouts: validStrengthWorkouts,
            strengthMetricsByID: strengthMetricsByID,
            calendar: calendar
        )

        let muscleGroupBalance = buildMuscleGroupBalance(
            strengthWorkouts: windowStrengthWorkouts
        )

        let exerciseOneRMProgressions = buildExerciseOneRMProgressions(
            strengthWorkouts: windowStrengthWorkouts,
            calendar: calendar
        )

        let currentWeekVolumeKg = weeklyBuckets.last?.volumeKg ?? 0
        let previousWeekVolumeKg = weeklyBuckets.count >= 2 ? weeklyBuckets[weeklyBuckets.count - 2].volumeKg : 0
        let totalWindowVolumeKg = weeklyBuckets.reduce(0) { $0 + $1.volumeKg }
        let totalWindowWorkouts = weeklyBuckets.reduce(0) { $0 + $1.workoutCount }
        let totalWindowWorkingSets = weeklyBuckets.reduce(0) { $0 + $1.workingSetCount }

        return TrainingPerformanceAnalyticsSnapshot(
            window: window,
            asOf: asOf,
            windowStartDate: windowStartDate,
            windowEndDate: todayStart,
            warmupStartDate: warmupStartDate,
            hasHealthKitContribution: hasHealthKitContribution,
            weeklyBuckets: weeklyBuckets,
            lastSevenDaysVolume: lastSevenDaysVolume,
            currentWeekVolumeKg: currentWeekVolumeKg,
            previousWeekVolumeKg: previousWeekVolumeKg,
            totalWindowVolumeKg: totalWindowVolumeKg,
            totalWindowWorkouts: totalWindowWorkouts,
            totalWindowWorkingSets: totalWindowWorkingSets,
            muscleGroupBalance: muscleGroupBalance,
            exerciseOneRMProgressions: exerciseOneRMProgressions,
            loadSummary: loadComputation.summary
        )
    }

    /// Epley 1RM estimation formula: `weight * (1 + reps / 30)` for `2...12` reps,
    /// and exact `weight` for `1` rep. Returns `nil` when inputs are non-finite,
    /// non-positive, or outside `1...12` reps.
    public static func estimatedOneRepMax(weightKg: Double, reps: Int) -> Double? {
        guard weightKg.isFinite, weightKg > 0,
              (oneRMMinimumReps...oneRMMaximumReps).contains(reps) else {
            return nil
        }
        if reps == 1 {
            return weightKg
        }
        return weightKg * (1.0 + Double(reps) / 30.0)
    }

    public static func classifyACWR(_ acwr: Double?) -> ACWRStatus {
        guard let acwr, acwr.isFinite, acwr >= 0 else {
            return .baselineBuilding
        }
        if acwr < acwrSweetSpotLowerBound {
            return .underloaded
        }
        if acwr <= acwrSweetSpotUpperBound {
            return .sweetSpot
        }
        return .highLoad
    }

    // MARK: - Internal Models

    private struct EvaluatedStrengthWorkout {
        let workingSetCount: Int
        let volumeKg: Double
        let averageRPE: Double
        let summaryInput: StrengthWorkoutSummaryInput
    }

    private struct ClassifiedLoadEvent {
        let date: Date
        let load: Double
        let sourceKind: TrainingLoadSourceKind
        let fromHealthKit: Bool
    }

    private struct LoadComputationResult {
        let summary: TrainingLoadAnalyticsSummary
        let dailyPointByDay: [Date: TrainingLoadDailyAnalyticsPoint]
    }

    // MARK: - Temporal & Calendar Helpers

    private func isValidCompletedSession(startDate: Date, endDate: Date, asOf: Date) -> Bool {
        endDate > startDate && endDate <= asOf
    }

    private func startOfWeek(for date: Date, calendar: Calendar) -> Date {
        if let interval = calendar.dateInterval(of: .weekOfYear, for: date) {
            return calendar.startOfDay(for: interval.start)
        }
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        if let start = calendar.date(from: components) {
            return calendar.startOfDay(for: start)
        }
        return calendar.startOfDay(for: date)
    }

    private func makeWeekStarts(weekCount: Int, asOf: Date, calendar: Calendar) -> [Date] {
        guard weekCount > 0 else { return [] }
        let currentWeekStart = startOfWeek(for: asOf, calendar: calendar)
        return (0..<weekCount).reversed().compactMap { offset in
            calendar.date(byAdding: .weekOfYear, value: -offset, to: currentWeekStart)
                .map { calendar.startOfDay(for: $0) }
        }
    }

    private func makeRecentDayStarts(dayCount: Int, todayStart: Date, calendar: Calendar) -> [Date] {
        guard dayCount > 0 else { return [] }
        return (0..<dayCount).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: todayStart)
                .map { calendar.startOfDay(for: $0) }
        }
    }

    // MARK: - Set & Volume Evaluation

    private func isQualifiedWorkingSet(_ set: StrengthSetAnalyticsInput) -> Bool {
        set.setKind != .warmup && set.isCompleted
    }

    private func positiveFiniteWeight(_ weight: Double?) -> Double? {
        guard let weight, weight.isFinite, weight > 0 else { return nil }
        return weight
    }

    private func positiveReps(_ reps: Int?) -> Int? {
        guard let reps, reps > 0 else { return nil }
        return reps
    }

    private func volumeContributionKg(for set: StrengthSetAnalyticsInput) -> Double {
        guard isQualifiedWorkingSet(set), !set.isAssisted else { return 0 }

        var volume = 0.0
        if let primaryWeight = positiveFiniteWeight(set.weightKg),
           let primaryReps = positiveReps(set.reps) {
            let primaryContribution = primaryWeight * Double(primaryReps)
            if primaryContribution.isFinite, primaryContribution > 0 {
                volume += primaryContribution
            }
        }

        if set.isUnilateral,
           let secondaryWeight = positiveFiniteWeight(set.secondaryWeightKg) {
            let resolvedSecondaryReps = positiveReps(set.secondaryReps) ?? positiveReps(set.reps)
            if let secondaryReps = resolvedSecondaryReps {
                let secondaryContribution = secondaryWeight * Double(secondaryReps)
                if secondaryContribution.isFinite, secondaryContribution > 0 {
                    volume += secondaryContribution
                }
            }
        }

        return volume.isFinite && volume > 0 ? volume : 0
    }

    private func oneRepMaxObservation(for set: StrengthSetAnalyticsInput) -> Double? {
        guard isQualifiedWorkingSet(set), !set.isAssisted else { return nil }

        var bestEstimate: Double?
        if let primaryWeight = positiveFiniteWeight(set.weightKg),
           let primaryReps = positiveReps(set.reps),
           let estimate = Self.estimatedOneRepMax(weightKg: primaryWeight, reps: primaryReps) {
            bestEstimate = estimate
        }

        if set.isUnilateral,
           let secondaryWeight = positiveFiniteWeight(set.secondaryWeightKg) {
            let resolvedSecondaryReps = positiveReps(set.secondaryReps) ?? positiveReps(set.reps)
            if let secondaryReps = resolvedSecondaryReps,
               let secondaryEstimate = Self.estimatedOneRepMax(weightKg: secondaryWeight, reps: secondaryReps) {
                bestEstimate = max(bestEstimate ?? secondaryEstimate, secondaryEstimate)
            }
        }

        return bestEstimate
    }

    private func evaluateStrengthWorkouts(
        _ workouts: [StrengthWorkoutAnalyticsInput]
    ) -> [UUID: EvaluatedStrengthWorkout] {
        var evaluated: [UUID: EvaluatedStrengthWorkout] = [:]
        for workout in workouts {
            var workingSetCount = 0
            var totalVolumeKg = 0.0
            var rpeValues: [Double] = []

            for exercise in workout.exercises {
                for set in exercise.sets where isQualifiedWorkingSet(set) {
                    workingSetCount += 1
                    totalVolumeKg += volumeContributionKg(for: set)
                    if let rpe = set.rpe, rpe.isFinite, rpe > 0 {
                        rpeValues.append(min(max(rpe, 1.0), 10.0))
                    }
                }
            }

            let averageRPE = rpeValues.isEmpty
                ? 7.0
                : rpeValues.reduce(0, +) / Double(rpeValues.count)

            let summaryInput = StrengthWorkoutSummaryInput(
                startDate: workout.startDate,
                endDate: workout.endDate,
                workingVolume: totalVolumeKg,
                setCount: workingSetCount,
                estimatedRPE: averageRPE,
                healthKitUUID: workout.healthKitUUID?.uuidString
            )

            evaluated[workout.id] = EvaluatedStrengthWorkout(
                workingSetCount: workingSetCount,
                volumeKg: totalVolumeKg,
                averageRPE: averageRPE,
                summaryInput: summaryInput
            )
        }
        return evaluated
    }

    // MARK: - Deduplication & Load Events

    private func deduplicateHealthWorkouts(
        _ healthWorkouts: [HealthKitWorkoutLoadInput],
        against strengthWorkouts: [StrengthWorkoutAnalyticsInput]
    ) -> (kept: [HealthKitWorkoutLoadInput], deduplicatedCount: Int) {
        let hkWindows = healthWorkouts.map {
            TrainingLoadCalculator.DeduplicationWorkoutWindow(
                id: $0.id,
                activityType: $0.activityType,
                startDate: $0.startDate,
                endDate: $0.endDate
            )
        }
        let strengthWindows = strengthWorkouts.map {
            TrainingLoadCalculator.DeduplicationStrengthWindow(
                startDate: $0.startDate,
                endDate: $0.endDate,
                healthKitUUID: $0.healthKitUUID?.uuidString
            )
        }
        let result = loadCalculator.deduplicateIndices(
            healthWorkouts: hkWindows,
            againstStrengthWorkouts: strengthWindows
        )
        let kept = result.keptIndices.map { healthWorkouts[$0] }
        return (kept, result.deduplicatedCount)
    }

    private func buildLoadEvents(
        strengthWorkouts: [StrengthWorkoutAnalyticsInput],
        strengthMetricsByID: [UUID: EvaluatedStrengthWorkout],
        healthWorkouts: [HealthKitWorkoutLoadInput]
    ) -> [ClassifiedLoadEvent] {
        var events: [ClassifiedLoadEvent] = []

        for workout in strengthWorkouts {
            guard let evaluated = strengthMetricsByID[workout.id] else { continue }
            let load = loadCalculator.strengthLoad(evaluated.summaryInput)
            guard load.isFinite, load > 0 else { continue }
            events.append(
                ClassifiedLoadEvent(
                    date: workout.startDate,
                    load: load,
                    sourceKind: .strengthSessionRPE,
                    fromHealthKit: false
                )
            )
        }

        for workout in healthWorkouts {
            let fallbackDuration = workout.endDate.timeIntervalSince(workout.startDate)
            let effectiveDuration = (workout.duration.isFinite && workout.duration > 0)
                ? workout.duration
                : fallbackDuration
            guard effectiveDuration.isFinite, effectiveDuration > 0 else { continue }

            if workout.hasVerifiedHeartRateCoverage,
               let averageHeartRate = workout.averageHeartRate,
               averageHeartRate.isFinite,
               averageHeartRate > 0 {
                let trimpLoad = loadCalculator.trimp(
                    duration: effectiveDuration,
                    averageHeartRate: averageHeartRate,
                    restingHeartRate: Self.defaultEstimatedRestingHeartRate,
                    maximumHeartRate: Self.defaultEstimatedMaximumHeartRate
                )
                guard trimpLoad.isFinite, trimpLoad > 0 else { continue }
                events.append(
                    ClassifiedLoadEvent(
                        date: workout.startDate,
                        load: trimpLoad,
                        sourceKind: .banisterTRIMP,
                        fromHealthKit: true
                    )
                )
            } else {
                let estimatedLoad = (effectiveDuration / 60.0) * Self.durationEstimateLoadPerMinute
                guard estimatedLoad.isFinite, estimatedLoad > 0 else { continue }
                events.append(
                    ClassifiedLoadEvent(
                        date: workout.startDate,
                        load: estimatedLoad,
                        sourceKind: .durationEstimate,
                        fromHealthKit: true
                    )
                )
            }
        }

        return events
    }

    private func computeLoadSummary(
        events: [ClassifiedLoadEvent],
        windowStartDate: Date,
        warmupStartDate: Date,
        todayStart: Date,
        deduplicatedHealthWorkoutCount: Int,
        calendar: Calendar
    ) -> LoadComputationResult {
        let positiveEvents = events.filter { $0.load.isFinite && $0.load > 0 }
        guard let earliestEventDate = positiveEvents.map(\.date).min() else {
            let emptySummary = TrainingLoadAnalyticsSummary(
                acuteTrainingLoad: 0,
                chronicTrainingLoad: 0,
                trainingStressBalance: 0,
                acuteChronicWorkloadRatio: nil,
                acwrStatus: .baselineBuilding,
                baselineDaysElapsed: 0,
                atlDelta7d: 0,
                ctlDelta7d: 0,
                tsbDelta7d: 0,
                totalBanisterTRIMP: 0,
                totalStrengthSessionRPE: 0,
                totalDurationEstimateLoad: 0,
                hasDurationEstimatedHealthKitLoad: false,
                deduplicatedHealthWorkoutCount: deduplicatedHealthWorkoutCount,
                dailyTrajectory: []
            )
            return LoadComputationResult(summary: emptySummary, dailyPointByDay: [:])
        }

        let earliestPositiveDay = calendar.startOfDay(for: earliestEventDate)
        let simulationStartDay = max(earliestPositiveDay, warmupStartDate)
        let simulationEvents = positiveEvents.filter { event in
            let day = calendar.startOfDay(for: event.date)
            return day >= simulationStartDay && day <= todayStart
        }

        var trimpByDay: [Date: Double] = [:]
        var strengthRPEByDay: [Date: Double] = [:]
        var durationEstimateByDay: [Date: Double] = [:]
        for event in simulationEvents {
            let day = calendar.startOfDay(for: event.date)
            switch event.sourceKind {
            case .banisterTRIMP:
                trimpByDay[day, default: 0] += event.load
            case .strengthSessionRPE:
                strengthRPEByDay[day, default: 0] += event.load
            case .durationEstimate:
                durationEstimateByDay[day, default: 0] += event.load
            }
        }

        let rawTrajectory = loadCalculator.buildDailyLoadTrajectory(
            events: simulationEvents.map {
                TrainingLoadCalculator.DailyLoadInput(date: $0.date, load: $0.load)
            },
            from: simulationStartDay,
            through: todayStart,
            calendar: calendar
        )

        var fullAnalyticsPoints: [TrainingLoadDailyAnalyticsPoint] = []
        var dailyPointByDay: [Date: TrainingLoadDailyAnalyticsPoint] = [:]

        for point in rawTrajectory {
            let daysElapsed = calendarDaysElapsed(from: earliestPositiveDay, to: point.date, calendar: calendar)
            let acwr: Double? = if daysElapsed >= Self.minimumACWRBaselineDays,
                                   point.chronicTrainingLoad > Self.minimumCTLForACWR {
                point.acuteTrainingLoad / point.chronicTrainingLoad
            } else {
                nil
            }

            let analyticsPoint = TrainingLoadDailyAnalyticsPoint(
                dayDate: point.date,
                dailyLoad: point.dailyLoad,
                banisterTRIMPLoad: trimpByDay[point.date, default: 0],
                strengthSessionRPELoad: strengthRPEByDay[point.date, default: 0],
                durationEstimateLoad: durationEstimateByDay[point.date, default: 0],
                acuteTrainingLoad: point.acuteTrainingLoad,
                chronicTrainingLoad: point.chronicTrainingLoad,
                trainingStressBalance: point.trainingStressBalance,
                acuteChronicWorkloadRatio: acwr
            )
            fullAnalyticsPoints.append(analyticsPoint)
            dailyPointByDay[point.date] = analyticsPoint
        }

        let windowTrajectory = fullAnalyticsPoints.filter { point in
            point.dayDate >= windowStartDate && point.dayDate <= todayStart
        }

        let latestPoint = dailyPointByDay[todayStart] ?? fullAnalyticsPoints.last
        let atl = latestPoint?.acuteTrainingLoad ?? 0
        let ctl = latestPoint?.chronicTrainingLoad ?? 0
        let tsb = latestPoint?.trainingStressBalance ?? 0
        let acwr = latestPoint?.acuteChronicWorkloadRatio
        let baselineDaysElapsed = calendarDaysElapsed(from: earliestPositiveDay, to: todayStart, calendar: calendar)

        let sevenDaysAgoDate = calendar.date(byAdding: .day, value: -7, to: todayStart)
        let point7dAgo = sevenDaysAgoDate.flatMap { dailyPointByDay[$0] }
        let atlDelta7d = atl - (point7dAgo?.acuteTrainingLoad ?? 0)
        let ctlDelta7d = ctl - (point7dAgo?.chronicTrainingLoad ?? 0)
        let tsbDelta7d = tsb - (point7dAgo?.trainingStressBalance ?? 0)

        let totalBanisterTRIMP = windowTrajectory.reduce(0) { $0 + $1.banisterTRIMPLoad }
        let totalStrengthSessionRPE = windowTrajectory.reduce(0) { $0 + $1.strengthSessionRPELoad }
        let totalDurationEstimateLoad = windowTrajectory.reduce(0) { $0 + $1.durationEstimateLoad }
        let hasDurationEstimatedHealthKitLoad = simulationEvents.contains { event in
            event.fromHealthKit && event.sourceKind == .durationEstimate
        }

        let summary = TrainingLoadAnalyticsSummary(
            acuteTrainingLoad: atl,
            chronicTrainingLoad: ctl,
            trainingStressBalance: tsb,
            acuteChronicWorkloadRatio: acwr,
            acwrStatus: Self.classifyACWR(acwr),
            baselineDaysElapsed: baselineDaysElapsed,
            atlDelta7d: atlDelta7d,
            ctlDelta7d: ctlDelta7d,
            tsbDelta7d: tsbDelta7d,
            totalBanisterTRIMP: totalBanisterTRIMP,
            totalStrengthSessionRPE: totalStrengthSessionRPE,
            totalDurationEstimateLoad: totalDurationEstimateLoad,
            hasDurationEstimatedHealthKitLoad: hasDurationEstimatedHealthKitLoad,
            deduplicatedHealthWorkoutCount: deduplicatedHealthWorkoutCount,
            dailyTrajectory: windowTrajectory
        )

        return LoadComputationResult(summary: summary, dailyPointByDay: dailyPointByDay)
    }

    /// Counts inclusive calendar days from the first positive load day through `targetDay`.
    /// First positive load day itself = 1; 41 days later (`date + 41d`) = 42.
    private func calendarDaysElapsed(from earliestDay: Date, to targetDay: Date, calendar: Calendar) -> Int {
        guard targetDay >= earliestDay else { return 0 }
        let delta = calendar.dateComponents([.day], from: earliestDay, to: targetDay).day ?? 0
        return max(0, delta + 1)
    }

    // MARK: - Weekly & Daily Buckets

    private func buildWeeklyBuckets(
        weekSlotStarts: [Date],
        todayStart: Date,
        windowStrengthWorkouts: [StrengthWorkoutAnalyticsInput],
        strengthMetricsByID: [UUID: EvaluatedStrengthWorkout],
        loadEvents: [ClassifiedLoadEvent],
        dailyPointByDay: [Date: TrainingLoadDailyAnalyticsPoint],
        calendar: Calendar
    ) -> [TrainingWeekBucket] {
        var workoutsByWeekStart: [Date: [StrengthWorkoutAnalyticsInput]] = [:]
        for workout in windowStrengthWorkouts {
            let weekStart = startOfWeek(for: workout.startDate, calendar: calendar)
            workoutsByWeekStart[weekStart, default: []].append(workout)
        }

        var eventsByWeekStart: [Date: [ClassifiedLoadEvent]] = [:]
        for event in loadEvents {
            let day = calendar.startOfDay(for: event.date)
            guard day <= todayStart else { continue }
            let weekStart = startOfWeek(for: event.date, calendar: calendar)
            eventsByWeekStart[weekStart, default: []].append(event)
        }

        let currentWeekStart = weekSlotStarts.last
        return weekSlotStarts.map { weekStart in
            let nextWeekStart = calendar.date(byAdding: .weekOfYear, value: 1, to: weekStart) ?? weekStart
            let naturalWeekEnd = calendar.date(byAdding: .day, value: -1, to: nextWeekStart) ?? weekStart
            let isCurrentPartialWeek = (weekStart == currentWeekStart) && (todayStart < naturalWeekEnd)
            let effectiveEndDay = min(naturalWeekEnd, todayStart)

            let weekWorkouts = workoutsByWeekStart[weekStart] ?? []
            var volumeKg = 0.0
            var workingSetCount = 0
            var totalDurationSeconds: TimeInterval = 0
            var activeDays = Set<Date>()

            for workout in weekWorkouts {
                if let metrics = strengthMetricsByID[workout.id] {
                    volumeKg += metrics.volumeKg
                    workingSetCount += metrics.workingSetCount
                }
                totalDurationSeconds += max(0, workout.endDate.timeIntervalSince(workout.startDate))
                activeDays.insert(calendar.startOfDay(for: workout.startDate))
            }

            let weekEvents = eventsByWeekStart[weekStart] ?? []
            var banisterTRIMPLoad = 0.0
            var strengthSessionRPELoad = 0.0
            var durationEstimateLoad = 0.0
            for event in weekEvents {
                activeDays.insert(calendar.startOfDay(for: event.date))
                switch event.sourceKind {
                case .banisterTRIMP:
                    banisterTRIMPLoad += event.load
                case .strengthSessionRPE:
                    strengthSessionRPELoad += event.load
                case .durationEstimate:
                    durationEstimateLoad += event.load
                }
            }
            let totalLoad = banisterTRIMPLoad + strengthSessionRPELoad + durationEstimateLoad
            let endPoint = dailyPointByDay[effectiveEndDay]
            let weekMuscleBalance = buildMuscleGroupBalance(strengthWorkouts: weekWorkouts)

            return TrainingWeekBucket(
                weekStartDate: weekStart,
                weekEndDate: effectiveEndDay,
                isCurrentPartialWeek: isCurrentPartialWeek,
                volumeKg: volumeKg,
                workoutCount: weekWorkouts.count,
                workingSetCount: workingSetCount,
                activeDaysCount: activeDays.count,
                totalDurationSeconds: totalDurationSeconds,
                totalLoad: totalLoad,
                banisterTRIMPLoad: banisterTRIMPLoad,
                strengthSessionRPELoad: strengthSessionRPELoad,
                durationEstimateLoad: durationEstimateLoad,
                endOfWeekATL: endPoint?.acuteTrainingLoad ?? 0,
                endOfWeekCTL: endPoint?.chronicTrainingLoad ?? 0,
                endOfWeekTSB: endPoint?.trainingStressBalance ?? 0,
                endOfWeekACWR: endPoint?.acuteChronicWorkloadRatio,
                muscleGroupBalance: weekMuscleBalance
            )
        }
    }

    private func buildDailyVolumeSlots(
        dayStarts: [Date],
        strengthWorkouts: [StrengthWorkoutAnalyticsInput],
        strengthMetricsByID: [UUID: EvaluatedStrengthWorkout],
        calendar: Calendar
    ) -> [DailyVolumeSlot] {
        var volumeByDay: [Date: Double] = [:]
        var setsByDay: [Date: Int] = [:]
        var workoutCountByDay: [Date: Int] = [:]

        for workout in strengthWorkouts {
            let day = calendar.startOfDay(for: workout.startDate)
            if let metrics = strengthMetricsByID[workout.id] {
                volumeByDay[day, default: 0] += metrics.volumeKg
                setsByDay[day, default: 0] += metrics.workingSetCount
            }
            workoutCountByDay[day, default: 0] += 1
        }

        return dayStarts.map { day in
            DailyVolumeSlot(
                dayDate: day,
                volumeKg: volumeByDay[day, default: 0],
                workingSetCount: setsByDay[day, default: 0],
                workoutCount: workoutCountByDay[day, default: 0]
            )
        }
    }

    // MARK: - Muscle Group Balance

    private func buildMuscleGroupBalance(
        strengthWorkouts: [StrengthWorkoutAnalyticsInput]
    ) -> [MuscleGroupBalanceItem] {
        var setsByGroup: [String: Int] = [:]
        var volumeByGroup: [String: Double] = [:]

        for workout in strengthWorkouts {
            for exercise in workout.exercises {
                let groupKey = exercise.muscleGroupRawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !groupKey.isEmpty else { continue }
                for set in exercise.sets where isQualifiedWorkingSet(set) {
                    setsByGroup[groupKey, default: 0] += 1
                    volumeByGroup[groupKey, default: 0] += volumeContributionKg(for: set)
                }
            }
        }

        let totalSets = setsByGroup.values.reduce(0, +)
        let totalVolume = volumeByGroup.values.reduce(0, +)

        return setsByGroup.keys
            .map { groupKey in
                let setCount = setsByGroup[groupKey, default: 0]
                let volumeKg = volumeByGroup[groupKey, default: 0]
                let setShare = totalSets > 0 ? Double(setCount) / Double(totalSets) : 0
                let volumeShare = totalVolume > 0 ? volumeKg / totalVolume : 0
                return MuscleGroupBalanceItem(
                    muscleGroupRawValue: groupKey,
                    workingSetCount: setCount,
                    volumeKg: volumeKg,
                    setShare: setShare,
                    volumeShare: volumeShare
                )
            }
            .sorted { lhs, rhs in
                if lhs.workingSetCount != rhs.workingSetCount {
                    return lhs.workingSetCount > rhs.workingSetCount
                }
                if lhs.volumeKg != rhs.volumeKg {
                    return lhs.volumeKg > rhs.volumeKg
                }
                return lhs.muscleGroupRawValue < rhs.muscleGroupRawValue
            }
    }

    // MARK: - Epley 1RM Progression

    private struct ExerciseOneRMAccumulator {
        var displayName: String
        var muscleGroupRawValue: String
        var sessionIDs: Set<UUID> = []
        var bestPointByDay: [Date: ExerciseOneRMPoint] = [:]
    }

    private func buildExerciseOneRMProgressions(
        strengthWorkouts: [StrengthWorkoutAnalyticsInput],
        calendar: Calendar
    ) -> [ExerciseOneRMProgression] {
        var accumulators: [String: ExerciseOneRMAccumulator] = [:]

        for workout in strengthWorkouts {
            let sessionDay = calendar.startOfDay(for: workout.startDate)
            for exercise in workout.exercises {
                let exerciseID = exercise.exerciseID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !exerciseID.isEmpty else { continue }

                var bestWorkoutEstimate: Double?
                for set in exercise.sets {
                    guard let estimate = oneRepMaxObservation(for: set) else { continue }
                    bestWorkoutEstimate = max(bestWorkoutEstimate ?? estimate, estimate)
                }

                guard let bestEstimate = bestWorkoutEstimate else { continue }

                var accumulator = accumulators[exerciseID] ?? ExerciseOneRMAccumulator(
                    displayName: exercise.displayName,
                    muscleGroupRawValue: exercise.muscleGroupRawValue
                )
                accumulator.sessionIDs.insert(workout.id)

                if let existing = accumulator.bestPointByDay[sessionDay] {
                    if bestEstimate > existing.estimatedOneRMKg {
                        accumulator.bestPointByDay[sessionDay] = ExerciseOneRMPoint(
                            dayDate: sessionDay,
                            estimatedOneRMKg: bestEstimate,
                            workoutID: workout.id
                        )
                    }
                } else {
                    accumulator.bestPointByDay[sessionDay] = ExerciseOneRMPoint(
                        dayDate: sessionDay,
                        estimatedOneRMKg: bestEstimate,
                        workoutID: workout.id
                    )
                }

                accumulators[exerciseID] = accumulator
            }
        }

        return accumulators
            .compactMap { exerciseID, accumulator -> ExerciseOneRMProgression? in
                let sortedPoints = accumulator.bestPointByDay.values.sorted { $0.dayDate < $1.dayDate }
                guard let firstPoint = sortedPoints.first, let latestPoint = sortedPoints.last else {
                    return nil
                }
                let peak = sortedPoints.map(\.estimatedOneRMKg).max() ?? latestPoint.estimatedOneRMKg
                return ExerciseOneRMProgression(
                    exerciseID: exerciseID,
                    displayName: accumulator.displayName,
                    muscleGroupRawValue: accumulator.muscleGroupRawValue,
                    qualifiedSessionCount: accumulator.sessionIDs.count,
                    latestEstimatedOneRMKg: latestPoint.estimatedOneRMKg,
                    peakEstimatedOneRMKg: peak,
                    deltaFromFirstKg: latestPoint.estimatedOneRMKg - firstPoint.estimatedOneRMKg,
                    points: sortedPoints
                )
            }
            .sorted { lhs, rhs in
                if lhs.qualifiedSessionCount != rhs.qualifiedSessionCount {
                    return lhs.qualifiedSessionCount > rhs.qualifiedSessionCount
                }
                let lhsLatestDate = lhs.points.last?.dayDate ?? .distantPast
                let rhsLatestDate = rhs.points.last?.dayDate ?? .distantPast
                if lhsLatestDate != rhsLatestDate {
                    return lhsLatestDate > rhsLatestDate
                }
                return lhs.exerciseID < rhs.exerciseID
            }
    }
}
