import Foundation
import HealthKitService
import Observation
import OSLog
import SwiftData
import VitalModels

extension TrainingAnalyticsWindow {
    var localizedShortLabel: String {
        switch self {
        case .fourWeeks:
            String(localized: "training_window_4w", defaultValue: "4W", comment: "4-week training analytics window")
        case .twelveWeeks:
            String(localized: "training_window_12w", defaultValue: "12W", comment: "12-week training analytics window")
        case .sixMonths:
            String(localized: "training_window_6m", defaultValue: "6M", comment: "6-month training analytics window")
        case .oneYear:
            String(localized: "training_window_1y", defaultValue: "1Y", comment: "1-year training analytics window")
        }
    }
}

enum TrainingAnalyticsLoadState: Equatable, Sendable {
    case loading
    case empty
    case error
    case populated(TrainingPerformanceAnalyticsSnapshot)

    var snapshot: TrainingPerformanceAnalyticsSnapshot? {
        if case .populated(let snapshot) = self {
            return snapshot
        }
        return nil
    }
}

enum TrainingPillCategory: Equatable, Sendable {
    case success
    case primary
    case warning
    case neutral
}

enum TrainingAnalyticsFormatter {
    private static let poundsPerKilogram = 2.20462

    /// Total training volume is fixed to `kg` (< 1000 kg) and `t` (>= 1000 kg, 1 decimal).
    static func volume(_ volumeKg: Double) -> String {
        guard volumeKg.isFinite, volumeKg > 0 else { return "0 kg" }
        if volumeKg >= 1_000 {
            let tons = volumeKg / 1_000.0
            return String(format: "%.1f t", tons)
        }
        return "\(Int(volumeKg.rounded())) kg"
    }

    /// Estimated 1RM respects the user's `kg` / `lb` weight unit preference.
    static func oneRepMax(_ weightKg: Double, unit: WeightUnit) -> String {
        guard weightKg.isFinite, weightKg > 0 else { return "--" }
        switch unit {
        case .kg:
            return String(format: "%.1f kg", weightKg)
        case .lb:
            return String(format: "%.1f lb", weightKg * poundsPerKilogram)
        }
    }

    static func oneRepMaxValue(_ weightKg: Double, unit: WeightUnit) -> Double {
        switch unit {
        case .kg: weightKg
        case .lb: weightKg * poundsPerKilogram
        }
    }

    static func acwrText(_ acwr: Double?) -> String {
        guard let acwr, acwr.isFinite else { return "--" }
        return String(format: "%.2f", acwr)
    }

    static func loadValue(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        return String(format: "%.1f", value)
    }

    static func signedLoadValue(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        return String(format: "%+.1f", value)
    }

    static func acwrBadge(for status: ACWRStatus) -> (label: String, tone: TrainingPillCategory) {
        switch status {
        case .sweetSpot:
            (
                String(
                    localized: "training_acwr_sweet_spot",
                    defaultValue: "Sweet Spot",
                    comment: "ACWR sweet spot 0.8 to 1.3 status pill"
                ),
                .success
            )
        case .underloaded:
            (
                String(
                    localized: "training_acwr_underloaded",
                    defaultValue: "Deload",
                    comment: "ACWR below 0.8 deload/recovery status pill"
                ),
                .primary
            )
        case .highLoad:
            (
                String(
                    localized: "training_acwr_high_load",
                    defaultValue: "High Load",
                    comment: "ACWR above 1.3 high load warning status pill"
                ),
                .warning
            )
        case .baselineBuilding:
            (
                String(
                    localized: "training_acwr_baseline_building",
                    defaultValue: "Building Baseline",
                    comment: "ACWR status when fewer than 42 baseline days have elapsed"
                ),
                .neutral
            )
        }
    }

    static func weekRangeLabel(start: Date, end: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    static func shortDate(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("Md")
        return formatter.string(from: date)
    }
}

@MainActor
@Observable
final class TrainingAnalyticsState {
    typealias LocalWorkoutFetcher = @Sendable (_ startDate: Date, _ endDate: Date) async throws -> [StrengthWorkoutAnalyticsInput]
    typealias HealthWorkoutFetcher = @Sendable (_ range: DateInterval) async throws -> [HealthKitWorkoutLoadInput]

    let isOverviewMode: Bool

    private(set) var loadState: TrainingAnalyticsLoadState = .loading
    private(set) var isRefreshing = false
    private(set) var windowGeneration: UInt64 = 0
    private(set) var localRevocationEpoch: UInt64 = 0
    private(set) var globalRevocationEpoch: UInt64 = 0
    private(set) var loadedWindow: TrainingAnalyticsWindow?
    private(set) var isHealthKitBlended = false
    private(set) var lastObservedHealthWorkoutDayStart: Date?

    var revocationEpoch: UInt64 { max(localRevocationEpoch, globalRevocationEpoch) }

    var selectedWindow: TrainingAnalyticsWindow
    var selectedWeekStart: Date?
    var selectedExerciseID: String?

    private var cachedLocalWorkouts: [StrengthWorkoutAnalyticsInput] = []
    private var lastLoadAsOf: Date = Date()
    private var lastCalendar: Calendar = .current

    private let calculator: TrainingPerformanceAnalyticsCalculator
    private let logger = Logger(subsystem: "com.vitalstride", category: "TrainingAnalytics")

    init(
        selectedWindow: TrainingAnalyticsWindow = .twelveWeeks,
        isOverviewMode: Bool = false,
        calculator: TrainingPerformanceAnalyticsCalculator = TrainingPerformanceAnalyticsCalculator()
    ) {
        self.selectedWindow = isOverviewMode ? .fourWeeks : selectedWindow
        self.isOverviewMode = isOverviewMode
        self.calculator = calculator
    }

    var snapshot: TrainingPerformanceAnalyticsSnapshot? {
        loadState.snapshot
    }

    var selectedWeekBucket: TrainingWeekBucket? {
        guard let snapshot else { return nil }
        if let selectedWeekStart,
           let matched = snapshot.weeklyBuckets.first(where: { $0.weekStartDate == selectedWeekStart }) {
            return matched
        }
        return snapshot.weeklyBuckets.last
    }

    var selectedExerciseProgression: ExerciseOneRMProgression? {
        guard let snapshot else { return nil }
        if let selectedExerciseID,
           let matched = snapshot.exerciseOneRMProgressions.first(where: { $0.exerciseID == selectedExerciseID }) {
            return matched
        }
        return snapshot.exerciseOneRMProgressions.first
    }

    /// Returns the precomputed muscle group working-set balance for the currently selected
    /// week (falling back to the latest week). Works across all historical weeks in 12W/6M/1Y.
    var selectedWeekMuscleGroupBalance: [MuscleGroupBalanceItem] {
        guard let bucket = selectedWeekBucket else {
            return snapshot?.muscleGroupBalance ?? []
        }
        return bucket.muscleGroupBalance
    }

    // MARK: - Loading

    func load(
        container: ModelContainer,
        service: HealthKitService?,
        cache: HealthDataCache? = nil,
        coordinator: HealthRevocationCoordinator?,
        window: TrainingAnalyticsWindow? = nil,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        let localFetcher: LocalWorkoutFetcher = { @Sendable startDate, endDate in
            try await Task.detached(priority: .userInitiated) {
                let reader = TrainingAnalyticsWorkoutReader(modelContainer: container)
                return try await reader.fetchStrengthWorkouts(from: startDate, through: endDate)
            }.value
        }
        let healthFetcher: HealthWorkoutFetcher?
        if let hkService = service {
            healthFetcher = { @Sendable range in
                let result = try await hkService.fetchWorkouts(dateRange: range)
                return result.workouts.map { record in
                    HealthKitWorkoutLoadInput(
                        record: record,
                        // HealthWorkoutRecord carries only a summary average heart rate without
                        // continuous sample coverage proof; never fabricate Banister TRIMP from
                        // an unverified summary average. Route through explicit `.durationEstimate`.
                        hasVerifiedHeartRateCoverage: false
                    )
                }
            }
        } else {
            healthFetcher = nil
        }
        let onDisappearance: (@MainActor () async -> Void)?
        if let coordinator, let cache {
            onDisappearance = {
                _ = await coordinator.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "training_comparable_workout_disappearance"
                )
            }
        } else {
            onDisappearance = nil
        }
        await loadWithFetchers(
            localFetcher: localFetcher,
            healthFetcher: healthFetcher,
            coordinatorEpoch: { coordinator?.revocationEpoch ?? 0 },
            isPurgeInFlight: { coordinator?.isPurgeInFlight ?? false },
            onComparableWorkoutDisappearance: onDisappearance,
            window: window,
            asOf: asOf,
            calendar: calendar
        )
    }

    func loadWithFetchers(
        localFetcher: LocalWorkoutFetcher,
        healthFetcher: HealthWorkoutFetcher?,
        coordinatorEpoch: () -> UInt64 = { 0 },
        isPurgeInFlight: () -> Bool = { false },
        onComparableWorkoutDisappearance: (@MainActor () async -> Void)? = nil,
        window: TrainingAnalyticsWindow? = nil,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        let targetWindow = isOverviewMode ? .fourWeeks : (window ?? selectedWindow)
        selectedWindow = targetWindow
        windowGeneration &+= 1
        let generation = windowGeneration
        let capturedLocalEpoch = localRevocationEpoch
        let capturedGlobalEpoch = coordinatorEpoch()
        if capturedGlobalEpoch > globalRevocationEpoch {
            globalRevocationEpoch = capturedGlobalEpoch
        }
        lastLoadAsOf = asOf
        lastCalendar = calendar
        isRefreshing = true

        // Mask any previously HealthKit-blended result immediately on reload/foreground
        // by falling back to local-only calculation until fresh HK verification succeeds.
        if isHealthKitBlended {
            applyLocalOnlySnapshot(
                localWorkouts: cachedLocalWorkouts,
                window: targetWindow,
                asOf: asOf,
                calendar: calendar
            )
        }

        let fetchInterval = Self.queryInterval(for: targetWindow, asOf: asOf, calendar: calendar)

        let localWorkouts: [StrengthWorkoutAnalyticsInput]
        do {
            localWorkouts = try await localFetcher(fetchInterval.start, fetchInterval.end)
        } catch is CancellationError {
            if generation == windowGeneration {
                isRefreshing = false
            }
            return
        } catch {
            logger.error("training_local_fetch_failed")
            guard generation == windowGeneration else { return }
            isRefreshing = false
            if loadState.snapshot == nil {
                loadState = .error
            }
            return
        }

        guard !Task.isCancelled, generation == windowGeneration else { return }

        cachedLocalWorkouts = localWorkouts
        applyLocalOnlySnapshot(
            localWorkouts: localWorkouts,
            window: targetWindow,
            asOf: asOf,
            calendar: calendar
        )
        loadedWindow = targetWindow

        // Attempt fresh, bounded HealthKit workout blend only if verifier confirms access
        // and windowGeneration + local/global revocation epochs + purge state remain clean.
        guard let healthFetcher else {
            isRefreshing = false
            return
        }

        guard !isPurgeInFlight() else {
            isRefreshing = false
            return
        }

        let healthWorkouts: [HealthKitWorkoutLoadInput]
        do {
            healthWorkouts = try await healthFetcher(fetchInterval)
        } catch is CancellationError {
            if generation == windowGeneration {
                isRefreshing = false
            }
            return
        } catch {
            logger.info("training_hk_blend_unavailable_falling_back_to_local")
            if generation == windowGeneration {
                isRefreshing = false
            }
            return
        }

        guard !Task.isCancelled,
              generation == windowGeneration,
              capturedLocalEpoch == localRevocationEpoch,
              capturedGlobalEpoch == coordinatorEpoch(),
              !isPurgeInFlight() else {
            if generation == windowGeneration {
                isRefreshing = false
            }
            return
        }

        // Never rely on `getRequestStatusForAuthorization == .unnecessary` as workout read proof
        // (Apple HealthKit returns `.unnecessary` even after silent revocation). Instead, judge
        // workout read presence directly from the fresh bounded query result:
        // - Non-empty result: record non-numeric comparable observation day and blend.
        // - Empty result: stay on local-only SwiftData analytics and detect comparable
        //   disappearance when a previously observed workout day fell inside this range.
        let validHealthWorkouts = healthWorkouts.filter { workout in
            workout.endDate > workout.startDate && workout.endDate <= asOf
        }
        guard !validHealthWorkouts.isEmpty else {
            if let previouslyObservedDay = lastObservedHealthWorkoutDayStart {
                let observedStart = calendar.startOfDay(for: previouslyObservedDay)
                let observedEnd = calendar.date(byAdding: .day, value: 1, to: observedStart) ?? observedStart
                let requiredEnd = min(observedEnd, asOf)
                if fetchInterval.start <= observedStart && fetchInterval.end >= requiredEnd {
                    lastObservedHealthWorkoutDayStart = nil
                    logger.info("training_hk_comparable_workout_disappearance")
                    await onComparableWorkoutDisappearance?()
                }
            }
            isRefreshing = false
            return
        }

        if let latestObservedStart = validHealthWorkouts.map(\.startDate).max() {
            let latestDayStart = calendar.startOfDay(for: latestObservedStart)
            if let existing = lastObservedHealthWorkoutDayStart {
                lastObservedHealthWorkoutDayStart = max(existing, latestDayStart)
            } else {
                lastObservedHealthWorkoutDayStart = latestDayStart
            }
        }

        let blendedSnapshot = calculator.analyze(
            strengthWorkouts: localWorkouts,
            healthWorkouts: validHealthWorkouts,
            window: targetWindow,
            asOf: asOf,
            calendar: calendar
        )
        commitSnapshot(blendedSnapshot, isHealthKitBlended: blendedSnapshot.hasHealthKitContribution)
        isRefreshing = false
    }

    /// Immediately strips any HealthKit contribution and falls back to local-only SwiftData
    /// strength analytics. Local strength volume, frequency, muscle balance, and 1RM are
    /// preserved intact. Any in-flight HealthKit blend is invalidated via separated local and
    /// global epochs + generation, without ever locking out future re-authorization recovery.
    func handleHealthKitRevocation(newEpoch: UInt64? = nil) {
        if let newEpoch, newEpoch > globalRevocationEpoch {
            globalRevocationEpoch = newEpoch
        }
        localRevocationEpoch &+= 1
        windowGeneration &+= 1
        isRefreshing = false
        isHealthKitBlended = false
        lastObservedHealthWorkoutDayStart = nil

        let targetWindow = loadedWindow ?? selectedWindow
        applyLocalOnlySnapshot(
            localWorkouts: cachedLocalWorkouts,
            window: targetWindow,
            asOf: lastLoadAsOf,
            calendar: lastCalendar
        )
    }

    func selectWeek(_ weekStart: Date) {
        selectedWeekStart = weekStart
    }

    func selectExercise(_ exerciseID: String) {
        selectedExerciseID = exerciseID
    }

    // MARK: - Helpers

    static func queryInterval(
        for window: TrainingAnalyticsWindow,
        asOf: Date,
        calendar: Calendar
    ) -> DateInterval {
        let todayStart = calendar.startOfDay(for: asOf)
        let totalDaysBack = (window.weekCount * 7) + TrainingPerformanceAnalyticsCalculator.warmupDays + 7
        let start = calendar.date(byAdding: .day, value: -totalDaysBack, to: todayStart) ?? todayStart
        return DateInterval(start: start, end: asOf)
    }

    private func applyLocalOnlySnapshot(
        localWorkouts: [StrengthWorkoutAnalyticsInput],
        window: TrainingAnalyticsWindow,
        asOf: Date,
        calendar: Calendar
    ) {
        let localSnapshot = calculator.analyze(
            strengthWorkouts: localWorkouts,
            healthWorkouts: [],
            window: window,
            asOf: asOf,
            calendar: calendar
        )
        commitSnapshot(localSnapshot, isHealthKitBlended: false)
    }

    private func commitSnapshot(
        _ snapshot: TrainingPerformanceAnalyticsSnapshot,
        isHealthKitBlended: Bool
    ) {
        self.isHealthKitBlended = isHealthKitBlended
        let hasAnyData = snapshot.totalWindowWorkouts > 0
            || snapshot.loadSummary.totalBanisterTRIMP > 0
            || snapshot.loadSummary.totalDurationEstimateLoad > 0
            || snapshot.loadSummary.totalStrengthSessionRPE > 0

        if hasAnyData {
            loadState = .populated(snapshot)
            if let selectedWeekStart,
               !snapshot.weeklyBuckets.contains(where: { $0.weekStartDate == selectedWeekStart }) {
                self.selectedWeekStart = snapshot.weeklyBuckets.last?.weekStartDate
            } else if selectedWeekStart == nil {
                self.selectedWeekStart = snapshot.weeklyBuckets.last?.weekStartDate
            }
            if let selectedExerciseID,
               !snapshot.exerciseOneRMProgressions.contains(where: { $0.exerciseID == selectedExerciseID }) {
                self.selectedExerciseID = snapshot.exerciseOneRMProgressions.first?.exerciseID
            } else if selectedExerciseID == nil {
                self.selectedExerciseID = snapshot.exerciseOneRMProgressions.first?.exerciseID
            }
        } else {
            loadState = .empty
            selectedWeekStart = nil
            selectedExerciseID = nil
        }
    }
}

// MARK: - Preview Factories

extension TrainingAnalyticsState {
    static func previewPopulated(
        window: TrainingAnalyticsWindow = .twelveWeeks,
        isOverviewMode: Bool = false
    ) -> TrainingAnalyticsState {
        let calendar = Calendar(identifier: .gregorian)
        let asOf = Date()
        var workouts: [StrengthWorkoutAnalyticsInput] = []
        let exercises: [(id: String, name: String, group: String, baseWeight: Double)] = [
            ("bench_press", "Bench Press", MuscleGroup.chest.rawValue, 80),
            ("back_squat", "Back Squat", MuscleGroup.legs.rawValue, 110),
            ("barbell_row", "Barbell Row", MuscleGroup.back.rawValue, 70)
        ]
        for dayOffset in stride(from: -60, through: 0, by: 2) {
            guard let start = calendar.date(byAdding: .day, value: dayOffset, to: asOf.addingTimeInterval(-3600)) else {
                continue
            }
            let exercise = exercises[abs(dayOffset / 2) % exercises.count]
            let progressionBonus = Double(60 + dayOffset) * 0.15
            let sets = (0..<4).map { _ in
                StrengthSetAnalyticsInput(
                    setKind: .working,
                    isCompleted: true,
                    weightKg: exercise.baseWeight + progressionBonus,
                    reps: 6,
                    rpe: 8.0
                )
            }
            workouts.append(
                StrengthWorkoutAnalyticsInput(
                    id: UUID(),
                    startDate: start,
                    endDate: start.addingTimeInterval(3600),
                    exercises: [
                        StrengthExerciseAnalyticsInput(
                            exerciseID: exercise.id,
                            displayName: exercise.name,
                            muscleGroupRawValue: exercise.group,
                            sets: sets
                        )
                    ]
                )
            )
        }
        let state = TrainingAnalyticsState(selectedWindow: window, isOverviewMode: isOverviewMode)
        state.cachedLocalWorkouts = workouts
        state.lastLoadAsOf = asOf
        state.lastCalendar = calendar
        let snapshot = TrainingPerformanceAnalyticsCalculator().analyze(
            strengthWorkouts: workouts,
            healthWorkouts: [],
            window: isOverviewMode ? .fourWeeks : window,
            asOf: asOf,
            calendar: calendar
        )
        state.commitSnapshot(snapshot, isHealthKitBlended: false)
        return state
    }

    static func previewEmpty(
        window: TrainingAnalyticsWindow = .twelveWeeks,
        isOverviewMode: Bool = false
    ) -> TrainingAnalyticsState {
        let state = TrainingAnalyticsState(selectedWindow: window, isOverviewMode: isOverviewMode)
        state.loadState = .empty
        return state
    }
}
