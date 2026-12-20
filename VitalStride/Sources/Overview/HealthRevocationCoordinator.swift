import Foundation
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

    private(set) var revocationEpoch: UInt64 = 0
    private(set) var isVerificationComplete = false
    private(set) var isRevocationInFlight = false
    private(set) var lastPurgeSucceeded = true

    private var handlers: [CleanupToken: CleanupHandler] = [:]
    private var activeRevocationTask: Task<Bool, Never>?
    private var activeColdStartTask: Task<Bool, Never>?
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

    func unregisterHandler(_ token: CleanupToken) {
        handlers.removeValue(forKey: token)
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
        if let activeColdStartTask {
            return await activeColdStartTask.value
        }

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            self.isVerificationComplete = false
            await cache.setHydrationVerified(false)

            if await cache.isPersistencePurgePending {
                let purged = await self.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "pending_purge_retry"
                )
                if !purged {
                    return false
                }
            }

            do {
                let status = try await service.authorizationStatus()
                guard !Task.isCancelled else { return false }
                if status != .unnecessary {
                    _ = await self.triggerRevocation(
                        cache: cache,
                        service: service,
                        reason: "launch_status_not_unnecessary"
                    )
                    self.isVerificationComplete = true
                    return false
                }
            } catch {
                self.logger.error("launch_auth_check_error reason=\(error.localizedDescription)")
                return false
            }

            let comparableDisappearance = await self.detectComparableDisappearance(
                cache: cache,
                service: service,
                calendar: calendar
            )
            guard !Task.isCancelled else { return false }

            if comparableDisappearance {
                _ = await self.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "launch_comparable_disappearance"
                )
                self.isVerificationComplete = true
                return false
            }

            await cache.setHydrationVerified(true)
            await cache.hydrate(types: hydrateTypes)
            self.isVerificationComplete = true
            return true
        }

        activeColdStartTask = task
        let verified = await task.value
        activeColdStartTask = nil
        return verified
    }

    /// Privacy-conservative comparable disappearance policy:
    /// Checks only sample types that have previously been observed on a recorded local day.
    /// Returns `true` only when a previously observed sample type now returns zero samples
    /// on its exact previously observed local calendar day without error or cancellation.
    func detectComparableDisappearance(
        cache: HealthDataCache,
        service: HealthKitService,
        types: Set<HealthSampleType>? = nil,
        calendar: Calendar = .current
    ) async -> Bool {
        let observedDays = await cache.allObservedDays()
        let candidates: [(HealthSampleType, Date)]
        if let types {
            candidates = observedDays.filter { types.contains($0.key) }
        } else {
            candidates = Array(observedDays)
        }
        guard !candidates.isEmpty else { return false }

        for (sampleType, observedDayStart) in candidates {
            guard !Task.isCancelled else { return false }
            do {
                let stillExists = try await cache.hasSamples(
                    for: sampleType,
                    onLocalDay: observedDayStart,
                    calendar: calendar
                )
                if !stillExists {
                    logger.info("comparable_disappearance_detected type=\(sampleType.rawValue)")
                    return true
                }
            } catch is CancellationError {
                return false
            } catch {
                logger.error("comparable_probe_error type=\(sampleType.rawValue)")
                return false
            }
        }
        return false
    }

    /// Evaluates whether fresh HealthKit results for a given sample type represent a
    /// comparable disappearance compared to previously observed local day evidence.
    func shouldTriggerComparableRevocation(
        for sampleType: HealthSampleType,
        freshPoints: [HealthDataPoint],
        queriedInterval: DateInterval,
        cache: HealthDataCache,
        calendar: Calendar = .current
    ) async -> Bool {
        guard freshPoints.isEmpty else { return false }
        guard let lastObservedDay = await cache.lastObservedDay(for: sampleType) else {
            return false
        }
        let observedStart = calendar.startOfDay(for: lastObservedDay)
        let observedEnd = calendar.date(byAdding: .day, value: 1, to: observedStart) ?? observedStart
        return observedStart < queriedInterval.end && observedEnd > queriedInterval.start
    }

    /// Verifies read access for `DataView` through the single serial coordinator rather than
    /// ad-hoc cache purges. Does not purge on transient errors.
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

        do {
            let status = try await service.authorizationStatus()
            if status == .shouldRequest {
                _ = await triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "dataview_status_should_request"
                )
                return false
            }

            let disappeared = await detectComparableDisappearance(
                cache: cache,
                service: service,
                types: probeScope,
                calendar: calendar
            )
            if disappeared {
                _ = await triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "dataview_comparable_disappearance"
                )
                return false
            }

            let cachedTypes = await cache.cachedTypes()
            let accessProbeTypes = cachedTypes.isEmpty ? probeScope : cachedTypes
            let hasAccess = await service.probeReadAccess(for: accessProbeTypes)
            if !hasAccess {
                _ = await triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "dataview_probe_denied"
                )
                return false
            }

            await cache.setHydrationVerified(true)
            isVerificationComplete = true
            return true
        } catch is CancellationError {
            return false
        } catch {
            logger.error("dataview_auth_check_error reason=\(error.localizedDescription)")
            return false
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
