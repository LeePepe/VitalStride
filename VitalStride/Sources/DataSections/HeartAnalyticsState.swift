import Foundation
import HealthKitService
import Observation
import OSLog

extension HeartAnalyticsWindow {
    var localizedShortLabel: String {
        switch self {
        case .sevenDays:
            String(localized: "heart_window_7d", defaultValue: "7D", comment: "7-day heart analytics window")
        case .thirtyDays:
            String(localized: "heart_window_30d", defaultValue: "30D", comment: "30-day heart analytics window")
        case .ninetyDays:
            String(localized: "heart_window_90d", defaultValue: "90D", comment: "90-day heart analytics window")
        case .oneYear:
            String(localized: "heart_window_1y", defaultValue: "1Y", comment: "1-year heart analytics window")
        }
    }
}

enum HeartAnalyticsLoadState: Equatable, Sendable {
    case loading
    case empty
    case error
    case populated(HeartWindowAnalytics)

    var windowAnalytics: HeartWindowAnalytics? {
        if case .populated(let analytics) = self {
            return analytics
        }
        return nil
    }
}

struct SelectedDayHeartRateSummary: Equatable, Sendable {
    let dayDate: Date
    let minHeartRate: Double?
    let avgHeartRate: Double?
    let maxHeartRate: Double?

    var hasData: Bool {
        minHeartRate != nil || avgHeartRate != nil || maxHeartRate != nil
    }
}

@MainActor
@Observable
final class HeartAnalyticsState {
    let isOverviewMode: Bool

    private(set) var loadState: HeartAnalyticsLoadState = .loading
    private(set) var isRefreshing = false
    private(set) var windowGeneration: UInt64 = 0
    private(set) var selectedDayHRGeneration: UInt64 = 0
    private(set) var revocationEpoch: UInt64 = 0
    private(set) var loadedWindow: HeartAnalyticsWindow?
    private(set) var failedWindow: HeartAnalyticsWindow?
    var selectedWindow: HeartAnalyticsWindow
    var selectedDayDate: Date?

    private(set) var selectedDayHeartRate: SelectedDayHeartRateSummary?
    private(set) var isLoadingSelectedDayHeartRate = false
    private(set) var isForegroundRevalidationPending = false

    var onSilentRevocationPurged: (@MainActor () async -> Void)?

    private let calculator = HeartRecoveryAnalyticsCalculator()
    private let logger = Logger(subsystem: "com.vitalstride", category: "HeartAnalytics")
    private var isRevalidatingInFlight = false
    private var pendingRevalidationWindow: HeartAnalyticsWindow?
    private var lastObservedHRVDayInSession: Date?
    private var lastObservedRHRDayInSession: Date?
    private var lastObservedVO2DayInSession: Date?
    private var lastObservedHRDayInSession: Date?

    init(
        selectedWindow: HeartAnalyticsWindow = .thirtyDays,
        isOverviewMode: Bool = false
    ) {
        self.selectedWindow = isOverviewMode ? .sevenDays : selectedWindow
        self.isOverviewMode = isOverviewMode
    }

    var windowAnalytics: HeartWindowAnalytics? {
        loadState.windowAnalytics
    }

    var observedDays: [HeartDayAnalytics] {
        windowAnalytics?.calendarDays.compactMap(\.day) ?? []
    }

    /// All calendar local days in the active window (inclusive of HR-only or empty days),
    /// allowing users to step to and inspect any day in the window independently of HRV/RHR.
    var selectableCalendarDates: [Date] {
        windowAnalytics?.calendarDays.map(\.dayDate) ?? []
    }

    var selectedDay: HeartDayAnalytics? {
        guard let analytics = windowAnalytics else { return nil }
        if let selectedDayDate {
            if let matched = analytics.calendarDays.compactMap(\.day).first(where: { $0.dayDate == selectedDayDate }) {
                return matched
            }
            if analytics.calendarDays.contains(where: { $0.dayDate == selectedDayDate }) {
                return HeartDayAnalytics(
                    dayDate: selectedDayDate,
                    hrvSDNN: nil,
                    restingHeartRate: nil,
                    minHeartRate: selectedDayHeartRate?.dayDate == selectedDayDate ? selectedDayHeartRate?.minHeartRate : nil,
                    avgHeartRate: selectedDayHeartRate?.dayDate == selectedDayDate ? selectedDayHeartRate?.avgHeartRate : nil,
                    maxHeartRate: selectedDayHeartRate?.dayDate == selectedDayDate ? selectedDayHeartRate?.maxHeartRate : nil,
                    vo2Max: nil,
                    hrvCorridorStatus: .missing,
                    rhrElevatedAboveBaseline: false
                )
            }
        }
        return analytics.latestObservedHRVDay
            ?? analytics.latestObservedRHRDay
            ?? analytics.calendarDays.compactMap(\.day).last
            ?? HeartDayAnalytics(
                dayDate: analytics.todaySlot.dayDate,
                hrvSDNN: nil,
                restingHeartRate: nil,
                minHeartRate: selectedDayHeartRate?.dayDate == analytics.todaySlot.dayDate ? selectedDayHeartRate?.minHeartRate : nil,
                avgHeartRate: selectedDayHeartRate?.dayDate == analytics.todaySlot.dayDate ? selectedDayHeartRate?.avgHeartRate : nil,
                maxHeartRate: selectedDayHeartRate?.dayDate == analytics.todaySlot.dayDate ? selectedDayHeartRate?.maxHeartRate : nil,
                vo2Max: nil,
                hrvCorridorStatus: .missing,
                rhrElevatedAboveBaseline: false
            )
    }

    var canStepToPreviousDay: Bool {
        guard let index = selectedDayIndex else { return false }
        return index > 0
    }

    var canStepToNextDay: Bool {
        guard let index = selectedDayIndex else { return false }
        return index + 1 < selectableCalendarDates.count
    }

    private var selectedDayIndex: Int? {
        guard let currentDate = selectedDayDate ?? selectedDay?.dayDate else { return nil }
        return selectableCalendarDates.firstIndex(where: { $0 == currentDate })
    }

    func stepToPreviousDay() -> Date? {
        guard let index = selectedDayIndex, index > 0 else { return nil }
        let target = selectableCalendarDates[index - 1]
        selectedDayDate = target
        return target
    }

    func stepToNextDay() -> Date? {
        guard let index = selectedDayIndex, index + 1 < selectableCalendarDates.count else { return nil }
        let target = selectableCalendarDates[index + 1]
        selectedDayDate = target
        return target
    }

    func selectDay(near date: Date, calendar: Calendar = .current) -> Date? {
        let dates = selectableCalendarDates
        guard !dates.isEmpty else { return nil }
        let targetDay = calendar.startOfDay(for: date)
        if let exact = dates.first(where: { calendar.isDate($0, inSameDayAs: targetDay) }) {
            selectedDayDate = exact
            return exact
        }
        if let nearest = dates.min(by: {
            abs($0.timeIntervalSince(targetDay)) < abs($1.timeIntervalSince(targetDay))
        }) {
            selectedDayDate = nearest
            return nearest
        }
        return nil
    }

    func resetForAuthorizationRevoked(
        newEpoch: UInt64? = nil,
        persistencePurgeSucceeded: Bool = false
    ) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        } else {
            revocationEpoch &+= 1
        }
        windowGeneration &+= 1
        selectedDayHRGeneration &+= 1
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        loadedWindow = nil
        failedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        pendingRevalidationWindow = nil
        if persistencePurgeSucceeded {
            lastObservedHRVDayInSession = nil
            lastObservedRHRDayInSession = nil
            lastObservedVO2DayInSession = nil
            lastObservedHRDayInSession = nil
        }
        loadState = .empty
    }

    func markLoading() {
        windowGeneration &+= 1
        isRefreshing = false
        failedWindow = nil
        loadState = .loading
    }

    func markEmpty() {
        windowGeneration &+= 1
        selectedDayHRGeneration &+= 1
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        loadedWindow = nil
        failedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        loadState = .empty
    }

    func markError() {
        windowGeneration &+= 1
        isRefreshing = false
        failedWindow = selectedWindow
        loadState = .error
    }

    /// Loads heart and recovery analytics for the active window.
    ///
    /// Strict tiered fetching:
    /// - Overview mode (`isOverviewMode == true`): only fetches `.heartRateVariabilitySDNN`
    ///   and `.restingHeartRate` over `max(7D, 60 completed local days)`. Never fetches
    ///   `.vo2Max` or raw `.heartRate`.
    /// - Detail mode (`isOverviewMode == false`): fetches `.heartRateVariabilitySDNN` and
    ///   `.restingHeartRate` over `max(window, 60 completed local days)` and `.vo2Max` over
    ///   the display window. Raw `.heartRate` is fetched strictly on demand for the single
    ///   selected local day via `loadSelectedDayHeartRate(...)`.
    func load(
        cache: HealthDataCache,
        service: HealthKitService? = nil,
        coordinator: HealthRevocationCoordinator? = nil,
        window: HeartAnalyticsWindow? = nil,
        forceRefresh: Bool = false,
        revalidatingAuthorization: Bool = false,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        let activeWindow: HeartAnalyticsWindow = isOverviewMode ? .sevenDays : (window ?? selectedWindow)
        if !revalidatingAuthorization && isRevalidatingInFlight {
            selectedWindow = activeWindow
            pendingRevalidationWindow = activeWindow
            return
        }

        if let coordinator {
            revocationEpoch = max(revocationEpoch, coordinator.revocationEpoch)
        }

        selectedWindow = activeWindow
        windowGeneration &+= 1
        let capturedWindowGen = windowGeneration
        let capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
        failedWindow = nil

        let hasPopulatedData = loadState.windowAnalytics != nil
        if revalidatingAuthorization {
            isForegroundRevalidationPending = true
        }
        let effectiveRevalidating = revalidatingAuthorization || isForegroundRevalidationPending
        let hydrationUnverified = !(await cache.isHydrationVerified)
        let purgePending = await cache.isPersistencePurgePending

        guard isWindowLoadCurrent(
            capturedWindowGen: capturedWindowGen,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        ) else {
            return
        }

        if purgePending {
            if let coordinator {
                let purged = await coordinator.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "heart_pending_purge_retry"
                )
                if !purged {
                    guard !Task.isCancelled,
                          capturedWindowGen == windowGeneration,
                          coordinator.revocationEpoch == revocationEpoch
                    else {
                        return
                    }
                    loadState = .empty
                    isRefreshing = false
                    return
                }
            } else {
                let purged = await cache.purgeAllReturningSuccess()
                service?.clearAllAnchors()
                guard !Task.isCancelled, capturedWindowGen == windowGeneration else {
                    return
                }
                resetForAuthorizationRevoked(persistencePurgeSucceeded: purged)
                if !purged {
                    return
                }
            }
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
        }

        if effectiveRevalidating || hydrationUnverified {
            loadState = .loading
            isRefreshing = false
            isRevalidatingInFlight = true
        } else if hasPopulatedData {
            isRefreshing = true
        } else {
            loadState = .loading
        }

        defer {
            if (effectiveRevalidating || hydrationUnverified) && capturedWindowGen == windowGeneration {
                isRevalidatingInFlight = false
                if pendingRevalidationWindow == activeWindow {
                    pendingRevalidationWindow = nil
                }
            }
        }

        if let service {
            do {
                let status = try await service.authorizationStatus()
                guard isWindowLoadCurrent(
                    capturedWindowGen: capturedWindowGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                if status != .unnecessary {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        reason: "heart_status_not_unnecessary"
                    )
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                // Transient authorization status error must never trigger a false revocation purge.
                guard isWindowLoadCurrent(
                    capturedWindowGen: capturedWindowGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                handleLoadError(
                    activeWindow: activeWindow,
                    hasPopulatedData: hasPopulatedData,
                    effectiveRevalidating: effectiveRevalidating || hydrationUnverified,
                    error: error
                )
                return
            }

            // Foreground / unverified revalidation must also probe any previously recorded
            // raw `.heartRate` local day using Slice 1's DST-safe `limit = 1` existence probe.
            if (effectiveRevalidating || hydrationUnverified),
               let priorHRDay = await cache.lastObservedDay(for: .heartRate) ?? lastObservedHRDayInSession {
                guard isWindowLoadCurrent(
                    capturedWindowGen: capturedWindowGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                let probeResult: HealthRevocationCoordinator.SampleProbeResult
                if let coordinator {
                    probeResult = await coordinator.probeObservedDay(
                        for: .heartRate,
                        observedDayStart: priorHRDay,
                        cache: cache,
                        calendar: calendar
                    )
                } else {
                    do {
                        let exists = try await cache.hasSamples(
                            for: .heartRate,
                            onLocalDay: priorHRDay,
                            calendar: calendar
                        )
                        probeResult = exists ? .observed : .comparableEmpty
                    } catch is CancellationError {
                        probeResult = .cancelled
                    } catch {
                        probeResult = .failed
                    }
                }
                guard isWindowLoadCurrent(
                    capturedWindowGen: capturedWindowGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                switch probeResult {
                case .comparableEmpty:
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        reason: "heart_foreground_hr_probe_disappearance"
                    )
                    return
                case .cancelled:
                    return
                case .failed:
                    handleLoadError(
                        activeWindow: activeWindow,
                        hasPopulatedData: hasPopulatedData,
                        effectiveRevalidating: effectiveRevalidating || hydrationUnverified,
                        error: HealthKitServiceError.queryFailed(underlying: CancellationError())
                    )
                    return
                case .observed, .incomparableEmpty:
                    break
                }
            }
        }

        let startClock = ContinuousClock.now
        let todayStart = calendar.startOfDay(for: asOf)
        let baselineLookbackDays = max(activeWindow.dayCount, 60 + 1)
        let baselineStart = calendar.date(byAdding: .day, value: -baselineLookbackDays, to: todayStart) ?? todayStart
        let baselineInterval = DateInterval(start: min(baselineStart, asOf), end: asOf)
        let windowStart = calendar.date(byAdding: .day, value: -(activeWindow.dayCount - 1), to: todayStart) ?? todayStart
        let windowInterval = DateInterval(start: min(windowStart, asOf), end: asOf)
        let shouldForceRefresh = forceRefresh || effectiveRevalidating || hydrationUnverified

        do {
            async let hrvFetch: [HealthDataPoint] = shouldForceRefresh
                ? try await cache.refresh(.heartRateVariabilitySDNN, in: baselineInterval)
                : try await cache.data(for: .heartRateVariabilitySDNN, in: baselineInterval)
            async let rhrFetch: [HealthDataPoint] = shouldForceRefresh
                ? try await cache.refresh(.restingHeartRate, in: baselineInterval)
                : try await cache.data(for: .restingHeartRate, in: baselineInterval)

            let hrvPoints = try await hrvFetch
            let rhrPoints = try await rhrFetch

            let vo2FetchOutcome: OptionalFetchOutcome
            if isOverviewMode {
                vo2FetchOutcome = .skipped
            } else {
                vo2FetchOutcome = await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .vo2Max,
                    interval: windowInterval,
                    forceRefresh: shouldForceRefresh
                )
            }
            let vo2Points = vo2FetchOutcome.points

            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }

            if shouldForceRefresh {
                let disappeared = await checkComparableDisappearance(
                    hrvPoints: hrvPoints,
                    rhrPoints: rhrPoints,
                    vo2Outcome: vo2FetchOutcome,
                    baselineInterval: baselineInterval,
                    windowInterval: windowInterval,
                    cache: cache,
                    coordinator: coordinator,
                    asOf: asOf,
                    calendar: calendar
                )
                guard isWindowLoadCurrent(
                    capturedWindowGen: capturedWindowGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                if disappeared {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        reason: "heart_comparable_disappearance"
                    )
                    return
                }
            }

            await recordNonNumericObservationEvidence(
                hrvPoints: hrvPoints,
                rhrPoints: rhrPoints,
                vo2Points: vo2Points,
                cache: cache,
                coordinator: coordinator,
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                asOf: asOf,
                calendar: calendar
            )

            // Re-verify generation AND live global coordinator revocationEpoch after the
            // suspension point above so a reentrant revocation can never be overwritten.
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }

            let analytics = calculator.analyzeWindow(
                hrvPoints: hrvPoints,
                restingHeartRatePoints: rhrPoints,
                heartRatePoints: [],
                vo2MaxPoints: vo2Points,
                window: activeWindow,
                asOf: asOf,
                calendar: calendar
            )

            var hasAnyContent = analytics.hrvObservedDays > 0
                || analytics.rhrObservedDays > 0
                || !analytics.vo2MaxPoints.isEmpty
                || analytics.hrvCorridor.observedDays > 0
                || analytics.rhrCorridor.observedDays > 0

            // Support HR-only local days in Detail mode even when HRV/RHR/VO2Max are absent.
            var initialHRDaySummary: SelectedDayHeartRateSummary?
            let defaultCandidateDay = selectedDayDate
                .flatMap { current in
                    analytics.calendarDays.contains(where: { $0.dayDate == current }) ? current : nil
                }
                ?? analytics.latestObservedHRVDay?.dayDate
                ?? analytics.latestObservedRHRDay?.dayDate
                ?? analytics.calendarDays.compactMap(\.day).last?.dayDate
                ?? analytics.todaySlot.dayDate

            if !isOverviewMode, !hasAnyContent {
                let dayStart = calendar.startOfDay(for: defaultCandidateDay)
                let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
                let intervalEnd = min(nextDayStart, asOf)
                if intervalEnd > dayStart {
                    let candidateHRPoints = try? await cache.fetchDirect(
                        for: .heartRate,
                        in: DateInterval(start: dayStart, end: intervalEnd)
                    )
                    guard isWindowLoadCurrent(
                        capturedWindowGen: capturedWindowGen,
                        capturedRevocationEpoch: capturedRevocationEpoch,
                        coordinator: coordinator
                    ) else {
                        return
                    }
                    if let hrPoints = candidateHRPoints,
                       let summary = calculator.dailyHeartRateSummary(
                           from: hrPoints,
                           onLocalDay: dayStart,
                           asOf: asOf,
                           calendar: calendar
                       ) {
                        hasAnyContent = true
                        initialHRDaySummary = SelectedDayHeartRateSummary(
                            dayDate: dayStart,
                            minHeartRate: summary.min,
                            avgHeartRate: summary.avg,
                            maxHeartRate: summary.max
                        )
                        lastObservedHRDayInSession = dayStart
                        await cache.recordObservedDay(dayStart, for: .heartRate, calendar: calendar)
                        guard isWindowLoadCurrent(
                            capturedWindowGen: capturedWindowGen,
                            capturedRevocationEpoch: capturedRevocationEpoch,
                            coordinator: coordinator
                        ) else {
                            return
                        }
                    }
                }
                // If the default candidate day (typically today) had no HR yet, check whether any
                // earlier local day in the window has raw `.heartRate` using DST-safe limit=1 probes
                // so Detail mode does not hide the day stepper behind `.empty` on HR-only history.
                if !hasAnyContent {
                    for slot in analytics.calendarDays.reversed() where slot.dayDate != dayStart {
                        guard isWindowLoadCurrent(
                            capturedWindowGen: capturedWindowGen,
                            capturedRevocationEpoch: capturedRevocationEpoch,
                            coordinator: coordinator
                        ) else {
                            return
                        }
                        let probeExists = (try? await cache.hasSamples(
                            for: .heartRate,
                            onLocalDay: slot.dayDate,
                            calendar: calendar
                        )) ?? false
                        guard isWindowLoadCurrent(
                            capturedWindowGen: capturedWindowGen,
                            capturedRevocationEpoch: capturedRevocationEpoch,
                            coordinator: coordinator
                        ) else {
                            return
                        }
                        if probeExists {
                            let historicalStart = calendar.startOfDay(for: slot.dayDate)
                            let historicalNext = calendar.date(byAdding: .day, value: 1, to: historicalStart) ?? historicalStart
                            let historicalEnd = min(historicalNext, asOf)
                            if historicalEnd > historicalStart,
                               let hrPoints = try? await cache.fetchDirect(
                                   for: .heartRate,
                                   in: DateInterval(start: historicalStart, end: historicalEnd)
                               ) {
                                guard isWindowLoadCurrent(
                                    capturedWindowGen: capturedWindowGen,
                                    capturedRevocationEpoch: capturedRevocationEpoch,
                                    coordinator: coordinator
                                ) else {
                                    return
                                }
                                if let summary = calculator.dailyHeartRateSummary(
                                    from: hrPoints,
                                    onLocalDay: historicalStart,
                                    asOf: asOf,
                                    calendar: calendar
                                ) {
                                    hasAnyContent = true
                                    initialHRDaySummary = SelectedDayHeartRateSummary(
                                        dayDate: historicalStart,
                                        minHeartRate: summary.min,
                                        avgHeartRate: summary.avg,
                                        maxHeartRate: summary.max
                                    )
                                    selectedDayDate = historicalStart
                                    lastObservedHRDayInSession = historicalStart
                                    await cache.recordObservedDay(historicalStart, for: .heartRate, calendar: calendar)
                                    guard isWindowLoadCurrent(
                                        capturedWindowGen: capturedWindowGen,
                                        capturedRevocationEpoch: capturedRevocationEpoch,
                                        coordinator: coordinator
                                    ) else {
                                        return
                                    }
                                }
                            }
                            if hasAnyContent {
                                break
                            }
                        }
                    }
                }
            }

            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }

            if !hasAnyContent {
                loadedWindow = activeWindow
                selectedDayDate = nil
                selectedDayHeartRate = nil
                loadState = .empty
            } else {
                loadedWindow = activeWindow
                if let currentSelected = selectedDayDate,
                   analytics.calendarDays.contains(where: { $0.dayDate == currentSelected }) {
                    selectedDayDate = currentSelected
                } else {
                    selectedDayDate = analytics.latestObservedHRVDay?.dayDate
                        ?? analytics.latestObservedRHRDay?.dayDate
                        ?? analytics.calendarDays.compactMap(\.day).last?.dayDate
                        ?? defaultCandidateDay
                }
                if let initialHRDaySummary {
                    selectedDayHeartRate = initialHRDaySummary
                    isLoadingSelectedDayHeartRate = false
                }
                loadState = .populated(analytics)
            }

            if effectiveRevalidating || hydrationUnverified {
                isForegroundRevalidationPending = false
            }
            failedWindow = nil
            isRefreshing = false

            if (effectiveRevalidating || hydrationUnverified),
               let followUpWindow = pendingRevalidationWindow,
               followUpWindow != activeWindow {
                pendingRevalidationWindow = nil
                isRevalidatingInFlight = false
                await load(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    window: followUpWindow,
                    forceRefresh: forceRefresh,
                    revalidatingAuthorization: false,
                    asOf: asOf,
                    calendar: calendar
                )
                return
            }

            if !isOverviewMode, initialHRDaySummary == nil, let dayToLoad = selectedDayDate {
                await loadSelectedDayHeartRate(
                    dayDate: dayToLoad,
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    asOf: asOf,
                    calendar: calendar
                )
            }

            let elapsed = ContinuousClock.now - startClock
            let ms = elapsed.components.seconds * 1_000
                + elapsed.components.attoseconds / 1_000_000_000_000_000
            logger.info(
                "heart_load_complete window_days=\(activeWindow.dayCount) hrv_obs=\(analytics.hrvObservedDays) rhr_obs=\(analytics.rhrObservedDays) ms=\(ms)"
            )
        } catch is CancellationError {
            return
        } catch {
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
            handleLoadError(
                activeWindow: activeWindow,
                hasPopulatedData: hasPopulatedData,
                effectiveRevalidating: effectiveRevalidating || hydrationUnverified,
                error: error
            )
        }
    }

    /// Fetches raw `.heartRate` strictly for a single local calendar day via uncached
    /// `cache.fetchDirect`, isolated by `selectedDayHRGeneration` so switching days never
    /// cancels or restarts multi-period window loads.
    func loadSelectedDayHeartRate(
        dayDate: Date,
        cache: HealthDataCache,
        service: HealthKitService? = nil,
        coordinator: HealthRevocationCoordinator? = nil,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        guard !isOverviewMode else { return }
        selectedDayHRGeneration &+= 1
        let capturedHRGen = selectedDayHRGeneration
        let capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
        let dayStart = calendar.startOfDay(for: dayDate)
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let intervalEnd = min(nextDayStart, asOf)
        guard intervalEnd > dayStart else {
            selectedDayHeartRate = SelectedDayHeartRateSummary(
                dayDate: dayStart,
                minHeartRate: nil,
                avgHeartRate: nil,
                maxHeartRate: nil
            )
            isLoadingSelectedDayHeartRate = false
            return
        }

        isLoadingSelectedDayHeartRate = true
        let interval = DateInterval(start: dayStart, end: intervalEnd)

        do {
            let points = try await cache.fetchDirect(for: .heartRate, in: interval)
            guard isSelectedDayHRLoadCurrent(
                capturedHRGen: capturedHRGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }

            if points.isEmpty {
                let persistedHRDay = await cache.lastObservedDay(for: .heartRate)
                guard isSelectedDayHRLoadCurrent(
                    capturedHRGen: capturedHRGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
                if let priorDay = persistedHRDay ?? lastObservedHRDayInSession,
                   calendar.isDate(priorDay, inSameDayAs: dayStart) {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        reason: "heart_single_day_hr_disappearance"
                    )
                    return
                }
            }

            if !points.isEmpty {
                lastObservedHRDayInSession = dayStart
                await cache.recordObservedDay(dayStart, for: .heartRate, calendar: calendar)
                guard isSelectedDayHRLoadCurrent(
                    capturedHRGen: capturedHRGen,
                    capturedRevocationEpoch: capturedRevocationEpoch,
                    coordinator: coordinator
                ) else {
                    return
                }
            }

            let summary = calculator.dailyHeartRateSummary(
                from: points,
                onLocalDay: dayStart,
                asOf: asOf,
                calendar: calendar
            )
            selectedDayHeartRate = SelectedDayHeartRateSummary(
                dayDate: dayStart,
                minHeartRate: summary?.min,
                avgHeartRate: summary?.avg,
                maxHeartRate: summary?.max
            )
            isLoadingSelectedDayHeartRate = false
        } catch is CancellationError {
            return
        } catch {
            guard isSelectedDayHRLoadCurrent(
                capturedHRGen: capturedHRGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
            selectedDayHeartRate = SelectedDayHeartRateSummary(
                dayDate: dayStart,
                minHeartRate: nil,
                avgHeartRate: nil,
                maxHeartRate: nil
            )
            isLoadingSelectedDayHeartRate = false
            logger.error("heart_day_hr_failed reason=\(error.localizedDescription)")
        }
    }

    func revalidateOnForeground(
        cache: HealthDataCache,
        service: HealthKitService? = nil,
        coordinator: HealthRevocationCoordinator? = nil,
        window: HeartAnalyticsWindow? = nil,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        await load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: window,
            forceRefresh: true,
            revalidatingAuthorization: true,
            asOf: asOf,
            calendar: calendar
        )
    }

    // MARK: - Helpers

    private enum OptionalFetchOutcome: Sendable {
        case loaded([HealthDataPoint])
        case failed
        case cancelled
        case skipped

        var points: [HealthDataPoint] {
            if case .loaded(let points) = self { return points }
            return []
        }
    }

    private func currentEffectiveRevocationEpoch(
        coordinator: HealthRevocationCoordinator?
    ) -> UInt64 {
        max(revocationEpoch, coordinator?.revocationEpoch ?? 0)
    }

    private func isWindowLoadCurrent(
        capturedWindowGen: UInt64,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled,
              capturedWindowGen == windowGeneration,
              capturedRevocationEpoch == revocationEpoch else {
            return false
        }
        if let coordinator, coordinator.revocationEpoch != capturedRevocationEpoch {
            return false
        }
        return true
    }

    private func isSelectedDayHRLoadCurrent(
        capturedHRGen: UInt64,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled,
              capturedHRGen == selectedDayHRGeneration,
              capturedRevocationEpoch == revocationEpoch else {
            return false
        }
        if let coordinator, coordinator.revocationEpoch != capturedRevocationEpoch {
            return false
        }
        return true
    }

    private func performRevocation(
        cache: HealthDataCache,
        service: HealthKitService?,
        coordinator: HealthRevocationCoordinator?,
        reason: String
    ) async {
        if let coordinator {
            let purged = await coordinator.triggerRevocation(
                cache: cache,
                service: service,
                reason: reason
            )
            resetForAuthorizationRevoked(
                newEpoch: coordinator.revocationEpoch,
                persistencePurgeSucceeded: purged
            )
        } else {
            let purged = await cache.purgeAllReturningSuccess()
            service?.clearAllAnchors()
            resetForAuthorizationRevoked(persistencePurgeSucceeded: purged)
        }
        await onSilentRevocationPurged?()
        logger.info("heart_revocation_purged reason=\(reason)")
    }

    private func checkComparableDisappearance(
        hrvPoints: [HealthDataPoint],
        rhrPoints: [HealthDataPoint],
        vo2Outcome: OptionalFetchOutcome,
        baselineInterval: DateInterval,
        windowInterval: DateInterval,
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator?,
        asOf: Date,
        calendar: Calendar
    ) async -> Bool {
        if await isComparableDisappearance(
            sampleType: .heartRateVariabilitySDNN,
            freshPoints: hrvPoints,
            interval: baselineInterval,
            sessionObservedDay: lastObservedHRVDayInSession,
            cache: cache,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        ) {
            return true
        }
        if await isComparableDisappearance(
            sampleType: .restingHeartRate,
            freshPoints: rhrPoints,
            interval: baselineInterval,
            sessionObservedDay: lastObservedRHRDayInSession,
            cache: cache,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        ) {
            return true
        }
        if !isOverviewMode,
           case .loaded(let vo2Points) = vo2Outcome,
           await isComparableDisappearance(
               sampleType: .vo2Max,
               freshPoints: vo2Points,
               interval: windowInterval,
               sessionObservedDay: lastObservedVO2DayInSession,
               cache: cache,
               coordinator: coordinator,
               asOf: asOf,
               calendar: calendar
           ) {
            return true
        }
        return false
    }

    private func isComparableDisappearance(
        sampleType: HealthSampleType,
        freshPoints: [HealthDataPoint],
        interval: DateInterval,
        sessionObservedDay: Date?,
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator?,
        asOf: Date,
        calendar: Calendar
    ) async -> Bool {
        guard freshPoints.isEmpty else { return false }
        if let coordinator {
            if await coordinator.shouldTriggerComparableRevocation(
                for: sampleType,
                freshPoints: freshPoints,
                queriedInterval: interval,
                cache: cache,
                asOf: asOf,
                calendar: calendar
            ) {
                return true
            }
        } else if let persistedDay = await cache.lastObservedDay(for: sampleType) {
            let dayStart = calendar.startOfDay(for: persistedDay)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
            let requiredEnd = min(dayEnd, asOf)
            if interval.start <= dayStart && interval.end >= requiredEnd {
                return true
            }
        }
        if let sessionObservedDay {
            let dayStart = calendar.startOfDay(for: sessionObservedDay)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
            let requiredEnd = min(dayEnd, asOf)
            return interval.start <= dayStart && interval.end >= requiredEnd
        }
        return false
    }

    private func recordNonNumericObservationEvidence(
        hrvPoints: [HealthDataPoint],
        rhrPoints: [HealthDataPoint],
        vo2Points: [HealthDataPoint],
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator?,
        capturedWindowGen: UInt64,
        capturedRevocationEpoch: UInt64,
        asOf: Date,
        calendar: Calendar
    ) async {
        guard isWindowLoadCurrent(
            capturedWindowGen: capturedWindowGen,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        ) else {
            return
        }
        if let latestHRV = hrvPoints
            .filter({ $0.startDate <= asOf && $0.value.isFinite && (1.0...300.0).contains($0.value) })
            .map(\.startDate)
            .max() {
            let dayStart = calendar.startOfDay(for: latestHRV)
            lastObservedHRVDayInSession = dayStart
            await cache.recordObservedDay(dayStart, for: .heartRateVariabilitySDNN, calendar: calendar)
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
        }
        if let latestRHR = rhrPoints
            .filter({ $0.startDate <= asOf && $0.value.isFinite && (25.0...220.0).contains($0.value) })
            .map(\.startDate)
            .max() {
            let dayStart = calendar.startOfDay(for: latestRHR)
            lastObservedRHRDayInSession = dayStart
            await cache.recordObservedDay(dayStart, for: .restingHeartRate, calendar: calendar)
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
        }
        if !isOverviewMode,
           let latestVO2 = vo2Points
               .filter({ $0.startDate <= asOf && $0.value.isFinite && $0.value > 0 })
               .map(\.startDate)
               .max() {
            let dayStart = calendar.startOfDay(for: latestVO2)
            lastObservedVO2DayInSession = dayStart
            await cache.recordObservedDay(dayStart, for: .vo2Max, calendar: calendar)
        }
    }

    private func handleLoadError(
        activeWindow: HeartAnalyticsWindow,
        hasPopulatedData: Bool,
        effectiveRevalidating: Bool,
        error: any Error
    ) {
        isRefreshing = false
        logger.error("heart_load_failed window_days=\(activeWindow.dayCount) reason=\(error.localizedDescription)")
        if effectiveRevalidating {
            let retryWindow = pendingRevalidationWindow ?? activeWindow
            pendingRevalidationWindow = nil
            selectedWindow = retryWindow
            loadedWindow = nil
            selectedDayDate = nil
            selectedDayHeartRate = nil
            failedWindow = retryWindow
            loadState = .error
        } else if hasPopulatedData, let loadedWindow, loadedWindow != activeWindow {
            selectedWindow = loadedWindow
            failedWindow = activeWindow
        } else if !hasPopulatedData {
            failedWindow = activeWindow
            loadState = .error
        } else {
            failedWindow = activeWindow
        }
    }

    private nonisolated static func fetchOptionalPoints(
        cache: HealthDataCache,
        type: HealthSampleType,
        interval: DateInterval,
        forceRefresh: Bool
    ) async -> OptionalFetchOutcome {
        do {
            let points = forceRefresh
                ? try await cache.refresh(type, in: interval)
                : try await cache.data(for: type, in: interval)
            return .loaded(points)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }
}

// MARK: - Deterministic Formatting & Local Narrative Helpers

enum HeartPillCategory: Equatable, Sendable {
    case success
    case primary
    case warning
    case danger
}

enum HeartAnalyticsFormatter {
    static func milliseconds(_ value: Double) -> String {
        "\(Int(value.rounded())) ms"
    }

    static func signedMilliseconds(_ delta: Double) -> String {
        let rounded = Int(delta.rounded())
        if rounded > 0 {
            return "+\(rounded) ms"
        }
        return "\(rounded) ms"
    }

    static func bpm(_ value: Double) -> String {
        "\(Int(value.rounded())) bpm"
    }

    static func signedBPM(_ delta: Double) -> String {
        let rounded = Int(delta.rounded())
        if rounded > 0 {
            return "+\(rounded) bpm"
        }
        return "\(rounded) bpm"
    }

    static func vo2Max(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    static func signedVO2Delta(_ delta: Double) -> String {
        String(format: "%+.1f", delta)
    }

    static func dayTitle(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().weekday(.abbreviated))
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month().day())
    }

    static func corridorBadge(for status: HeartCorridorStatus) -> (label: String, tone: HeartPillCategory) {
        switch status {
        case .above:
            return (
                String(localized: "heart_corridor_status_above", defaultValue: "Above corridor", comment: "HRV above 60-day personal corridor"),
                .success
            )
        case .within:
            return (
                String(localized: "heart_corridor_status_within", defaultValue: "In corridor", comment: "HRV within 60-day personal corridor"),
                .primary
            )
        case .below:
            return (
                String(localized: "heart_corridor_status_below", defaultValue: "Below corridor", comment: "HRV below 60-day personal corridor"),
                .warning
            )
        case .baselineBuilding:
            return (
                String(localized: "heart_corridor_status_building", defaultValue: "Building baseline", comment: "60-day HRV baseline still collecting required days"),
                .primary
            )
        case .missing:
            return (
                String(localized: "heart_corridor_status_missing", defaultValue: "No record today", comment: "No HRV record for today"),
                .warning
            )
        }
    }
}

/// Purely local, deterministic heart recovery interpretation engine.
/// Produces structured copy solely from `HeartWindowAnalytics` with zero remote AI
/// providers and zero network access.
enum HeartLocalNarrativeBuilder {
    struct InsightItem: Identifiable, Equatable, Sendable {
        let id: String
        let icon: String
        let title: String
        let detail: String
    }

    static func buildInsights(from analytics: HeartWindowAnalytics) -> [InsightItem] {
        var items: [InsightItem] = []

        if analytics.hrvCorridor.isAvailable,
           let lower = analytics.hrvCorridor.lowerBound,
           let upper = analytics.hrvCorridor.upperBound {
            let rangeText = "\(Int(lower.rounded()))–\(Int(upper.rounded())) ms"
            if let latest = analytics.latestObservedHRVDay, let hrv = latest.hrvSDNN {
                let statusText = HeartAnalyticsFormatter.corridorBadge(for: latest.hrvCorridorStatus).label
                items.append(
                    InsightItem(
                        id: "hrv_corridor",
                        icon: "waveform.path.ecg",
                        title: String(localized: "heart_local_hrv_title", defaultValue: "HRV Personal Corridor", comment: "Local HRV corridor insight title"),
                        detail: String(
                            localized: "heart_local_hrv_detail",
                            defaultValue: "Latest HRV is \(HeartAnalyticsFormatter.milliseconds(hrv)) (\(statusText)) against your 60-day corridor of \(rangeText).",
                            comment: "Local HRV corridor insight body"
                        )
                    )
                )
            }
        } else {
            let observed = analytics.hrvCorridor.observedDays
            let required = analytics.hrvCorridor.requiredDays
            items.append(
                InsightItem(
                    id: "hrv_building",
                    icon: "clock.badge.checkmark",
                    title: String(localized: "heart_local_baseline_title", defaultValue: "60-Day Baseline Progress", comment: "Local baseline progress title"),
                    detail: String(
                        localized: "heart_local_baseline_detail",
                        defaultValue: "Collected \(observed) of \(required) observed days in the past 60 completed days. The personal corridor unlocks automatically once \(required) days are recorded.",
                        comment: "Local baseline progress detail"
                    )
                )
            )
        }

        if let latestRHRDay = analytics.latestObservedRHRDay,
           let rhr = latestRHRDay.restingHeartRate {
            if latestRHRDay.rhrElevatedAboveBaseline, let upper = analytics.rhrCorridor.upperBound {
                items.append(
                    InsightItem(
                        id: "rhr_elevated",
                        icon: "heart.fill",
                        title: String(localized: "heart_local_rhr_elevated_title", defaultValue: "Resting Heart Rate Above +1 SD", comment: "Local elevated RHR title"),
                        detail: String(
                            localized: "heart_local_rhr_elevated_detail",
                            defaultValue: "Latest resting heart rate (\(HeartAnalyticsFormatter.bpm(rhr))) is above your 60-day upper reference (\(HeartAnalyticsFormatter.bpm(upper))).",
                            comment: "Local elevated RHR detail"
                        )
                    )
                )
            } else {
                items.append(
                    InsightItem(
                        id: "rhr_steady",
                        icon: "heart.fill",
                        title: String(localized: "heart_local_rhr_steady_title", defaultValue: "Resting Heart Rate", comment: "Local steady RHR title"),
                        detail: String(
                            localized: "heart_local_rhr_steady_detail",
                            defaultValue: "Latest resting heart rate is \(HeartAnalyticsFormatter.bpm(rhr)) with \(analytics.rhrObservedDays) observed days in the selected window.",
                            comment: "Local steady RHR detail"
                        )
                    )
                )
            }
        }

        if let latestVO2 = analytics.latestVO2Max {
            let deltaSuffix: String
            if let delta = analytics.vo2MaxWindowDelta {
                deltaSuffix = String(
                    localized: "heart_local_vo2_delta_suffix",
                    defaultValue: " (\(HeartAnalyticsFormatter.signedVO2Delta(delta)) in window)",
                    comment: "Local VO2Max delta suffix"
                )
            } else {
                deltaSuffix = ""
            }
            items.append(
                InsightItem(
                    id: "vo2max",
                    icon: "lungs.fill",
                    title: String(localized: "heart_local_vo2_title", defaultValue: "Cardio Fitness (VO₂Max)", comment: "Local VO2Max title"),
                    detail: String(
                        localized: "heart_local_vo2_detail",
                        defaultValue: "Latest VO₂Max is \(HeartAnalyticsFormatter.vo2Max(latestVO2.value)) mL/kg·min\(deltaSuffix) across \(analytics.vo2MaxPoints.count) recorded samples.",
                        comment: "Local VO2Max detail"
                    )
                )
            )
        }

        return items
    }
}

// MARK: - Preview Fixtures

extension HeartAnalyticsState {
    static func previewPopulated(
        window: HeartAnalyticsWindow = .sevenDays,
        isOverviewMode: Bool = false,
        todayMissing: Bool = false
    ) -> HeartAnalyticsState {
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        var hrvPoints: [HealthDataPoint] = []
        var rhrPoints: [HealthDataPoint] = []
        var vo2Points: [HealthDataPoint] = []

        for offset in 0..<24 {
            if offset == 0 && todayMissing { continue }
            if offset == 3 { continue }
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let sampleTime = day.addingTimeInterval(7 * 3_600)
            hrvPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .heartRateVariabilitySDNN,
                    startDate: sampleTime,
                    endDate: sampleTime.addingTimeInterval(60),
                    value: 62.0 + Double((offset * 7) % 18) - 6.0,
                    unit: "ms",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
            rhrPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .restingHeartRate,
                    startDate: sampleTime,
                    endDate: sampleTime.addingTimeInterval(60),
                    value: 52.0 + Double(offset % 6),
                    unit: "bpm",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
            if offset % 5 == 0 {
                vo2Points.append(
                    HealthDataPoint(
                        id: UUID(),
                        sampleType: .vo2Max,
                        startDate: sampleTime.addingTimeInterval(10 * 3_600),
                        endDate: sampleTime.addingTimeInterval(10 * 3_600 + 60),
                        value: 46.5 + Double(24 - offset) * 0.08,
                        unit: "mL/kg·min",
                        sleepStage: nil,
                        sourceName: "Apple Watch"
                    )
                )
            }
        }

        let calculator = HeartRecoveryAnalyticsCalculator()
        let analytics = calculator.analyzeWindow(
            hrvPoints: hrvPoints,
            restingHeartRatePoints: rhrPoints,
            heartRatePoints: [],
            vo2MaxPoints: isOverviewMode ? [] : vo2Points,
            window: window,
            asOf: now,
            calendar: calendar
        )

        let state = HeartAnalyticsState(selectedWindow: window, isOverviewMode: isOverviewMode)
        state.loadState = .populated(analytics)
        state.loadedWindow = window
        state.selectedDayDate = analytics.latestObservedHRVDay?.dayDate
        if !isOverviewMode, let selected = state.selectedDayDate {
            state.selectedDayHeartRate = SelectedDayHeartRateSummary(
                dayDate: selected,
                minHeartRate: 49,
                avgHeartRate: 68,
                maxHeartRate: 142
            )
        }
        return state
    }

    static func previewEmpty(isOverviewMode: Bool = false) -> HeartAnalyticsState {
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: isOverviewMode)
        state.loadState = .empty
        return state
    }
}
