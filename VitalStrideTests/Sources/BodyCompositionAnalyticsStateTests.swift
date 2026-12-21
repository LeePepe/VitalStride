import Foundation
import HealthKit
import HealthKitService
import Testing
import VitalModels
@testable import VitalStride

@Suite("BodyCompositionAnalyticsState")
@MainActor
struct BodyCompositionAnalyticsStateTests {
    private final class MockBodyCompHealthStore: HealthStoreProviding, @unchecked Sendable {
        static var isHealthDataAvailable: Bool { true }

        private let lock = NSLock()
        private var samplesByType: [HKSampleType: [HKSample]]
        private var authStatus: HKAuthorizationRequestStatus
        private var queryError: (any Error)?
        private var authError: (any Error)?
        private var shouldThrowOnSpecificWindow: Bool = false

        init(
            samplesByType: [HKSampleType: [HKSample]] = [:],
            authStatus: HKAuthorizationRequestStatus = .unnecessary
        ) {
            self.samplesByType = samplesByType
            self.authStatus = authStatus
        }

        func setSamples(_ samples: [HKSample], for type: HKSampleType) {
            lock.withLock { samplesByType[type] = samples }
        }

        func setAuthStatus(_ status: HKAuthorizationRequestStatus) {
            lock.withLock { authStatus = status }
        }

        func setQueryError(_ error: (any Error)?) {
            lock.withLock { queryError = error }
        }

        func setAuthError(_ error: (any Error)?) {
            lock.withLock { authError = error }
        }

        func requestAuthorization(toShare typesToShare: Set<HKSampleType>, read typesToRead: Set<HKObjectType>) async throws {}

        func statusForAuthorizationRequest(
            toShare typesToShare: Set<HKSampleType>,
            read typesToRead: Set<HKObjectType>
        ) async throws -> HKAuthorizationRequestStatus {
            try lock.withLock {
                if let authError { throw authError }
                return authStatus
            }
        }

        func executeAnchoredQuery(
            type: HKSampleType,
            predicate: NSPredicate?,
            anchor: HKQueryAnchor?,
            limit: Int
        ) async throws -> AnchoredQueryResult {
            let samples = try executeSampleQuerySync(type: type)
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

        func executeSampleQuery(type: HKSampleType, predicate: NSPredicate?, limit: Int) async throws -> [HKSample] {
            try executeSampleQuerySync(type: type)
        }

        func delete(_ objects: [HKObject]) async throws {}

        private func executeSampleQuerySync(type: HKSampleType) throws -> [HKSample] {
            try lock.withLock {
                if let queryError { throw queryError }
                return samplesByType[type] ?? []
            }
        }
    }

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int = 8, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour
        )) ?? Date(timeIntervalSince1970: 0)
    }

    private static func makeTestEnvironment(
        store: MockBodyCompHealthStore
    ) -> (HealthDataCache, HealthKitService, HealthRevocationCoordinator, UserDefaults, String) {
        let suiteName = "body-comp-state-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let anchorStore = HealthKitAnchorStore(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
        let service = HealthKitService(healthStore: store, anchorStore: anchorStore, deviceIdentifier: "test-device")
        let cache = HealthDataCache(
            dataProvider: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: suiteName
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        return (cache, service, coordinator, defaults, suiteName)
    }

    @Test("weight-only user restart never triggers false revocation purge for unobserved body fat/lean mass/BMI")
    func weightOnlyRestartDoesNotFalsePurge() async {
        let calendar = Self.utcCalendar()
        let may10 = Self.makeDate(year: 2026, month: 5, day: 10, calendar: calendar)
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 75.0), start: may10, end: may10),
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 74.0), start: may18, end: may18),
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        let firstLoadOK = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(firstLoadOK == true)
        #expect(coordinator.revocationEpoch == 0)
        #expect(state.analytics?.observedWeightDays == 2)
        #expect(state.analytics?.observedBodyFatDays == 0)

        // Only .bodyMass should have an observed day recorded; unobserved types must remain absent
        let observedDays = await cache.allObservedDays()
        #expect(observedDays[.bodyMass] == calendar.startOfDay(for: may18))
        #expect(observedDays[.bodyFatPercentage] == nil)
        #expect(observedDays[.leanBodyMass] == nil)
        #expect(observedDays[.bodyMassIndex] == nil)

        // Simulated app restart / foreground re-verification with a fresh state instance
        let restartedState = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        let secondLoadOK = await restartedState.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(secondLoadOK == true)
        #expect(coordinator.revocationEpoch == 0)
        #expect(restartedState.analytics?.latestWeightPoint?.rawWeightKg == 74.0)
    }

    @Test("true revocation clears shared state synchronously in willPurge and increments global revocation epoch")
    func trueRevocationSynchronouslyClearsWillPurgeAndPurgesGlobally() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18),
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        var sawEmptyDuringWillPurge = false
        let tokens = ContentView.registerBodyCompositionRevocationHandlers(for: state, on: coordinator)
        let auditToken = coordinator.registerWillPurgeHandler { _ in
            sawEmptyDuringWillPurge = (state.analytics == nil && !state.isAccessVerified)
        }
        defer {
            ContentView.unregisterBodyCompositionRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
            coordinator.unregisterHandler(auditToken)
        }

        let loaded = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(loaded == true)
        #expect(state.analytics != nil)

        // Simulate silent HealthKit read revocation: previously observed .bodyMass disappears
        store.setSamples([], for: HKQuantityType(.bodyMass))
        let afterRevoke = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(afterRevoke == false)
        #expect(coordinator.revocationEpoch == 1)
        #expect(sawEmptyDuringWillPurge == true)
        #expect(state.analytics == nil)
        #expect(state.loadState == .empty)
        #expect(state.isAccessVerified == false)
        #expect((await cache.allObservedDays()).isEmpty)
    }

    @Test("indeterminate verification hides stale in-memory state without purging persisted observed days")
    func indeterminateHidesStaleDataWithoutPurgingDisk() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18),
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        _ = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.analytics != nil)

        // Transient authorization check error -> .indeterminate
        struct TransientError: Error {}
        store.setAuthError(TransientError())
        let result = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(result == false)
        #expect(state.analytics == nil)
        #expect(state.loadState == .loading)
        #expect(state.isAccessVerified == false)
        #expect(coordinator.revocationEpoch == 0)
        #expect((await cache.allObservedDays())[.bodyMass] == calendar.startOfDay(for: may18))
    }

    @Test("window switch failure rolls back selectedWindow, preserves prior analytics, and records failedWindow")
    func windowSwitchFailureRollbackPreservesPriorAnalytics() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18),
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        _ = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)

        // Simulate query failure when switching to 90D
        struct QueryFailure: Error {}
        store.setQueryError(QueryFailure())
        let switched = await state.loadFresh(
            window: .ninetyDays,
            previousWindow: .thirtyDays,
            previousAnalytics: state.analytics,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(switched == false)
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.failedWindow == .ninetyDays)
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)
    }

    @Test("formatting respects kg/lb preference, 0.158->15.8% body fat normalization, and VoiceOver honest date")
    func formattingUnitsBodyFatAndVoiceOverHonestDate() {
        let calendar = Self.utcCalendar()
        let dec19 = Self.makeDate(year: 2026, month: 12, day: 19, calendar: calendar)
        let dec21 = Self.makeDate(year: 2026, month: 12, day: 21, hour: 12, calendar: calendar)

        #expect(BodyCompositionFormatter.weightString(73.3, unit: .kg) == "73.3 kg")
        #expect(BodyCompositionFormatter.weightString(73.3, unit: .lb) == "161.6 lb")
        #expect(BodyCompositionFormatter.bodyFatPercentString(0.158) == "15.8%")
        #expect(BodyCompositionFormatter.bodyFatPercentString(15.8) == "15.8%")

        let analytics = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: [
                HealthDataPoint(id: UUID(), sampleType: .bodyMass, startDate: dec19, endDate: dec19, value: 73.3, unit: "kg", sleepStage: nil, sourceName: "Scale")
            ],
            bodyFatPoints: [
                HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: dec19, endDate: dec19, value: 0.158, unit: "%", sleepStage: nil, sourceName: "Scale")
            ],
            window: .thirtyDays,
            asOf: dec21,
            calendar: calendar
        )

        let staleDate = BodyCompositionOverviewCard.staleDateLabel(for: analytics, calendar: calendar)
        #expect(staleDate != nil)
        #expect(staleDate?.contains("12/19") == true)

        let secondary = BodyCompositionOverviewCard.secondarySummaryText(for: analytics, unit: .kg)
        #expect(secondary.contains("73.3 kg"))
        #expect(secondary.contains("15.8%"))

        let a11y = BodyCompositionOverviewCard.populatedAccessibilityLabel(
            analytics: analytics,
            primaryText: BodyCompositionFormatter.weightString(analytics.latestWeightPoint?.rawWeightKg, unit: .kg),
            staleDateLabel: staleDate,
            deltaLabel: BodyCompositionOverviewCard.sevenDayDeltaPillLabel(for: analytics, unit: .kg),
            secondaryText: secondary
        )
        #expect(a11y.contains("73.3 kg"))
        #expect(a11y.contains("12/19"))
        #expect(a11y.contains("15.8%"))
    }
}
