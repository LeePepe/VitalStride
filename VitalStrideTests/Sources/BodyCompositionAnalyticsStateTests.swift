import Foundation
import HealthKit
import HealthKitService
import Testing
import VitalModels
@testable import VitalStride

@Suite("BodyCompositionAnalyticsState")
@MainActor
struct BodyCompositionAnalyticsStateTests {
    private actor MockBodyCompHealthStore: HealthStoreProviding {
        nonisolated static var isHealthDataAvailable: Bool { true }

        private var samplesByType: [HKSampleType: [HKSample]]
        private var authStatus: HKAuthorizationRequestStatus
        private var queryError: (any Error)?
        private var authError: (any Error)?
        private var throwQueryErrorAfterCount: Int?
        private var queryCount = 0
        private var suspendNextQuery = false
        private var queryContinuation: CheckedContinuation<Void, Never>?
        private var querySuspendedWaiter: CheckedContinuation<Void, Never>?
        private var suspendNextAuthCheck = false
        private var authContinuation: CheckedContinuation<Void, Never>?
        private var authSuspendedWaiter: CheckedContinuation<Void, Never>?

        init(
            samplesByType: [HKSampleType: [HKSample]] = [:],
            authStatus: HKAuthorizationRequestStatus = .unnecessary
        ) {
            self.samplesByType = samplesByType
            self.authStatus = authStatus
        }

        func setSamples(_ samples: [HKSample], for type: HKSampleType) {
            samplesByType[type] = samples
        }

        func setAuthStatus(_ status: HKAuthorizationRequestStatus) {
            authStatus = status
        }

        func setQueryError(_ error: (any Error)?) {
            queryError = error
            throwQueryErrorAfterCount = nil
        }

        func setQueryError(_ error: (any Error)?, afterSuccessfulQueries count: Int) {
            queryError = error
            throwQueryErrorAfterCount = count
            queryCount = 0
        }

        func setAuthError(_ error: (any Error)?) {
            authError = error
        }

        func setSuspendNextQuery(_ value: Bool) {
            suspendNextQuery = value
        }

        func waitUntilQuerySuspended() async {
            if queryContinuation != nil { return }
            await withCheckedContinuation { continuation in
                querySuspendedWaiter = continuation
            }
        }

        func resumeSuspendedQuery() {
            queryContinuation?.resume()
            queryContinuation = nil
        }

        func setSuspendNextAuthCheck(_ value: Bool) {
            suspendNextAuthCheck = value
        }

        func waitUntilAuthCheckSuspended() async {
            if authContinuation != nil { return }
            await withCheckedContinuation { continuation in
                authSuspendedWaiter = continuation
            }
        }

        func resumeSuspendedAuthCheck() {
            authContinuation?.resume()
            authContinuation = nil
        }

        func requestAuthorization(toShare typesToShare: Set<HKSampleType>, read typesToRead: Set<HKObjectType>) async throws {}

        func statusForAuthorizationRequest(
            toShare typesToShare: Set<HKSampleType>,
            read typesToRead: Set<HKObjectType>
        ) async throws -> HKAuthorizationRequestStatus {
            if suspendNextAuthCheck {
                suspendNextAuthCheck = false
                await withCheckedContinuation { continuation in
                    authContinuation = continuation
                    authSuspendedWaiter?.resume()
                    authSuspendedWaiter = nil
                }
            }
            if let authError { throw authError }
            return authStatus
        }

        nonisolated func executeAnchoredQuery(
            type: HKSampleType,
            predicate: NSPredicate?,
            anchor: HKQueryAnchor?,
            limit: Int
        ) async throws -> AnchoredQueryResult {
            let samples = try await fetchSamples(type: type)
            return AnchoredQueryResult(samples: samples, deletedObjectUUIDs: [], newAnchor: nil)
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
            try await fetchSamples(type: type)
        }

        func delete(_ objects: [HKObject]) async throws {}

        private func fetchSamples(type: HKSampleType) async throws -> [HKSample] {
            if suspendNextQuery && type == HKQuantityType(.bodyMass) {
                suspendNextQuery = false
                await withCheckedContinuation { continuation in
                    queryContinuation = continuation
                    querySuspendedWaiter?.resume()
                    querySuspendedWaiter = nil
                }
            }
            if let threshold = throwQueryErrorAfterCount {
                queryCount += 1
                if queryCount > threshold, let queryError {
                    throw queryError
                }
            } else if let queryError {
                throw queryError
            }
            return samplesByType[type] ?? []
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
        var willPurgeRan = false
        var sawClearedBeforeDidPurge = false
        let tokens = ContentView.registerBodyCompositionRevocationHandlers(for: state, on: coordinator)
        let willAuditToken = coordinator.registerWillPurgeHandler { _ in
            willPurgeRan = true
        }
        let didAuditToken = coordinator.registerHandler { _ in
            sawClearedBeforeDidPurge = (willPurgeRan && state.analytics == nil && !state.isAccessVerified)
        }
        defer {
            ContentView.unregisterBodyCompositionRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
            coordinator.unregisterHandler(willAuditToken)
            coordinator.unregisterHandler(didAuditToken)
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
        await store.setSamples([], for: HKQuantityType(.bodyMass))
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
        #expect(sawClearedBeforeDidPurge == true)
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
        await store.setAuthError(TransientError())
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
        #expect(state.loadState == .error)
        #expect(state.failedWindow == .thirtyDays)
        #expect(state.isAccessVerified == false)
        #expect(coordinator.revocationEpoch == 0)
        #expect((await cache.allObservedDays())[.bodyMass] == calendar.startOfDay(for: may18))

        // Clearing transient error and retrying via failedWindow recovers cleanly
        await store.setAuthError(nil)
        let retryResult = await state.verifyAndLoad(
            window: state.failedWindow ?? state.selectedWindow,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(retryResult == true)
        #expect(state.isAccessVerified == true)
        #expect(state.failedWindow == nil)
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)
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
        await store.setQueryError(QueryFailure())
        // Simulate segmented bar setting selectedWindow before verifyAndLoad runs
        state.selectedWindow = .ninetyDays
        let switched = await state.loadFresh(
            window: .ninetyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(switched == false)
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.loadedWindow == .thirtyDays)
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

    @Test("partial today interval does not falsely trigger revocation purge for same-day observed weight")
    func partialTodayIntervalDoesNotFalsePurge() async {
        let calendar = Self.utcCalendar()
        let may20Evening = Self.makeDate(year: 2026, month: 5, day: 20, hour: 21, calendar: calendar)
        let may20Morning = Self.makeDate(year: 2026, month: 5, day: 20, hour: 6, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may20Evening, end: may20Evening)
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
            asOf: may20Evening,
            calendar: calendar
        )
        #expect((await cache.allObservedDays())[.bodyMass] == calendar.startOfDay(for: may20Evening))

        // Simulate an empty partial-day fetch (asOf = May 20 06:00 does not cover the full observed day May 20)
        await store.setSamples([], for: HKQuantityType(.bodyMass))
        _ = await state.loadFresh(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: may20Morning,
            calendar: calendar
        )
        #expect(coordinator.revocationEpoch == 0)
        #expect((await cache.allObservedDays())[.bodyMass] == calendar.startOfDay(for: may20Evening))
    }

    @Test("recordObservedDay rejects writes when expectedPurgeEpoch mismatches current cache epoch")
    func recordObservedDayRejectsStalePurgeEpoch() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let store = MockBodyCompHealthStore()
        let (cache, _, _, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let staleEpoch = await cache.currentPurgeEpoch
        _ = await cache.purgeAllReturningSuccess()
        await cache.recordObservedDay(
            may18,
            for: .bodyMass,
            expectedPurgeEpoch: staleEpoch,
            calendar: calendar
        )
        #expect((await cache.allObservedDays()).isEmpty)
    }

    @Test("nearestDayPoint keeps chart selection and detail snapshot aligned on sparse gap days")
    func nearestDayPointAlignsChartAndSnapshot() async {
        let calendar = Self.utcCalendar()
        let may1 = Self.makeDate(year: 2026, month: 5, day: 1, calendar: calendar)
        let may10 = Self.makeDate(year: 2026, month: 5, day: 10, calendar: calendar)
        let may3Gap = Self.makeDate(year: 2026, month: 5, day: 3, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 75.0), start: may1, end: may1),
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.5), start: may10, end: may10)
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
        state.selectedDayDate = may3Gap

        let expected = BodyCompositionAnalyticsState.nearestDayPoint(
            to: may3Gap,
            in: state.analytics?.weightPoints ?? []
        )
        #expect(expected?.dayDate == calendar.startOfDay(for: may1))
        #expect(state.selectedDayPoint == expected)
    }

    @Test("GenericHealthAggregator filters invalid bodyFatPercentage samples and normalizes valid 0...1 ratios")
    func genericHealthAggregatorFiltersInvalidBodyFat() {
        let calendar = Self.utcCalendar()
        let may10 = Self.makeDate(year: 2026, month: 5, day: 10, hour: 9, calendar: calendar)
        let may11 = Self.makeDate(year: 2026, month: 5, day: 11, hour: 9, calendar: calendar)
        let interval = DateInterval(
            start: Self.makeDate(year: 2026, month: 5, day: 9, hour: 0, calendar: calendar),
            end: Self.makeDate(year: 2026, month: 5, day: 12, hour: 0, calendar: calendar)
        )
        let samples = [
            HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: may10, endDate: may10, value: 0.158, unit: "%", sleepStage: nil, sourceName: "Scale"),
            HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: may10, endDate: may10, value: 0.005, unit: "%", sleepStage: nil, sourceName: "Bad"),
            HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: may11, endDate: may11, value: 0.0, unit: "%", sleepStage: nil, sourceName: "Zero"),
            HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: may11, endDate: may11, value: .nan, unit: "%", sleepStage: nil, sourceName: "NaN")
        ]
        let daily = GenericHealthAggregator.aggregateDiscrete(
            dataPoints: samples,
            sampleType: .bodyFatPercentage,
            in: interval,
            calendar: calendar
        )
        #expect(daily.count == 1)
        #expect(daily[0].date == calendar.startOfDay(for: may10))
        #expect(abs(daily[0].value - 15.8) < 0.0001)
    }

    @Test("authorizationNotDetermined during loadFresh hides stale data and transitions to retryable error without global purge")
    func authorizationNotDeterminedTransitionsToRetryableErrorWithoutPurge() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18)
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
        #expect(coordinator.revocationEpoch == 0)

        await store.setAuthStatus(.shouldRequest)
        state.selectedWindow = .ninetyDays
        let loadResult = await state.loadFresh(
            window: .ninetyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(loadResult == false)
        #expect(coordinator.revocationEpoch == 0)
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.loadedWindow == .thirtyDays)
        #expect(state.failedWindow == .ninetyDays)
        #expect(state.analytics == nil)
        #expect(state.loadState == .error)
        #expect((await cache.allObservedDays())[.bodyMass] == calendar.startOfDay(for: may18))
    }

    @Test("coordinator .revoked outcome triggers global purge directly without a second re-probe")
    func coordinatorRevokedTriggersGlobalPurgeWithoutSecondProbe() async {
        struct TransientProbeError: Error {}

        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18)
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        let tokens = ContentView.registerBodyCompositionRevocationHandlers(for: state, on: coordinator)
        defer {
            ContentView.unregisterBodyCompositionRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
        }

        _ = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.analytics != nil)
        #expect(coordinator.revocationEpoch == 0)

        // Simulate comparable disappearance on the first probe (returns empty -> coordinator returns .revoked),
        // while any hypothetical second probe would throw a transient error.
        await store.setSamples([], for: HKQuantityType(.bodyMass))
        await store.setQueryError(TransientProbeError(), afterSuccessfulQueries: 1)

        let result = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(result == false)
        #expect(coordinator.revocationEpoch == 1)
        #expect(state.analytics == nil)
        #expect((await cache.allObservedDays()).isEmpty)
    }

    @Test("stale in-flight read is blocked from committing UI once a newer verification starts")
    func staleReadBlockedWhileNewVerificationInFlight() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18)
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
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)

        // Start a 90D loadFresh that suspends inside the HealthKit query with a different weight (70.0)
        await store.setSamples(
            [HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 70.0), start: may18, end: may18)],
            for: HKQuantityType(.bodyMass)
        )
        await store.setSuspendNextQuery(true)
        let staleReadTask = Task {
            await state.loadFresh(
                window: .ninetyDays,
                cache: cache,
                service: service,
                coordinator: coordinator,
                asOf: asOf,
                calendar: calendar
            )
        }
        await store.waitUntilQuerySuspended()

        // Start a new foreground verification that stays in flight
        await store.setSuspendNextAuthCheck(true)
        let newVerifyTask = Task {
            await state.verifyAndLoad(
                window: .thirtyDays,
                cache: cache,
                service: service,
                coordinator: coordinator,
                asOf: asOf,
                calendar: calendar
            )
        }
        await store.waitUntilAuthCheckSuspended()

        // Resume the stale read while new verification is still in flight -> must be rejected!
        await store.resumeSuspendedQuery()
        let staleCommitted = await staleReadTask.value
        #expect(staleCommitted == false)
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)

        // Clean up the suspended verification
        await store.resumeSuspendedAuthCheck()
        _ = await newVerifyTask.value
    }

    @Test("first-stage indeterminate verification rolls back selectedWindow to loadedWindow")
    func firstStageIndeterminateRollsBackSelectedWindow() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): [
                HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.3), start: may18, end: may18)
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
        #expect(state.loadedWindow == .thirtyDays)

        struct AuthCheckError: Error {}
        await store.setAuthError(AuthCheckError())
        state.selectedWindow = .oneYear
        let result = await state.verifyAndLoad(
            window: .oneYear,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(result == false)
        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.loadedWindow == .thirtyDays)
        #expect(state.failedWindow == .oneYear)
        #expect(state.analytics == nil)
        #expect(state.loadState == .error)
        #expect(state.isAccessVerified == false)
        #expect(coordinator.revocationEpoch == 0)

        // Retrying failedWindow after transient error clears loads the requested window cleanly
        await store.setAuthError(nil)
        let retryResult = await state.verifyAndLoad(
            window: state.failedWindow,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(retryResult == true)
        #expect(state.selectedWindow == .oneYear)
        #expect(state.loadedWindow == .oneYear)
        #expect(state.failedWindow == nil)
        #expect(state.analytics?.latestWeightPoint?.rawWeightKg == 73.3)
    }

    @Test("body-fat-only records populate analytics and expose selectedDayPoint without weight samples")
    func bodyFatOnlyPopulatesSelectedDayPoint() async {
        let calendar = Self.utcCalendar()
        let may18 = Self.makeDate(year: 2026, month: 5, day: 18, calendar: calendar)
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let store = MockBodyCompHealthStore(samplesByType: [
            HKQuantityType(.bodyFatPercentage): [
                HKQuantitySample(type: HKQuantityType(.bodyFatPercentage), quantity: HKQuantity(unit: .percent(), doubleValue: 0.164), start: may18, end: may18)
            ]
        ])
        let (cache, service, coordinator, defaults, suiteName) = Self.makeTestEnvironment(store: store)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        let loaded = await state.verifyAndLoad(
            window: .thirtyDays,
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: asOf,
            calendar: calendar
        )
        #expect(loaded == true)
        #expect(state.analytics?.weightPoints.isEmpty == true)
        #expect(state.analytics?.bodyFatPoints.count == 1)
        #expect(state.selectedDayPoint?.dayDate == calendar.startOfDay(for: may18))
        #expect(abs((state.selectedDayPoint?.bodyFatPercent ?? 0) - 16.4) < 0.0001)
    }
}
