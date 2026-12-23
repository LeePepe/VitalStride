import Foundation
import DesignKit
import HealthKit
import HealthKitService
import Observation
import OSLog
import SwiftUI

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

    var trendSectionTitle: String {
        switch self {
        case .sevenDays:
            String(localized: "sleep_trend_card_title_7d", defaultValue: "7D Sleep Trend & Debt", comment: "7-day sleep trend and debt card title")
        case .thirtyDays:
            String(localized: "sleep_trend_card_title_30d", defaultValue: "30D Sleep Trend & Debt", comment: "30-day sleep trend and debt card title")
        case .ninetyDays:
            String(localized: "sleep_trend_card_title_90d", defaultValue: "90D Sleep Trend & Debt", comment: "90-day sleep trend and debt card title")
        }
    }
}

enum SleepDetailSheet: String, CaseIterable, Identifiable, Equatable, Sendable {
    case stages
    case trendAndDebt
    case physiology
    case consistency

    var id: String { rawValue }
}

struct SleepHeartRatePoint: Identifiable, Equatable, Sendable {
    let date: Date
    let bpm: Double

    var id: Date { date }
}

/// Dedicated 4-stage tonal scale engineered for high contrast and monotonic depth ordering
/// on both Warm Basalt light (`#FFFFFF`) and dark (`#181C1C`) card surfaces.
enum SleepStagePalette {
    static func hex(for stage: SleepStageKind, isDark: Bool) -> String {
        switch (stage, isDark) {
        case (.deep, false): "#1B4F72"
        case (.deep, true): "#4A89DC"
        case (.core, false): "#0E7C82"
        case (.core, true): "#2FA4AA"
        case (.rem, false): "#38A3B8"
        case (.rem, true): "#87CED2"
        case (.awake, false): "#D97706"
        case (.awake, true): "#F5B82E"
        }
    }

    static func color(for stage: SleepStageKind, isDark: Bool) -> Color {
        Color(hex: hex(for: stage, isDark: isDark))
    }

    static func trendHighlightGradient(isDark: Bool) -> LinearGradient {
        let top = color(for: .rem, isDark: isDark)
        let bottom = color(for: .core, isDark: isDark)
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    static func trendMetBarColor(isDark: Bool) -> Color {
        color(for: .core, isDark: isDark).opacity(0.32)
    }
}

/// Pure 24-hour clock dial angle math for mapping bedtime and wake wall-clock minutes
/// (`00:00` at top `-90°`, `06:00` at right `0°`, `12:00` at bottom `90°`, `18:00` at left `180°`).
enum SleepClockDialMath {
    static func normalizedMinutes(_ minutesFromMidnight: Double) -> Double {
        let wrapped = minutesFromMidnight.truncatingRemainder(dividingBy: 1_440.0)
        return wrapped < 0 ? wrapped + 1_440.0 : wrapped
    }

    static func angleDegrees(minutesFromMidnight: Double) -> Double {
        let norm = normalizedMinutes(minutesFromMidnight)
        return -90.0 + (norm / 1_440.0) * 360.0
    }

    static func sleepArcAngles(
        bedtimeMinutesFromMidnight: Double,
        wakeMinutesFromMidnight: Double
    ) -> (startDegrees: Double, endDegrees: Double, sweepDegrees: Double, trimFraction: Double) {
        let startNorm = normalizedMinutes(bedtimeMinutesFromMidnight)
        let endNorm = normalizedMinutes(wakeMinutesFromMidnight)
        var deltaMinutes = endNorm - startNorm
        if deltaMinutes <= 0 {
            deltaMinutes += 1_440.0
        }
        let clampedMinutes = min(1_440.0, max(0.0, deltaMinutes))
        let startDeg = -90.0 + (startNorm / 1_440.0) * 360.0
        let sweepDeg = (clampedMinutes / 1_440.0) * 360.0
        let endDeg = startDeg + sweepDeg
        return (
            startDegrees: startDeg,
            endDegrees: endDeg,
            sweepDegrees: sweepDeg,
            trimFraction: min(1.0, max(0.0, clampedMinutes / 1_440.0))
        )
    }

    static func pointOnCircle(center: CGPoint, radius: CGFloat, angleDegrees: Double) -> CGPoint {
        let radians = angleDegrees * .pi / 180.0
        return CGPoint(
            x: center.x + radius * CGFloat(Foundation.cos(radians)),
            y: center.y + radius * CGFloat(Foundation.sin(radians))
        )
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
    private(set) var readGeneration: UInt64 = 0
    var loadGeneration: UInt64 { readGeneration }
    private(set) var verificationGeneration: UInt64 = 0
    private(set) var revocationEpoch: UInt64 = 0
    private(set) var isAccessVerified = false
    private(set) var loadedWindow: SleepAnalyticsWindow?
    private(set) var failedWindow: SleepAnalyticsWindow?
    var selectedWindow: SleepAnalyticsWindow
    var selectedNightDate: Date?
    var activeSheet: SleepDetailSheet?
    private(set) var overnightHeartRateByNight: [Date: [SleepHeartRatePoint]] = [:]
    var onSilentRevocationPurged: (@MainActor () async -> Void)?
    var onDidCheckPendingPurgeForTesting: (@MainActor () async -> Void)?
    var onDidReadTerminalCacheEpochForTesting: (@MainActor () async -> Void)?
    var onDidCompletePurgeAwaitForTesting: (@MainActor () async -> Void)?

    private let calculator = SleepAnalyticsCalculator()
    private let logger = Logger(subsystem: "com.vitalstride", category: "SleepAnalytics")
    private(set) var hasUnpurgedSleepData = false
    private(set) var isForegroundRevalidationPending = false
    private var isRevalidatingInFlight = false
    private var pendingRevalidationWindow: SleepAnalyticsWindow?
    private var lastObservedSleepDayInSession: Date?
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

    var selectedNightHeartRateCurve: [SleepHeartRatePoint] {
        guard let night = selectedNight else { return [] }
        return overnightHeartRateByNight[night.nightDate] ?? []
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

    func resetForAuthorizationRevoked(
        newEpoch: UInt64? = nil,
        persistencePurgeSucceeded: Bool = false
    ) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        } else {
            revocationEpoch &+= 1
        }
        readGeneration &+= 1
        verificationGeneration &+= 1
        lastRevocationMutationReadGen = readGeneration
        lastRevocationMutationVerifyGen = verificationGeneration
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        loadedWindow = nil
        failedWindow = nil
        selectedNightDate = nil
        activeSheet = nil
        overnightHeartRateByNight = [:]
        if persistencePurgeSucceeded {
            hasUnpurgedSleepData = false
            lastObservedSleepDayInSession = nil
        }
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        pendingRevalidationWindow = nil
        loadState = .empty
    }

    /// Unified terminal outcome handler for revocation/purge completions:
    /// transitions to `.empty` ONLY when persistence cleanup is confirmed complete
    /// (`persistencePurgeSucceeded == true`), otherwise fails closed to retryable `.error`.
    func applyCompletedPurgeOutcome(
        newEpoch: UInt64? = nil,
        persistencePurgeSucceeded: Bool,
        retryWindow: SleepAnalyticsWindow? = nil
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

    /// Fail-closed state when a persistence purge fails or remains incomplete (`!purged`):
    /// hides all unverified health values, closes sheets, retains `hasUnpurgedSleepData` for retry,
    /// and transitions to retryable `.error` rather than disguising incomplete cleanup as `.empty`.
    func failClosedForIncompletePurge(
        newEpoch: UInt64? = nil,
        retryWindow: SleepAnalyticsWindow? = nil
    ) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        }
        readGeneration &+= 1
        verificationGeneration &+= 1
        lastRevocationMutationReadGen = readGeneration
        lastRevocationMutationVerifyGen = verificationGeneration
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        hasUnpurgedSleepData = true
        isRefreshing = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        let resolvedRetry = retryWindow ?? pendingRevalidationWindow ?? selectedWindow
        pendingRevalidationWindow = nil
        selectedWindow = resolvedRetry
        loadedWindow = nil
        selectedNightDate = nil
        activeSheet = nil
        overnightHeartRateByNight = [:]
        failedWindow = resolvedRetry
        loadState = .error
    }

    /// Hides stale in-memory sleep state on `.indeterminate` verification or while a global
    /// purge is in flight without falsely marking data `.empty` or triggering an unverified disk purge.
    func hideStaleDataForIndeterminate(
        targetLoadState: SleepAnalyticsLoadState = .error,
        retryWindow: SleepAnalyticsWindow? = nil
    ) {
        loadInvocationID &+= 1
        readGeneration &+= 1
        verificationGeneration &+= 1
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        let resolvedRetry = retryWindow ?? pendingRevalidationWindow ?? selectedWindow
        pendingRevalidationWindow = nil
        selectedWindow = resolvedRetry
        loadedWindow = nil
        selectedNightDate = nil
        activeSheet = nil
        overnightHeartRateByNight = [:]
        failedWindow = targetLoadState == .error ? resolvedRetry : nil
        loadState = targetLoadState
    }

    private func currentEffectiveRevocationEpoch(coordinator: HealthRevocationCoordinator?) -> UInt64 {
        max(revocationEpoch, coordinator?.revocationEpoch ?? 0)
    }

    func captureRefreshOwnership(coordinator: HealthRevocationCoordinator?) -> RefreshOwnership {
        RefreshOwnership(
            invocationID: loadInvocationID,
            readGeneration: readGeneration,
            verificationGeneration: verificationGeneration,
            commitGeneration: commitGeneration,
            revocationEpoch: revocationEpoch,
            coordinatorEpoch: coordinator?.revocationEpoch
        )
    }

    /// Validates that an outer async refresh (e.g. `OverviewView` awaiting `snapshotState.load`)
    /// still owns `self` before scrubbing or mutating sleep state, preventing a stale outer refresh
    /// from wiping out a newer authorized `load` that started or committed while suspended.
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
        let unchangedSinceCapture = readGeneration == ownership.readGeneration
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
              readGeneration == lastRevocationMutationReadGen,
              verificationGeneration == lastRevocationMutationVerifyGen
        else {
            return false
        }
        return true
    }

    private func isReadStillCurrent(
        readGen: UInt64,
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
            && readGen == readGeneration
            && verificationMatches
            && currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch
            && coordinator?.isPurgeInFlight != true
    }

    private func isReadStillCurrentAndVerified(
        readGen: UInt64,
        capturedVerificationGen: UInt64,
        capturedRevocationEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        isReadStillCurrent(
            readGen: readGen,
            capturedVerificationGen: capturedVerificationGen,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        )
            && isAccessVerified
            && verifiedRevocationEpoch == capturedRevocationEpoch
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
        let unmodifiedDuringPurge = readGeneration == prePurgeReadGen
            && verificationGeneration == prePurgeVerifyGen
            && revocationEpoch == prePurgeStateEpoch
        let mutatedOnlyByExpectedCoordinatorPurge: Bool = if let expectedCoordinatorEpoch {
            revocationEpoch == expectedCoordinatorEpoch
                && readGeneration == lastRevocationMutationReadGen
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

    private func readTerminalCachePurgeEpoch(_ cache: HealthDataCache) async -> UInt64 {
        let epoch = await cache.currentPurgeEpoch
        if let hook = onDidReadTerminalCacheEpochForTesting {
            await hook()
        }
        return epoch
    }

    func markLoading() {
        loadInvocationID &+= 1
        readGeneration &+= 1
        isRefreshing = false
        failedWindow = nil
        loadState = .loading
    }

    func markEmpty() {
        loadInvocationID &+= 1
        readGeneration &+= 1
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        isRefreshing = false
        loadedWindow = nil
        failedWindow = nil
        selectedNightDate = nil
        activeSheet = nil
        overnightHeartRateByNight = [:]
        loadState = .empty
    }

    func markError() {
        loadInvocationID &+= 1
        readGeneration &+= 1
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        activeVerificationGeneration = nil
        isRefreshing = false
        isForegroundRevalidationPending = false
        isRevalidatingInFlight = false
        failedWindow = selectedWindow
        loadState = .error
    }

    /// Immediately scrubs any populated in-memory sleep health values and dismisses open sheets
    /// synchronously on `@MainActor` before suspending at a purge or persistence check `await`.
    func scrubInMemoryHealthValuesBeforePurge() {
        isAccessVerified = false
        verifiedRevocationEpoch = nil
        activeVerificationGeneration = nil
        isRefreshing = false
        loadedWindow = nil
        failedWindow = nil
        selectedNightDate = nil
        activeSheet = nil
        overnightHeartRateByNight = [:]
        if case .populated = loadState {
            loadState = .loading
        }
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
        readGeneration &+= 1
        var readGen = readGeneration
        var capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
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
            isRevalidatingInFlight = true
            if hasPopulatedData {
                // True Stale-While-Revalidate: keep currently populated analytics visible while
                // background authorization & sample revalidation runs so foreground transitions
                // never flash a blank loading screen. Any revocation, indeterminate status,
                // `willPurge`, or revalidation error immediately purges state and closes sheets.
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
            if effectiveRevalidating && invocationID == loadInvocationID {
                isRevalidatingInFlight = false
                if pendingRevalidationWindow == activeWindow {
                    pendingRevalidationWindow = nil
                }
            }
        }

        let prePendingCheckVerifyGen = verificationGeneration
        let isPurgePending = await cache.isPersistencePurgePending
        if let hook = onDidCheckPendingPurgeForTesting {
            await hook()
        }
        guard !Task.isCancelled,
              invocationID == loadInvocationID,
              readGen == readGeneration,
              prePendingCheckVerifyGen == verificationGeneration,
              currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch
        else { return }
        if coordinator?.isPurgeInFlight == true {
            hideStaleDataForIndeterminate(
                targetLoadState: .loading,
                retryWindow: activeWindow
            )
            return
        }

        if isPurgePending {
            scrubInMemoryHealthValuesBeforePurge()
            let preRetryReadGen = readGeneration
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
                    reason: "sleep_pending_purge_retry"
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
            ) else { return }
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
            hasUnpurgedSleepData = false
            lastObservedSleepDayInSession = nil
            readGeneration &+= 1
            readGen = readGeneration
            capturedRevocationEpoch = currentEffectiveRevocationEpoch(coordinator: coordinator)
            if loadState.windowAnalytics == nil {
                loadState = .loading
            }
            guard isReadStillCurrent(
                readGen: readGen,
                capturedVerificationGen: nil,
                capturedRevocationEpoch: capturedRevocationEpoch,
                coordinator: coordinator
            ) else { return }
        }

        let capturedCacheEpoch = await cache.currentPurgeEpoch
        guard isReadStillCurrent(
            readGen: readGen,
            capturedVerificationGen: nil,
            capturedRevocationEpoch: capturedRevocationEpoch,
            coordinator: coordinator
        ) else { return }

        let capturedVerificationGen: UInt64
        if let service {
            verificationGeneration &+= 1
            let verifyGen = verificationGeneration
            capturedVerificationGen = verifyGen
            activeVerificationGeneration = verifyGen
            let authResult = await Self.verifySleepReadAccess(service: service)
            let postVerifyCacheEpoch = await cache.currentPurgeEpoch
            guard postVerifyCacheEpoch == capturedCacheEpoch,
                  !Task.isCancelled,
                  readGen == readGeneration,
                  verifyGen == verificationGeneration,
                  currentEffectiveRevocationEpoch(coordinator: coordinator) == capturedRevocationEpoch,
                  coordinator?.isPurgeInFlight != true
            else { return }
            activeVerificationGeneration = nil
            switch authResult {
            case .authorized:
                isAccessVerified = true
                verifiedRevocationEpoch = capturedRevocationEpoch
            case .revoked:
                await performRevocation(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    invocationID: invocationID,
                    readGen: readGen,
                    capturedVerificationGen: capturedVerificationGen,
                    reason: "sleep_read_access_denied"
                )
                logger.info("auth_revoked_cleared window_days=\(activeWindow.days)")
                return
            case .indeterminate(let error):
                logger.error("auth_check_indeterminate window_days=\(activeWindow.days)")
                hideStaleDataForIndeterminate(
                    targetLoadState: .error,
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
                _ = error
                return
            }
        } else {
            verificationGeneration &+= 1
            capturedVerificationGen = verificationGeneration
            activeVerificationGeneration = nil
            isAccessVerified = true
            verifiedRevocationEpoch = capturedRevocationEpoch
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

            let postSleepCacheEpoch = await cache.currentPurgeEpoch
            guard postSleepCacheEpoch == capturedCacheEpoch,
                  isReadStillCurrentAndVerified(
                      readGen: readGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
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
                let postComparableCacheEpoch = await cache.currentPurgeEpoch
                guard postComparableCacheEpoch == capturedCacheEpoch,
                      isReadStillCurrentAndVerified(
                          readGen: readGen,
                          capturedVerificationGen: capturedVerificationGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else { return }
                if isComparable {
                    await performRevocation(
                        cache: cache,
                        service: service,
                        coordinator: coordinator,
                        invocationID: invocationID,
                        readGen: readGen,
                        capturedVerificationGen: capturedVerificationGen,
                        reason: "sleep_silent_revocation"
                    )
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
                heartRatePoints = try await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .heartRate,
                    interval: physiologyInterval,
                    forceRefresh: shouldForceRefresh
                )
                hrvPoints = try await Self.fetchOptionalPoints(
                    cache: cache,
                    type: .heartRateVariabilitySDNN,
                    interval: physiologyInterval,
                    forceRefresh: shouldForceRefresh
                )
            }

            let postPhysiologyCacheEpoch = await cache.currentPurgeEpoch
            guard postPhysiologyCacheEpoch == capturedCacheEpoch,
                  isReadStillCurrentAndVerified(
                      readGen: readGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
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
                let finalEmptyCacheEpoch = await readTerminalCachePurgeEpoch(cache)
                guard finalEmptyCacheEpoch == capturedCacheEpoch,
                      isReadStillCurrentAndVerified(
                          readGen: readGen,
                          capturedVerificationGen: capturedVerificationGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else { return }
                loadedWindow = activeWindow
                selectedNightDate = nil
                activeSheet = nil
                overnightHeartRateByNight = [:]
                commitGeneration &+= 1
                loadState = .empty
            } else {
                // Record the actual sample startDate's local calendar day rather than the 18:00
                // night anchor so post-midnight sleep samples (e.g., 00:30–07:00) match single-day
                // HealthKit startDate probes without false disappearance.
                let candidateObservedDay: Date? = if let latestSleepSampleStart = sleepPoints
                    .filter({ $0.startDate <= asOf })
                    .map(\.startDate)
                    .max() {
                    calendar.startOfDay(for: latestSleepSampleStart)
                } else if let latestNight = analytics.observedNights.last {
                    latestNight.nightDate
                } else {
                    nil
                }
                if let candidateObservedDay {
                    let preRecordCacheEpoch = await cache.currentPurgeEpoch
                    guard preRecordCacheEpoch == capturedCacheEpoch,
                          isReadStillCurrentAndVerified(
                              readGen: readGen,
                              capturedVerificationGen: capturedVerificationGen,
                              capturedRevocationEpoch: capturedRevocationEpoch,
                              coordinator: coordinator
                          )
                    else { return }
                    await cache.recordObservedDay(
                        candidateObservedDay,
                        for: .sleepAnalysis,
                        expectedPurgeEpoch: capturedCacheEpoch,
                        calendar: calendar
                    )
                    let postRecordCacheEpoch = await cache.currentPurgeEpoch
                    guard postRecordCacheEpoch == capturedCacheEpoch,
                          isReadStillCurrentAndVerified(
                              readGen: readGen,
                              capturedVerificationGen: capturedVerificationGen,
                              capturedRevocationEpoch: capturedRevocationEpoch,
                              coordinator: coordinator
                          )
                    else { return }
                    lastObservedSleepDayInSession = candidateObservedDay
                }

                let finalCacheEpoch = await readTerminalCachePurgeEpoch(cache)
                guard finalCacheEpoch == capturedCacheEpoch,
                      isReadStillCurrentAndVerified(
                          readGen: readGen,
                          capturedVerificationGen: capturedVerificationGen,
                          capturedRevocationEpoch: capturedRevocationEpoch,
                          coordinator: coordinator
                      )
                else { return }
                loadedWindow = activeWindow
                hasUnpurgedSleepData = true
                overnightHeartRateByNight = isOverviewMode
                    ? [:]
                    : Self.extractOvernightHeartRateCurves(
                        nights: analytics.observedNights,
                        heartRatePoints: heartRatePoints
                    )
                if let currentSelected = selectedNightDate,
                   analytics.observedNights.contains(where: { $0.nightDate == currentSelected }) {
                    selectedNightDate = currentSelected
                } else {
                    selectedNightDate = analytics.observedNights.last?.nightDate
                }
                commitGeneration &+= 1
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
            let errorCacheEpoch = await readTerminalCachePurgeEpoch(cache)
            guard errorCacheEpoch == capturedCacheEpoch,
                  isReadStillCurrent(
                      readGen: readGen,
                      capturedVerificationGen: capturedVerificationGen,
                      capturedRevocationEpoch: capturedRevocationEpoch,
                      coordinator: coordinator
                  )
            else { return }
            if Self.isExplicitHealthKitAuthorizationDenial(error) {
                await performRevocation(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    invocationID: invocationID,
                    readGen: readGen,
                    capturedVerificationGen: capturedVerificationGen,
                    reason: "sleep_fetch_authorization_denied"
                )
                logger.info("fetch_auth_revoked_cleared window_days=\(activeWindow.days)")
                return
            }
            if case HealthKitServiceError.authorizationNotDetermined = error {
                hideStaleDataForIndeterminate(
                    targetLoadState: .error,
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
                return
            }
            isRefreshing = false
            logger.error("load_failed window_days=\(activeWindow.days) reason=\(error.localizedDescription)")
            if effectiveRevalidating {
                // Never leave stale health data on screen when foreground revalidation fails.
                hideStaleDataForIndeterminate(
                    targetLoadState: .error,
                    retryWindow: pendingRevalidationWindow ?? activeWindow
                )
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

    private func performRevocation(
        cache: HealthDataCache,
        service: HealthKitService?,
        coordinator: HealthRevocationCoordinator?,
        invocationID: UInt64,
        readGen: UInt64,
        capturedVerificationGen: UInt64,
        reason: String
    ) async {
        // Synchronously scrub all populated sleep metrics and dismiss open sheets BEFORE
        // suspending at any coordinator or cache purge `await` (including when `coordinator == nil`).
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
            prePurgeReadGen: readGen,
            prePurgeVerifyGen: capturedVerificationGen,
            prePurgeStateEpoch: prePurgeStateEpoch,
            expectedCoordinatorEpoch: expectedCoordinatorEpoch,
            coordinator: coordinator
        ) else { return }

        let confirmedCoordinatorPurge = coordinator != nil && purgeSucceeded
        applyCompletedPurgeOutcome(
            newEpoch: coordinator?.revocationEpoch,
            persistencePurgeSucceeded: confirmedCoordinatorPurge
        )
        await onSilentRevocationPurged?()
    }

    /// Re-verifies HealthKit sleep authorization against the live HealthStore.
    /// Distinguishes explicit revocation from transient errors / cancellation so errors never
    /// cause false cache purges.
    private enum SleepAuthCheckResult {
        case authorized
        case revoked
        case indeterminate((any Error)?)
    }

    private static func verifySleepReadAccess(
        service: HealthKitService
    ) async -> SleepAuthCheckResult {
        do {
            let status = try await service.authorizationStatus()
            guard !Task.isCancelled else { return .indeterminate(CancellationError()) }
            switch status {
            case .unnecessary:
                break
            case .shouldRequest, .unknown:
                return .indeterminate(HealthKitServiceError.authorizationNotDetermined)
            @unknown default:
                return .indeterminate(HealthKitServiceError.authorizationNotDetermined)
            }
            let now = Date()
            let probeRange = DateInterval(start: now.addingTimeInterval(-60), end: now)
            _ = try await service.fetchData(for: .sleepAnalysis, dateRange: probeRange)
            guard !Task.isCancelled else { return .indeterminate(CancellationError()) }
            return .authorized
        } catch is CancellationError {
            return .indeterminate(CancellationError())
        } catch {
            if isExplicitHealthKitAuthorizationDenial(error) {
                return .revoked
            }
            return .indeterminate(error)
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

    private nonisolated static func fetchOptionalPoints(
        cache: HealthDataCache,
        type: HealthSampleType,
        interval: DateInterval,
        forceRefresh: Bool
    ) async throws -> [HealthDataPoint] {
        do {
            return forceRefresh
                ? try await cache.refresh(type, in: interval)
                : try await cache.data(for: type, in: interval)
        } catch {
            if isExplicitHealthKitAuthorizationDenial(error) {
                throw error
            }
            if error is CancellationError, Task.isCancelled {
                throw error
            }
            return []
        }
    }

    nonisolated static func extractOvernightHeartRateCurves(
        nights: [SleepNightAnalytics],
        heartRatePoints: [HealthDataPoint],
        maxPointsPerNight: Int = 24
    ) -> [Date: [SleepHeartRatePoint]] {
        guard !nights.isEmpty, !heartRatePoints.isEmpty else { return [:] }
        let validHR = heartRatePoints
            .filter { $0.sampleType == .heartRate && $0.value > 0 && $0.value.isFinite }
            .sorted { $0.startDate < $1.startDate }
        guard !validHR.isEmpty else { return [:] }

        var result: [Date: [SleepHeartRatePoint]] = [:]
        for night in nights {
            guard let onset = night.sleepOnset, let wake = night.finalWake, wake > onset else {
                continue
            }
            let windowSamples = validHR
                .filter { $0.startDate >= onset && $0.startDate <= wake }
                .map { SleepHeartRatePoint(date: $0.startDate, bpm: $0.value) }
            guard !windowSamples.isEmpty else { continue }
            if windowSamples.count <= maxPointsPerNight {
                result[night.nightDate] = windowSamples
            } else {
                let nadir = windowSamples.min(by: { $0.bpm < $1.bpm })
                let strideStep = Double(windowSamples.count - 1) / Double(max(1, maxPointsPerNight - 1))
                var sampled: [SleepHeartRatePoint] = []
                for index in 0..<maxPointsPerNight {
                    let sourceIndex = min(windowSamples.count - 1, Int((Double(index) * strideStep).rounded()))
                    let candidate = windowSamples[sourceIndex]
                    if sampled.last?.date != candidate.date {
                        sampled.append(candidate)
                    }
                }
                if let nadir, !sampled.contains(where: { $0.date == nadir.date }) {
                    sampled.append(nadir)
                    sampled.sort { $0.date < $1.date }
                }
                result[night.nightDate] = sampled
            }
        }
        return result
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

    static func compactUnsignedDebt(_ debtSeconds: TimeInterval) -> String {
        let clamped = max(0, Int(debtSeconds.rounded()))
        if clamped < 60 {
            return String(localized: "sleep_debt_zero_short", defaultValue: "0m", comment: "Zero sleep debt compact")
        }
        return duration(TimeInterval(clamped))
    }

    static func signedTrendDelta(
        current: TimeInterval,
        average: TimeInterval,
        observedCount: Int
    ) -> String? {
        guard observedCount >= 2, average > 0 else { return nil }
        let deltaMinutes = Int(((current - average) / 60.0).rounded())
        if deltaMinutes == 0 {
            return "→ 0m"
        }
        let absSeconds = TimeInterval(abs(deltaMinutes) * 60)
        let formattedMagnitude = abs(deltaMinutes) < 60 ? "\(abs(deltaMinutes))m" : duration(absSeconds)
        return deltaMinutes > 0 ? "↗ +\(formattedMagnitude)" : "↘ -\(formattedMagnitude)"
    }

    static func sleepWindowText(_ night: SleepNightAnalytics, spaced: Bool = false, calendar: Calendar = .current) -> String? {
        guard let onset = night.sleepOnset, let wake = night.finalWake else { return nil }
        let separator = spaced ? " – " : "–"
        return "\(timeOfDay(onset, calendar: calendar))\(separator)\(timeOfDay(wake, calendar: calendar))"
    }

    static func targetHoursShort(_ targetSeconds: TimeInterval) -> String {
        let hours = max(0, targetSeconds / 3_600.0)
        if abs(hours.rounded() - hours) < 0.05 {
            return "\(Int(hours.rounded()))h"
        }
        return String(format: "%.1fh", hours)
    }

    static func regularityStatusLabel(stdDevMinutes: Double?, socialJetlagMinutes: Double?) -> String {
        guard stdDevMinutes != nil || socialJetlagMinutes != nil else {
            return String(localized: "sleep_regularity_building", defaultValue: "Building baseline", comment: "Regularity status while baseline is building")
        }
        let std = stdDevMinutes ?? 0
        let jetlag = socialJetlagMinutes ?? 0
        if std <= 25 && jetlag <= 45 {
            return String(localized: "sleep_regularity_steady", defaultValue: "Steady rhythm", comment: "Steady sleep rhythm status")
        } else if std <= 45 && jetlag <= 75 {
            return String(localized: "sleep_regularity_moderate", defaultValue: "Mild drift", comment: "Mild sleep drift status")
        } else {
            return String(localized: "sleep_regularity_irregular", defaultValue: "Irregular", comment: "Irregular sleep rhythm status")
        }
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

            let hrCurveValues: [Double] = [58, 55, 52, 49, 51, 54, 55, 57]
            let sleepSpan = max(3_600, finalWake.timeIntervalSince(onset))
            for (sampleIdx, bpm) in hrCurveValues.enumerated() {
                let fraction = Double(sampleIdx + 1) / Double(hrCurveValues.count + 1)
                let sampleTime = onset.addingTimeInterval(sleepSpan * fraction)
                hrPoints.append(HealthDataPoint(
                    id: UUID(), sampleType: .heartRate, startDate: sampleTime,
                    endDate: sampleTime, value: bpm, unit: "count/min",
                    sleepStage: nil, sourceName: "Apple Watch"
                ))
            }
            hrvPoints.append(HealthDataPoint(
                id: UUID(), sampleType: .heartRateVariabilitySDNN, startDate: onset.addingTimeInterval(7_200),
                endDate: onset.addingTimeInterval(7_260), value: 68, unit: "ms",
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
        state.overnightHeartRateByNight = extractOvernightHeartRateCurves(
            nights: analytics.observedNights,
            heartRatePoints: hrPoints
        )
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
