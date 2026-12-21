import Foundation
import HealthKit
import HealthKitService
import os
import Testing
@testable import VitalStride

@Suite("HydrationAnalyticsState & Deep Link & Revocation")
@MainActor
struct HydrationAnalyticsStateTests {
    private final class MockHydrationHealthStore: HealthStoreProviding, Sendable {
        static let isHealthDataAvailable = true

        struct State: Sendable {
            var authStatus: HKAuthorizationStatus = .sharingAuthorized
            var requestStatus: HKAuthorizationRequestStatus = .unnecessary
            var savedSamples: [HKQuantitySample] = []
            var deletedCount = 0
            var querySamples: [HKSample] = []
            var authRequestCount = 0
        }

        private let storage = OSAllocatedUnfairLock(initialState: State())

        init(
            authStatus: HKAuthorizationStatus = .sharingAuthorized,
            requestStatus: HKAuthorizationRequestStatus = .unnecessary,
            querySamples: [HKSample] = []
        ) {
            storage.withLock { state in
                state.authStatus = authStatus
                state.requestStatus = requestStatus
                state.querySamples = querySamples
            }
        }

        var savedSamples: [HKQuantitySample] {
            storage.withLock(\.savedSamples)
        }

        var deletedCount: Int {
            storage.withLock(\.deletedCount)
        }

        var authRequestCount: Int {
            storage.withLock(\.authRequestCount)
        }

        func setAuthStatus(_ status: HKAuthorizationStatus) {
            storage.withLock { $0.authStatus = status }
        }

        func setRequestStatus(_ status: HKAuthorizationRequestStatus) {
            storage.withLock { $0.requestStatus = status }
        }

        func requestAuthorization(
            toShare typesToShare: Set<HKSampleType>,
            read typesToRead: Set<HKObjectType>
        ) async throws {
            storage.withLock { state in
                state.authRequestCount += 1
                if state.authStatus == .notDetermined {
                    state.authStatus = .sharingAuthorized
                }
            }
        }

        func statusForAuthorizationRequest(
            toShare typesToShare: Set<HKSampleType>,
            read typesToRead: Set<HKObjectType>
        ) async throws -> HKAuthorizationRequestStatus {
            storage.withLock(\.requestStatus)
        }

        func executeAnchoredQuery(
            type: HKSampleType,
            predicate: NSPredicate?,
            anchor: HKQueryAnchor?,
            limit: Int
        ) async throws -> AnchoredQueryResult {
            let samples = storage.withLock(\.querySamples)
            return AnchoredQueryResult(samples: samples, deletedObjectUUIDs: [], newAnchor: nil)
        }

        func executeObserverAnchoredQuery(
            type: HKSampleType,
            predicate: NSPredicate?,
            anchor: HKQueryAnchor?,
            limit: Int
        ) -> AsyncStream<AnchoredQueryResult> {
            AsyncStream { $0.finish() }
        }

        func stopQuery(_ query: HKQuery) {}

        func executeSampleQuery(
            type: HKSampleType,
            predicate: NSPredicate?,
            limit: Int
        ) async throws -> [HKSample] {
            storage.withLock(\.querySamples)
        }

        func save(_ object: HKObject) async throws {
            if let quantitySample = object as? HKQuantitySample {
                storage.withLock { state in
                    state.savedSamples.append(quantitySample)
                }
            }
        }

        func delete(_ objects: [HKObject]) async throws {
            storage.withLock { state in
                state.deletedCount += objects.count
            }
        }

        func authorizationStatus(for type: HKObjectType) -> HKAuthorizationStatus {
            storage.withLock(\.authStatus)
        }
    }

    private final class StubWaterDataProvider: HealthDataProviding, Sendable {
        private let storage: OSAllocatedUnfairLock<[HealthDataPoint]>

        init(points: [HealthDataPoint]) {
            self.storage = OSAllocatedUnfairLock(initialState: points)
        }

        func setPoints(_ points: [HealthDataPoint]) {
            storage.withLock { $0 = points }
        }

        func fetchData(
            for sampleType: HealthSampleType,
            dateRange: DateInterval?
        ) async throws -> HealthFetchResult {
            let points = storage.withLock { $0 }
            return HealthFetchResult(dataPoints: points, deletedObjectIDs: [])
        }
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.vitalstride.tests.hydration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Step adjustment clamps strictly to 50...1000 mL and never stores health intake totals")
    func stepClampingAndPrivacyIsolation() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )
        #expect(state.stepMilliliters == 250)

        for _ in 0..<25 {
            state.decrementStep()
        }
        #expect(state.stepMilliliters == 50)

        for _ in 0..<40 {
            state.incrementStep()
        }
        #expect(state.stepMilliliters == 1_000)

        let persistedKeys = Set(defaults.persistentDomain(forName: suiteName)?.keys.map { $0 } ?? [])
        #expect(persistedKeys.isSubset(of: [HydrationPreferences.stepStorageKey, HydrationPreferences.goalStorageKey]))
    }

    @Test("Deep-link parser accepts valid hydration URLs and rejects invalid or out-of-range parameters")
    func deepLinkParsingValidation() throws {
        let openURL = try #require(URL(string: "vitalstride://hydration"))
        #expect(HydrationPreferences.parseDeepLink(openURL) == .openDetail)

        let logURL = try #require(URL(string: "vitalstride://hydration/log?ml=350"))
        #expect(HydrationPreferences.parseDeepLink(logURL) == .logWater(milliliters: 350))

        let minURL = try #require(URL(string: "vitalstride://hydration/log?ml=50"))
        #expect(HydrationPreferences.parseDeepLink(minURL) == .logWater(milliliters: 50))

        let maxURL = try #require(URL(string: "vitalstride://hydration/log?ml=1000"))
        #expect(HydrationPreferences.parseDeepLink(maxURL) == .logWater(milliliters: 1_000))

        let invalidURLs = [
            "https://vitalstride.app/hydration/log?ml=250",
            "vitalstride://workout/log?ml=250",
            "vitalstride://hydration/unknown",
            "vitalstride://hydration/log",
            "vitalstride://hydration/log?ml=abc",
            "vitalstride://hydration/log?ml=0",
            "vitalstride://hydration/log?ml=49",
            "vitalstride://hydration/log?ml=1001",
            "vitalstride://hydration/log?ml=-250",
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            #expect(HydrationPreferences.parseDeepLink(url) == nil)
        }
    }

    @Test("logWater saves idempotent HKQuantitySample with sync metadata and requests feature-scoped auth when notDetermined")
    func logWaterIdempotentWriteAndAuth() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .notDetermined)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-state")
        let provider = StubWaterDataProvider(points: [])
        let cache = HealthDataCache(dataProvider: provider)

        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )
        let ok = await state.logWater(milliliters: 300, cache: cache, service: service)

        #expect(ok == true)
        #expect(store.authRequestCount == 1)
        #expect(store.savedSamples.count == 1)
        let saved = store.savedSamples.first
        #expect(saved?.quantity.doubleValue(for: .literUnit(with: .milli)) == 300)
        let syncID = saved?.metadata?[HKMetadataKeySyncIdentifier] as? String
        #expect(syncID?.hasPrefix("com.vitalstride.hydration.") == true)
        #expect(saved?.metadata?[HKMetadataKeySyncVersion] as? Int == 1)
    }

    @Test("deleteOwnedEntry protects external Apple Health entries without touching HealthStore")
    func deleteProtectsExternalSamples() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-delete")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let externalEntry = HydrationEntry(
            id: UUID(),
            timestamp: Date(),
            milliliters: 500,
            sourceName: "Health",
            sourceBundleIdentifier: "com.apple.Health",
            isOwnedByCurrentApp: false
        )

        let deleted = await state.deleteOwnedEntry(externalEntry, cache: cache, service: service)
        #expect(deleted == false)
        #expect(store.deletedCount == 0)
    }

    @Test("HealthRevocationCoordinator willPurge and didPurge immediately clear in-memory hydration data")
    func revocationClearsInMemoryHydration() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let ownedPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: now,
            endDate: now,
            value: 600,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-revocation")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: [ownedPoint]))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)

        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )
        await state.load(cache: cache, service: service, forceRefresh: false, asOf: now)
        #expect(state.summary.todayTotalMilliliters == 600)

        let willToken = coordinator.registerWillPurgeHandler { newEpoch in
            state.resetForRevocation(newEpoch: newEpoch)
        }
        let didToken = coordinator.registerHandler { _ in
            state.resetForRevocation(newEpoch: coordinator.revocationEpoch)
        }
        defer {
            coordinator.unregisterHandler(willToken)
            coordinator.unregisterHandler(didToken)
        }

        _ = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "unit_test_revocation"
        )
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        #expect(state.revocationEpoch == coordinator.revocationEpoch)
    }
}
