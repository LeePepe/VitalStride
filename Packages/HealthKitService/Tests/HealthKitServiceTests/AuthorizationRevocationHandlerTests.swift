import Foundation
import HealthKit
import Testing
@testable import HealthKitService

// MY-1381 追加需求 — Verify `HealthDataCache.handleAuthorizationRevoked`
// invokes every injected `AuthorizationRevocationHandling` conformer.
// The app target uses this to purge `RoutingSignalEntry` from the
// Telemetry `.none` partition when HealthKit access is revoked (宪法 I).
struct AuthorizationRevocationHandlerTests {

    actor SpyHandler: AuthorizationRevocationHandling {
        private var _callCount = 0
        private let shouldThrow: Bool

        init(shouldThrow: Bool = false) {
            self.shouldThrow = shouldThrow
        }

        var callCount: Int { _callCount }

        func purgeOnAuthorizationRevoked() async throws {
            _callCount += 1
            if shouldThrow {
                throw NSError(domain: "test", code: 1)
            }
        }
    }

    @Test("handleAuthorizationRevoked invokes every registered revocation handler")
    func revokeInvokesAllHandlers() async {
        let mock = MockHealthDataProvider()
        let a = SpyHandler()
        let b = SpyHandler()
        let cache = HealthDataCache(
            dataProvider: mock,
            revocationHandlers: [a, b]
        )

        await cache.handleAuthorizationRevoked()

        await #expect(a.callCount == 1)
        await #expect(b.callCount == 1)
    }

    @Test("handleAuthorizationRevoked continues past a thrown handler error")
    func revokeSurvivesHandlerError() async {
        let mock = MockHealthDataProvider()
        let thrower = SpyHandler(shouldThrow: true)
        let survivor = SpyHandler()
        let cache = HealthDataCache(
            dataProvider: mock,
            revocationHandlers: [thrower, survivor]
        )

        await cache.handleAuthorizationRevoked()

        // Both handlers must run even if the first throws — the cache's
        // revoke path is best-effort per handler (宪法 I: full-clear on
        // revoke is required; a single subsystem failure MUST NOT block
        // the others).
        await #expect(thrower.callCount == 1)
        await #expect(survivor.callCount == 1)
    }

    @Test("Cache with no handlers registered behaves as before")
    func revokeWithNoHandlersIsBackwardCompatible() async {
        let mock = MockHealthDataProvider()
        let cache = HealthDataCache(dataProvider: mock)

        // Exercising the code path — no crash / assertion failure means
        // the default empty handler list is respected.
        await cache.handleAuthorizationRevoked()
    }

    private func makeIsolatedSuiteName() -> String {
        let suiteName = "com.vitalstride.tests.revocation.\(UUID().uuidString)"
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        return suiteName
    }

    @Test("Failed purge persists isPersistencePurgePending across cold restart until retry succeeds")
    func failedPurgePersistsPendingFlagAcrossRestart() async throws {
        let suiteName = makeIsolatedSuiteName()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let persistence = MockHealthCachePersistence()
        let provider = MockHealthDataProvider()
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .heartRateVariabilitySDNN,
            startDate: Date(),
            endDate: Date(),
            value: 58,
            unit: "ms",
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
        let encoded = try JSONEncoder().encode([point])
        try await persistence.upsert(
            PersistedCacheEntry(
                sampleType: HealthSampleType.heartRateVariabilitySDNN.rawValue,
                dataPointsData: encoded,
                fetchedAt: Date(),
                coveredRangeStart: nil,
                coveredRangeEnd: nil
            )
        )

        let firstCache = HealthDataCache(
            dataProvider: provider,
            persistence: persistence,
            stateDefaults: try #require(UserDefaults(suiteName: suiteName)),
            stateKeyPrefix: "restart-test"
        )
        await firstCache.recordObservedDay(Date(), for: .heartRateVariabilitySDNN)
        #expect(await firstCache.lastObservedDay(for: .heartRateVariabilitySDNN) != nil)

        // Simulate L2 deletion failure
        persistence.shouldThrow = true
        let firstResult = await firstCache.purgeAllReturningSuccess()
        #expect(!firstResult)
        #expect(await firstCache.isPersistencePurgePending)
        #expect(await firstCache.lastObservedDay(for: .heartRateVariabilitySDNN) == nil)

        // Simulate cold restart with a brand new HealthDataCache instance backed by the same defaults & L2 store
        persistence.shouldThrow = false
        let restartedCache = HealthDataCache(
            dataProvider: provider,
            persistence: persistence,
            stateDefaults: try #require(UserDefaults(suiteName: suiteName)),
            stateKeyPrefix: "restart-test"
        )
        #expect(await restartedCache.isPersistencePurgePending)

        // Hydrate and data reads must remain blocked so stale unpurged L2 is never exposed
        await restartedCache.hydrate()
        #expect(await restartedCache.cachedTypes().isEmpty)
        let blockedPoints = try await restartedCache.data(for: .heartRateVariabilitySDNN)
        #expect(blockedPoints.isEmpty)
        #expect(provider.fetchCallCount[.heartRateVariabilitySDNN] == nil)

        // Retry purge succeeds -> pending flag clears and L2 is emptied
        let retryResult = await restartedCache.purgeAllReturningSuccess()
        #expect(retryResult)
        #expect(!(await restartedCache.isPersistencePurgePending))
        #expect(persistence.store.isEmpty)
    }

    @Test("Cold-start hydration verification gate blocks L2 exposure until verified")
    func coldStartVerificationGateBlocksL2UntilVerified() async throws {
        let suiteName = makeIsolatedSuiteName()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let persistence = MockHealthCachePersistence()
        let provider = MockHealthDataProvider()
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: Date(),
            endDate: Date(),
            value: 54,
            unit: "bpm",
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
        try await persistence.upsert(
            PersistedCacheEntry(
                sampleType: HealthSampleType.restingHeartRate.rawValue,
                dataPointsData: try JSONEncoder().encode([point]),
                fetchedAt: Date(),
                coveredRangeStart: nil,
                coveredRangeEnd: nil
            )
        )

        let cache = HealthDataCache(
            dataProvider: provider,
            persistence: persistence,
            stateDefaults: try #require(UserDefaults(suiteName: suiteName)),
            stateKeyPrefix: "verify-gate",
            requireHydrationVerification: true
        )
        #expect(!(await cache.isHydrationVerified))

        // Hydrate before verification does not populate L1
        await cache.hydrate()
        #expect(await cache.cachedTypes().isEmpty)

        // Once verified, hydrate loads L2 into L1
        let currentEpoch = await cache.currentPurgeEpoch
        let accepted = await cache.setHydrationVerified(true, expectedPurgeEpoch: currentEpoch)
        #expect(accepted)
        await cache.hydrate()
        #expect(await cache.cachedTypes().contains(.restingHeartRate))
    }

    @Test("Comparable observation evidence stores only non-numeric local days and clears on purge")
    func comparableObservationEvidenceLifecycle() async throws {
        let suiteName = makeIsolatedSuiteName()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 15)))
        let day2 = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 12, hour: 9)))

        let cache = HealthDataCache(
            dataProvider: MockHealthDataProvider(),
            stateDefaults: try #require(UserDefaults(suiteName: suiteName)),
            stateKeyPrefix: "evidence-test"
        )
        await cache.recordObservedDay(day1, for: .heartRateVariabilitySDNN, calendar: calendar)
        await cache.recordObservedDay(day2, for: .heartRateVariabilitySDNN, calendar: calendar)
        // Older day should not regress latest observed day
        await cache.recordObservedDay(day1, for: .heartRateVariabilitySDNN, calendar: calendar)

        let expectedDay2Start = calendar.startOfDay(for: day2)
        #expect(await cache.lastObservedDay(for: .heartRateVariabilitySDNN) == expectedDay2Start)

        // Survives cold restart
        let restarted = HealthDataCache(
            dataProvider: MockHealthDataProvider(),
            stateDefaults: try #require(UserDefaults(suiteName: suiteName)),
            stateKeyPrefix: "evidence-test"
        )
        #expect(await restarted.lastObservedDay(for: .heartRateVariabilitySDNN) == expectedDay2Start)

        // Cleared on authorization revocation purge
        _ = await restarted.purgeAllReturningSuccess()
        #expect(await restarted.allObservedDays().isEmpty)
    }

    @Test("HealthKitService purgeEpoch discards in-flight anchor save and samples when clearAllAnchors races")
    func healthKitServicePurgeEpochBlocksStaleAnchorWrite() async throws {
        let suiteName = makeIsolatedSuiteName()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let anchorStore = HealthKitAnchorStore(
            defaults: try #require(UserDefaults(suiteName: suiteName)),
            keyPrefix: "epoch-anchor-test"
        )
        let gatedStore = GatedAnchoredHealthStore()
        let service = HealthKitService(
            healthStore: gatedStore,
            anchorStore: anchorStore,
            deviceIdentifier: "test-device"
        )

        let fetchTask = Task {
            try await service.fetchData(for: .heartRateVariabilitySDNN, dateRange: nil)
        }

        await gatedStore.waitUntilQueryStarted()
        // Simulate revocation mid-flight
        service.clearAllAnchors()
        await gatedStore.releaseQuery()

        let result = try await fetchTask.value
        #expect(result.dataPoints.isEmpty)
        #expect(anchorStore.anchor(for: .heartRateVariabilitySDNN, deviceIdentifier: "test-device") == nil)
    }

    @Test("DST-safe single-day probe uses exact local day boundaries and limit = 1")
    func dstSafeSingleDayProbeUsesLocalBoundsAndLimitOne() async throws {
        let spyStore = ProbeSpyHealthStore(returnSample: true)
        let service = HealthKitService(
            healthStore: spyStore,
            deviceIdentifier: "dst-probe-device"
        )
        let cache = HealthDataCache(
            dataProvider: service,
            sampleExistenceProber: service
        )

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        // Spring forward DST day (23 hours): 2026-03-08
        let springNoon = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let exists = try await cache.hasSamples(
            for: .heartRate,
            onLocalDay: springNoon,
            calendar: calendar
        )
        #expect(exists)
        let expectedStart = calendar.startOfDay(for: springNoon)
        let expectedEnd = try #require(calendar.date(byAdding: .day, value: 1, to: expectedStart))
        #expect(expectedEnd.timeIntervalSince(expectedStart) == 23 * 3600)
        let insideSample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 72),
            start: expectedStart.addingTimeInterval(22 * 3600),
            end: expectedStart.addingTimeInterval(22 * 3600)
        )
        let nextDaySample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 72),
            start: expectedEnd,
            end: expectedEnd
        )
        let evaluation = await spyStore.lastEvaluation(
            insideSample: insideSample,
            outsideSample: nextDaySample
        )
        #expect(evaluation?.limit == 1)
        #expect(evaluation?.matchedInside == true)
        #expect(evaluation?.matchedOutside == false)
    }

    @Test("acceptPreparedWorkoutFetch discards stale checkpoint from pre-revocation purgeEpoch")
    func acceptPreparedWorkoutFetchDiscardsStaleEpochCheckpoint() throws {
        let defaultsSuite = "com.vitalstride.tests.workout.epoch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let anchorStore = HealthKitAnchorStore(defaults: defaults)
        let service = HealthKitService(
            healthStore: ProbeSpyHealthStore(returnSample: true),
            anchorStore: anchorStore,
            deviceIdentifier: "test-workout-epoch"
        )

        let preRevocationEpoch = service.currentPurgeEpoch
        let staleCheckpoint = WorkoutAnchorCheckpoint(
            source: .baselineSnapshot,
            anchor: HKQueryAnchor(fromValue: 42)
        )
        let stalePrepared = PreparedWorkoutFetch(
            workouts: [],
            deletedObjectIDs: [],
            source: .baselineSnapshot,
            coverage: nil,
            checkpoint: staleCheckpoint,
            purgeEpoch: preRevocationEpoch
        )

        // Simulate revocation advancing purgeEpoch before the prepared workout fetch is accepted.
        service.clearAllAnchors()
        service.acceptPreparedWorkoutFetch(stalePrepared)

        #expect(anchorStore.workoutAnchor(for: "test-workout-epoch") == nil)
    }
}

private actor GatedAnchoredHealthStore: HealthStoreProviding {
    static var isHealthDataAvailable: Bool { true }

    private var started = false
    private var startedCont: CheckedContinuation<Void, Never>?
    private var released = false
    private var releaseCont: CheckedContinuation<Void, Never>?

    func waitUntilQueryStarted() async {
        if started { return }
        await withCheckedContinuation { startedCont = $0 }
    }

    func releaseQuery() {
        released = true
        releaseCont?.resume()
        releaseCont = nil
    }

    private func parkAtGate() async {
        started = true
        startedCont?.resume()
        startedCont = nil
        if !released {
            await withCheckedContinuation { releaseCont = $0 }
        }
    }

    nonisolated func requestAuthorization(toShare: Set<HKSampleType>, read: Set<HKObjectType>) async throws {}
    nonisolated func statusForAuthorizationRequest(toShare: Set<HKSampleType>, read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus {
        .unnecessary
    }

    nonisolated func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        await parkAtGate()
        let sample = HKQuantitySample(
            type: HKQuantityType(.heartRateVariabilitySDNN),
            quantity: HKQuantity(unit: .secondUnit(with: .milli), doubleValue: 64),
            start: Date(),
            end: Date()
        )
        return AnchoredQueryResult(
            samples: [sample],
            deletedObjectUUIDs: [],
            newAnchor: HKQueryAnchor(fromValue: 42)
        )
    }

    nonisolated func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult> {
        AsyncStream { $0.finish() }
    }

    nonisolated func stopQuery(_ query: HKQuery) {}
    nonisolated func executeSampleQuery(type: HKSampleType, predicate: NSPredicate?, limit: Int) async throws -> [HKSample] { [] }
    nonisolated func delete(_ objects: [HKObject]) async throws {}
}

private actor ProbeSpyHealthStore: HealthStoreProviding {
    static var isHealthDataAvailable: Bool { true }

    struct EvaluationResult: Sendable {
        let limit: Int
        let matchedInside: Bool
        let matchedOutside: Bool
    }

    private let returnSample: Bool
    private var _lastLimit: Int?
    private var _lastPredicateFormat: String?

    init(returnSample: Bool) {
        self.returnSample = returnSample
    }

    private func record(limit: Int, predicateFormat: String?) {
        _lastLimit = limit
        _lastPredicateFormat = predicateFormat
    }

    func lastEvaluation(
        insideSample: HKQuantitySample,
        outsideSample: HKQuantitySample
    ) -> EvaluationResult? {
        guard let limit = _lastLimit, let format = _lastPredicateFormat else { return nil }
        let predicate = NSPredicate(format: format)
        return EvaluationResult(
            limit: limit,
            matchedInside: predicate.evaluate(with: insideSample),
            matchedOutside: predicate.evaluate(with: outsideSample)
        )
    }

    nonisolated func requestAuthorization(toShare: Set<HKSampleType>, read: Set<HKObjectType>) async throws {}
    nonisolated func statusForAuthorizationRequest(toShare: Set<HKSampleType>, read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus {
        .unnecessary
    }

    nonisolated func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        AnchoredQueryResult(samples: [], deletedObjectUUIDs: [], newAnchor: nil)
    }

    nonisolated func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult> {
        AsyncStream { $0.finish() }
    }

    nonisolated func stopQuery(_ query: HKQuery) {}

    nonisolated func executeSampleQuery(type: HKSampleType, predicate: NSPredicate?, limit: Int) async throws -> [HKSample] {
        await record(limit: limit, predicateFormat: predicate?.predicateFormat)
        guard returnSample else { return [] }
        let sample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 70),
            start: Date(),
            end: Date()
        )
        return [sample]
    }

    nonisolated func delete(_ objects: [HKObject]) async throws {}
}
