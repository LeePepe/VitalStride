import Foundation
import HealthKit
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

    var rhrCardTitle: String {
        let label = localizedShortLabel
        return String(
            localized: "heart_rhr_card_title_window",
            defaultValue: "Resting Heart Rate (\(label))",
            comment: "Resting heart rate card title including active window"
        )
    }

    /// Suppresses per-day point markers on dense 90D / 1Y timelines to avoid visual dot noise.
    var showsPerDayPointMarkers: Bool {
        switch self {
        case .sevenDays, .thirtyDays:
            true
        case .ninetyDays, .oneYear:
            false
        }
    }
}

enum HeartDetailSheet: String, CaseIterable, Identifiable, Equatable, Sendable {
    case hrvCorridor
    case restingHeartRate
    case allDayHeartRate
    case vo2Max

    var id: String { rawValue }
}

enum HeartVO2MaxGrade: Int, CaseIterable, Equatable, Sendable {
    case low = 0
    case good = 1
    case excellent = 2
    case superior = 3

    var localizedLabel: String {
        switch self {
        case .low:
            String(localized: "heart_vo2_grade_low", defaultValue: "Low", comment: "VO2Max qualitative grade: low")
        case .good:
            String(localized: "heart_vo2_grade_good", defaultValue: "Good", comment: "VO2Max qualitative grade: good")
        case .excellent:
            String(localized: "heart_vo2_grade_excellent", defaultValue: "Excellent", comment: "VO2Max qualitative grade: excellent")
        case .superior:
            String(localized: "heart_vo2_grade_superior", defaultValue: "Superior", comment: "VO2Max qualitative grade: superior")
        }
    }

    static func classify(_ value: Double) -> HeartVO2MaxGrade {
        switch value {
        case ..<35.0: .low
        case 35.0..<44.0: .good
        case 44.0..<52.0: .excellent
        default: .superior
        }
    }

    /// Maps VO2Max (25...60 mL/kg·min) onto a 0...1 normalized bullet bar position.
    static func normalizedPosition(for value: Double) -> Double {
        let clamped = min(60.0, max(25.0, value))
        return (clamped - 25.0) / 35.0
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
    var readGeneration: UInt64 { windowGeneration }
    private(set) var verificationGeneration: UInt64 = 0
    private(set) var selectedDayHRGeneration: UInt64 = 0
    private(set) var revocationEpoch: UInt64 = 0
    private(set) var isAccessVerified = false
    private(set) var loadedWindow: HeartAnalyticsWindow?
    private(set) var failedWindow: HeartAnalyticsWindow?
    var selectedWindow: HeartAnalyticsWindow
    var selectedDayDate: Date?
    var activeSheet: HeartDetailSheet?

    private(set) var selectedDayHeartRate: SelectedDayHeartRateSummary?
    private(set) var observedDayHeartRatesByDate: [Date: SelectedDayHeartRateSummary] = [:]
    private(set) var isLoadingSelectedDayHeartRate = false
    private(set) var isForegroundRevalidationPending = false
    private(set) var hasUnpurgedHeartData = false

    var onSilentRevocationPurged: (@MainActor () async -> Void)?
    var onDidCheckPendingPurgeForTesting: (@MainActor () async -> Void)?
    var onDidReadTerminalCacheEpochForTesting: (@MainActor () async -> Void)?
    var onDidCompletePurgeAwaitForTesting: (@MainActor () async -> Void)?

    private let calculator = HeartRecoveryAnalyticsCalculator()
    private let logger = Logger(subsystem: "com.vitalstride", category: "HeartAnalytics")
    private var isRevalidatingInFlight = false
    private var pendingRevalidationWindow: HeartAnalyticsWindow?
    private var lastObservedHRVDayInSession: Date?
    private var lastObservedRHRDayInSession: Date?
    private var lastObservedVO2DayInSession: Date?
    private var lastObservedHRDayInSession: Date?
    private var activeVerificationGeneration: UInt64?
    private var verifiedRevocationEpoch: UInt64?
    private(set) var loadInvocationID: UInt64 = 0
    private(set) var commitGeneration: UInt64 = 0
    private var lastRevocationMutationReadGen: UInt64?
    private var lastRevocationMutationVerifyGen: UInt64?

    struct RefreshOwnership: Equatable, Sendable {
        let invocationID: UInt64
        let readGeneration: UInt64
        let verificationGeneration: UInt64
        let commitGeneration: UInt64
        let revocationEpoch: UInt64
        let coordinatorEpoch: UInt64?
    }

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

    /// Returns 7 recent local day slots enriched with any observed single-day heart rate summary
    /// (honestly leaving unobserved days nil without fabricating data or widening raw HR fetches).
    func recentSevenDayHeartRateSlots(
        analytics: HeartWindowAnalytics,
        calendar: Calendar = .current
    ) -> [(dayDate: Date, summary: SelectedDayHeartRateSummary?)] {
        let slots = Array(analytics.calendarDays.suffix(7))
        return slots.map { slot in
            let normalized = calendar.startOfDay(for: slot.dayDate)
            if let summary = observedDayHeartRatesByDate[normalized], summary.hasData {
                return (dayDate: slot.dayDate, summary: summary)
            }
            if let selected = selectedDayHeartRate,
               selected.hasData,
               calendar.isDate(selected.dayDate, inSameDayAs: normalized) {
                return (dayDate: slot.dayDate, summary: selected)
            }
            if let day = slot.day,
               day.minHeartRate != nil || day.avgHeartRate != nil || day.maxHeartRate != nil {
                return (
                    dayDate: slot.dayDate,
                    summary: SelectedDayHeartRateSummary(
                        dayDate: normalized,
                        minHeartRate: day.minHeartRate,
                        avgHeartRate: day.avgHeartRate,
                        maxHeartRate: day.maxHeartRate
                    )
                )
            }
            return (dayDate: slot.dayDate, summary: nil)
        }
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

    // MARK: - Privacy / Revocation / Fail-Closed State Machine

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
        verificationGeneration &+= 1
        selectedDayHRGeneration &+= 1
        lastRevocationMutationReadGen = windowGeneration
        lastRevocationMutationVerifyGen = verificationGeneration
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        loadedWindow = nil
        failedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        observedDayHeartRatesByDate = [:]
        activeSheet = nil
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        pendingRevalidationWindow = nil
        if persistencePurgeSucceeded {
            hasUnpurgedHeartData = false
            lastObservedHRVDayInSession = nil
            lastObservedRHRDayInSession = nil
            lastObservedVO2DayInSession = nil
            lastObservedHRDayInSession = nil
        }
        loadState = .empty
    }

    /// Transitions to `.empty` ONLY when persistence purge is confirmed complete;
    /// otherwise fails closed to retryable `.error`.
    func applyCompletedPurgeOutcome(
        newEpoch: UInt64? = nil,
        persistencePurgeSucceeded: Bool,
        retryWindow: HeartAnalyticsWindow? = nil
    ) {
        if persistencePurgeSucceeded {
            resetForAuthorizationRevoked(
                newEpoch: newEpoch,
                persistencePurgeSucceeded: true
            )
        } else {
            failClosedForIncompletePurge(
                newEpoch: newEpoch ?? (revocationEpoch &+ 1),
                retryWindow: retryWindow
            )
        }
    }

    /// Fail-closed state when persistence purge fails or coordinator is nil:
    /// scrubs all health values, closes sheets, retains `hasUnpurgedHeartData` for retry,
    /// and transitions to retryable `.error`.
    func failClosedForIncompletePurge(
        newEpoch: UInt64? = nil,
        retryWindow: HeartAnalyticsWindow? = nil
    ) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        }
        windowGeneration &+= 1
        verificationGeneration &+= 1
        selectedDayHRGeneration &+= 1
        lastRevocationMutationReadGen = windowGeneration
        lastRevocationMutationVerifyGen = verificationGeneration
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        hasUnpurgedHeartData = true
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        let resolvedRetry = retryWindow ?? pendingRevalidationWindow ?? selectedWindow
        pendingRevalidationWindow = nil
        selectedWindow = resolvedRetry
        loadedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        observedDayHeartRatesByDate = [:]
        activeSheet = nil
        failedWindow = resolvedRetry
        loadState = .error
    }

    /// Hides stale in-memory heart state on `.indeterminate` verification or while a global
    /// purge is in flight without falsely marking data `.empty` or triggering an unverified disk purge.
    func hideStaleDataForIndeterminate(
        targetLoadState: HeartAnalyticsLoadState = .error,
        retryWindow: HeartAnalyticsWindow? = nil
    ) {
        loadInvocationID &+= 1
        windowGeneration &+= 1
        verificationGeneration &+= 1
        selectedDayHRGeneration &+= 1
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        let resolvedRetry = retryWindow ?? pendingRevalidationWindow ?? selectedWindow
        pendingRevalidationWindow = nil
        selectedWindow = resolvedRetry
        loadedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        observedDayHeartRatesByDate = [:]
        activeSheet = nil
        failedWindow = targetLoadState == .error ? resolvedRetry : nil
        loadState = targetLoadState
    }

    /// Immediately scrubs populated in-memory heart health values and closes any open L3 sheet
    /// synchronously on `@MainActor` before suspending at a purge or persistence check `await`.
    func scrubInMemoryHealthValuesBeforePurge() {
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        activeVerificationGeneration = nil
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        loadedWindow = nil
        failedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        observedDayHeartRatesByDate = [:]
        activeSheet = nil
        if case .populated = loadState {
            loadState = .loading
        }
    }

    func captureRefreshOwnership(coordinator: HealthRevocationCoordinator?) -> RefreshOwnership {
        RefreshOwnership(
            invocationID: loadInvocationID,
            readGeneration: windowGeneration,
            verificationGeneration: verificationGeneration,
            commitGeneration: commitGeneration,
            revocationEpoch: revocationEpoch,
            coordinatorEpoch: coordinator?.revocationEpoch
        )
    }

    func isStillOwnedByOuterRefresh(
        _ ownership: RefreshOwnership,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard loadInvocationID == ownership.invocationID,
              commitGeneration == ownership.commitGeneration,
              activeVerificationGeneration == nil,
              coordinator?.isPurgeInFlight != true
        else {
            return false
        }
        let unchangedSinceCapture = windowGeneration == ownership.readGeneration
            && verificationGeneration == ownership.verificationGeneration
            && revocationEpoch == ownership.revocationEpoch
        if unchangedSinceCapture {
            if let coordinator, let startCoordEpoch = ownership.coordinatorEpoch {
                return coordinator.revocationEpoch == startCoordEpoch
                    || coordinator.revocationEpoch == startCoordEpoch &+ 1
            }
            return true
        }
        guard let coordinator,
              let startCoordEpoch = ownership.coordinatorEpoch,
              !isAccessVerified,
              coordinator.revocationEpoch == startCoordEpoch &+ 1,
              revocationEpoch == coordinator.revocationEpoch,
              windowGeneration == lastRevocationMutationReadGen,
              verificationGeneration == lastRevocationMutationVerifyGen
        else {
            return false
        }
        return true
    }

    func markLoading() {
        loadInvocationID &+= 1
        windowGeneration &+= 1
        isRefreshing = false
        failedWindow = nil
        loadState = .loading
    }

    func markEmpty() {
        loadInvocationID &+= 1
        windowGeneration &+= 1
        selectedDayHRGeneration &+= 1
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        isLoadingSelectedDayHeartRate = false
        loadedWindow = nil
        failedWindow = nil
        selectedDayDate = nil
        selectedDayHeartRate = nil
        observedDayHeartRatesByDate = [:]
        activeSheet = nil
        loadState = .empty
    }

    func markError() {
        loadInvocationID &+= 1
        windowGeneration &+= 1
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        activeVerificationGeneration = nil
        isRefreshing = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        failedWindow = selectedWindow
        loadState = .error
    }

    // MARK: - Loading & True SWR Revalidation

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
        if coordinator?.isPurgeInFlight == true {
            hideStaleDataForIndeterminate(
                targetLoadState: .loading,
                retryWindow: activeWindow
            )
            return
        }

        selectedWindow = activeWindow
        loadInvocationID &+= 1
        let invocationID = loadInvocationID
        windowGeneration &+= 1
        var capturedWindowGen = windowGeneration
        var capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
        failedWindow = nil

        let hasPopulatedData = loadState.windowAnalytics != nil
        if hasPopulatedData {
            hasUnpurgedHeartData = true
        }
        if revalidatingAuthorization {
            isForegroundRevalidationPending = true
        }
        let effectiveRevalidating = revalidatingAuthorization || isForegroundRevalidationPending
        let prePendingCheckVerifyGen = verificationGeneration
        let hydrationUnverified = !(await cache.isHydrationVerified)
        let purgePending = await cache.isPersistencePurgePending
        if let hook = onDidCheckPendingPurgeForTesting {
            await hook()
        }

        guard !Task.isCancelled,
              invocationID == loadInvocationID,
              capturedWindowGen == windowGeneration,
              prePendingCheckVerifyGen == verificationGeneration,
              currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch
        else {
            return
        }
        if coordinator?.isPurgeInFlight == true {
            hideStaleDataForIndeterminate(
                targetLoadState: .loading,
                retryWindow: activeWindow
            )
            return
        }

        if purgePending {
            scrubInMemoryHealthValuesBeforePurge()
            let preRetryReadGen = windowGeneration
            let preRetryVerifyGen = verificationGeneration
            let preRetryStateEpoch = revocationEpoch
            let expectedRetryCoordinatorEpoch = coordinator.map {
                $0.isPurgeInFlight ? $0.revocationEpoch : ($0.revocationEpoch &+ 1)
            }
            let purged: Bool
            if let coordinator {
                purged = await coordinator.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "heart_pending_purge_retry"
                )
            } else {
                _ = await cache.purgeAllReturningSuccess()
                service?.clearAllAnchors()
                purged = false
            }
            if let hook = onDidCompletePurgeAwaitForTesting {
                await hook()
            }
            guard isPostPurgeContextStillCurrent(
                invocationID: invocationID,
                prePurgeReadGen: preRetryReadGen,
                prePurgeVerifyGen: preRetryVerifyGen,
                prePurgeStateEpoch: preRetryStateEpoch,
                expectedCoordinatorEpoch: expectedRetryCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return
            }
            if let coordinator {
                revocationEpoch = max(revocationEpoch, coordinator.revocationEpoch)
            }
            if !purged {
                failClosedForIncompletePurge(
                    newEpoch: coordinator?.revocationEpoch ?? (revocationEpoch &+ 1),
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
                return
            }
            guard coordinator?.isPurgeInFlight != true else {
                hideStaleDataForIndeterminate(
                    targetLoadState: .loading,
                    retryWindow: activeWindow
                )
                return
            }
            hasUnpurgedHeartData = false
            lastObservedHRVDayInSession = nil
            lastObservedRHRDayInSession = nil
            lastObservedVO2DayInSession = nil
            lastObservedHRDayInSession = nil
            windowGeneration &+= 1
            capturedWindowGen = windowGeneration
            capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
            if loadState.windowAnalytics == nil {
                loadState = .loading
            }
            guard isWindowLoadCurrent(
                capturedWindowGen: capturedWindowGen,
                capturedVerificationGen: nil,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else {
                return
            }
        }

        // True Stale-While-Revalidate (SWR):
        // Keep populated analytics visible during foreground revalidation (never flash `.loading`)
        // when hydration is already verified; any revocation / indeterminate / error immediately scrubs.
        if effectiveRevalidating || hydrationUnverified {
            isRevalidatingInFlight = true
            if hasPopulatedData && !hydrationUnverified {
                isRefreshing = true
            } else {
                loadState = .loading
                isRefreshing = false
            }
        } else if hasPopulatedData {
            isRefreshing = true
        } else {
            loadState = .loading
        }

        defer {
            if (effectiveRevalidating || hydrationUnverified) && invocationID == loadInvocationID {
                isRevalidatingInFlight = false
                if pendingRevalidationWindow == activeWindow {
                    pendingRevalidationWindow = nil
                }
            }
        }

        let capturedCacheEpoch = await cache.currentPurgeEpoch
        guard isWindowLoadCurrent(
            capturedWindowGen: capturedWindowGen,
            capturedVerificationGen: nil,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        ) else {
            return
        }

        let capturedVerificationGen: UInt64
        if let service {
            verificationGeneration &+= 1
            let verifyGen = verificationGeneration
            capturedVerificationGen = verifyGen
            activeVerificationGeneration = verifyGen
            defer {
                if activeVerificationGeneration == verifyGen {
                    activeVerificationGeneration = nil
                }
            }
            do {
                let status = try await service.authorizationStatus()
                if status != .unnecessary {
                    if !Task.isCancelled,
                       capturedWindowGen == windowGeneration,
                       verifyGen == verificationGeneration,
                       currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                       coordinator?.isPurgeInFlight != true {
                        // Synchronously mask loaded health values & close any open L3 sheet BEFORE any await.
                        scrubInMemoryHealthValuesBeforePurge()
                    }
                    let postStatusCacheEpoch = await cache.currentPurgeEpoch
                    guard postStatusCacheEpoch == capturedCacheEpoch,
                          !Task.isCancelled,
                          capturedWindowGen == windowGeneration,
                          verifyGen == verificationGeneration,
                          currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                          coordinator?.isPurgeInFlight != true
                    else {
                        return
                    }
                    activeVerificationGeneration = nil
                    switch status {
                    case .shouldRequest, .unknown:
                        hideStaleDataForIndeterminate(
                            targetLoadState: .error,
                            retryWindow: pendingRevalidationWindow ?? activeWindow
                        )
                    case .unnecessary:
                        break
                    @unknown default:
                        hideStaleDataForIndeterminate(
                            targetLoadState: .error,
                            retryWindow: pendingRevalidationWindow ?? activeWindow
                        )
                    }
                    return
                }
                let postStatusCacheEpoch = await cache.currentPurgeEpoch
                guard postStatusCacheEpoch == capturedCacheEpoch,
                      !Task.isCancelled,
                      capturedWindowGen == windowGeneration,
                      verifyGen == verificationGeneration,
                      currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                      coordinator?.isPurgeInFlight != true
                else {
                    return
                }
                activeVerificationGeneration = nil
                isAccessVerified = true
                verifiedRevocationEpoch = capturedRevocationEpoch
            } catch is CancellationError {
                return
            } catch {
                let isExplicitDenial = Self.isExplicitHealthKitAuthorizationDenial(error)
                if !Task.isCancelled,
                   capturedWindowGen == windowGeneration,
                   verifyGen == verificationGeneration,
                   currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                   coordinator?.isPurgeInFlight != true {
                    // Synchronously mask loaded health values & close any open L3 sheet BEFORE any await.
                    scrubInMemoryHealthValuesBeforePurge()
                }
                let postErrorCacheEpoch = await cache.currentPurgeEpoch
                guard postErrorCacheEpoch == capturedCacheEpoch,
                      !Task.isCancelled,
                      capturedWindowGen == windowGeneration,
                      verifyGen == verificationGeneration,
                      currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                      coordinator?.isPurgeInFlight != true
                else {
                    return
                }
                activeVerificationGeneration = nil
                if isExplicitDenial {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        invocationID: invocationID,
                        capturedWindowGen: capturedWindowGen,
                        capturedVerificationGen: capturedVerificationGen,
                        reason: "heart_status_explicit_denial"
                    )
                    return
                }
                hideStaleDataForIndeterminate(
                    targetLoadState: .error,
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
                return
            }

            // Foreground / unverified revalidation must also probe any previously recorded
            // raw `.heartRate` local day using DST-safe `limit = 1` existence probe.
            if (effectiveRevalidating || hydrationUnverified),
               let priorHRDay = await cache.lastObservedDay(for: .heartRate) ?? lastObservedHRDayInSession {
                let postHRDayCacheEpoch = await cache.currentPurgeEpoch
                guard postHRDayCacheEpoch == capturedCacheEpoch,
                      isWindowLoadCurrentAndVerified(
                          capturedWindowGen: capturedWindowGen,
                          capturedVerificationGen: capturedVerificationGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else {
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
                        probeResult = Self.isExplicitHealthKitAuthorizationDenial(error) ? .comparableEmpty : .failed
                    }
                }
                let shouldScrubBeforePostProbeEpoch: Bool
                switch probeResult {
                case .comparableEmpty, .failed:
                    shouldScrubBeforePostProbeEpoch = true
                case .observed, .incomparableEmpty, .cancelled:
                    shouldScrubBeforePostProbeEpoch = false
                }
                if shouldScrubBeforePostProbeEpoch,
                   isWindowLoadCurrentAndVerified(
                       capturedWindowGen: capturedWindowGen,
                       capturedVerificationGen: capturedVerificationGen,
                       capturedRevocationEpoch: capturedRevocationEpoch,
                       coordinator: coordinator
                   ) {
                    // Synchronously scrub loaded values & close L3 sheets BEFORE suspending at cache epoch await.
                    scrubInMemoryHealthValuesBeforePurge()
                }
                let postProbeCacheEpoch = await cache.currentPurgeEpoch
                guard postProbeCacheEpoch == capturedCacheEpoch,
                      isWindowLoadCurrent(
                          capturedWindowGen: capturedWindowGen,
                          capturedVerificationGen: capturedVerificationGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else {
                    return
                }
                switch probeResult {
                case .comparableEmpty:
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        invocationID: invocationID,
                        capturedWindowGen: capturedWindowGen,
                        capturedVerificationGen: capturedVerificationGen,
                        reason: "heart_foreground_hr_probe_disappearance"
                    )
                    return
                case .cancelled:
                    return
                case .failed:
                    hideStaleDataForIndeterminate(
                        targetLoadState: .error,
                        retryWindow: pendingRevalidationWindow ?? activeWindow
                    )
                    return
                case .observed, .incomparableEmpty:
                    break
                }
            }
        } else {
            verificationGeneration &+= 1
            capturedVerificationGen = verificationGeneration
            activeVerificationGeneration = nil
            isAccessVerified = true
            verifiedRevocationEpoch = capturedRevocationEpoch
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
                vo2FetchOutcome = try await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .vo2Max,
                    interval: windowInterval,
                    forceRefresh: shouldForceRefresh
                )
            }
            let vo2Points = vo2FetchOutcome.points

            let postFetchCacheEpoch = await cache.currentPurgeEpoch
            guard postFetchCacheEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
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
                if disappeared,
                   isWindowLoadCurrentAndVerified(
                       capturedWindowGen: capturedWindowGen,
                       capturedVerificationGen: capturedVerificationGen,
                       capturedRevocationEpoch: capturedRevocationEpoch,
                       coordinator: coordinator
                   ) {
                    // Synchronously scrub loaded health values & close L3 sheets BEFORE suspending at cache epoch await.
                    scrubInMemoryHealthValuesBeforePurge()
                }
                let postDisappearCacheEpoch = await readTerminalCachePurgeEpoch(cache)
                guard postDisappearCacheEpoch == capturedCacheEpoch,
                      (disappeared
                          ? isWindowLoadCurrent(
                              capturedWindowGen: capturedWindowGen,
                              capturedVerificationGen: capturedVerificationGen,
                              capturedRevocationEpoch: capturedRevocationEpoch,
                              coordinator: coordinator
                          )
                          : isWindowLoadCurrentAndVerified(
                              capturedWindowGen: capturedWindowGen,
                              capturedVerificationGen: capturedVerificationGen,
                              capturedRevocationEpoch: capturedRevocationEpoch,
                              coordinator: coordinator
                          ))
                else {
                    return
                }
                if disappeared {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        invocationID: invocationID,
                        capturedWindowGen: capturedWindowGen,
                        capturedVerificationGen: capturedVerificationGen,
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
                capturedVerificationGen: capturedVerificationGen,
                capturedRevocationEpoch: capturedRevocationEpoch,
                capturedCacheEpoch: capturedCacheEpoch,
                asOf: asOf,
                calendar: calendar
            )

            let postRecordCacheEpoch = await cache.currentPurgeEpoch
            guard postRecordCacheEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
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
                    let candidateHRPoints = try await Self.fetchDirectOptionalPoints(
                        cache: cache,
                        type: .heartRate,
                        interval: DateInterval(start: dayStart, end: intervalEnd)
                    )
                    let postCandidateCacheEpoch = await cache.currentPurgeEpoch
                    guard postCandidateCacheEpoch == capturedCacheEpoch,
                          isWindowLoadCurrentAndVerified(
                              capturedWindowGen: capturedWindowGen,
                              capturedVerificationGen: capturedVerificationGen,
                              capturedRevocationEpoch: capturedRevocationEpoch,
                              coordinator: coordinator
                          )
                    else {
                        return
                    }
                    if let summary = calculator.dailyHeartRateSummary(
                        from: candidateHRPoints,
                        onLocalDay: dayStart,
                        asOf: asOf,
                        calendar: calendar
                    ) {
                        hasAnyContent = true
                        let daySummary = SelectedDayHeartRateSummary(
                            dayDate: dayStart,
                            minHeartRate: summary.min,
                            avgHeartRate: summary.avg,
                            maxHeartRate: summary.max
                        )
                        initialHRDaySummary = daySummary
                        observedDayHeartRatesByDate[dayStart] = daySummary
                        lastObservedHRDayInSession = dayStart
                        await cache.recordObservedDay(
                            dayStart,
                            for: .heartRate,
                            expectedPurgeEpoch: capturedCacheEpoch,
                            calendar: calendar
                        )
                        let postHRRecordEpoch = await cache.currentPurgeEpoch
                        guard postHRRecordEpoch == capturedCacheEpoch,
                              isWindowLoadCurrentAndVerified(
                                  capturedWindowGen: capturedWindowGen,
                                  capturedVerificationGen: capturedVerificationGen,
                                  capturedRevocationEpoch: capturedRevocationEpoch,
                                  coordinator: coordinator
                              )
                        else {
                            return
                        }
                    }
                }
                if !hasAnyContent {
                    for slot in analytics.calendarDays.reversed() where slot.dayDate != dayStart {
                        guard isWindowLoadCurrentAndVerified(
                            capturedWindowGen: capturedWindowGen,
                            capturedVerificationGen: capturedVerificationGen,
                            capturedRevocationEpoch: capturedRevocationEpoch,
                            coordinator: coordinator
                        ) else {
                            return
                        }
                        let probeExists = try await Self.probeHasSamples(
                            cache: cache,
                            type: .heartRate,
                            onLocalDay: slot.dayDate,
                            calendar: calendar
                        )
                        let postLoopProbeEpoch = await cache.currentPurgeEpoch
                        guard postLoopProbeEpoch == capturedCacheEpoch,
                              isWindowLoadCurrentAndVerified(
                                  capturedWindowGen: capturedWindowGen,
                                  capturedVerificationGen: capturedVerificationGen,
                                  capturedRevocationEpoch: capturedRevocationEpoch,
                                  coordinator: coordinator
                              )
                        else {
                            return
                        }
                        if probeExists {
                            let historicalStart = calendar.startOfDay(for: slot.dayDate)
                            let historicalNext = calendar.date(byAdding: .day, value: 1, to: historicalStart) ?? historicalStart
                            let historicalEnd = min(historicalNext, asOf)
                            if historicalEnd > historicalStart {
                                let hrPoints = try await Self.fetchDirectOptionalPoints(
                                    cache: cache,
                                    type: .heartRate,
                                    interval: DateInterval(start: historicalStart, end: historicalEnd)
                                )
                                let postHistEpoch = await cache.currentPurgeEpoch
                                guard postHistEpoch == capturedCacheEpoch,
                                      isWindowLoadCurrentAndVerified(
                                          capturedWindowGen: capturedWindowGen,
                                          capturedVerificationGen: capturedVerificationGen,
                                          capturedRevocationEpoch: capturedRevocationEpoch,
                                          coordinator: coordinator
                                      )
                                else {
                                    return
                                }
                                if let summary = calculator.dailyHeartRateSummary(
                                    from: hrPoints,
                                    onLocalDay: historicalStart,
                                    asOf: asOf,
                                    calendar: calendar
                                ) {
                                    hasAnyContent = true
                                    let daySummary = SelectedDayHeartRateSummary(
                                        dayDate: historicalStart,
                                        minHeartRate: summary.min,
                                        avgHeartRate: summary.avg,
                                        maxHeartRate: summary.max
                                    )
                                    initialHRDaySummary = daySummary
                                    observedDayHeartRatesByDate[historicalStart] = daySummary
                                    selectedDayDate = historicalStart
                                    lastObservedHRDayInSession = historicalStart
                                    await cache.recordObservedDay(
                                        historicalStart,
                                        for: .heartRate,
                                        expectedPurgeEpoch: capturedCacheEpoch,
                                        calendar: calendar
                                    )
                                    let postHistRecEpoch = await cache.currentPurgeEpoch
                                    guard postHistRecEpoch == capturedCacheEpoch,
                                          isWindowLoadCurrentAndVerified(
                                              capturedWindowGen: capturedWindowGen,
                                              capturedVerificationGen: capturedVerificationGen,
                                              capturedRevocationEpoch: capturedRevocationEpoch,
                                              coordinator: coordinator
                                          )
                                    else {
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

            let terminalCacheEpoch = await readTerminalCachePurgeEpoch(cache)
            guard terminalCacheEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }

            if !hasAnyContent {
                loadedWindow = activeWindow
                selectedDayDate = nil
                selectedDayHeartRate = nil
                observedDayHeartRatesByDate = [:]
                activeSheet = nil
                commitGeneration &+= 1
                loadState = .empty
            } else {
                loadedWindow = activeWindow
                hasUnpurgedHeartData = true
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
                commitGeneration &+= 1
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
            let isExplicitDenial = Self.isExplicitHealthKitAuthorizationDenial(error)
            let isAuthNotDetermined: Bool = if case HealthKitServiceError.authorizationNotDetermined = error {
                true
            } else {
                false
            }
            if (isExplicitDenial || isAuthNotDetermined || effectiveRevalidating || hydrationUnverified),
               isWindowLoadCurrent(
                   capturedWindowGen: capturedWindowGen,
                   capturedVerificationGen: capturedVerificationGen,
                   capturedRevocationEpoch: capturedRevocationEpoch,
                   coordinator: coordinator
               ) {
                // Synchronously scrub loaded health values & close open L3 sheets BEFORE any terminal await.
                scrubInMemoryHealthValuesBeforePurge()
            }
            let errorCacheEpoch = await readTerminalCachePurgeEpoch(cache)
            guard errorCacheEpoch == capturedCacheEpoch,
                  isWindowLoadCurrent(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }
            if isExplicitDenial {
                await performRevocation(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    invocationID: invocationID,
                    capturedWindowGen: capturedWindowGen,
                    capturedVerificationGen: capturedVerificationGen,
                    reason: "heart_fetch_authorization_denied"
                )
                return
            }
            if isAuthNotDetermined {
                hideStaleDataForIndeterminate(
                    targetLoadState: .error,
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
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
        let capturedInvocationID = loadInvocationID
        let capturedWindowGen = windowGeneration
        let capturedVerifyGen = verificationGeneration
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

        let capturedCacheEpoch = await cache.currentPurgeEpoch
        guard isSelectedDayHRLoadCurrent(
            capturedHRGen: capturedHRGen,
            capturedWindowGen: capturedWindowGen,
            capturedVerifyGen: capturedVerifyGen,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        ) else {
            return
        }

        isLoadingSelectedDayHeartRate = true
        let interval = DateInterval(start: dayStart, end: intervalEnd)

        do {
            let points = try await cache.fetchDirect(for: .heartRate, in: interval)
            let postFetchEpoch = await cache.currentPurgeEpoch
            guard postFetchEpoch == capturedCacheEpoch,
                  isSelectedDayHRLoadCurrent(
                      capturedHRGen: capturedHRGen,
                      capturedWindowGen: capturedWindowGen,
                      capturedVerifyGen: capturedVerifyGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }

            if points.isEmpty {
                let persistedHRDay = await cache.lastObservedDay(for: .heartRate)
                let postCheckEpoch = await cache.currentPurgeEpoch
                guard postCheckEpoch == capturedCacheEpoch,
                      isSelectedDayHRLoadCurrent(
                          capturedHRGen: capturedHRGen,
                          capturedWindowGen: capturedWindowGen,
                          capturedVerifyGen: capturedVerifyGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else {
                    return
                }
                if let priorDay = persistedHRDay ?? lastObservedHRDayInSession,
                   calendar.isDate(priorDay, inSameDayAs: dayStart) {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        invocationID: capturedInvocationID,
                        capturedWindowGen: capturedWindowGen,
                        capturedVerificationGen: capturedVerifyGen,
                        reason: "heart_single_day_hr_disappearance"
                    )
                    return
                }
            }

            if !points.isEmpty {
                lastObservedHRDayInSession = dayStart
                await cache.recordObservedDay(
                    dayStart,
                    for: .heartRate,
                    expectedPurgeEpoch: capturedCacheEpoch,
                    calendar: calendar
                )
                let postRecordEpoch = await cache.currentPurgeEpoch
                guard postRecordEpoch == capturedCacheEpoch,
                      isSelectedDayHRLoadCurrent(
                          capturedHRGen: capturedHRGen,
                          capturedWindowGen: capturedWindowGen,
                          capturedVerifyGen: capturedVerifyGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else {
                    return
                }
            }

            let summary = calculator.dailyHeartRateSummary(
                from: points,
                onLocalDay: dayStart,
                asOf: asOf,
                calendar: calendar
            )
            let resolvedSummary = SelectedDayHeartRateSummary(
                dayDate: dayStart,
                minHeartRate: summary?.min,
                avgHeartRate: summary?.avg,
                maxHeartRate: summary?.max
            )
            selectedDayHeartRate = resolvedSummary
            if resolvedSummary.hasData {
                observedDayHeartRatesByDate[dayStart] = resolvedSummary
            }
            isLoadingSelectedDayHeartRate = false
        } catch is CancellationError {
            return
        } catch {
            let isExplicitDenial = Self.isExplicitHealthKitAuthorizationDenial(error)
            let isIndeterminateAuthError: Bool = if case HealthKitServiceError.authorizationNotDetermined = error {
                true
            } else {
                Self.isHealthKitAuthorizationNotDetermined(error)
            }
            if (isExplicitDenial || isIndeterminateAuthError),
               isSelectedDayHRLoadCurrent(
                   capturedHRGen: capturedHRGen,
                   capturedWindowGen: capturedWindowGen,
                   capturedVerifyGen: capturedVerifyGen,
                   capturedRevocationEpoch: capturedRevocationEpoch,
                   coordinator: coordinator
               ) {
                // Synchronously scrub loaded health values & close L3 sheets BEFORE suspending at cache epoch await.
                scrubInMemoryHealthValuesBeforePurge()
            }
            let errorCacheEpoch = await readTerminalCachePurgeEpoch(cache)
            guard errorCacheEpoch == capturedCacheEpoch,
                  !Task.isCancelled,
                  capturedHRGen == selectedDayHRGeneration,
                  capturedWindowGen == windowGeneration,
                  capturedVerifyGen == verificationGeneration,
                  currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                  coordinator?.isPurgeInFlight != true,
                  (isExplicitDenial || isIndeterminateAuthError || isAccessVerified)
            else {
                return
            }
            if isExplicitDenial {
                await performRevocation(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    invocationID: capturedInvocationID,
                    capturedWindowGen: capturedWindowGen,
                    capturedVerificationGen: capturedVerifyGen,
                    reason: "heart_single_day_hr_denied"
                  )
                return
            }
            if isIndeterminateAuthError {
                scrubInMemoryHealthValuesBeforePurge()
                loadState = .error
                failedWindow = selectedWindow
                logger.error("heart_day_hr_indeterminate_auth reason=\(error.localizedDescription)")
                return
            }
            isLoadingSelectedDayHeartRate = false
            selectedDayHeartRate = SelectedDayHeartRateSummary(
                dayDate: dayStart,
                minHeartRate: nil,
                avgHeartRate: nil,
                maxHeartRate: nil
            )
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
            window: window ?? selectedWindow,
            forceRefresh: true,
            revalidatingAuthorization: true,
            asOf: asOf,
            calendar: calendar
        )
    }

    // MARK: - Private Helpers

    private enum OptionalFetchOutcome: Sendable {
        case skipped
        case loaded([HealthDataPoint])
        case failed
        case cancelled

        var points: [HealthDataPoint] {
            if case .loaded(let points) = self {
                return points
            }
            return []
        }
    }

    private func currentEffectiveRevocationEpoch(coordinator: HealthRevocationCoordinator?) -> UInt64 {
        max(revocationEpoch, coordinator?.revocationEpoch ?? 0)
    }

    private func isWindowLoadCurrent(
        capturedWindowGen: UInt64,
        capturedVerificationGen: UInt64?,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        let verificationMatches: Bool = if let capturedVerificationGen {
            capturedVerificationGen == verificationGeneration && activeVerificationGeneration == nil
        } else {
            true
        }
        return !Task.isCancelled
            && capturedWindowGen == windowGeneration
            && verificationMatches
            && currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch
            && coordinator?.isPurgeInFlight != true
    }

    private func isWindowLoadCurrentAndVerified(
        capturedWindowGen: UInt64,
        capturedVerificationGen: UInt64,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        isWindowLoadCurrent(
            capturedWindowGen: capturedWindowGen,
            capturedVerificationGen: capturedVerificationGen,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        )
            && isAccessVerified
            && verifiedRevocationEpoch == capturedRevocationEpoch
    }

    private func isSelectedDayHRLoadCurrent(
        capturedHRGen: UInt64,
        capturedWindowGen: UInt64,
        capturedVerifyGen: UInt64,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled,
              capturedHRGen == selectedDayHRGeneration,
              capturedWindowGen == windowGeneration,
              capturedVerifyGen == verificationGeneration,
              currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
              coordinator?.isPurgeInFlight != true,
              isAccessVerified
        else {
            return false
        }
        return true
    }

    private func isPostPurgeContextStillCurrent(
        invocationID: UInt64,
        prePurgeReadGen: UInt64,
        prePurgeVerifyGen: UInt64,
        prePurgeStateEpoch: UInt64,
        expectedCoordinatorEpoch: UInt64?,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled,
              invocationID == loadInvocationID,
              activeVerificationGeneration == nil,
              !isAccessVerified
        else {
            return false
        }
        let unmodifiedDuringPurge = windowGeneration == prePurgeReadGen
            && verificationGeneration == prePurgeVerifyGen
            && revocationEpoch == prePurgeStateEpoch
        let mutatedOnlyByExpectedCoordinatorPurge: Bool = if let expectedCoordinatorEpoch {
            revocationEpoch == expectedCoordinatorEpoch
                && windowGeneration == lastRevocationMutationReadGen
                && verificationGeneration == lastRevocationMutationVerifyGen
        } else {
            false
        }
        guard unmodifiedDuringPurge || mutatedOnlyByExpectedCoordinatorPurge else {
            return false
        }
        if let coordinator, let expectedCoordinatorEpoch {
            return !coordinator.isPurgeInFlight
                && coordinator.revocationEpoch == expectedCoordinatorEpoch
        }
        return true
    }

    /// Test-only async hook invoked inside `readTerminalCachePurgeEpoch` / comparable disappearance
    /// before the cache-epoch `await` resolves so tests can assert synchronous pre-await scrubbing
    /// while the async call is still suspended.
    var onBeforeTerminalCacheEpochAwaitForTesting: (@MainActor () async -> Void)?

    private func readTerminalCachePurgeEpoch(_ cache: HealthDataCache) async -> UInt64 {
        if let hook = onBeforeTerminalCacheEpochAwaitForTesting {
            await hook()
        }
        let epoch = await cache.currentPurgeEpoch
        if let hook = onDidReadTerminalCacheEpochForTesting {
            await hook()
        }
        return epoch
    }

    private func performRevocation(
        cache: HealthDataCache,
        service: HealthKitService?,
        coordinator: HealthRevocationCoordinator?,
        invocationID: UInt64,
        capturedWindowGen: UInt64,
        capturedVerificationGen: UInt64,
        reason: String
    ) async {
        // Synchronously scrub populated health values and close open L3 sheets before any await.
        scrubInMemoryHealthValuesBeforePurge()

        let prePurgeStateEpoch = revocationEpoch
        let expectedCoordinatorEpoch = coordinator.map {
            $0.isPurgeInFlight ? $0.revocationEpoch : ($0.revocationEpoch &+ 1)
        }
        let purgeSucceeded: Bool
        if let coordinator {
            purgeSucceeded = await coordinator.triggerRevocation(
                cache: cache,
                service: service,
                reason: reason
            )
        } else {
            _ = await cache.purgeAllReturningSuccess()
            service?.clearAllAnchors()
            purgeSucceeded = false
        }
        if let hook = onDidCompletePurgeAwaitForTesting {
            await hook()
        }
        guard isPostPurgeContextStillCurrent(
            invocationID: invocationID,
            prePurgeReadGen: capturedWindowGen,
            prePurgeVerifyGen: capturedVerificationGen,
            prePurgeStateEpoch: prePurgeStateEpoch,
            expectedCoordinatorEpoch: expectedCoordinatorEpoch,
            coordinator: coordinator
        ) else {
            return
        }

        let confirmedCoordinatorPurge = coordinator != nil && purgeSucceeded
        applyCompletedPurgeOutcome(
            newEpoch: coordinator?.revocationEpoch,
            persistencePurgeSucceeded: confirmedCoordinatorPurge
        )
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
        capturedVerificationGen: UInt64,
        capturedRevocationEpoch: UInt64,
        capturedCacheEpoch: UInt64,
        asOf: Date,
        calendar: Calendar
    ) async {
        guard isWindowLoadCurrentAndVerified(
            capturedWindowGen: capturedWindowGen,
            capturedVerificationGen: capturedVerificationGen,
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
            await cache.recordObservedDay(
                dayStart,
                for: .heartRateVariabilitySDNN,
                expectedPurgeEpoch: capturedCacheEpoch,
                calendar: calendar
            )
            let postEpoch = await cache.currentPurgeEpoch
            guard postEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }
            lastObservedHRVDayInSession = dayStart
        }
        if let latestRHR = rhrPoints
            .filter({ $0.startDate <= asOf && $0.value.isFinite && (25.0...220.0).contains($0.value) })
            .map(\.startDate)
            .max() {
            let dayStart = calendar.startOfDay(for: latestRHR)
            await cache.recordObservedDay(
                dayStart,
                for: .restingHeartRate,
                expectedPurgeEpoch: capturedCacheEpoch,
                calendar: calendar
            )
            let postEpoch = await cache.currentPurgeEpoch
            guard postEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }
            lastObservedRHRDayInSession = dayStart
        }
        if !isOverviewMode,
           let latestVO2 = vo2Points
               .filter({ $0.startDate <= asOf && $0.value.isFinite && $0.value > 0 })
               .map(\.startDate)
               .max() {
            let dayStart = calendar.startOfDay(for: latestVO2)
            await cache.recordObservedDay(
                dayStart,
                for: .vo2Max,
                expectedPurgeEpoch: capturedCacheEpoch,
                calendar: calendar
            )
            let postEpoch = await cache.currentPurgeEpoch
            guard postEpoch == capturedCacheEpoch,
                  isWindowLoadCurrentAndVerified(
                      capturedWindowGen: capturedWindowGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else {
                return
            }
            lastObservedVO2DayInSession = dayStart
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
            hideStaleDataForIndeterminate(
                targetLoadState: .error,
                retryWindow: pendingRevalidationWindow ?? activeWindow
            )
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

    nonisolated static func isExplicitHealthKitAuthorizationDenial(_ error: any Error) -> Bool {
        if case let HealthKitServiceError.queryFailed(underlying) = error {
            return isExplicitHealthKitAuthorizationDenial(underlying)
        }
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain
            && nsError.code == HKError.Code.errorAuthorizationDenied.rawValue
    }

    nonisolated static func isHealthKitAuthorizationNotDetermined(_ error: any Error) -> Bool {
        if case let HealthKitServiceError.queryFailed(underlying) = error {
            return isHealthKitAuthorizationNotDetermined(underlying)
        }
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain
            && nsError.code == HKError.Code.errorAuthorizationNotDetermined.rawValue
    }

    private nonisolated static func fetchOptionalPoints(
        cache: HealthDataCache,
        type: HealthSampleType,
        interval: DateInterval,
        forceRefresh: Bool
    ) async throws -> OptionalFetchOutcome {
        do {
            let points = forceRefresh
                ? try await cache.refresh(type, in: interval)
                : try await cache.data(for: type, in: interval)
            return .loaded(points)
        } catch {
            if isExplicitHealthKitAuthorizationDenial(error) {
                throw error
            }
            if case HealthKitServiceError.authorizationNotDetermined = error {
                throw error
            }
            if error is CancellationError {
                return .cancelled
            }
            return .failed
        }
    }

    private nonisolated static func fetchDirectOptionalPoints(
        cache: HealthDataCache,
        type: HealthSampleType,
        interval: DateInterval
    ) async throws -> [HealthDataPoint] {
        do {
            return try await cache.fetchDirect(for: type, in: interval)
        } catch {
            if isExplicitHealthKitAuthorizationDenial(error) {
                throw error
            }
            if case HealthKitServiceError.authorizationNotDetermined = error {
                throw error
            }
            if error is CancellationError, Task.isCancelled {
                throw error
            }
            return []
        }
    }

    private nonisolated static func probeHasSamples(
        cache: HealthDataCache,
        type: HealthSampleType,
        onLocalDay dayDate: Date,
        calendar: Calendar
    ) async throws -> Bool {
        do {
            return try await cache.hasSamples(for: type, onLocalDay: dayDate, calendar: calendar)
        } catch {
            if isExplicitHealthKitAuthorizationDenial(error) {
                throw error
            }
            if case HealthKitServiceError.authorizationNotDetermined = error {
                throw error
            }
            if error is CancellationError, Task.isCancelled {
                throw error
            }
            return false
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

    static func compactSignedDelta(_ delta: Double) -> String {
        let rounded = Int(delta.rounded())
        if rounded > 0 {
            return "↗ +\(rounded)"
        }
        if rounded < 0 {
            return "↘ \(rounded)"
        }
        return "→ 0"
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
            let summary = SelectedDayHeartRateSummary(
                dayDate: selected,
                minHeartRate: 49,
                avgHeartRate: 68,
                maxHeartRate: 142
            )
            state.selectedDayHeartRate = summary
            state.observedDayHeartRatesByDate[calendar.startOfDay(for: selected)] = summary
        }
        return state
    }

    static func previewEmpty(isOverviewMode: Bool = false) -> HeartAnalyticsState {
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: isOverviewMode)
        state.loadState = .empty
        return state
    }
}
