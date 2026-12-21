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
            var statusCheckError: (any Error)?
            var statusCheckDelayNanoseconds: UInt64 = 0
            var suspendNextStatusCheck = false
            var enteredSuspendedStatusCheck = false
            var suspendedStatusCheckEntryWaiter: CheckedContinuation<Void, Never>?
            var suspendedStatusCheckRelease: CheckedContinuation<Result<HKAuthorizationRequestStatus, any Error>, Never>?
            var saveDelayNanoseconds: UInt64 = 0
            var saveError: (any Error)?
            var saveCallCount = 0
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

        var saveCallCount: Int {
            storage.withLock(\.saveCallCount)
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

        func setStatusCheckError(_ error: (any Error)?) {
            storage.withLock { $0.statusCheckError = error }
        }

        func setStatusCheckDelayNanoseconds(_ delay: UInt64) {
            storage.withLock { $0.statusCheckDelayNanoseconds = delay }
        }

        var isStatusCheckSuspended: Bool {
            storage.withLock { $0.suspendedStatusCheckRelease != nil }
        }

        func armSuspendedStatusCheck() {
            storage.withLock { state in
                state.suspendNextStatusCheck = true
                state.enteredSuspendedStatusCheck = false
            }
        }

        func waitForSuspendedStatusCheckEntry() async {
            await withCheckedContinuation { continuation in
                let alreadyEntered = storage.withLock { state -> Bool in
                    if state.enteredSuspendedStatusCheck {
                        return true
                    }
                    state.suspendedStatusCheckEntryWaiter = continuation
                    return false
                }
                if alreadyEntered {
                    continuation.resume()
                }
            }
        }

        func resumeSuspendedStatusCheck(with result: Result<HKAuthorizationRequestStatus, any Error>) {
            let continuation = storage.withLock { state -> CheckedContinuation<Result<HKAuthorizationRequestStatus, any Error>, Never>? in
                let pending = state.suspendedStatusCheckRelease
                state.suspendedStatusCheckRelease = nil
                return pending
            }
            continuation?.resume(returning: result)
        }

        func setSaveDelayNanoseconds(_ delay: UInt64) {
            storage.withLock { $0.saveDelayNanoseconds = delay }
        }

        func setSaveError(_ error: (any Error)?) {
            storage.withLock { $0.saveError = error }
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
            let shouldSuspend = storage.withLock { state -> Bool in
                guard state.suspendNextStatusCheck else { return false }
                state.suspendNextStatusCheck = false
                return true
            }
            if shouldSuspend {
                let result = await withCheckedContinuation { continuation in
                    let entryWaiter = storage.withLock { state -> CheckedContinuation<Void, Never>? in
                        state.suspendedStatusCheckRelease = continuation
                        state.enteredSuspendedStatusCheck = true
                        let waiter = state.suspendedStatusCheckEntryWaiter
                        state.suspendedStatusCheckEntryWaiter = nil
                        return waiter
                    }
                    entryWaiter?.resume()
                }
                return try result.get()
            }
            let delay = storage.withLock(\.statusCheckDelayNanoseconds)
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            if let error = storage.withLock(\.statusCheckError) {
                throw error
            }
            return storage.withLock(\.requestStatus)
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
            let (delay, errorToThrow) = storage.withLock { state -> (UInt64, (any Error)?) in
                state.saveCallCount += 1
                return (state.saveDelayNanoseconds, state.saveError)
            }
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            if let errorToThrow {
                throw errorToThrow
            }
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

    private final class StubWaterDataProvider: HealthDataProviding, SampleExistenceProbing, Sendable {
        struct State: Sendable {
            var points: [HealthDataPoint]
            var delayNanoseconds: UInt64 = 0
        }

        private let storage: OSAllocatedUnfairLock<State>

        init(points: [HealthDataPoint], delayNanoseconds: UInt64 = 0) {
            self.storage = OSAllocatedUnfairLock(
                initialState: State(points: points, delayNanoseconds: delayNanoseconds)
            )
        }

        func setPoints(_ points: [HealthDataPoint]) {
            storage.withLock { $0.points = points }
        }

        func fetchData(
            for sampleType: HealthSampleType,
            dateRange: DateInterval?
        ) async throws -> HealthFetchResult {
            let snapshot = storage.withLock { $0 }
            if snapshot.delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: snapshot.delayNanoseconds)
            }
            let points = storage.withLock(\.points)
            return HealthFetchResult(dataPoints: points, deletedObjectIDs: [])
        }

        func hasSamples(
            for sampleType: HealthSampleType,
            onLocalDay dayStart: Date,
            calendar: Calendar
        ) async throws -> Bool {
            let points = storage.withLock(\.points)
            let normalizedDay = calendar.startOfDay(for: dayStart)
            return points.contains { point in
                point.sampleType == sampleType
                    && calendar.startOfDay(for: point.startDate) == normalizedDay
            }
        }

        func hasSamples(
            for sampleType: HealthSampleType,
            in dateRange: DateInterval
        ) async throws -> Bool {
            let points = storage.withLock(\.points)
            return points.contains { point in
                point.sampleType == sampleType && dateRange.contains(point.startDate)
            }
        }
    }

    private struct TransientStatusError: Error {}

    private final class SuspendingPurgePersistence: HealthCachePersisting, Sendable {
        struct State: Sendable {
            var enteredDeleteAll = false
            var entryWaiter: CheckedContinuation<Void, Never>?
            var releaseContinuation: CheckedContinuation<Void, Never>?
        }

        private let storage = OSAllocatedUnfairLock(initialState: State())

        func waitForDeleteAllEntry() async {
            await withCheckedContinuation { continuation in
                let alreadyEntered = storage.withLock { state -> Bool in
                    if state.enteredDeleteAll {
                        return true
                    }
                    state.entryWaiter = continuation
                    return false
                }
                if alreadyEntered {
                    continuation.resume()
                }
            }
        }

        func resumeDeleteAll() {
            let continuation = storage.withLock { state -> CheckedContinuation<Void, Never>? in
                let pending = state.releaseContinuation
                state.releaseContinuation = nil
                return pending
            }
            continuation?.resume()
        }

        func loadAll() async throws -> [PersistedCacheEntry] { [] }
        func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
        func upsert(_ entry: PersistedCacheEntry) async throws {}
        func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
        func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
        func deleteAvailableTypes() async throws {}

        func deleteAll() async throws {
            await withCheckedContinuation { continuation in
                let waiter = storage.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.releaseContinuation = continuation
                    state.enteredDeleteAll = true
                    let pendingWaiter = state.entryWaiter
                    state.entryWaiter = nil
                    return pendingWaiter
                }
                waiter?.resume()
            }
        }
    }

    private final class StubSampleExistenceProber: SampleExistenceProbing, Sendable {
        private let storage: OSAllocatedUnfairLock<Bool>

        init(samplesExist: Bool) {
            self.storage = OSAllocatedUnfairLock(initialState: samplesExist)
        }

        func setSamplesExist(_ exists: Bool) {
            storage.withLock { $0 = exists }
        }

        func hasSamples(
            for sampleType: HealthSampleType,
            onLocalDay dayStart: Date,
            calendar: Calendar
        ) async throws -> Bool {
            storage.withLock { $0 }
        }

        func hasSamples(
            for sampleType: HealthSampleType,
            in dateRange: DateInterval
        ) async throws -> Bool {
            storage.withLock { $0 }
        }
    }

    private final class RecordingWaterCachePersistence: HealthCachePersisting, Sendable {
        struct State: Sendable {
            var entries: [String: PersistedCacheEntry] = [:]
            var deleteAllCallCount = 0
            var upsertWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
        }

        private let storage = OSAllocatedUnfairLock(initialState: State())

        var deleteAllCallCount: Int {
            storage.withLock(\.deleteAllCallCount)
        }

        var persistedEntryCount: Int {
            storage.withLock { $0.entries.count }
        }

        func waitForUpsert(sampleType: String) async {
            await withCheckedContinuation { continuation in
                let alreadyPresent = storage.withLock { state -> Bool in
                    if state.entries[sampleType] != nil {
                        return true
                    }
                    state.upsertWaiters[sampleType, default: []].append(continuation)
                    return false
                }
                if alreadyPresent {
                    continuation.resume()
                }
            }
        }

        func loadAll() async throws -> [PersistedCacheEntry] {
            storage.withLock { Array($0.entries.values) }
        }

        func load(sampleType: String) async throws -> PersistedCacheEntry? {
            storage.withLock { $0.entries[sampleType] }
        }

        func upsert(_ entry: PersistedCacheEntry) async throws {
            let waiters = storage.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.entries[entry.sampleType] = entry
                return state.upsertWaiters.removeValue(forKey: entry.sampleType) ?? []
            }
            for waiter in waiters {
                waiter.resume()
            }
        }

        func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
        func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
        func deleteAvailableTypes() async throws {}

        func deleteAll() async throws {
            storage.withLock { state in
                state.deleteAllCallCount += 1
                state.entries.removeAll()
            }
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

    @Test("Deep-link parser accepts valid hydration URLs as navigation-only actions and rejects invalid parameters")
    func deepLinkParsingValidation() throws {
        let openURL = try #require(URL(string: "vitalstride://hydration"))
        #expect(HydrationPreferences.parseDeepLink(openURL) == .openDetail(suggestedMilliliters: nil))

        let logURL = try #require(URL(string: "vitalstride://hydration/log?ml=350"))
        #expect(HydrationPreferences.parseDeepLink(logURL) == .openDetail(suggestedMilliliters: 350))

        let cmdID = UUID()
        let cmdURL = try #require(URL(string: "vitalstride://hydration/log?ml=350&cmd=\(cmdID.uuidString)"))
        #expect(HydrationPreferences.parseDeepLink(cmdURL) == .openDetail(suggestedMilliliters: 350))

        let minURL = try #require(URL(string: "vitalstride://hydration/log?ml=50"))
        #expect(HydrationPreferences.parseDeepLink(minURL) == .openDetail(suggestedMilliliters: 50))

        let maxURL = try #require(URL(string: "vitalstride://hydration/log?ml=1000"))
        #expect(HydrationPreferences.parseDeepLink(maxURL) == .openDetail(suggestedMilliliters: 1_000))

        let invalidURLs = [
            "https://vitalstride.app/hydration/log?ml=250",
            "vitalstride://workout/log?ml=250",
            "vitalstride://hydration?foo=bar",
            "vitalstride://hydration/unknown",
            "vitalstride://hydration/log",
            "vitalstride://hydration/log?ml=abc",
            "vitalstride://hydration/log?ml=250.5",
            "vitalstride://hydration/log?ml=+250",
            "vitalstride://hydration/log?ml=0",
            "vitalstride://hydration/log?ml=49",
            "vitalstride://hydration/log?ml=1001",
            "vitalstride://hydration/log?ml=-250",
            "vitalstride://hydration/log?ml=250&ml=500",
            "vitalstride://hydration/log?ml=250&extra=1",
            "vitalstride://hydration/log?ml=250&cmd=not-a-uuid",
            "vitalstride://hydration/log?ml=250&cmd=\(cmdID.uuidString)&cmd=\(UUID().uuidString)",
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            #expect(HydrationPreferences.parseDeepLink(url) == nil)
        }
    }

    @Test("External hydration URL navigates without auto-writing HealthKit")
    func externalDeepLinkNeverAutoWritesHealthKit() throws {
        let navigation = AppNavigation()
        let url = try #require(URL(string: "vitalstride://hydration/log?ml=500"))
        navigation.handleIncomingURL(url)

        #expect(navigation.selectedTab == .overview)
        #expect(navigation.pendingHydrationDeepLink == .openDetail(suggestedMilliliters: 500))
    }

    @Test("Replaying trusted quick-log command with the same UUID is idempotent and never double-saves")
    func deepLinkCommandIDIdempotency() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-deeplink-idemp")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let cmdID = UUID()
        let command = HydrationQuickLogCommand(milliliters: 300, commandID: cmdID)
        let first = await state.handleTrustedQuickLog(
            command,
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        let second = await state.handleTrustedQuickLog(
            command,
            cache: cache,
            service: service,
            coordinator: coordinator
        )

        #expect(first == .logged(milliliters: 300))
        #expect(second == .logged(milliliters: 300))
        #expect(store.savedSamples.count == 1)
        let syncID = store.savedSamples.first?.metadata?[HKMetadataKeySyncIdentifier] as? String
        #expect(syncID == "com.vitalstride.hydration.\(cmdID.uuidString.lowercased())")
    }

    @Test("Two overlapping trusted quick-log calls with the same commandID coalesce into a single HealthKit save")
    func overlappingSameCommandIDCoalescesIntoSingleSave() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        store.setSaveDelayNanoseconds(80_000_000)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-overlap")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let command = HydrationQuickLogCommand(milliliters: 250, commandID: UUID())
        async let first = state.handleTrustedQuickLog(command, cache: cache, service: service, coordinator: coordinator)
        async let second = state.handleTrustedQuickLog(command, cache: cache, service: service, coordinator: coordinator)
        let results = await (first, second)

        #expect(results.0 == .logged(milliliters: 250))
        #expect(results.1 == .logged(milliliters: 250))
        #expect(store.savedSamples.count == 1)
        #expect(state.mutationStatus == .idle)
    }

    @Test("Consecutive QuickLogHydrationIntent invocations emit distinct commandIDs and record two separate saves")
    func consecutiveQuickLogIntentsRecordTwoDistinctSaves() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        HydrationQuickLogBridge.shared.clearPendingCommands()
        defer { HydrationQuickLogBridge.shared.clearPendingCommands() }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-two-taps")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let firstIntent = QuickLogHydrationIntent(milliliters: 250)
        _ = try await firstIntent.perform()
        let secondIntent = QuickLogHydrationIntent(milliliters: 250)
        _ = try await secondIntent.perform()

        let firstCommand = try #require(HydrationQuickLogBridge.shared.dequeueNextCommand())
        let secondCommand = try #require(HydrationQuickLogBridge.shared.dequeueNextCommand())
        #expect(HydrationQuickLogBridge.shared.dequeueNextCommand() == nil)

        #expect(firstCommand.commandID != secondCommand.commandID)
        _ = await state.handleTrustedQuickLog(firstCommand, cache: cache, service: service, coordinator: coordinator)
        _ = await state.handleTrustedQuickLog(secondCommand, cache: cache, service: service, coordinator: coordinator)

        #expect(store.savedSamples.count == 2)
    }

    @Test("Overlapping identical commandID calls propagate real failure when HealthKit save throws")
    func overlappingSameCommandIDPropagatesSaveFailure() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        store.setSaveDelayNanoseconds(80_000_000)
        store.setSaveError(TransientStatusError())
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-overlap-fail")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let cmdID = UUID()
        async let first = state.logWater(
            milliliters: 250,
            clientCommandID: cmdID,
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        async let second = state.logWater(
            milliliters: 250,
            clientCommandID: cmdID,
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        let results = await (first, second)

        #expect(results.0 == false)
        #expect(results.1 == false)
        #expect(store.saveCallCount == 1)
        #expect(store.savedSamples.isEmpty)
    }

    @Test("After indeterminate verification, updating goal or completing an in-flight quick log never exposes unverified summary or numeric feedback")
    func indeterminateBlocksGoalRefreshAndInFlightQuickLogFeedback() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: now,
            endDate: now,
            value: 800,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-indet-gate")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: [point]))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        await state.revalidateOnForeground(cache: cache, service: service, coordinator: coordinator, asOf: now)
        #expect(state.summary.todayTotalMilliliters == 800)

        // Start a delayed quick-log while verified, then flip to indeterminate mid-flight.
        store.setSaveDelayNanoseconds(90_000_000)
        let quickLogTask = Task {
            await state.handleTrustedQuickLog(
                HydrationQuickLogCommand(milliliters: 250, commandID: UUID()),
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        store.setStatusCheckError(TransientStatusError())
        await state.revalidateOnForeground(cache: cache, service: service, coordinator: coordinator, asOf: now)

        let feedback = await quickLogTask.value
        #expect(feedback == nil)
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)
        #expect(state.summary.todayTotalMilliliters == 0)

        // Updating goal while still indeterminate must not restore stale summary.
        await state.updateGoalMilliliters(2_500, cache: cache, service: service, coordinator: coordinator)
        #expect(state.goalMilliliters == 2_500)
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
    }

    @Test("Goal update while foreground verification is in-flight does not mask indeterminate outcome")
    func goalUpdateDuringInFlightVerificationDoesNotMaskIndeterminate() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: now,
            endDate: now,
            value: 650,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-verify-isolation")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: [point]))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        await state.revalidateOnForeground(cache: cache, service: service, coordinator: coordinator, asOf: now)
        _ = await state.handleTrustedQuickLog(
            HydrationQuickLogCommand(milliliters: 250, commandID: UUID()),
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        #expect(state.isAccessVerified == true)
        #expect(state.summary.todayTotalMilliliters == 650)
        #expect(state.isDeepLinkFeedbackPresented == true)

        // Suspend foreground verification so updateGoal runs while verification is in flight.
        store.setStatusCheckDelayNanoseconds(90_000_000)
        store.setStatusCheckError(TransientStatusError())
        let revalidateTask = Task {
            await state.revalidateOnForeground(cache: cache, service: service, coordinator: coordinator, asOf: now)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await state.updateGoalMilliliters(2_400, cache: cache, service: service, coordinator: coordinator)
        await revalidateTask.value

        #expect(state.isAccessVerified == false)
        #expect(state.goalMilliliters == 2_400)
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)
    }

    @Test("Concurrent load during delayed save does not abort save or wedge mutationStatus")
    func concurrentLoadDuringDelayedSaveRecoversIdleStatus() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        store.setSaveDelayNanoseconds(90_000_000)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-save-vs-load")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let saveTask = Task {
            await state.logWater(
                milliliters: 350,
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await state.load(cache: cache, service: service, coordinator: coordinator, forceRefresh: true)
        let saved = await saveTask.value

        #expect(saved == true)
        #expect(store.savedSamples.count == 1)
        #expect(state.mutationStatus == .idle)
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

    @Test("HealthRevocationCoordinator willPurge and didPurge immediately clear in-memory hydration data and snackbar feedback")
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

        let feedback = await state.handleTrustedQuickLog(
            HydrationQuickLogCommand(milliliters: 250, commandID: UUID()),
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        #expect(feedback == .logged(milliliters: 250))
        #expect(state.deepLinkFeedback == .logged(milliliters: 250))
        #expect(state.isDeepLinkFeedbackPresented == true)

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
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)
        #expect(state.revocationEpoch == coordinator.revocationEpoch)
    }

    @Test("Foreground revalidation hides previously displayed summary and feedback when verification is indeterminate")
    func foregroundRevalidationStopsOnIndeterminate() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: now,
            endDate: now,
            value: 750,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-indeterminate")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: [point]))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        await state.load(cache: cache, service: service, coordinator: coordinator, forceRefresh: false, asOf: now)
        _ = await state.handleTrustedQuickLog(
            HydrationQuickLogCommand(milliliters: 250, commandID: UUID()),
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        #expect(state.summary.todayTotalMilliliters == 750)
        #expect(state.isDeepLinkFeedbackPresented == true)

        store.setStatusCheckError(TransientStatusError())
        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            asOf: now
        )

        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)
    }

    @Test("In-flight load drops stale hydration data if revocation occurs mid-await")
    func inFlightLoadDropsStaleDataAfterRevocation() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let stalePoint = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: now,
            endDate: now,
            value: 900,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-race")
        let provider = StubWaterDataProvider(points: [stalePoint], delayNanoseconds: 120_000_000)
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let loadTask = Task {
            await state.load(
                cache: cache,
                service: service,
                coordinator: coordinator,
                forceRefresh: true,
                asOf: now
            )
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        _ = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "mid_load_revocation"
        )
        state.resetForRevocation(newEpoch: coordinator.revocationEpoch)
        await loadTask.value

        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
    }

    @Test("Widget FIFO queue preserves commands while purge is in flight and drains once isPurgeInFlight becomes false")
    func widgetQueuePreservedDuringPurgeAndDrainsAfterFallingEdge() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        HydrationQuickLogBridge.shared.clearPendingCommands()
        defer { HydrationQuickLogBridge.shared.clearPendingCommands() }

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-purge-queue")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: []))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let queuedCommand = HydrationQuickLogCommand(milliliters: 300, commandID: UUID())
        var sawPurgeInFlightDuringDidPurge = false
        var queueCountDuringPurge = 0

        let willToken = coordinator.registerWillPurgeHandler { _ in
            HydrationQuickLogBridge.shared.enqueue(queuedCommand)
        }
        let didToken = coordinator.registerHandler { _ in
            sawPurgeInFlightDuringDidPurge = coordinator.isPurgeInFlight
            queueCountDuringPurge = HydrationQuickLogBridge.shared.pendingCommands.count
        }
        defer {
            coordinator.unregisterHandler(willToken)
            coordinator.unregisterHandler(didToken)
        }

        _ = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "unit_test_purge_queue_preservation"
        )

        #expect(sawPurgeInFlightDuringDidPurge == true)
        #expect(queueCountDuringPurge == 1)
        #expect(coordinator.isPurgeInFlight == false)
        #expect(HydrationQuickLogBridge.shared.pendingCommands == [queuedCommand])

        await ContentView.handlePurgeInFlightTransition(wasPurging: false, isPurging: true) {
            await ContentView.drainPendingHydrationQuickLogs(
                hydrationState: state,
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
        #expect(HydrationQuickLogBridge.shared.pendingCommands == [queuedCommand])
        #expect(store.savedSamples.isEmpty)

        await ContentView.handlePurgeInFlightTransition(wasPurging: true, isPurging: true) {
            await ContentView.drainPendingHydrationQuickLogs(
                hydrationState: state,
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
        #expect(HydrationQuickLogBridge.shared.pendingCommands == [queuedCommand])
        #expect(store.savedSamples.isEmpty)

        await ContentView.handlePurgeInFlightTransition(wasPurging: true, isPurging: false) {
            await ContentView.drainPendingHydrationQuickLogs(
                hydrationState: state,
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
        #expect(HydrationQuickLogBridge.shared.pendingCommands.isEmpty)
        #expect(store.savedSamples.count == 1)
    }

    @Test("Newer verification finishing while an older verification is still suspended immediately loads populated data and ignores the stale completion")
    func newerVerificationLoadsWhileOlderVerificationIsSuspended() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let noon = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0))
        )
        let waterPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: noon.addingTimeInterval(-300),
            endDate: noon.addingTimeInterval(-300),
            value: 450,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized, requestStatus: .unnecessary)
        store.armSuspendedStatusCheck()

        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-concurrent-verify")
        let cache = HealthDataCache(dataProvider: StubWaterDataProvider(points: [waterPoint]))
        let coordinator = HealthRevocationCoordinator(initiallyVerified: false)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        let olderVerification = Task { @MainActor in
            await state.revalidateOnForeground(
                cache: cache,
                service: service,
                coordinator: coordinator,
                forceRefresh: true,
                asOf: noon,
                calendar: calendar
            )
        }
        await store.waitForSuspendedStatusCheckEntry()

        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: noon,
            calendar: calendar
        )

        #expect(store.isStatusCheckSuspended == true)
        #expect(state.isAccessVerified == true)
        if case .populated = state.loadState {
            // expected
        } else {
            Issue.record("Expected populated loadState after newer verification succeeded")
        }
        #expect(state.summary.todayTotalMilliliters == 450)

        store.resumeSuspendedStatusCheck(with: .failure(TransientStatusError()))
        await olderVerification.value

        #expect(store.isStatusCheckSuspended == false)
        #expect(state.isAccessVerified == true)
        if case .populated = state.loadState {
            // expected
        } else {
            Issue.record("Expected populated loadState to remain after stale verification completed")
        }
        #expect(state.summary.todayTotalMilliliters == 450)
    }

    @Test("ContentView root revocation registration clears shared HydrationAnalyticsState synchronously in willPurge before didPurge runs")
    func contentViewRootRevocationClearsSharedHydrationStateAcrossTabs() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let noon = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0))
        )
        let waterPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: noon.addingTimeInterval(-300),
            endDate: noon.addingTimeInterval(-300),
            value: 600,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: "com.leepepe.vitalstride"
        )
        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized, requestStatus: .unnecessary)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-root-revocation")
        let persistence = SuspendingPurgePersistence()
        let cache = HealthDataCache(
            dataProvider: StubWaterDataProvider(points: [waterPoint]),
            persistence: persistence
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        var didPurgeCalled = false
        let tokens = try #require(
            ContentView.registerHydrationRevocationHandlers(for: state, on: coordinator)
        )
        let sentinelDidPurgeToken = coordinator.registerHandler { _ in
            didPurgeCalled = true
        }
        defer {
            coordinator.unregisterHandler(sentinelDidPurgeToken)
            ContentView.unregisterHydrationRevocationHandlers(
                willPurgeToken: tokens.willPurge,
                didPurgeToken: tokens.didPurge,
                from: coordinator
            )
        }

        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: noon,
            calendar: calendar
        )
        _ = await state.handleTrustedQuickLog(
            HydrationQuickLogCommand(milliliters: 250, commandID: UUID()),
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        await state.load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: noon,
            calendar: calendar
        )
        #expect(state.summary.todayTotalMilliliters == 600)
        #expect(state.deepLinkFeedback != nil)
        #expect(state.isDeepLinkFeedbackPresented == true)

        let revocationTask = Task { @MainActor in
            await coordinator.triggerRevocation(
                cache: cache,
                service: service,
                reason: "unit_test_other_tab_revocation"
            )
        }
        await persistence.waitForDeleteAllEntry()

        #expect(coordinator.isPurgeInFlight == true)
        #expect(didPurgeCalled == false)
        #expect(state.isAccessVerified == false)
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)

        persistence.resumeDeleteAll()
        _ = await revocationTask.value

        #expect(didPurgeCalled == true)
        #expect(coordinator.isPurgeInFlight == false)
        #expect(state.isAccessVerified == false)
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        #expect(state.deepLinkFeedback == nil)
        #expect(state.isDeepLinkFeedbackPresented == false)
    }

    @Test("Loading water samples records non-numeric observed day so water-only read revocation triggers full L1/L2 purge")
    func waterOnlyReadRevocationTriggersFullPurgeViaObservedDay() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let noon = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0))
        )
        let expectedObservedDay = calendar.startOfDay(for: noon)
        let waterPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: noon.addingTimeInterval(-300),
            endDate: noon.addingTimeInterval(-300),
            value: 500,
            unit: "mL",
            sleepStage: nil,
            sourceName: "Apple Health",
            sourceBundleIdentifier: "com.apple.health"
        )

        let store = MockHydrationHealthStore(authStatus: .sharingAuthorized, requestStatus: .unnecessary)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-hydration-water-only-revocation")
        let provider = StubWaterDataProvider(points: [waterPoint])
        let prober = StubSampleExistenceProber(samplesExist: true)
        let persistence = RecordingWaterCachePersistence()
        let cache = HealthDataCache(
            dataProvider: provider,
            persistence: persistence,
            sampleExistenceProber: prober
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HydrationAnalyticsState(
            preferencesDefaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride"
        )

        var silentRevocationCount = 0
        state.onSilentRevocationPurged = {
            silentRevocationCount += 1
        }
        let tokens = try #require(
            ContentView.registerHydrationRevocationHandlers(for: state, on: coordinator)
        )
        defer {
            ContentView.unregisterHydrationRevocationHandlers(
                willPurgeToken: tokens.willPurge,
                didPurgeToken: tokens.didPurge,
                from: coordinator
            )
        }

        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: noon,
            calendar: calendar
        )

        #expect(state.summary.todayTotalMilliliters == 500)
        let recordedDay = await cache.lastObservedDay(for: .dietaryWater)
        #expect(recordedDay == expectedObservedDay)
        await persistence.waitForUpsert(sampleType: HealthSampleType.dietaryWater.rawValue)
        #expect(await cache.cachedTypes().contains(.dietaryWater))
        #expect(persistence.persistedEntryCount == 1)

        let epochBeforeRevocation = coordinator.revocationEpoch
        provider.setPoints([])
        prober.setSamplesExist(false)

        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: noon,
            calendar: calendar
        )

        #expect(coordinator.revocationEpoch == epochBeforeRevocation + 1)
        #expect(silentRevocationCount == 1)
        #expect(await cache.cachedTypes().isEmpty)
        #expect(persistence.deleteAllCallCount >= 1)
        #expect(persistence.persistedEntryCount == 0)
        #expect(await cache.lastObservedDay(for: .dietaryWater) == nil)
        #expect(state.isAccessVerified == false)
        #expect(state.summary.todayTotalMilliliters == 0)
        #expect(state.summary.todayEntries.isEmpty)
        if case .empty = state.loadState {
            // expected
        } else {
            Issue.record("Expected empty loadState after water-only revocation purge")
        }
    }
}
