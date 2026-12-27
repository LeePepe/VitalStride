import Foundation
import HealthKit
import HealthKitService
import Observation
import OSLog
import SwiftUI

/// App-wide serial coordinator that manages HealthKit authorization revocation epochs,
/// cold-start/foreground verification gates, and comparable disappearance detection.
@MainActor
@Observable
final class HealthRevocationCoordinator {
    typealias CleanupToken = UUID
    typealias CleanupHandler = @MainActor (_ persistencePurgeSucceeded: Bool) async -> Void
    typealias WillPurgeHandler = @MainActor (_ newEpoch: UInt64) -> Void

    /// Three-state verification result distinguishing confirmed access, confirmed revocation,
    /// and indeterminate outcomes (transient errors, cancellation, or incomplete verification).
    enum VerificationOutcome: Equatable, Sendable {
        case verified
        case revoked
        case indeterminate
    }

    /// Typed probe result preventing transient errors, task cancellations, or incomparable
    /// empty short windows from ever triggering a false revocation purge.
    enum SampleProbeResult: Equatable, Sendable {
        case observed
        case comparableEmpty
        case incomparableEmpty
        case failed
        case cancelled
    }

    nonisolated static func isExplicitHealthKitAuthorizationDenial(_ error: any Error) -> Bool {
        if case let HealthKitServiceError.queryFailed(underlying) = error {
            return isExplicitHealthKitAuthorizationDenial(underlying)
        }
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain
            && nsError.code == HKError.Code.errorAuthorizationDenied.rawValue
    }

    private(set) var revocationEpoch: UInt64 = 0
    private(set) var isVerificationComplete = false
    private(set) var isRevocationInFlight = false
    private(set) var lastPurgeSucceeded = true

    /// True while a revocation persistence purge is actively running.
    var isPurgeInFlight: Bool { isRevocationInFlight }

    private var handlers: [CleanupToken: CleanupHandler] = [:]
    private var willPurgeHandlers: [CleanupToken: WillPurgeHandler] = [:]
    private var activeRevocationTask: Task<Bool, Never>?
    private var isColdStartVerificationInFlight = false
    private let logger = Logger(subsystem: "com.vitalstride", category: "HealthRevocation")

    init(initiallyVerified: Bool = false) {
        self.isVerificationComplete = initiallyVerified
    }

    /// Registers a cleanup callback that clears derived in-memory state when a revocation
    /// epoch runs. Returns a token that should be unregistered when the view disappears.
    @discardableResult
    func registerHandler(_ handler: @escaping CleanupHandler) -> CleanupToken {
        let token = UUID()
        handlers[token] = handler
        return token
    }

    /// Registers a synchronous pre-purge callback invoked immediately when a revocation
    /// epoch starts (before `await`ing L1/L2 persistence purge), so views can mask or
    /// strip HealthKit-derived state without leaving stale blended data on screen.
    @discardableResult
    func registerWillPurgeHandler(_ handler: @escaping WillPurgeHandler) -> CleanupToken {
        let token = UUID()
        willPurgeHandlers[token] = handler
        return token
    }

    func unregisterHandler(_ token: CleanupToken) {
        handlers.removeValue(forKey: token)
        willPurgeHandlers.removeValue(forKey: token)
    }

    /// Executes a serial global revocation epoch:
    /// 1. Increments `revocationEpoch` (invalidating in-flight view loads)
    /// 2. Purges L1/L2 caches (`purgeAllReturningSuccess`) and clears all HealthKit anchors
    /// 3. Synchronously broadcasts cleanup to all registered view/state handlers
    ///
    /// Concurrent revocation calls coalesce onto the in-flight revocation task so
    /// epochs never interleave.
    @discardableResult
    func triggerRevocation(
        cache: HealthDataCache,
        service: HealthKitService?,
        reason: String
    ) async -> Bool {
        if let activeRevocationTask {
            return await activeRevocationTask.value
        }

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            self.isRevocationInFlight = true
            self.revocationEpoch &+= 1
            let currentEpoch = self.revocationEpoch

            // Synchronously notify views before awaiting persistence purge so no
            // HealthKit-blended UI remains visible while the purge is in flight.
            let prePurgeHandlers = Array(self.willPurgeHandlers.values)
            for willPurge in prePurgeHandlers {
                willPurge(currentEpoch)
            }

            let purgeSucceeded = await cache.purgeAllReturningSuccess()
            service?.clearAllAnchors()
            self.lastPurgeSucceeded = purgeSucceeded

            let snapshotHandlers = Array(self.handlers.values)
            for handler in snapshotHandlers {
                await handler(purgeSucceeded)
            }

            self.isRevocationInFlight = false
            self.logger.info("revocation_epoch=\(currentEpoch) reason=\(reason) purge_ok=\(purgeSucceeded)")
            return purgeSucceeded
        }

        activeRevocationTask = task
        let succeeded = await task.value
        activeRevocationTask = nil
        return succeeded
    }

    /// Cold-start gate: verifies HealthKit authorization and previously observed sample
    /// types before permitting `HealthDataCache.hydrate` or cache reads to expose L2 data.
    ///
    /// `HealthRevocationCoordinator` is the sole authority allowed to flip
    /// `cache.setHydrationVerified(true)`. Only `.verified` opens L2 cache exposure;
    /// `.indeterminate` (transient error / cancellation) neither purges nor exposes L2.
    ///
    /// - If a prior purge failed across process restarts (`isPersistencePurgePending`),
    ///   retries purge first and keeps L2 blocked until confirmed deleted.
    /// - Uses DST-safe single-day `limit = 1` probes for raw `.heartRate` and comparable
    ///   local-day/window probes for sparse types. Never infers revocation from blank
    ///   unobserved types, transient errors, or task cancellation.
    @discardableResult
    func verifyAndHydrateOnLaunch(
        cache: HealthDataCache,
        service: HealthKitService,
        hydrateTypes: Set<HealthSampleType> = HealthSampleType.overviewTypes,
        calendar: Calendar = .current
    ) async -> Bool {
        if isColdStartVerificationInFlight {
            return isVerificationComplete
        }
        isColdStartVerificationInFlight = true
        defer { isColdStartVerificationInFlight = false }

        isVerificationComplete = false
        await cache.resetHydrationVerification()

        if await cache.isPersistencePurgePending {
            let purged = await triggerRevocation(
                cache: cache,
                service: service,
                reason: "pending_purge_retry"
            )
            if !purged {
                return false
            }
        }

        guard !Task.isCancelled else { return false }
        let capturedEpoch = revocationEpoch
        let capturedCachePurgeEpoch = await cache.currentPurgeEpoch

        let outcome = await verifyComparableAccess(
            cache: cache,
            service: service,
            types: nil,
            fallbackProbeTypes: hydrateTypes,
            calendar: calendar
        )
        guard !Task.isCancelled else {
            await cache.resetHydrationVerification()
            isVerificationComplete = false
            return false
        }

        switch outcome {
        case .verified:
            guard capturedEpoch == revocationEpoch,
                  !(await cache.isPersistencePurgePending),
                  !Task.isCancelled
            else {
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            let accepted = await cache.setHydrationVerified(
                true,
                expectedPurgeEpoch: capturedCachePurgeEpoch
            )
            guard accepted, capturedEpoch == revocationEpoch, !Task.isCancelled else {
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            await cache.hydrate(types: hydrateTypes)
            guard capturedEpoch == revocationEpoch, !Task.isCancelled else {
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            isVerificationComplete = true
            return true
        case .revoked:
            _ = await triggerRevocation(
                cache: cache,
                service: service,
                reason: "launch_comparable_disappearance"
            )
            isVerificationComplete = true
            return false
        case .indeterminate:
            await cache.resetHydrationVerification()
            isVerificationComplete = false
            return false
        }
    }

    /// Re-verifies authorization and all previously recorded comparable observation days
    /// (including DST-safe single-day `limit = 1` probes for raw `.heartRate`).
    /// Only returns `.verified` when every candidate probe completes cleanly without
    /// disappearance, error, or cancellation.
    func verifyComparableAccess(
        cache: HealthDataCache,
        service: HealthKitService,
        types: Set<HealthSampleType>? = nil,
        fallbackProbeTypes: Set<HealthSampleType> = HealthSampleType.overviewTypes,
        calendar: Calendar = .current
    ) async -> VerificationOutcome {
        do {
            let status = try await service.authorizationStatus()
            guard !Task.isCancelled else { return .indeterminate }
            if status != .unnecessary {
                // `.shouldRequest` / `.unknown` indicate undetermined or unrequested authorization,
                // not confirmed revocation. Never trigger a destructive global purge from them.
                return .indeterminate
            }
        } catch is CancellationError {
            return .indeterminate
        } catch {
            if Self.isExplicitHealthKitAuthorizationDenial(error) {
                return .revoked
            }
            logger.error("comparable_auth_check_error reason=\(error.localizedDescription)")
            return .indeterminate
        }

        // Unconditionally inspect persisted L2 inventory on disk first so mixed scenarios
        // (some types recorded in observed-day metadata while additional persisted L2 types exist
        // on disk, or a failing disk inventory read) never bypass per-type verification.
        let persistedTypes: Set<HealthSampleType>
        switch await cache.persistedInventoryState() {
        case .empty:
            persistedTypes = []
        case .unknown:
            return .indeterminate
        case .populated(let inventoryTypes):
            persistedTypes = inventoryTypes
        }
        guard !Task.isCancelled else { return .indeterminate }

        let observedDays = await cache.allObservedDays()
        let candidates: [(HealthSampleType, Date)]
        if let types {
            candidates = observedDays.filter { types.contains($0.key) }
        } else {
            candidates = Array(observedDays)
        }
        let observedCandidateTypes = Set(candidates.map(\.0))
        let unrecordedPersistedTypes: Set<HealthSampleType>
        if let types {
            unrecordedPersistedTypes = persistedTypes.intersection(types).subtracting(observedCandidateTypes)
        } else {
            unrecordedPersistedTypes = persistedTypes.subtracting(observedCandidateTypes)
        }

        for (sampleType, observedDayStart) in candidates {
            let probe = await probeObservedDay(
                for: sampleType,
                observedDayStart: observedDayStart,
                cache: cache,
                calendar: calendar
            )
            switch probe {
            case .observed:
                continue
            case .comparableEmpty:
                logger.info("comparable_disappearance_detected type=\(sampleType.rawValue)")
                return .revoked
            case .incomparableEmpty:
                continue
            case .failed, .cancelled:
                return .indeterminate
            }
        }

        if !unrecordedPersistedTypes.isEmpty {
            let allReadable = await service.probeAllReadableSamplesExist(for: unrecordedPersistedTypes)
            guard !Task.isCancelled else { return .indeterminate }
            if !allReadable {
                return .indeterminate
            }
        }
        return .verified
    }

    /// Probes a single previously recorded local calendar day using the DST-safe `limit = 1`
    /// existence query. Distinguishes `.observed`, `.comparableEmpty`, `.failed`, `.cancelled`.
    func probeObservedDay(
        for sampleType: HealthSampleType,
        observedDayStart: Date,
        cache: HealthDataCache,
        calendar: Calendar = .current
    ) async -> SampleProbeResult {
        guard !Task.isCancelled else { return .cancelled }
        do {
            let stillExists: Bool
            if sampleType == .sleepAnalysis {
                // Cover both calendar-day startDate metadata and legacy 18:00 night-anchor
                // metadata (`nightDate` on day D with post-midnight sleep starting on day D+1
                // before 18:00) using wall-clock calendar arithmetic so 25h fall-back DST days
                // still end at local 18:00 on day D+1 rather than 17:00.
                let windowStart = calendar.startOfDay(for: observedDayStart)
                let nextDayStart = calendar.date(byAdding: .day, value: 1, to: windowStart)
                    ?? windowStart.addingTimeInterval(86_400)
                let windowEnd = calendar.date(
                    bySettingHour: 18,
                    minute: 0,
                    second: 0,
                    of: nextDayStart
                )
                    ?? nextDayStart.addingTimeInterval(18 * 3_600)
                stillExists = try await cache.hasSamples(
                    for: .sleepAnalysis,
                    in: DateInterval(start: windowStart, end: windowEnd)
                )
            } else {
                stillExists = try await cache.hasSamples(
                    for: sampleType,
                    onLocalDay: observedDayStart,
                    calendar: calendar
                )
            }
            guard !Task.isCancelled else { return .cancelled }
            return stillExists ? .observed : .comparableEmpty
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Self.isExplicitHealthKitAuthorizationDenial(error) {
                logger.info("comparable_probe_explicit_denial type=\(sampleType.rawValue)")
                return .comparableEmpty
            }
            logger.error("comparable_probe_error type=\(sampleType.rawValue)")
            return .failed
        }
    }

    /// Privacy-conservative comparable disappearance policy:
    /// Returns `true` only when `verifyComparableAccess` confirms `.revoked`.
    func detectComparableDisappearance(
        cache: HealthDataCache,
        service: HealthKitService,
        types: Set<HealthSampleType>? = nil,
        calendar: Calendar = .current
    ) async -> Bool {
        await verifyComparableAccess(
            cache: cache,
            service: service,
            types: types,
            calendar: calendar
        ) == .revoked
    }

    /// Classifies a completed fresh fetch result against previously recorded non-numeric
    /// observed-day metadata.
    func classifyFreshFetchResult(
        for sampleType: HealthSampleType,
        freshPoints: [HealthDataPoint],
        queriedInterval: DateInterval,
        cache: HealthDataCache,
        asOf: Date? = nil,
        calendar: Calendar = .current
    ) async -> SampleProbeResult {
        if !freshPoints.isEmpty {
            return .observed
        }
        guard let lastObservedDay = await cache.lastObservedDay(for: sampleType) else {
            return .incomparableEmpty
        }
        let observedStart = calendar.startOfDay(for: lastObservedDay)
        let observedEnd = calendar.date(byAdding: .day, value: 1, to: observedStart) ?? observedStart
        let requiredEnd = asOf.map { min(observedEnd, $0) } ?? observedEnd
        let fullyCovers = queriedInterval.start <= observedStart && queriedInterval.end >= requiredEnd
        return fullyCovers ? .comparableEmpty : .incomparableEmpty
    }

    /// Evaluates whether fresh HealthKit results for a given sample type represent a
    /// comparable disappearance compared to previously observed local day evidence.
    func shouldTriggerComparableRevocation(
        for sampleType: HealthSampleType,
        freshPoints: [HealthDataPoint],
        queriedInterval: DateInterval,
        cache: HealthDataCache,
        asOf: Date? = nil,
        calendar: Calendar = .current
    ) async -> Bool {
        await classifyFreshFetchResult(
            for: sampleType,
            freshPoints: freshPoints,
            queriedInterval: queriedInterval,
            cache: cache,
            asOf: asOf,
            calendar: calendar
        ) == .comparableEmpty
    }

    /// Verifies read access for `DataView` through the single serial coordinator rather than
    /// ad-hoc cache purges. Does not purge on transient errors, cancellation, or indeterminate
    /// probes, and never opens L2 hydration verification unless full comparable verification
    /// succeeds (`.verified`).
    func verifyDataViewAccess(
        cache: HealthDataCache,
        service: HealthKitService,
        probeScope: Set<HealthSampleType>,
        calendar: Calendar = .current
    ) async -> Bool {
        if await cache.isPersistencePurgePending {
            let purged = await triggerRevocation(
                cache: cache,
                service: service,
                reason: "dataview_pending_purge_retry"
            )
            if !purged {
                return false
            }
        }

        guard !Task.isCancelled else { return false }
        let capturedEpoch = revocationEpoch
        let capturedCachePurgeEpoch = await cache.currentPurgeEpoch

        let outcome = await verifyComparableAccess(
            cache: cache,
            service: service,
            types: nil,
            fallbackProbeTypes: probeScope,
            calendar: calendar
        )
        switch outcome {
        case .revoked:
            _ = await triggerRevocation(
                cache: cache,
                service: service,
                reason: "dataview_comparable_disappearance"
            )
            return false
        case .indeterminate:
            await cache.resetHydrationVerification()
            isVerificationComplete = false
            return false
        case .verified:
            let cachedTypes = await cache.cachedTypes()
            let observedTypes = Set(await cache.allObservedDays().keys)
            let accessProbeTypes = cachedTypes.union(observedTypes).isEmpty
                ? probeScope
                : cachedTypes.union(observedTypes)
            let hasAccess = await service.probeAllReadAccess(for: accessProbeTypes)
            guard !Task.isCancelled,
                  capturedEpoch == revocationEpoch,
                  !(await cache.isPersistencePurgePending)
            else {
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            if !hasAccess {
                // Do not purge on probe failure alone because `probeReadAccess` returns `false`
                // on transient query errors; keep L2 unverified and require re-verification.
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            let accepted = await cache.setHydrationVerified(
                true,
                expectedPurgeEpoch: capturedCachePurgeEpoch
            )
            guard accepted, capturedEpoch == revocationEpoch, !Task.isCancelled else {
                await cache.resetHydrationVerification()
                isVerificationComplete = false
                return false
            }
            isVerificationComplete = true
            return true
        }
    }
}

private struct HealthRevocationCoordinatorKey: EnvironmentKey {
    static let defaultValue: HealthRevocationCoordinator? = nil
}

extension EnvironmentValues {
    var healthRevocationCoordinator: HealthRevocationCoordinator? {
        get { self[HealthRevocationCoordinatorKey.self] }
        set { self[HealthRevocationCoordinatorKey.self] = newValue }
    }
}
