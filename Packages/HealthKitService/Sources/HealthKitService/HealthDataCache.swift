import Foundation
import HealthKit
import os

// MARK: - HealthDataProviding

public protocol HealthDataProviding: Sendable {
    func fetchData(
        for sampleType: HealthSampleType,
        dateRange: DateInterval?
    ) async throws -> HealthFetchResult
}

extension HealthKitService: HealthDataProviding {}

// MARK: - WorkoutDataProviding

public protocol WorkoutDataProviding: Sendable {
    func fetchWorkouts(dateRange: DateInterval?) async throws -> WorkoutFetchResult
}

protocol WorkoutPreparedDataProviding: WorkoutDataProviding, Sendable {
    func prepareWorkoutSnapshot(dateRange: DateInterval?) async throws -> PreparedWorkoutFetch
    func prepareWorkoutChanges(dateRange: DateInterval?) async throws -> PreparedWorkoutFetch
    func acceptPreparedWorkoutFetch(_ prepared: PreparedWorkoutFetch)
    func rejectPreparedWorkoutFetch(_ prepared: PreparedWorkoutFetch)
}

protocol WorkoutCheckpointTracking: Sendable {
    func currentWorkoutCheckpoint() -> WorkoutAnchorCheckpoint?
}

extension HealthKitService: WorkoutDataProviding, WorkoutPreparedDataProviding {}

// MARK: - AvailableTypesProbing

public protocol AvailableTypesProbing: Sendable {
    func probeAvailableTypes(from types: Set<HealthSampleType>) async -> Set<HealthSampleType>
}

extension HealthKitService: AvailableTypesProbing {}

// MARK: - SampleExistenceProbing

public protocol SampleExistenceProbing: Sendable {
    func hasSamples(
        for sampleType: HealthSampleType,
        onLocalDay dayStart: Date,
        calendar: Calendar
    ) async throws -> Bool
    func hasSamples(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> Bool
}

public extension SampleExistenceProbing {
    func hasSamples(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> Bool {
        try await hasSamples(for: sampleType, onLocalDay: dateRange.start, calendar: .current)
    }
}

extension HealthKitService: SampleExistenceProbing {}

// MARK: - CacheTelemetry

public struct CacheTelemetry: Sendable, Equatable {
    public let hits: Int
    public let misses: Int
    public let refreshes: Int

    public init(hits: Int, misses: Int, refreshes: Int) {
        self.hits = hits
        self.misses = misses
        self.refreshes = refreshes
    }
}

// MARK: - HealthDataCache

public actor HealthDataCache {
    private static let purgePendingDefaultsKey = "com.vitalstride.healthdatacache.persistencePurgePending"
    private static let comparableEvidenceDefaultsKey = "com.vitalstride.healthdatacache.comparableObservedDays"

    private struct CacheEntry {
        let dataPoints: [HealthDataPoint]
        let coveredRange: DateInterval?
        let fetchedAt: Date
    }

    private struct WorkoutCacheEntry {
        let workouts: [HealthWorkoutRecord]
        let coveredRange: DateInterval?
        let provenance: WorkoutProvenance
        let checkpoint: WorkoutAnchorCheckpoint?

        enum WorkoutProvenance {
            case baselineSnapshot
            case anchoredChanges
            case explicitRangeSnapshot
            case legacyFetch
        }
    }

    private struct FetchKey: Hashable {
        let sampleType: HealthSampleType
        let rangeStart: Date?
        let rangeEnd: Date?

        init(_ sampleType: HealthSampleType, _ dateRange: DateInterval?) {
            self.sampleType = sampleType
            self.rangeStart = dateRange?.start
            self.rangeEnd = dateRange?.end
        }
    }

    private struct WorkoutFetchKey: Hashable {
        let semantic: WorkoutAnchorSource
        let rangeStart: Date?
        let rangeEnd: Date?

        init(semantic: WorkoutAnchorSource, dateRange: DateInterval?) {
            self.semantic = semantic
            self.rangeStart = dateRange?.start
            self.rangeEnd = dateRange?.end
        }
    }

    public static let defaultTTL: TimeInterval = 3600

    private var cache: [HealthSampleType: CacheEntry] = [:]
    private var inFlightFetches: [FetchKey: Task<[HealthDataPoint], any Error>] = [:]
    private var backgroundRefreshTasks: [HealthSampleType: Task<Void, Never>] = [:]
    private var persistTasks: [HealthSampleType: Task<Void, Never>] = [:]
    private var activePersistenceWrites: [UUID: Task<Void, Never>] = [:]
    private let dataProvider: any HealthDataProviding
    private let persistence: (any HealthCachePersisting)?
    /// Optional cross-package revocation hooks. Each conformer is invoked
    /// best-effort during `handleAuthorizationRevoked` — one failure does
    /// not block the others. Populated by the app target (spec 019 Stage 3c
    /// injects `RoutingSignalStore` here so the Telemetry `.none` partition
    /// is purged on HealthKit revoke, per MY-1381 追加需求).
    private let revocationHandlers: [any AuthorizationRevocationHandling]
    private let cacheTTL: TimeInterval
    private var generation: UInt64 = 0
    private var purgeEpoch: UInt64 = 0
    private let stateDefaults: UserDefaults?
    private let stateKeyPrefix: String
    private var inMemoryPurgePending: Bool = false
    private var inMemoryObservedDays: [HealthSampleType: Date] = [:]
    private var hydrationVerified: Bool
    // Per-type explicit-refresh generation. Bumped on every refresh() and on
    // invalidate/invalidateAll so any in-flight background refresh whose
    // performFetch started under the old value must NOT commit its result to
    // the cache (its result would race with — or worse, merge into — the
    // explicit refresh's whole-entry replacement).
    private var refreshGenerations: [HealthSampleType: UInt64] = [:]

    private var hitCounts: [HealthSampleType: Int] = [:]
    private var missCounts: [HealthSampleType: Int] = [:]
    private var refreshCounts: [HealthSampleType: Int] = [:]

    private var workoutCache: WorkoutCacheEntry?
    private var workoutInFlightFetches: [WorkoutFetchKey: Task<[HealthWorkoutRecord], any Error>] = [:]
    private var workoutRequestOwners: [WorkoutFetchKey: WorkoutRequestOwner] = [:]
    private struct WorkoutRequestOwner: Sendable {
        let generation: UInt64
        let requestID: UUID
    }
    private let workoutProvider: (any WorkoutDataProviding)?
    private var workoutHitCount: Int = 0
    private var workoutMissCount: Int = 0
    private var workoutRefreshCount: Int = 0
    private var workoutGeneration: UInt64 = 0

    private var availableTypes: Set<HealthSampleType>?
    private var availableTypesFetchedAt: Date?
    private var availableTypesProbeTask: Task<Void, Never>?
    private var availableTypesPersistTask: Task<Void, Never>?
    private let typesProber: (any AvailableTypesProbing)?
    private let sampleExistenceProber: (any SampleExistenceProbing)?

    private let logger = Logger(subsystem: "com.vitalstride", category: "HealthDataCache")
    private let signposter = OSSignposter(subsystem: "com.vitalstride", category: "HealthDataCache")
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    public init(
        dataProvider: any HealthDataProviding,
        workoutProvider: (any WorkoutDataProviding)? = nil,
        persistence: (any HealthCachePersisting)? = nil,
        typesProber: (any AvailableTypesProbing)? = nil,
        sampleExistenceProber: (any SampleExistenceProbing)? = nil,
        revocationHandlers: [any AuthorizationRevocationHandling] = [],
        cacheTTL: TimeInterval = HealthDataCache.defaultTTL,
        stateDefaults: UserDefaults? = nil,
        stateKeyPrefix: String = "default",
        requireHydrationVerification: Bool = false
    ) {
        self.dataProvider = dataProvider
        self.workoutProvider = workoutProvider
        self.persistence = persistence
        self.typesProber = typesProber
        self.sampleExistenceProber = sampleExistenceProber ?? (dataProvider as? any SampleExistenceProbing)
        self.revocationHandlers = revocationHandlers
        self.cacheTTL = cacheTTL
        self.stateDefaults = stateDefaults
        self.stateKeyPrefix = stateKeyPrefix
        self.hydrationVerified = !requireHydrationVerification
    }

    // MARK: - Purge Epoch & Cold-Start Gate

    public var currentPurgeEpoch: UInt64 {
        purgeEpoch
    }

    public var isPersistencePurgePending: Bool {
        if let stateDefaults {
            return stateDefaults.bool(forKey: purgePendingStorageKey)
        }
        return inMemoryPurgePending
    }

    public var isHydrationVerified: Bool {
        hydrationVerified
    }

    /// Atomically updates `hydrationVerified` inside the cache actor.
    /// Setting `verified == true` requires an exact match against the current `purgeEpoch`
    /// and `!isPersistencePurgePending`, eliminating cross-actor TOCTOU windows where an
    /// intervening revocation could be overwritten by a stale verification result.
    @discardableResult
    public func setHydrationVerified(
        _ verified: Bool = true,
        expectedPurgeEpoch: UInt64
    ) -> Bool {
        if !verified {
            hydrationVerified = false
            return true
        }
        guard !isPersistencePurgePending else {
            hydrationVerified = false
            return false
        }
        guard expectedPurgeEpoch == purgeEpoch else {
            return false
        }
        hydrationVerified = true
        return true
    }

    /// Explicitly clears `hydrationVerified` without requiring an epoch check.
    public func resetHydrationVerification() {
        hydrationVerified = false
    }

    /// Result of inspecting persisted L2 cache inventory on disk.
    /// Distinguishes an empty store, concrete persisted sample types, and unknown/failed reads
    /// so cold-start verification can fail closed when disk state is unreadable.
    public enum PersistedInventoryState: Sendable, Equatable {
        case empty
        case populated(Set<HealthSampleType>)
        case unknown
    }

    /// Returns the exact set of sample types currently stored in L2 persistence.
    /// Returns `.unknown` when persistence inspection throws or contains unrecognized sample types
    /// so callers fail closed instead of opening unverified disk caches.
    public func persistedInventoryState() async -> PersistedInventoryState {
        guard let persistence else { return .empty }
        do {
            let entries = try await persistence.loadAll()
            let available = try await persistence.loadAvailableTypes()
            var sampleTypes: Set<HealthSampleType> = []
            for entry in entries {
                guard let parsed = HealthSampleType(rawValue: entry.sampleType) else {
                    return .unknown
                }
                sampleTypes.insert(parsed)
            }
            if let available {
                for rawValue in available.typeRawValues {
                    guard let parsed = HealthSampleType(rawValue: rawValue) else {
                        return .unknown
                    }
                    sampleTypes.insert(parsed)
                }
            }
            return sampleTypes.isEmpty ? .empty : .populated(sampleTypes)
        } catch {
            logger.error("healthkit_cache_inventory_read_failed")
            return .unknown
        }
    }

    // MARK: - Non-Numeric Comparable Observation Evidence (Cold-Start / Foreground Recovery)

    /// Records the latest observed local `startOfDay` for a sample type.
    /// Privacy (Constitution §I): stores ONLY sample type identifiers and local day timestamps — never numeric values.
    public func recordObservedDay(
        _ dayStart: Date,
        for sampleType: HealthSampleType,
        expectedPurgeEpoch: UInt64? = nil,
        calendar: Calendar = .current
    ) {
        guard !isPersistencePurgePending else { return }
        if let expectedPurgeEpoch, expectedPurgeEpoch != purgeEpoch {
            return
        }
        let normalizedDay = calendar.startOfDay(for: dayStart)
        var map = comparableObservedDaysMap()
        if let existing = map[sampleType], existing >= normalizedDay {
            return
        }
        map[sampleType] = normalizedDay
        saveComparableObservedDaysMap(map)
    }

    public func lastObservedDay(for sampleType: HealthSampleType) -> Date? {
        comparableObservedDaysMap()[sampleType]
    }

    public func allObservedDays() -> [HealthSampleType: Date] {
        comparableObservedDaysMap()
    }

    public func clearObservedDays() {
        if let stateDefaults {
            stateDefaults.removeObject(forKey: comparableEvidenceStorageKey)
        } else {
            inMemoryObservedDays = [:]
        }
    }

    // MARK: - Single-Day Existence Probe & Uncached Range Read

    /// DST-safe single local-day existence probe (`limit = 1`), forwarded to `HealthKitService`.
    public func hasSamples(
        for sampleType: HealthSampleType,
        onLocalDay dayStart: Date,
        calendar: Calendar = .current
    ) async throws -> Bool {
        guard let sampleExistenceProber else {
            return false
        }
        let capturedEpoch = purgeEpoch
        let exists = try await sampleExistenceProber.hasSamples(
            for: sampleType,
            onLocalDay: dayStart,
            calendar: calendar
        )
        guard purgeEpoch == capturedEpoch else {
            return false
        }
        return exists
    }

    /// Interval existence probe (`limit = 1`) forwarded to `HealthKitService`, used for
    /// sleep-night comparable windows spanning past midnight (legacy 18:00 anchor compatibility).
    public func hasSamples(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> Bool {
        guard let sampleExistenceProber else {
            return false
        }
        let capturedEpoch = purgeEpoch
        let exists = try await sampleExistenceProber.hasSamples(
            for: sampleType,
            in: dateRange
        )
        guard purgeEpoch == capturedEpoch else {
            return false
        }
        return exists
    }

    /// Reads an explicit date range directly from the provider without reading or mutating
    /// the wide-window L1/L2 cache or scheduling SWR.
    public func fetchDirect(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> [HealthDataPoint] {
        let capturedEpoch = purgeEpoch
        let result = try await dataProvider.fetchData(for: sampleType, dateRange: dateRange)
        guard purgeEpoch == capturedEpoch else {
            return []
        }
        return Self.filtered(result.dataPoints, by: dateRange)
    }

    // MARK: - Hydration

    public func hydrate(types: Set<HealthSampleType>? = nil) async {
        guard let persistence else { return }
        guard !isPersistencePurgePending else {
            logger.info("hydrate skipped — persistence purge pending")
            return
        }
        guard hydrationVerified else {
            logger.info("hydrate skipped — cold-start verification pending")
            return
        }
        let capturedEpoch = purgeEpoch
        let capturedGeneration = generation

        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("hydrate_available_types", id: signpostID)

        do {
            if let persisted = try await persistence.loadAvailableTypes() {
                guard purgeEpoch == capturedEpoch,
                      generation == capturedGeneration,
                      !isPersistencePurgePending,
                      hydrationVerified else {
                    signposter.endInterval("hydrate_available_types", state)
                    logger.info("hydrate available types discarded due to epoch/gate change")
                    return
                }
                let restored = Set(persisted.typeRawValues.compactMap { HealthSampleType(rawValue: $0) })
                availableTypes = restored
                availableTypesFetchedAt = persisted.fetchedAt
                logger.info("restored \(restored.count) available types from L2")
            } else {
                logger.info("first-time probe, no L2 available types data")
            }
        } catch {
            logger.info("available types L2 hydration failed")
        }

        signposter.endInterval("hydrate_available_types", state)

        do {
            let entries: [PersistedCacheEntry]
            if let types {
                entries = try await loadEntries(for: types, from: persistence)
            } else {
                entries = try await persistence.loadAll()
            }
            guard purgeEpoch == capturedEpoch,
                  generation == capturedGeneration,
                  !isPersistencePurgePending,
                  hydrationVerified else {
                logger.info("hydrate entries discarded due to epoch/gate change")
                return
            }
            var hydratedCount = 0
            for entry in entries {
                guard let sampleType = HealthSampleType(rawValue: entry.sampleType) else { continue }
                guard let decoded = decodePersisted(entry) else { continue }
                cache[sampleType] = CacheEntry(
                    dataPoints: decoded.dataPoints,
                    coveredRange: decoded.coveredRange,
                    fetchedAt: entry.fetchedAt
                )
                hydratedCount += 1
            }
            logger.info("hydrated \(hydratedCount) entries from persistence")
        } catch {
            logger.info("persistence hydration failed")
        }
    }

    private func loadEntries(
        for types: Set<HealthSampleType>,
        from persistence: any HealthCachePersisting
    ) async throws -> [PersistedCacheEntry] {
        var results: [PersistedCacheEntry] = []
        for type in types {
            if let entry = try await persistence.load(sampleType: type.rawValue) {
                results.append(entry)
            }
        }
        return results
    }

    // MARK: - Query

    public func data(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval? = nil
    ) async throws -> [HealthDataPoint] {
        if isPersistencePurgePending {
            logger.info("healthkit_cache_read_blocked_purge_pending type=\(sampleType.rawValue)")
            return []
        }

        if let entry = cache[sampleType], Self.coversRange(entry.coveredRange, requested: dateRange) {
            hitCounts[sampleType, default: 0] += 1
            let stale = Self.isStale(entry.fetchedAt, ttl: cacheTTL)
            logger.info(
                "healthkit_cache_hit type=\(sampleType.rawValue) stale=\(stale) total=\(self.hitCounts[sampleType, default: 0])"
            )
            if stale {
                scheduleBackgroundRefresh(sampleType: sampleType, dateRange: entry.coveredRange)
            }
            return Self.filtered(entry.dataPoints, by: dateRange)
        }

        if hydrationVerified, let persistence {
            let l2Epoch = purgeEpoch
            let l2Generation = generation
            if let persisted = try? await persistence.load(sampleType: sampleType.rawValue),
               purgeEpoch == l2Epoch,
               generation == l2Generation,
               !isPersistencePurgePending,
               hydrationVerified,
               let decoded = decodePersisted(persisted),
               Self.coversRange(decoded.coveredRange, requested: dateRange)
            {
                let entry = CacheEntry(
                    dataPoints: decoded.dataPoints,
                    coveredRange: decoded.coveredRange,
                    fetchedAt: persisted.fetchedAt
                )
                cache[sampleType] = entry
                hitCounts[sampleType, default: 0] += 1
                logger.info(
                    "healthkit_cache_l2_hit type=\(sampleType.rawValue) total=\(self.hitCounts[sampleType, default: 0])"
                )
                if Self.isStale(persisted.fetchedAt, ttl: cacheTTL) {
                    scheduleBackgroundRefresh(sampleType: sampleType, dateRange: decoded.coveredRange)
                }
                return Self.filtered(decoded.dataPoints, by: dateRange)
            }
            if purgeEpoch != l2Epoch || isPersistencePurgePending {
                return []
            }
        }

        missCounts[sampleType, default: 0] += 1
        logger.info(
            "healthkit_cache_miss type=\(sampleType.rawValue) total=\(self.missCounts[sampleType, default: 0])"
        )

        let points = try await fetchCoalesced(sampleType: sampleType, dateRange: dateRange)
        return Self.filtered(points, by: dateRange)
    }

    // MARK: - Refresh

    public func refresh(
        _ sampleType: HealthSampleType,
        in dateRange: DateInterval? = nil
    ) async throws -> [HealthDataPoint] {
        if isPersistencePurgePending {
            logger.info("healthkit_cache_refresh_blocked_purge_pending type=\(sampleType.rawValue)")
            return []
        }
        cancelInFlightFetches(for: sampleType)
        // Cancel any already-scheduled background refresh for this type and
        // bump the per-type refresh generation. An in-flight background
        // refresh whose Task.cancel arrives too late — or whose performFetch
        // has already awaited the provider — will see the bumped generation
        // in performFetch's post-await guard and abandon its cache write.
        // This is what makes explicit refresh deterministically win over any
        // previously scheduled background refresh for the same sample type,
        // even when the background refresh completes strictly after the
        // explicit refresh has replaced the entry.
        backgroundRefreshTasks[sampleType]?.cancel()
        backgroundRefreshTasks[sampleType] = nil
        refreshGenerations[sampleType, default: 0] &+= 1

        refreshCounts[sampleType, default: 0] += 1
        logger.info(
            "healthkit_cache_refresh type=\(sampleType.rawValue) total=\(self.refreshCounts[sampleType, default: 0])"
        )

        let points = try await performFetch(
            sampleType: sampleType,
            dateRange: dateRange,
            replaceExistingRange: true
        )
        return Self.filtered(points, by: dateRange)
    }

    // MARK: - Invalidation

    public func invalidate(_ sampleType: HealthSampleType) {
        cache[sampleType] = nil
        cancelInFlightFetches(for: sampleType)
        logger.info("cache invalidated type=\(sampleType.rawValue)")
    }

    public func invalidateAll() {
        generation &+= 1
        cache = [:]
        for task in inFlightFetches.values { task.cancel() }
        inFlightFetches = [:]
        for task in backgroundRefreshTasks.values { task.cancel() }
        backgroundRefreshTasks = [:]
        for task in persistTasks.values { task.cancel() }
        persistTasks = [:]
        workoutCache = nil
        for task in workoutInFlightFetches.values { task.cancel() }
        workoutInFlightFetches = [:]
        workoutRequestOwners = [:]
        availableTypes = nil
        availableTypesFetchedAt = nil
        availableTypesProbeTask?.cancel()
        availableTypesProbeTask = nil
        availableTypesPersistTask?.cancel()
        availableTypesPersistTask = nil
        resetTelemetry()
        logger.info("cache invalidated all")
    }

    // MARK: - Authorization

    public func handleAuthorizationRevoked() async {
        _ = await purgeAllReturningSuccess()
    }

    /// Clears L1 caches, L2 persistence, and registered revocation handlers, returning `true`
    /// only when L2 persistence deletion and all revocation handlers succeeded without error.
    public func purgeAllReturningSuccess() async -> Bool {
        purgeEpoch &+= 1
        let myEpoch = purgeEpoch
        setPersistencePurgePending(true)
        clearObservedDays()
        if let healthKitService = dataProvider as? HealthKitService {
            healthKitService.clearAllAnchors()
        }
        let inFlightWrites = Array(activePersistenceWrites.values)
        invalidateAll()
        // Fence and drain all in-flight persistence writes started under previous epochs
        // before executing L2 deletion so a slow write cannot land after deleteAll().
        for writeTask in inFlightWrites {
            await writeTask.value
        }
        var allSucceeded = true
        if let persistence {
            do {
                try await persistence.deleteAll()
                try await persistence.deleteAvailableTypes()
                logger.info("authorization revoked — cache and persistence cleared")
            } catch {
                allSucceeded = false
                logger.error("authorization revoked — cache cleared but persistence deleteAll failed: \(error)")
            }
        } else {
            logger.info("authorization revoked — cache cleared (no persistence)")
        }
        // 宪法 I / MY-1381 追加需求: purge cross-package Telemetry-partition
        // rows (e.g. `RoutingSignalEntry`) whose values may derive from
        // HealthKit. Each handler runs best-effort — one failure does not
        // block the others, and errors are logged category-only so no
        // health data or signal payload leaks into unified log.
        for (index, handler) in revocationHandlers.enumerated() {
            do {
                try await handler.purgeOnAuthorizationRevoked()
            } catch {
                allSucceeded = false
                logger.error("authorization revoked — revocation handler #\(index) purge failed category=\(String(describing: type(of: error)), privacy: .public)")
            }
        }
        if allSucceeded && purgeEpoch == myEpoch {
            setPersistencePurgePending(false)
        }
        return allSucceeded
    }

    public func handleAuthorizationRevoked(
        anchorStore: HealthKitAnchorStore,
        deviceIdentifier: String
    ) async {
        await handleAuthorizationRevoked()
        anchorStore.removeAllAnchors(for: deviceIdentifier)
        logger.info("anchors cleared for device=\(deviceIdentifier)")
    }

    // MARK: - Telemetry

    public func telemetry(for sampleType: HealthSampleType) -> CacheTelemetry {
        CacheTelemetry(
            hits: hitCounts[sampleType, default: 0],
            misses: missCounts[sampleType, default: 0],
            refreshes: refreshCounts[sampleType, default: 0]
        )
    }

    public func workoutTelemetry() -> CacheTelemetry {
        CacheTelemetry(
            hits: workoutHitCount,
            misses: workoutMissCount,
            refreshes: workoutRefreshCount
        )
    }

    public func cachedTypes() -> Set<HealthSampleType> {
        Set(cache.keys)
    }


    public func hasWorkoutCache() -> Bool {
        workoutCache != nil
    }

    // MARK: - Available Types

    public func getAvailableTypes() -> Set<HealthSampleType>? {
        availableTypes
    }

    public func probeAndUpdateAvailableTypes(from types: Set<HealthSampleType>) async {
        guard let typesProber else { return }
        guard !isPersistencePurgePending else { return }

        let probeGeneration = generation
        let probeEpoch = purgeEpoch
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("probe_available_types", id: signpostID)

        let probed = await typesProber.probeAvailableTypes(from: types)

        signposter.endInterval("probe_available_types", state)

        guard generation == probeGeneration, purgeEpoch == probeEpoch, !isPersistencePurgePending else { return }
        let fetchedAt = Date()
        availableTypes = probed
        availableTypesFetchedAt = fetchedAt
        logger.info("probe updated: \(probed.count) available types")

        persistAvailableTypesInBackground(
            types: probed,
            fetchedAt: fetchedAt,
            probeGeneration: probeGeneration,
            probeEpoch: probeEpoch
        )
    }

    public func scheduleAvailableTypesProbe(from types: Set<HealthSampleType>) {
        guard typesProber != nil else { return }
        guard !isPersistencePurgePending else { return }
        guard availableTypesProbeTask == nil else { return }

        let probeGeneration = generation
        let probeEpoch = purgeEpoch
        let task = Task {
            defer { availableTypesProbeTask = nil }
            guard self.generation == probeGeneration, self.purgeEpoch == probeEpoch, !self.isPersistencePurgePending else { return }
            await probeAndUpdateAvailableTypes(from: types)
        }
        availableTypesProbeTask = task
    }

    public func isAvailableTypesStale() -> Bool {
        guard let fetchedAt = availableTypesFetchedAt else { return true }
        return Self.isStale(fetchedAt, ttl: cacheTTL)
    }

    // MARK: - Workout Query

    public func workoutData(
        in dateRange: DateInterval? = nil
    ) async throws -> [HealthWorkoutRecord] {
        guard let workoutProvider else {
            return []
        }

        if let entry = workoutCache {
            let compatible = Self.workoutEntryCompatible(entry, for: dateRange)
            if compatible {
                workoutHitCount += 1
                logger.info(
                    "healthkit_workout_cache_hit total=\(self.workoutHitCount)"
                )
                return dateRange == nil ? entry.workouts : Self.filteredWorkouts(entry.workouts, by: dateRange)
            }
        }

        workoutMissCount += 1
        logger.info(
            "healthkit_workout_cache_miss total=\(self.workoutMissCount)"
        )

        let workouts = try await fetchWorkoutCoalesced(dateRange: dateRange, provider: workoutProvider)
        return Self.filteredWorkouts(workouts, by: dateRange)
    }

    // MARK: - Workout Refresh

    public func refreshWorkouts(
        in dateRange: DateInterval? = nil
    ) async throws -> [HealthWorkoutRecord] {
        guard let workoutProvider else {
            return []
        }

        for task in workoutInFlightFetches.values {
            task.cancel()
        }
        workoutInFlightFetches = [:]
        workoutRequestOwners = [:]

        workoutRefreshCount += 1
        logger.info(
            "healthkit_workout_cache_refresh total=\(self.workoutRefreshCount)"
        )

        let workouts = try await performWorkoutFetch(dateRange: dateRange, provider: workoutProvider)
        return Self.filteredWorkouts(workouts, by: dateRange)
    }

    // MARK: - Workout Invalidation

    public func invalidateWorkouts() {
        workoutCache = nil
        for task in workoutInFlightFetches.values {
            task.cancel()
        }
        workoutInFlightFetches = [:]
        workoutRequestOwners = [:]
        logger.info("workout cache invalidated")
    }

    // MARK: - Private — Fetch

    private func fetchCoalesced(
        sampleType: HealthSampleType,
        dateRange: DateInterval?
    ) async throws -> [HealthDataPoint] {
        let key = FetchKey(sampleType, dateRange)
        if let existingTask = inFlightFetches[key] {
            return try await existingTask.value
        }
        return try await performFetch(sampleType: sampleType, dateRange: dateRange)
    }

    private func performFetch(
        sampleType: HealthSampleType,
        dateRange: DateInterval?,
        mergeWithExisting: Bool = false,
        replaceExistingRange: Bool = false,
        scheduledRefreshGeneration: UInt64? = nil
    ) async throws -> [HealthDataPoint] {
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("healthkit_fetch", id: signpostID)
        let start = ContinuousClock.now
        let fetchGeneration = generation
        let fetchEpoch = purgeEpoch
        // For background refreshes, use the generation captured at SCHEDULE
        // time (in scheduleBackgroundRefresh). This closes the pre-dispatch
        // window: a bg refresh scheduled before refresh() bumped the counter
        // must not commit even if its Task body only starts executing after
        // the bump. For other callers, snapshot now — they cannot race with
        // themselves.
        let fetchRefreshGeneration = scheduledRefreshGeneration
            ?? refreshGenerations[sampleType, default: 0]

        let key = FetchKey(sampleType, dateRange)
        let task = Task { [dataProvider] in
            try await dataProvider.fetchData(for: sampleType, dateRange: dateRange).dataPoints
        }
        inFlightFetches[key] = task

        do {
            let points = try await task.value
            inFlightFetches[key] = nil

            if purgeEpoch != fetchEpoch || isPersistencePurgePending {
                signposter.endInterval("healthkit_fetch", state)
                logger.info("healthkit_fetch_discarded_purge_epoch type=\(sampleType.rawValue)")
                return []
            }

            var resultPoints = points
            let refreshWinsOverBackground =
                mergeWithExisting
                && refreshGenerations[sampleType, default: 0] != fetchRefreshGeneration
            if generation == fetchGeneration, !refreshWinsOverBackground {
                let existing = cache[sampleType]

                if mergeWithExisting, let existing {
                    // Background refresh path: merge fresh data into the existing
                    // entry and PRESERVE the existing coveredRange (never widen or
                    // shrink). Refreshing fetchedAt is required — otherwise the
                    // entry stays stale under TTL and every subsequent access
                    // re-schedules a redundant background refresh.
                    var pointsByID = Dictionary(
                        existing.dataPoints.map { ($0.id, $0) },
                        uniquingKeysWith: { _, new in new }
                    )
                    for point in points {
                        pointsByID[point.id] = point
                    }
                    let merged = Array(pointsByID.values).sorted { $0.startDate < $1.startDate }
                    cache[sampleType] = CacheEntry(
                        dataPoints: merged,
                        coveredRange: existing.coveredRange,
                        fetchedAt: Date()
                    )
                    persistInBackground(
                        sampleType: sampleType,
                        dataPoints: merged,
                        dateRange: existing.coveredRange,
                        fetchGeneration: fetchGeneration,
                        fetchEpoch: fetchEpoch
                    )
                    resultPoints = merged
                } else if !replaceExistingRange,
                          let existing,
                          Self.coversRange(existing.coveredRange, requested: dateRange)
                {
                    // Cache-miss path (not an explicit refresh): the existing entry
                    // already covers this fetch's range, so a narrower completed
                    // fetch must not overwrite the wider cached range. Serve the
                    // caller from the freshly-fetched narrow data and leave the
                    // wider cache entry intact (immutable — no in-place mutation).
                    resultPoints = points
                } else {
                    cache[sampleType] = CacheEntry(
                        dataPoints: points,
                        coveredRange: dateRange,
                        fetchedAt: Date()
                    )
                    persistInBackground(
                        sampleType: sampleType,
                        dataPoints: points,
                        dateRange: dateRange,
                        fetchGeneration: fetchGeneration,
                        fetchEpoch: fetchEpoch
                    )
                    resultPoints = points
                }
            } else if refreshWinsOverBackground {
                // An explicit refresh landed while this background refresh was
                // awaiting the provider. Return the freshly-fetched data to the
                // caller (for symmetry with other paths that do so) but do NOT
                // touch the cache — the explicit refresh's replacement is the
                // canonical entry.
                logger.info(
                    "healthkit_cache_bg_refresh_superseded type=\(sampleType.rawValue)"
                )
                resultPoints = points
            }

            signposter.endInterval("healthkit_fetch", state)
            logFetchDuration(sampleType: sampleType, count: resultPoints.count, start: start)
            return resultPoints
        } catch {
            inFlightFetches[key] = nil
            signposter.endInterval("healthkit_fetch", state)
            throw error
        }
    }

    // MARK: - Private — Persistence

    private func persistInBackground(
        sampleType: HealthSampleType,
        dataPoints: [HealthDataPoint],
        dateRange: DateInterval?,
        fetchGeneration: UInt64,
        fetchEpoch: UInt64
    ) {
        guard let persistence else { return }
        guard !isPersistencePurgePending else { return }
        guard let data = try? jsonEncoder.encode(dataPoints) else { return }

        let entry = PersistedCacheEntry(
            sampleType: sampleType.rawValue,
            dataPointsData: data,
            fetchedAt: Date(),
            coveredRangeStart: dateRange?.start,
            coveredRangeEnd: dateRange?.end
        )

        let writeID = UUID()
        let task = Task {
            defer {
                persistTasks[sampleType] = nil
                activePersistenceWrites[writeID] = nil
            }
            guard self.generation == fetchGeneration, self.purgeEpoch == fetchEpoch, !self.isPersistencePurgePending else { return }
            do {
                try await persistence.upsert(entry)
                if self.generation != fetchGeneration || self.purgeEpoch != fetchEpoch || self.isPersistencePurgePending {
                    try? await persistence.deleteAll()
                }
            } catch {
                logger.info("persistence write failed type=\(sampleType.rawValue)")
            }
        }
        persistTasks[sampleType] = task
        activePersistenceWrites[writeID] = task
    }

    private func persistAvailableTypesInBackground(
        types: Set<HealthSampleType>,
        fetchedAt: Date,
        probeGeneration: UInt64,
        probeEpoch: UInt64
    ) {
        guard let persistence else { return }
        guard !isPersistencePurgePending else { return }

        let entry = PersistedAvailableTypes(
            typeRawValues: Set(types.map(\.rawValue)),
            fetchedAt: fetchedAt
        )

        let writeID = UUID()
        let task = Task {
            defer {
                availableTypesPersistTask = nil
                activePersistenceWrites[writeID] = nil
            }
            guard self.generation == probeGeneration, self.purgeEpoch == probeEpoch, !self.isPersistencePurgePending else { return }
            do {
                try await persistence.saveAvailableTypes(entry)
                if self.generation != probeGeneration || self.purgeEpoch != probeEpoch || self.isPersistencePurgePending {
                    try? await persistence.deleteAvailableTypes()
                }
            } catch {
                logger.info("available types persistence write failed")
            }
        }
        availableTypesPersistTask = task
        activePersistenceWrites[writeID] = task
    }

    private func decodePersisted(
        _ persisted: PersistedCacheEntry
    ) -> (dataPoints: [HealthDataPoint], coveredRange: DateInterval?)? {
        guard let dataPoints = try? jsonDecoder.decode(
            [HealthDataPoint].self,
            from: persisted.dataPointsData
        ) else {
            return nil
        }
        let coveredRange: DateInterval?
        if let start = persisted.coveredRangeStart, let end = persisted.coveredRangeEnd {
            coveredRange = DateInterval(start: start, end: end)
        } else {
            coveredRange = nil
        }
        return (dataPoints, coveredRange)
    }

    // MARK: - Private — Background Refresh

    private func scheduleBackgroundRefresh(
        sampleType: HealthSampleType,
        dateRange: DateInterval?
    ) {
        guard backgroundRefreshTasks[sampleType] == nil else { return }
        guard !isPersistencePurgePending else { return }
        let refreshGeneration = generation
        let refreshEpoch = purgeEpoch
        // Capture the per-type refresh generation at SCHEDULE time, not when
        // the Task body starts executing. Passing this into performFetch as
        // scheduledRefreshGeneration closes the pre-dispatch window: a bg
        // refresh scheduled before an explicit refresh() bumps the counter
        // is rejected on completion, even if its Task body only starts
        // running (and would otherwise re-read the counter) after the bump.
        let scheduledRefreshGeneration = refreshGenerations[sampleType, default: 0]

        let task = Task {
            defer { backgroundRefreshTasks[sampleType] = nil }
            guard self.generation == refreshGeneration, self.purgeEpoch == refreshEpoch, !self.isPersistencePurgePending else { return }
            // Also short-circuit before dispatching the fetch when a
            // refresh() has already superseded us. This avoids a needless
            // provider round-trip; correctness still relies on the
            // post-await guard in performFetch, but this trims the window
            // when the bump lands between schedule and Task body start.
            guard refreshGenerations[sampleType, default: 0] == scheduledRefreshGeneration else {
                logger.info(
                    "healthkit_cache_bg_refresh_superseded_predispatch type=\(sampleType.rawValue)"
                )
                return
            }
            do {
                _ = try await performFetch(
                    sampleType: sampleType,
                    dateRange: dateRange,
                    mergeWithExisting: true,
                    scheduledRefreshGeneration: scheduledRefreshGeneration
                )
                guard self.purgeEpoch == refreshEpoch, !self.isPersistencePurgePending else { return }
                refreshCounts[sampleType, default: 0] += 1
                logger.info("background refresh completed type=\(sampleType.rawValue)")
            } catch {
                logger.info("background refresh failed type=\(sampleType.rawValue)")
            }
        }
        backgroundRefreshTasks[sampleType] = task
    }

    // MARK: - Private — Helpers

    private var purgePendingStorageKey: String {
        "\(Self.purgePendingDefaultsKey).\(stateKeyPrefix)"
    }

    private var comparableEvidenceStorageKey: String {
        "\(Self.comparableEvidenceDefaultsKey).\(stateKeyPrefix)"
    }

    private func setPersistencePurgePending(_ pending: Bool) {
        if let stateDefaults {
            if pending {
                stateDefaults.set(true, forKey: purgePendingStorageKey)
            } else {
                stateDefaults.removeObject(forKey: purgePendingStorageKey)
            }
        } else {
            inMemoryPurgePending = pending
        }
    }

    private func comparableObservedDaysMap() -> [HealthSampleType: Date] {
        guard let stateDefaults else {
            return inMemoryObservedDays
        }
        guard let rawDict = stateDefaults.dictionary(forKey: comparableEvidenceStorageKey) as? [String: TimeInterval] else {
            return [:]
        }
        var result: [HealthSampleType: Date] = [:]
        for (rawKey, timestamp) in rawDict {
            if let sampleType = HealthSampleType(rawValue: rawKey), timestamp.isFinite {
                result[sampleType] = Date(timeIntervalSince1970: timestamp)
            }
        }
        return result
    }

    private func saveComparableObservedDaysMap(_ map: [HealthSampleType: Date]) {
        guard let stateDefaults else {
            inMemoryObservedDays = map
            return
        }
        var encoded: [String: TimeInterval] = [:]
        for (sampleType, date) in map {
            encoded[sampleType.rawValue] = date.timeIntervalSince1970
        }
        stateDefaults.set(encoded, forKey: comparableEvidenceStorageKey)
    }

    private func cancelInFlightFetches(for sampleType: HealthSampleType) {
        let keysToRemove = inFlightFetches.keys.filter { $0.sampleType == sampleType }
        for key in keysToRemove {
            inFlightFetches[key]?.cancel()
            inFlightFetches[key] = nil
        }
    }

    private func logFetchDuration(
        sampleType: HealthSampleType,
        count: Int,
        start: ContinuousClock.Instant
    ) {
        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000
            + elapsed.components.attoseconds / 1_000_000_000_000_000
        logger.info(
            "healthkit_fetch_duration_ms type=\(sampleType.rawValue) ms=\(ms) count=\(count)"
        )
    }

    private func resetTelemetry() {
        hitCounts = [:]
        missCounts = [:]
        refreshCounts = [:]
        workoutHitCount = 0
        workoutMissCount = 0
        workoutRefreshCount = 0
    }

    private static func filtered(
        _ points: [HealthDataPoint],
        by dateRange: DateInterval?
    ) -> [HealthDataPoint] {
        guard let dateRange else { return points }
        return points.filter { dateRange.contains($0.startDate) }
    }

    private static func coversRange(
        _ cached: DateInterval?,
        requested: DateInterval?
    ) -> Bool {
        switch (cached, requested) {
        case (nil, _):
            return true
        case (_, nil):
            return false
        case let (cached?, requested?):
            return cached.start <= requested.start && cached.end >= requested.end
        }
    }

    private static func workoutEntryCompatible(_ entry: WorkoutCacheEntry, for requestedRange: DateInterval?) -> Bool {
        if requestedRange == nil {
            switch entry.provenance {
            case .baselineSnapshot, .anchoredChanges, .legacyFetch:
                return true
            case .explicitRangeSnapshot:
                return false
            }
        }

        guard let cachedRange = workoutCoverage(for: entry) else {
            return false
        }

        switch entry.provenance {
        case .explicitRangeSnapshot:
            return coversWorkoutRange(cachedRange, requested: requestedRange)
        case .baselineSnapshot, .anchoredChanges, .legacyFetch:
            return coversWorkoutRange(cachedRange, requested: requestedRange)
        }
    }

    private static func coversWorkoutRange(
        _ cached: DateInterval?,
        requested: DateInterval?
    ) -> Bool {
        switch (cached, requested) {
        case (nil, nil):
            return true
        case (nil, _), (_, nil):
            return false
        case let (cached?, requested?):
            return cached.start <= requested.start && cached.end >= requested.end
        }
    }

    private static func workoutCoverage(for entry: WorkoutCacheEntry) -> DateInterval? {
        if let coveredRange = entry.coveredRange {
            return coveredRange
        }

        guard !entry.workouts.isEmpty else { return nil }

        let earliestStart = entry.workouts.map(\.startDate).min() ?? Date()
        let latestEnd = entry.workouts.map(\.endDate).max() ?? Date()
        return DateInterval(start: earliestStart, end: latestEnd)
    }

    private static func isStale(_ fetchedAt: Date, ttl: TimeInterval) -> Bool {
        Date().timeIntervalSince(fetchedAt) > ttl
    }

    // MARK: - Private Workout Helpers

    private func fetchWorkoutCoalesced(
        dateRange: DateInterval?,
        provider: any WorkoutDataProviding
    ) async throws -> [HealthWorkoutRecord] {
        let baseline = self.workoutCache
        let semantic: WorkoutAnchorSource = if dateRange != nil {
            .explicitRangeSnapshot
        } else if let baseline, baseline.provenance != .explicitRangeSnapshot {
            .anchoredChanges
        } else {
            .baselineSnapshot
        }
        let key = WorkoutFetchKey(semantic: semantic, dateRange: dateRange)
        if let existingTask = workoutInFlightFetches[key] {
            return try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                let value = try await existingTask.value
                try Task.checkCancellation()
                return value
            }, onCancel: {
                // Coalesced waiters cancel themselves without disrupting the owning fetch.
            })
        }
        return try await performWorkoutFetch(dateRange: dateRange, provider: provider)
    }

    private func performWorkoutFetch(
        dateRange: DateInterval?,
        provider: any WorkoutDataProviding
    ) async throws -> [HealthWorkoutRecord] {
        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("healthkit_workout_fetch", id: signpostID)
        let start = ContinuousClock.now
        workoutGeneration += 1
        let fetchGeneration = workoutGeneration
        let baseline = self.workoutCache
        let semantic: WorkoutAnchorSource = if dateRange != nil {
            .explicitRangeSnapshot
        } else if let baseline, baseline.provenance != .explicitRangeSnapshot {
            .anchoredChanges
        } else {
            .baselineSnapshot
        }
        let key = WorkoutFetchKey(semantic: semantic, dateRange: dateRange)
        let requestID = UUID()
        workoutRequestOwners[key] = WorkoutRequestOwner(generation: fetchGeneration, requestID: requestID)

        let task = Task { [dateRange, provider, requestID, key, fetchGeneration] in
            if let preparedProvider = provider as? any WorkoutPreparedDataProviding {
                let baseline = self.workoutCache
                let prepared: PreparedWorkoutFetch
                do {
                    if dateRange != nil {
                        prepared = try await preparedProvider.prepareWorkoutSnapshot(dateRange: dateRange)
                    } else if let baseline, baseline.provenance != .explicitRangeSnapshot {
                        prepared = try await preparedProvider.prepareWorkoutChanges(dateRange: nil)
                    } else {
                        prepared = try await preparedProvider.prepareWorkoutSnapshot(dateRange: nil)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                }

                let merged = Self.applyPreparedWorkoutFetch(
                    current: baseline,
                    prepared: prepared,
                    requestedRange: dateRange
                )

                guard self.workoutGeneration == fetchGeneration,
                      self.workoutRequestOwners[key]?.generation == fetchGeneration,
                      self.workoutRequestOwners[key]?.requestID == requestID
                else {
                    preparedProvider.rejectPreparedWorkoutFetch(prepared)
                    throw CancellationError()
                }

                if Task.isCancelled {
                    preparedProvider.rejectPreparedWorkoutFetch(prepared)
                    throw CancellationError()
                }

                let provenance: WorkoutCacheEntry.WorkoutProvenance = switch prepared.source {
                case .baselineSnapshot:
                    .baselineSnapshot
                case .anchoredChanges:
                    .anchoredChanges
                case .explicitRangeSnapshot:
                    .explicitRangeSnapshot
                }
                let publishedEntry = WorkoutCacheEntry(
                    workouts: merged,
                    coveredRange: prepared.coverage ?? dateRange,
                    provenance: provenance,
                    checkpoint: prepared.checkpoint
                )
                self.workoutCache = publishedEntry
                self.workoutRequestOwners[key] = WorkoutRequestOwner(
                    generation: fetchGeneration,
                    requestID: requestID
                )

                if prepared.checkpoint != nil,
                   (prepared.source == .baselineSnapshot || prepared.source == .anchoredChanges) {
                    preparedProvider.acceptPreparedWorkoutFetch(prepared)
                }
                return merged
            }

            let result = try await provider.fetchWorkouts(dateRange: dateRange)
            guard self.workoutGeneration == fetchGeneration,
                  self.workoutRequestOwners[key]?.generation == fetchGeneration,
                  self.workoutRequestOwners[key]?.requestID == requestID
            else {
                throw CancellationError()
            }
            if Task.isCancelled {
                throw CancellationError()
            }
            let workouts = result.workouts
            self.workoutCache = WorkoutCacheEntry(
                workouts: workouts,
                coveredRange: dateRange,
                provenance: .legacyFetch,
                checkpoint: nil
            )
            return workouts
        }

        workoutInFlightFetches[key] = task

        do {
            let workouts = try await withTaskCancellationHandler(operation: {
                try await task.value
            }, onCancel: {
                task.cancel()
            })
            if workoutRequestOwners[key]?.requestID == requestID {
                workoutRequestOwners[key] = nil
                workoutInFlightFetches[key] = nil
            }
            signposter.endInterval("healthkit_workout_fetch", state)
            logWorkoutFetchDuration(count: workouts.count, start: start)
            return workouts
        } catch {
            if workoutRequestOwners[key]?.requestID == requestID {
                workoutRequestOwners[key] = nil
                workoutInFlightFetches[key] = nil
            }
            signposter.endInterval("healthkit_workout_fetch", state)
            throw error
        }
    }

    private static func applyPreparedWorkoutFetch(
        current: WorkoutCacheEntry?,
        prepared: PreparedWorkoutFetch,
        requestedRange: DateInterval?
    ) -> [HealthWorkoutRecord] {
        let base = current?.workouts ?? []

        switch prepared.source {
        case .baselineSnapshot:
            return Self.normalizedWorkoutSet(prepared.workouts)
        case .explicitRangeSnapshot:
            return Self.normalizedWorkoutSet(prepared.workouts)
        case .anchoredChanges:
            if prepared.workouts.isEmpty && prepared.deletedObjectIDs.isEmpty {
                return Self.normalizedWorkoutSet(base)
            }

            var byID: [UUID: HealthWorkoutRecord] = [:]
            for workout in base {
                byID[workout.id] = workout
            }
            for workout in prepared.workouts {
                byID[workout.id] = workout
            }
            for id in prepared.deletedObjectIDs {
                byID[id] = nil
            }
            let merged = Array(byID.values)
            return Self.normalizedWorkoutSet(merged)
        }
    }

    private static func normalizedWorkoutSet(
        _ workouts: [HealthWorkoutRecord]
    ) -> [HealthWorkoutRecord] {
        var deduped: [UUID: HealthWorkoutRecord] = [:]
        for workout in workouts {
            deduped[workout.id] = workout
        }
        return Array(deduped.values).sorted {
            if $0.startDate == $1.startDate {
                return $0.id.uuidString < $1.id.uuidString
            }
            return $0.startDate > $1.startDate
        }
    }

    private func logWorkoutFetchDuration(
        count: Int,
        start: ContinuousClock.Instant
    ) {
        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000
            + elapsed.components.attoseconds / 1_000_000_000_000_000
        logger.info(
            "healthkit_workout_fetch_duration_ms ms=\(ms) count=\(count)"
        )
    }

    private static func filteredWorkouts(
        _ workouts: [HealthWorkoutRecord],
        by dateRange: DateInterval?
    ) -> [HealthWorkoutRecord] {
        guard let dateRange else { return workouts }
        return workouts.filter { dateRange.contains($0.startDate) }
    }
}
