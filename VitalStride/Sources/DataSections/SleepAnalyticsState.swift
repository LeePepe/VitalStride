import Foundation
import HealthKitService
import Observation
import OSLog

enum SleepAnalyticsWindow: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90

    var id: Int { rawValue }
    var days: Int { rawValue }

    var localizedShortLabel: String {
        switch self {
        case .sevenDays:
            String(localized: "sleep_window_7d", defaultValue: "7D", comment: "7-day sleep window")
        case .thirtyDays:
            String(localized: "sleep_window_30d", defaultValue: "30D", comment: "30-day sleep window")
        case .ninetyDays:
            String(localized: "sleep_window_90d", defaultValue: "90D", comment: "90-day sleep window")
        }
    }
}

enum SleepAnalyticsLoadState: Equatable, Sendable {
    case loading
    case empty
    case error
    case populated(SleepWindowAnalytics)

    var windowAnalytics: SleepWindowAnalytics? {
        if case .populated(let analytics) = self {
            return analytics
        }
        return nil
    }
}

@MainActor
@Observable
final class SleepAnalyticsState {
    let isOverviewMode: Bool

    private(set) var loadState: SleepAnalyticsLoadState = .loading
    private(set) var isRefreshing = false
    private(set) var loadGeneration: UInt64 = 0
    private(set) var loadedWindow: SleepAnalyticsWindow?
    private(set) var failedWindow: SleepAnalyticsWindow?
    var selectedWindow: SleepAnalyticsWindow
    var selectedNightDate: Date?
    var onSilentRevocationPurged: (@MainActor () async -> Void)?

    private let calculator = SleepAnalyticsCalculator()
    private let logger = Logger(subsystem: "com.vitalstride", category: "SleepAnalytics")
    private(set) var hasUnpurgedSleepData = false
    private(set) var isForegroundRevalidationPending = false
    private var isRevalidatingInFlight = false
    private var pendingRevalidationWindow: SleepAnalyticsWindow?
    private var lastObservedSleepDayInSession: Date?

    init(
        selectedWindow: SleepAnalyticsWindow = .sevenDays,
        isOverviewMode: Bool = false
    ) {
        self.selectedWindow = selectedWindow
        self.isOverviewMode = isOverviewMode
    }

    var windowAnalytics: SleepWindowAnalytics? {
        loadState.windowAnalytics
    }

    var observedNights: [SleepNightAnalytics] {
        windowAnalytics?.observedNights ?? []
    }

    var selectedNight: SleepNightAnalytics? {
        guard let analytics = windowAnalytics else { return nil }
        if let selectedNightDate,
           let matched = analytics.observedNights.first(where: { $0.nightDate == selectedNightDate }) {
            return matched
        }
        return analytics.observedNights.last
    }

    var canStepToPreviousNight: Bool {
        guard let currentIndex = selectedNightIndex else { return false }
        return currentIndex > 0
    }

    var canStepToNextNight: Bool {
        guard let currentIndex = selectedNightIndex else { return false }
        return currentIndex + 1 < observedNights.count
    }

    private var selectedNightIndex: Int? {
        guard let current = selectedNight else { return nil }
        return observedNights.firstIndex(where: { $0.nightDate == current.nightDate })
    }

    func stepToPreviousNight() {
        guard let index = selectedNightIndex, index > 0 else { return }
        selectedNightDate = observedNights[index - 1].nightDate
    }

    func stepToNextNight() {
        guard let index = selectedNightIndex, index + 1 < observedNights.count else { return }
        selectedNightDate = observedNights[index + 1].nightDate
    }

    func selectNight(near date: Date, calendar: Calendar = .current) {
        let nights = observedNights
        guard !nights.isEmpty else { return }
        let targetDay = calendar.startOfDay(for: date)
        if let exact = nights.first(where: { calendar.isDate($0.nightDate, inSameDayAs: targetDay) }) {
            selectedNightDate = exact.nightDate
            return
        }
        if let nearest = nights.min(by: {
            abs($0.nightDate.timeIntervalSince(targetDay)) < abs($1.nightDate.timeIntervalSince(targetDay))
        }) {
            selectedNightDate = nearest.nightDate
        }
    }

    func resetForAuthorizationRevoked(persistencePurgeSucceeded: Bool = false) {
        loadGeneration &+= 1
        isRefreshing = false
        loadedWindow = nil
        failedWindow = nil
        selectedNightDate = nil
        if persistencePurgeSucceeded {
            hasUnpurgedSleepData = false
            lastObservedSleepDayInSession = nil
        }
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        pendingRevalidationWindow = nil
        loadState = .empty
    }

    func markLoading() {
        loadGeneration &+= 1
        isRefreshing = false
        failedWindow = nil
        loadState = .loading
    }

    func markEmpty() {
        loadGeneration &+= 1
        isRefreshing = false
        loadedWindow = nil
        failedWindow = nil
        selectedNightDate = nil
        loadState = .empty
    }

    func markError() {
        loadGeneration &+= 1
        isRefreshing = false
        failedWindow = selectedWindow
        loadState = .error
    }

    func load(
        cache: HealthDataCache,
        service: HealthKitService? = nil,
        coordinator: HealthRevocationCoordinator? = nil,
        window: SleepAnalyticsWindow? = nil,
        targetDuration: TimeInterval = SleepAnalyticsCalculator.defaultTargetSleepDuration,
        forceRefresh: Bool = false,
        revalidatingAuthorization: Bool = false,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        let activeWindow = window ?? selectedWindow
        if !revalidatingAuthorization && isRevalidatingInFlight {
            // Preserve the user's newly selected window while letting the active foreground
            // revalidation complete without preemption; the active revalidation will re-run
            // for this window once authorization is confirmed.
            selectedWindow = activeWindow
            pendingRevalidationWindow = activeWindow
            return
        }
        selectedWindow = activeWindow
        loadGeneration &+= 1
        let generation = loadGeneration
        let capturedRevocationEpoch = coordinator?.revocationEpoch ?? 0
        failedWindow = nil

        let hasPopulatedData = loadState.windowAnalytics != nil
        if hasPopulatedData {
            hasUnpurgedSleepData = true
        }
        if revalidatingAuthorization {
            isForegroundRevalidationPending = true
        }
        let effectiveRevalidating = revalidatingAuthorization || isForegroundRevalidationPending
        if effectiveRevalidating {
            // Foreground/auth revalidation must never leave potentially revoked data on screen
            // while live HealthKit authorization and fresh samples are being verified.
            loadState = .loading
            isRefreshing = false
            isRevalidatingInFlight = true
        } else if hasPopulatedData {
            isRefreshing = true
        } else {
            loadState = .loading
        }
        defer {
            if effectiveRevalidating && generation == loadGeneration {
                isRevalidatingInFlight = false
                if pendingRevalidationWindow == activeWindow {
                    pendingRevalidationWindow = nil
                }
            }
        }

        if let service {
            let authResult = await Self.verifySleepReadAccess(
                cache: cache,
                service: service,
                coordinator: coordinator
            )
            guard !Task.isCancelled,
                  generation == loadGeneration,
                  (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
            else { return }
            switch authResult {
            case .authorized:
                break
            case .revoked(let purgeSucceeded):
                resetForAuthorizationRevoked(persistencePurgeSucceeded: purgeSucceeded)
                await onSilentRevocationPurged?()
                logger.info("auth_revoked_cleared window_days=\(activeWindow.days)")
                return
            case .indeterminate(let error):
                isRefreshing = false
                logger.error("auth_check_indeterminate window_days=\(activeWindow.days)")
                if effectiveRevalidating {
                    let retryWindow = pendingRevalidationWindow ?? activeWindow
                    pendingRevalidationWindow = nil
                    selectedWindow = retryWindow
                    loadedWindow = nil
                    selectedNightDate = nil
                    failedWindow = retryWindow
                    loadState = .error
                } else if !hasPopulatedData {
                    failedWindow = activeWindow
                    loadState = .error
                } else {
                    failedWindow = activeWindow
                }
                _ = error
                return
            }
        }

        let startClock = ContinuousClock.now
        let anchorEnd = SleepAnalyticsCalculator.latestCompletedNightAnchor(asOf: asOf, calendar: calendar)
        let sleepLookbackDays = max(activeWindow.days, 14) + 1
        let physiologyLookbackDays = activeWindow.days + 1

        let sleepStart = calendar.date(byAdding: .day, value: -sleepLookbackDays, to: anchorEnd) ?? anchorEnd
        let physiologyStart = calendar.date(byAdding: .day, value: -physiologyLookbackDays, to: anchorEnd) ?? anchorEnd
        let sleepInterval = DateInterval(start: min(sleepStart, asOf), end: asOf)
        let physiologyInterval = DateInterval(start: min(physiologyStart, asOf), end: asOf)
        let shouldForceRefresh = forceRefresh || effectiveRevalidating

        do {
            let sleepPoints: [HealthDataPoint] = shouldForceRefresh
                ? try await cache.refresh(.sleepAnalysis, in: sleepInterval)
                : try await cache.data(for: .sleepAnalysis, in: sleepInterval)

            guard !Task.isCancelled,
                  generation == loadGeneration,
                  (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
            else { return }

            // Apple HealthKit reports silent read revocation by returning an empty sample list
            // with no error. Only trigger comparable revocation when the queried interval
            // actually covers a previously observed sleep day (or when no day metadata exists
            // yet during legacy in-session revalidation) so switching to an incomparable
            // blank short window never triggers a false purge.
            if shouldForceRefresh, sleepPoints.isEmpty, hasUnpurgedSleepData {
                let isComparable: Bool
                if let priorDay = await cache.lastObservedDay(for: .sleepAnalysis) ?? lastObservedSleepDayInSession {
                    let dayStart = calendar.startOfDay(for: priorDay)
                    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
                    let requiredEnd = min(dayEnd, asOf)
                    isComparable = sleepInterval.start <= dayStart && sleepInterval.end >= requiredEnd
                } else {
                    isComparable = true
                }
                guard !Task.isCancelled,
                      generation == loadGeneration,
                      (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
                else { return }
                if isComparable {
                    let purgeSucceeded: Bool
                    if let coordinator {
                        purgeSucceeded = await coordinator.triggerRevocation(
                            cache: cache,
                            service: service,
                            reason: "sleep_silent_revocation"
                        )
                    } else {
                        purgeSucceeded = await cache.purgeAllReturningSuccess()
                        service?.clearAllAnchors()
                    }
                    guard !Task.isCancelled, generation == loadGeneration else { return }
                    resetForAuthorizationRevoked(persistencePurgeSucceeded: purgeSucceeded)
                    await onSilentRevocationPurged?()
                    logger.info("silent_revocation_purged window_days=\(activeWindow.days)")
                    return
                }
            }

            // Overview card only renders sleep duration, 7-day trend, and sleep debt — skip
            // raw `.heartRate` and `.heartRateVariabilitySDNN` fetches on the Overview path.
            let heartRatePoints: [HealthDataPoint]
            let hrvPoints: [HealthDataPoint]
            if isOverviewMode {
                heartRatePoints = []
                hrvPoints = []
            } else {
                heartRatePoints = await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .heartRate,
                    interval: physiologyInterval,
                    forceRefresh: shouldForceRefresh
                )
                hrvPoints = await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .heartRateVariabilitySDNN,
                    interval: physiologyInterval,
                    forceRefresh: shouldForceRefresh
                )
            }

            guard !Task.isCancelled,
                  generation == loadGeneration,
                  (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
            else { return }

            let analytics = calculator.analyzeWindow(
                windowDays: activeWindow.days,
                sleepPoints: sleepPoints,
                heartRatePoints: heartRatePoints,
                hrvPoints: hrvPoints,
                targetDuration: targetDuration,
                asOf: asOf,
                calendar: calendar
            )

            let hasWindowOrDebtData = analytics.observedCount > 0 || analytics.debt.observedNightCount14d > 0
            if !hasWindowOrDebtData {
                loadedWindow = activeWindow
                selectedNightDate = nil
                loadState = .empty
            } else {
                // Record the actual sample startDate's local calendar day rather than the 18:00
                // night anchor so post-midnight sleep samples (e.g., 00:30–07:00) match single-day
                // HealthKit startDate probes without false disappearance.
                if let latestSleepSampleStart = sleepPoints
                    .filter({ $0.startDate <= asOf })
                    .map(\.startDate)
                    .max() {
                    let sampleDayStart = calendar.startOfDay(for: latestSleepSampleStart)
                    await cache.recordObservedDay(sampleDayStart, for: .sleepAnalysis, calendar: calendar)
                    guard !Task.isCancelled,
                          generation == loadGeneration,
                          (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
                    else { return }
                    lastObservedSleepDayInSession = sampleDayStart
                } else if let latestNight = analytics.observedNights.last {
                    await cache.recordObservedDay(latestNight.nightDate, for: .sleepAnalysis, calendar: calendar)
                    guard !Task.isCancelled,
                          generation == loadGeneration,
                          (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
                    else { return }
                    lastObservedSleepDayInSession = latestNight.nightDate
                }
                guard !Task.isCancelled,
                      generation == loadGeneration,
                      (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
                else { return }
                loadedWindow = activeWindow
                hasUnpurgedSleepData = true
                if let currentSelected = selectedNightDate,
                   analytics.observedNights.contains(where: { $0.nightDate == currentSelected }) {
                    selectedNightDate = currentSelected
                } else {
                    selectedNightDate = analytics.observedNights.last?.nightDate
                }
                loadState = .populated(analytics)
            }
            if effectiveRevalidating {
                isForegroundRevalidationPending = false
            }
            failedWindow = nil
            isRefreshing = false

            if effectiveRevalidating,
               let followUpWindow = pendingRevalidationWindow,
               followUpWindow != activeWindow {
                pendingRevalidationWindow = nil
                isRevalidatingInFlight = false
                await load(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    window: followUpWindow,
                    targetDuration: targetDuration,
                    forceRefresh: forceRefresh,
                    revalidatingAuthorization: false,
                    asOf: asOf,
                    calendar: calendar
                )
                return
            }

            let elapsed = ContinuousClock.now - startClock
            let ms = elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
            logger.info("load_complete window_days=\(activeWindow.days) observed=\(analytics.observedCount) ms=\(ms)")
        } catch {
            guard !Task.isCancelled,
                  generation == loadGeneration,
                  (coordinator?.revocationEpoch ?? 0) == capturedRevocationEpoch
            else { return }
            isRefreshing = false
            logger.error("load_failed window_days=\(activeWindow.days) reason=\(error.localizedDescription)")
            if effectiveRevalidating {
                // Never leave stale health data on screen when foreground revalidation fails.
                let retryWindow = pendingRevalidationWindow ?? activeWindow
                pendingRevalidationWindow = nil
                selectedWindow = retryWindow
                loadedWindow = nil
                selectedNightDate = nil
                failedWindow = retryWindow
                loadState = .error
            } else if hasPopulatedData, let loadedWindow, loadedWindow != activeWindow {
                // Roll back selectedWindow to match the displayed data and surface the failed window for retry.
                selectedWindow = loadedWindow
                failedWindow = activeWindow
            } else if !hasPopulatedData {
                failedWindow = activeWindow
                loadState = .error
            } else {
                failedWindow = activeWindow
            }
        }
    }

    /// Re-verifies HealthKit read access and performs a fresh sample fetch on foreground activation
    /// or authorization change, purging all derived and cached state on silent revocation.
    func revalidateOnForeground(
        cache: HealthDataCache,
        service: HealthKitService? = nil,
        coordinator: HealthRevocationCoordinator? = nil,
        window: SleepAnalyticsWindow? = nil,
        targetDuration: TimeInterval = SleepAnalyticsCalculator.defaultTargetSleepDuration,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        await load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: window,
            targetDuration: targetDuration,
            forceRefresh: true,
            revalidatingAuthorization: true,
            asOf: asOf,
            calendar: calendar
        )
    }

    /// Re-verifies HealthKit sleep authorization against the live HealthStore.
    /// Distinguishes explicit revocation from transient errors / cancellation so errors never
    /// cause false cache purges.
    private enum SleepAuthCheckResult {
        case authorized
        case revoked(purgeSucceeded: Bool)
        case indeterminate((any Error)?)
    }

    private static func verifySleepReadAccess(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?
    ) async -> SleepAuthCheckResult {
        do {
            let status = try await service.authorizationStatus()
            guard !Task.isCancelled else { return .indeterminate(CancellationError()) }
            if status == .unnecessary {
                let hasReadAccess = await service.probeReadAccess(for: [.sleepAnalysis])
                guard !Task.isCancelled else { return .indeterminate(CancellationError()) }
                if hasReadAccess {
                    return .authorized
                }
                return .indeterminate(nil)
            }
        } catch is CancellationError {
            return .indeterminate(CancellationError())
        } catch {
            return .indeterminate(error)
        }
        if let coordinator {
            let purgeSucceeded = await coordinator.triggerRevocation(
                cache: cache,
                service: service,
                reason: "sleep_read_access_denied"
            )
            return .revoked(purgeSucceeded: purgeSucceeded)
        }
        let purgeSucceeded = await cache.purgeAllReturningSuccess()
        service.clearAllAnchors()
        return .revoked(purgeSucceeded: purgeSucceeded)
    }

    private nonisolated static func fetchOptionalPoints(
        cache: HealthDataCache,
        type: HealthSampleType,
        interval: DateInterval,
        forceRefresh: Bool
    ) async -> [HealthDataPoint] {
        do {
            return forceRefresh
                ? try await cache.refresh(type, in: interval)
                : try await cache.data(for: type, in: interval)
        } catch {
            return []
        }
    }
}

// MARK: - Formatting Helpers

enum SleepAnalyticsFormatter {
    static func duration(_ interval: TimeInterval) -> String {
        let clamped = max(0, Int(interval.rounded()))
        let hours = clamped / 3_600
        let minutes = (clamped % 3_600) / 60
        if hours > 0 {
            return String(
                localized: "sleep_duration_hm",
                defaultValue: "\(hours)h \(minutes)m",
                comment: "Sleep duration in hours and minutes"
            )
        }
        return String(
            localized: "sleep_duration_m",
            defaultValue: "\(minutes)m",
            comment: "Sleep duration in minutes"
        )
    }

    static func signedDebtHours(_ debtSeconds: TimeInterval) -> String {
        let hours = max(0, debtSeconds / 3_600.0)
        if hours < 0.05 {
            return String(
                localized: "sleep_debt_zero_hours",
                defaultValue: "0h",
                comment: "Zero sleep debt hours"
            )
        }
        let formatted = String(format: "%.1f", hours)
        return String(
            localized: "sleep_debt_negative_hours",
            defaultValue: "-\(formatted)h",
            comment: "Negative sleep debt in hours"
        )
    }

    static func axisHours(_ hours: Int) -> String {
        String(
            localized: "sleep_axis_hours",
            defaultValue: "\(hours)h",
            comment: "Chart Y-axis hours tick label"
        )
    }

    static func bpm(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return String(
            localized: "sleep_unit_bpm",
            defaultValue: "\(rounded) bpm",
            comment: "Heart rate in beats per minute"
        )
    }

    static func milliseconds(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return String(
            localized: "sleep_unit_ms",
            defaultValue: "\(rounded) ms",
            comment: "HRV in milliseconds"
        )
    }

    static func plusMinusMinutes(_ minutes: Double) -> String {
        let rounded = Int(minutes.rounded())
        return String(
            localized: "sleep_unit_plus_minus_min",
            defaultValue: "±\(rounded)m",
            comment: "Bedtime standard deviation in minutes"
        )
    }

    static func minutesShort(_ minutes: Double) -> String {
        let rounded = Int(minutes.rounded())
        return String(
            localized: "sleep_unit_min_short",
            defaultValue: "\(rounded)m",
            comment: "Duration in minutes (short)"
        )
    }

    static func wallClockFromMidnightMinutes(_ minutesFromMidnight: Double) -> String {
        let normalized = Int((minutesFromMidnight.rounded() + 1_440).truncatingRemainder(dividingBy: 1_440))
        let hour = (normalized / 60) % 24
        let minute = normalized % 60
        return String(format: "%02d:%02d", hour, minute)
    }

    static func timeOfDay(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    static func nightTitle(_ night: SleepNightAnalytics, calendar: Calendar = .current) -> String {
        let dateLabel = night.nightDate.formatted(.dateTime.month().day().weekday(.abbreviated))
        if let onset = night.sleepOnset, let wake = night.finalWake {
            return "\(dateLabel) · \(timeOfDay(onset, calendar: calendar))–\(timeOfDay(wake, calendar: calendar))"
        }
        return dateLabel
    }

    static func statusBadge(
        totalSleep: TimeInterval,
        target: TimeInterval = SleepAnalyticsCalculator.defaultTargetSleepDuration
    ) -> (label: String, tone: SleepPillCategory) {
        let ratio = target > 0 ? totalSleep / target : 0
        if ratio >= 0.98 {
            return (
                String(localized: "sleep_status_on_target", defaultValue: "On target", comment: "Sleep target met"),
                .success
            )
        } else if ratio >= 0.88 {
            return (
                String(localized: "sleep_status_near_target", defaultValue: "Close", comment: "Sleep near target"),
                .primary
            )
        } else if ratio >= 0.75 {
            return (
                String(localized: "sleep_status_short", defaultValue: "Short", comment: "Sleep slightly short"),
                .warning
            )
        } else {
            return (
                String(localized: "sleep_status_deficit", defaultValue: "Deficit", comment: "Sleep deficit"),
                .danger
            )
        }
    }
}

enum SleepPillCategory: Sendable {
    case success
    case primary
    case warning
    case danger
}

// MARK: - Preview Fixtures

extension SleepAnalyticsState {
    static func previewPopulated(
        window: SleepAnalyticsWindow = .sevenDays,
        includeMissingGap: Bool = false
    ) -> SleepAnalyticsState {
        let state = SleepAnalyticsState(selectedWindow: window)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10, minute: 0)) ?? Date()
        let calculator = SleepAnalyticsCalculator()

        var sleepPoints: [HealthDataPoint] = []
        var hrPoints: [HealthDataPoint] = []
        var hrvPoints: [HealthDataPoint] = []

        for offset in 0..<14 {
            if includeMissingGap && (offset == 2 || offset == 5) {
                continue
            }
            guard let eveningDay = calendar.date(byAdding: .day, value: -(offset + 1), to: calendar.startOfDay(for: asOf)) else {
                continue
            }
            let bedtimeHour = 23
            let bedtimeMinute = offset % 2 == 0 ? 15 : 40
            guard let bedStart = calendar.date(bySettingHour: bedtimeHour, minute: bedtimeMinute, second: 0, of: eveningDay) else {
                continue
            }
            let onset = bedStart.addingTimeInterval(15 * 60)
            let deepEnd = onset.addingTimeInterval(95 * 60)
            let core1End = deepEnd.addingTimeInterval(130 * 60)
            let awakeEnd = core1End.addingTimeInterval(12 * 60)
            let remEnd = awakeEnd.addingTimeInterval(100 * 60)
            let finalWake = remEnd.addingTimeInterval(TimeInterval((offset % 3 == 0 ? 125 : 95) * 60))

            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: bedStart, endDate: finalWake,
                value: 1, unit: "stage", sleepStage: .inBed, sourceName: "Apple Watch"
            ))
            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: onset, endDate: deepEnd,
                value: 1, unit: "stage", sleepStage: .asleepDeep, sourceName: "Apple Watch"
            ))
            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: deepEnd, endDate: core1End,
                value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Apple Watch"
            ))
            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: core1End, endDate: awakeEnd,
                value: 1, unit: "stage", sleepStage: .awake, sourceName: "Apple Watch"
            ))
            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: awakeEnd, endDate: remEnd,
                value: 1, unit: "stage", sleepStage: .asleepREM, sourceName: "Apple Watch"
            ))
            sleepPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .sleepAnalysis, startDate: remEnd, endDate: finalWake,
                value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Apple Watch"
            ))

            hrPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .heartRate, startDate: onset.addingTimeInterval(3_600),
                endDate: onset.addingTimeInterval(3_600), value: 49, unit: "count/min",
                sleepStage: nil, sourceName: "Apple Watch"
            ))
            hrPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .heartRate, startDate: onset.addingTimeInterval(10_800),
                endDate: onset.addingTimeInterval(10_800), value: 54, unit: "count/min",
                sleepStage: nil, sourceName: "Apple Watch"
            ))
            hrvPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .heartRateVariabilitySDNN, startDate: onset.addingTimeInterval(7_200),
                endDate: onset.addingTimeInterval(7_260), value: 64, unit: "ms",
                sleepStage: nil, sourceName: "Apple Watch"
            ))
        }

        let analytics = calculator.analyzeWindow(
            windowDays: window.days,
            sleepPoints: sleepPoints,
            heartRatePoints: hrPoints,
            hrvPoints: hrvPoints,
            asOf: asOf,
            calendar: calendar
        )
        state.selectedNightDate = analytics.observedNights.last?.nightDate
        state.loadState = .populated(analytics)
        return state
    }

    static func previewEmpty() -> SleepAnalyticsState {
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        state.markEmpty()
        return state
    }

    static func previewError() -> SleepAnalyticsState {
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        state.markError()
        return state
    }
}
