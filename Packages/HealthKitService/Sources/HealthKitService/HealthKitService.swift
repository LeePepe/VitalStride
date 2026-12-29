import Foundation
import HealthKit
import os

// MARK: - Notifications

extension Notification.Name {
    public static let healthKitAuthorizationChanged = Notification.Name("healthKitAuthorizationChanged")
}

// MARK: - HealthStore Abstraction

public protocol HealthStoreProviding: Sendable {
    static var isHealthDataAvailable: Bool { get }

    func requestAuthorization(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws

    func statusForAuthorizationRequest(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws -> HKAuthorizationRequestStatus

    func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult

    func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult>

    func stopQuery(_ query: HKQuery)

    func executeSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int
    ) async throws -> [HKSample]

    func executeSortedSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int,
        ascending: Bool
    ) async throws -> [HKSample]

    func save(_ object: HKObject) async throws

    func delete(_ objects: [HKObject]) async throws

    /// Execute a statistics query with `discreteAverage`. Returns `nil` when no
    /// matching samples exist. Errors are NOT thrown — they surface as `nil`
    /// (avg HR is optional metadata; it must never block workout record generation).
    func executeAverageQuantityQuery(
        quantityType: HKQuantityType,
        predicate: NSPredicate
    ) async -> HKQuantity?

    /// Check the current write authorization status for a sample/object type.
    func authorizationStatus(for type: HKObjectType) -> HKAuthorizationStatus

    /// Save a completed strength-training workout over `[startDate, endDate]`
    /// to Apple Health and return the persisted `HKWorkout.uuid.uuidString`.
    func saveStrengthWorkout(startDate: Date, endDate: Date) async throws -> String?

    /// Best-effort request to launch/wake the paired Apple Watch workout app
    /// with a strength-training configuration.
    func startWatchApp(with workoutConfiguration: HKWorkoutConfiguration) async throws

    /// Read the user's birth year from HealthKit characteristics if available
    /// and authorized. Returns `nil` silently when unavailable or unauthorized.
    ///
    /// Privacy (Constitution §I): Callers MUST NOT log, cache, or transmit the
    /// returned birth year or any age/maxHeartRate derived from it.
    func fetchBirthYear() -> Int?
}

public struct AnchoredQueryResult: Sendable {
    public let samples: [HKSample]
    public let deletedObjectUUIDs: [UUID]
    public let newAnchor: HKQueryAnchor?

    public init(samples: [HKSample], deletedObjectUUIDs: [UUID], newAnchor: HKQueryAnchor?) {
        self.samples = samples
        self.deletedObjectUUIDs = deletedObjectUUIDs
        self.newAnchor = newAnchor
    }
}

// MARK: - Default implementations

extension HealthStoreProviding {
    /// Default: no average available. HKHealthStore overrides this with the real
    /// HKStatisticsQuery. Test mocks may override to inject fixture values, but
    /// keeping a default here keeps the protocol source-compatible for existing
    /// mocks that don't care about avg HR.
    public func executeAverageQuantityQuery(
        quantityType: HKQuantityType,
        predicate: NSPredicate
    ) async -> HKQuantity? {
        nil
    }

    public func authorizationStatus(for type: HKObjectType) -> HKAuthorizationStatus {
        .sharingAuthorized
    }

    public func saveStrengthWorkout(startDate: Date, endDate: Date) async throws -> String? {
        nil
    }

    public func save(_ object: HKObject) async throws {}

    public func executeSortedSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int,
        ascending: Bool
    ) async throws -> [HKSample] {
        let samples = try await executeSampleQuery(type: type, predicate: predicate, limit: HKObjectQueryNoLimit)
        let sorted = samples.sorted { ascending ? $0.startDate < $1.startDate : $0.startDate > $1.startDate }
        if limit == HKObjectQueryNoLimit || limit <= 0 || sorted.count <= limit {
            return sorted
        }
        return Array(sorted.prefix(limit))
    }

    public func startWatchApp(with workoutConfiguration: HKWorkoutConfiguration) async throws {}

    public func fetchBirthYear() -> Int? { nil }
}

// MARK: - HKHealthStore Conformance

extension HKHealthStore: HealthStoreProviding {
    public static var isHealthDataAvailable: Bool {
        Self.isHealthDataAvailable()
    }

    public func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: type,
                predicate: predicate,
                anchor: anchor,
                limit: limit
            ) { _, samples, deletedObjects, newAnchor, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: AnchoredQueryResult(
                    samples: samples ?? [],
                    deletedObjectUUIDs: (deletedObjects ?? []).map(\.uuid),
                    newAnchor: newAnchor
                ))
            }
            self.execute(query)
        }
    }

    public func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult> {
        let store = self
        return AsyncStream { continuation in
            let query = HKAnchoredObjectQuery(
                type: type,
                predicate: predicate,
                anchor: anchor,
                limit: limit
            ) { _, samples, deletedObjects, newAnchor, error in
                guard error == nil else {
                    continuation.finish()
                    return
                }
                let result = AnchoredQueryResult(
                    samples: samples ?? [],
                    deletedObjectUUIDs: (deletedObjects ?? []).map(\.uuid),
                    newAnchor: newAnchor
                )
                continuation.yield(result)
            }

            query.updateHandler = { _, samples, deletedObjects, newAnchor, error in
                guard error == nil else {
                    continuation.finish()
                    return
                }
                let result = AnchoredQueryResult(
                    samples: samples ?? [],
                    deletedObjectUUIDs: (deletedObjects ?? []).map(\.uuid),
                    newAnchor: newAnchor
                )
                continuation.yield(result)
            }

            continuation.onTermination = { _ in
                store.stop(query)
            }

            store.execute(query)
        }
    }

    public func stopQuery(_ query: HKQuery) {
        stop(query)
    }

    public func executeSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int
    ) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: limit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples ?? [])
            }
            self.execute(query)
        }
    }

    public func executeSortedSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int,
        ascending: Bool
    ) async throws -> [HKSample] {
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: ascending)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: limit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: samples ?? [])
            }
            self.execute(query)
        }
    }

    public func save(_ object: HKObject) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            self.save(object) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func delete(_ objects: [HKObject]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            self.delete(objects) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func executeAverageQuantityQuery(
        quantityType: HKQuantityType,
        predicate: NSPredicate
    ) async -> HKQuantity? {
        await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: quantityType,
                quantitySamplePredicate: predicate,
                options: .discreteAverage
            ) { _, statistics, _ in
                // On error or no samples we return nil; avg HR is optional and
                // must not fail the workout fetch. Per privacy red line we do
                // NOT log the underlying error or the value here.
                continuation.resume(returning: statistics?.averageQuantity())
            }
            self.execute(query)
        }
    }

    public func saveStrengthWorkout(startDate: Date, endDate: Date) async throws -> String? {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        let builder = HKWorkoutBuilder(
            healthStore: self,
            configuration: configuration,
            device: .local()
        )
        let effectiveEndDate = max(startDate, endDate)
        try await builder.beginCollection(at: startDate)
        try await builder.endCollection(at: effectiveEndDate)
        let workout = try await builder.finishWorkout()
        return workout?.uuid.uuidString
    }

    public func fetchBirthYear() -> Int? {
        guard Self.isHealthDataAvailable() else { return nil }
        return (try? dateOfBirthComponents())?.year
    }
}

// MARK: - Hydration Authorization State

public enum HydrationWriteAuthorizationState: String, Sendable, Equatable {
    case authorized
    case denied
    case notDetermined
    case unavailable
}

// MARK: - Workout Energy Statistics Seam

internal protocol WorkoutEnergyStatisticsValue: Sendable {
    func sumQuantity() -> HKQuantity?
}

extension HKStatistics: WorkoutEnergyStatisticsValue {}

internal protocol WorkoutEnergyStatisticsProviding: Sendable {
    func energyStatistics(for quantityType: HKQuantityType) -> (any WorkoutEnergyStatisticsValue)?
}

extension HKWorkout: WorkoutEnergyStatisticsProviding {
    func energyStatistics(for quantityType: HKQuantityType) -> (any WorkoutEnergyStatisticsValue)? {
        statistics(for: quantityType)
    }
}

// MARK: - HealthKitService

public final class HealthKitService: Sendable {
    private let healthStore: any HealthStoreProviding
    private let anchorStore: HealthKitAnchorStore
    private let deviceIdentifier: String
    private let resolveWorkoutEnergyProvider: @Sendable (HKWorkout) -> any WorkoutEnergyStatisticsProviding
    private let logger: Logger
    private let signposter: OSSignposter
    private let purgeEpochLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    public static let writeTypes: Set<HKSampleType> = [
        HKWorkoutType.workoutType(),
    ]

    public static let hydrationReadTypes: Set<HKObjectType> = [
        HKQuantityType(.dietaryWater),
    ]

    public static let hydrationWriteTypes: Set<HKSampleType> = [
        HKQuantityType(.dietaryWater),
    ]

    public static let bodyCompositionSampleTypes: Set<HealthSampleType> = [
        .bodyMass,
        .bodyFatPercentage,
        .leanBodyMass,
        .bodyMassIndex,
    ]

    public static let maximumSingleHydrationMilliliters: Double = 5_000

    public static func hydrationSyncIdentifier(for clientCommandID: UUID) -> String {
        "com.vitalstride.hydration.\(clientCommandID.uuidString.lowercased())"
    }

    public static func isValidHydrationAmount(_ milliliters: Double) -> Bool {
        milliliters.isFinite && milliliters > 0 && milliliters <= maximumSingleHydrationMilliliters
    }

    public static func makeWaterIntakeSample(
        milliliters: Double,
        date: Date = Date(),
        clientCommandID: UUID = UUID(),
        syncVersion: Int = 1
    ) throws -> HKQuantitySample {
        guard isValidHydrationAmount(milliliters) else {
            throw HealthKitServiceError.invalidHydrationAmount
        }
        let quantity = HKQuantity(unit: .literUnit(with: .milli), doubleValue: milliliters)
        let metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: hydrationSyncIdentifier(for: clientCommandID),
            HKMetadataKeySyncVersion: max(1, syncVersion),
        ]
        return HKQuantitySample(
            type: HKQuantityType(.dietaryWater),
            quantity: quantity,
            start: date,
            end: date,
            metadata: metadata
        )
    }

    public static let readTypes: Set<HKObjectType> = {
        var types: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.stepCount),
            HKQuantityType(.bodyMass),
            HKQuantityType(.activeEnergyBurned),
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.basalEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.distanceCycling),
            HKQuantityType(.appleExerciseTime),
            HKQuantityType(.appleStandTime),
            HKQuantityType(.flightsClimbed),
            HKQuantityType(.bodyFatPercentage),
            HKQuantityType(.leanBodyMass),
            HKQuantityType(.height),
            HKQuantityType(.bodyMassIndex),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.vo2Max),
            HKQuantityType(.dietaryEnergyConsumed),
            HKQuantityType(.dietaryProtein),
            HKQuantityType(.dietaryCarbohydrates),
            HKQuantityType(.dietaryFatTotal),
            HKQuantityType(.dietaryWater),
            HKWorkoutType.workoutType(),
        ]
        if let dobType = HKObjectType.characteristicType(forIdentifier: .dateOfBirth) {
            types.insert(dobType)
        }
        return types
    }()

    public init(
        healthStore: any HealthStoreProviding = HKHealthStore(),
        anchorStore: HealthKitAnchorStore = HealthKitAnchorStore(),
        deviceIdentifier: String
    ) {
        self.healthStore = healthStore
        self.anchorStore = anchorStore
        self.deviceIdentifier = deviceIdentifier
        self.resolveWorkoutEnergyProvider = { $0 }
        self.logger = Logger(subsystem: "com.vitalstride", category: "HealthKitService")
        self.signposter = OSSignposter(subsystem: "com.vitalstride", category: "HealthKitService")
    }

    internal init(
        healthStore: any HealthStoreProviding,
        anchorStore: HealthKitAnchorStore = HealthKitAnchorStore(),
        deviceIdentifier: String,
        resolveWorkoutEnergyProvider: @escaping @Sendable (HKWorkout) -> any WorkoutEnergyStatisticsProviding
    ) {
        self.healthStore = healthStore
        self.anchorStore = anchorStore
        self.deviceIdentifier = deviceIdentifier
        self.resolveWorkoutEnergyProvider = resolveWorkoutEnergyProvider
        self.logger = Logger(subsystem: "com.vitalstride", category: "HealthKitService")
        self.signposter = OSSignposter(subsystem: "com.vitalstride", category: "HealthKitService")
    }

    public var currentPurgeEpoch: UInt64 {
        purgeEpochLock.withLock { $0 }
    }

    @discardableResult
    public func advancePurgeEpoch() -> UInt64 {
        purgeEpochLock.withLock { state in
            state &+= 1
            return state
        }
    }

    public func clearAllAnchors() {
        purgeEpochLock.withLock { state in
            state &+= 1
            anchorStore.removeAllAnchors(for: deviceIdentifier)
        }
    }

    /// DST-safe single local-day existence probe using `limit = 1` so callers can detect
    /// whether any raw samples (e.g. `.heartRate`) exist on a local calendar day without
    /// fetching the full day's raw sample stream.
    public func hasSamples(
        for sampleType: HealthSampleType,
        onLocalDay dayStart: Date,
        calendar: Calendar = .current
    ) async throws -> Bool {
        let normalizedStart = calendar.startOfDay(for: dayStart)
        let nextDayStart = calendar.date(byAdding: .day, value: 1, to: normalizedStart)
            ?? normalizedStart.addingTimeInterval(86_400)
        return try await hasSamples(
            for: sampleType,
            in: DateInterval(start: normalizedStart, end: nextDayStart)
        )
    }

    /// Interval existence probe (`limit = 1`) for sample types whose comparable window
    /// spans beyond a single calendar day (e.g. legacy 18:00 night-anchored sleep metadata).
    public func hasSamples(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> Bool {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }

        let hkType = sampleType.hkSampleType
        let status = try await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: [hkType]
        )
        guard status == .unnecessary else {
            throw HealthKitServiceError.authorizationNotDetermined
        }

        let predicate = HKQuery.predicateForSamples(
            withStart: dateRange.start,
            end: dateRange.end,
            options: .strictStartDate
        )

        let start = ContinuousClock.now
        do {
            let samples = try await healthStore.executeSampleQuery(
                type: hkType,
                predicate: predicate,
                limit: 1
            )
            logQuery(sampleType: sampleType, count: samples.count, start: start, isFirstSync: false, error: nil)
            return !samples.isEmpty
        } catch {
            logQuery(sampleType: sampleType, count: 0, start: start, isFirstSync: false, error: error)
            throw HealthKitServiceError.queryFailed(underlying: error)
        }
    }

    /// Outcome of probing HealthKit read access across a set of sample types.
    public enum ReadAccessProbeOutcome: Sendable, Equatable {
        case authorized
        case authorizationDenied
        case indeterminate
    }

    public func probeReadAccess(for types: Set<HealthSampleType>) async -> Bool {
        await probeReadAccessOutcome(for: types) == .authorized
    }

    /// Probes read access and distinguishes explicit HealthKit authorization denial from
    /// transient errors or task cancellation.
    public func probeReadAccessOutcome(for types: Set<HealthSampleType>) async -> ReadAccessProbeOutcome {
        guard type(of: healthStore).isHealthDataAvailable, !types.isEmpty else { return .indeterminate }
        let window = HKQuery.predicateForSamples(
            withStart: Date(timeIntervalSinceNow: -30 * 24 * 3600),
            end: Date()
        )
        var sawAuthorizationDenied = false
        var sawOtherError = false
        for sampleType in types {
            if Task.isCancelled {
                return .indeterminate
            }
            do {
                _ = try await healthStore.executeAnchoredQuery(
                    type: sampleType.hkSampleType,
                    predicate: window,
                    anchor: nil,
                    limit: 1
                )
                return .authorized
            } catch {
                let nsError = error as NSError
                if nsError.domain == HKErrorDomain && (
                    nsError.code == HKError.Code.errorAuthorizationDenied.rawValue ||
                    nsError.code == HKError.Code.errorAuthorizationNotDetermined.rawValue
                ) {
                    sawAuthorizationDenied = true
                } else {
                    sawOtherError = true
                }
                continue
            }
        }
        if sawAuthorizationDenied && !sawOtherError {
            return .authorizationDenied
        }
        return .indeterminate
    }

    /// Probes read access for every type in `types` and returns `true` only when every
    /// requested sample type completes its query without error or cancellation.
    public func probeAllReadAccess(for types: Set<HealthSampleType>) async -> Bool {
        guard type(of: healthStore).isHealthDataAvailable, !types.isEmpty else { return false }
        let window = HKQuery.predicateForSamples(
            withStart: Date(timeIntervalSinceNow: -30 * 24 * 3600),
            end: Date()
        )
        for sampleType in types {
            if Task.isCancelled {
                return false
            }
            do {
                _ = try await healthStore.executeAnchoredQuery(
                    type: sampleType.hkSampleType,
                    predicate: window,
                    anchor: nil,
                    limit: 1
                )
            } catch {
                return false
            }
        }
        return !Task.isCancelled
    }

    /// Probes every type in `types` and returns `true` only when EVERY requested sample type
    /// succeeds without error/cancellation AND returns at least one readable sample from fresh
    /// HealthKit. Because Apple HealthKit reports silent read revocation as empty success,
    /// requiring per-type readable samples prevents a single unrelated granted type (e.g., steps)
    /// from authorizing exposure of unverified persisted L2 caches for other types (e.g., HRV/sleep).
    public func probeAllReadableSamplesExist(for types: Set<HealthSampleType>) async -> Bool {
        guard type(of: healthStore).isHealthDataAvailable, !types.isEmpty else { return false }
        let window = HKQuery.predicateForSamples(
            withStart: Date(timeIntervalSinceNow: -30 * 24 * 3600),
            end: Date()
        )
        for sampleType in types {
            if Task.isCancelled {
                return false
            }
            do {
                let result = try await healthStore.executeAnchoredQuery(
                    type: sampleType.hkSampleType,
                    predicate: window,
                    anchor: nil,
                    limit: 1
                )
                if result.samples.isEmpty {
                    return false
                }
            } catch {
                return false
            }
        }
        return !Task.isCancelled
    }

    public func probeAvailableTypes(from types: Set<HealthSampleType>) async -> Set<HealthSampleType> {
        guard type(of: healthStore).isHealthDataAvailable else { return [] }

        let signpostID = signposter.makeSignpostID()
        let state = signposter.beginInterval("probeAvailableTypes", id: signpostID)
        let start = ContinuousClock.now

        let windowStart = Date(timeIntervalSinceNow: -30 * 24 * 3600)
        let windowEnd = Date()

        let available = await withTaskGroup(of: HealthSampleType?.self) { group in
            for sampleType in types {
                group.addTask {
                    do {
                        let predicate = HKQuery.predicateForSamples(
                            withStart: windowStart,
                            end: windowEnd
                        )
                        let result = try await self.healthStore.executeAnchoredQuery(
                            type: sampleType.hkSampleType,
                            predicate: predicate,
                            anchor: nil,
                            limit: 1
                        )
                        return result.samples.isEmpty ? nil : sampleType
                    } catch {
                        return nil
                    }
                }
            }

            var result: Set<HealthSampleType> = []
            for await sampleType in group {
                if let sampleType {
                    result.insert(sampleType)
                }
            }
            return result
        }

        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        logger.info("probe completed: \(available.count)/\(types.count) types available, \(ms)ms")
        signposter.endInterval("probeAvailableTypes", state)

        return available
    }

    public func requestAuthorization() async throws {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        try await healthStore.requestAuthorization(toShare: Self.writeTypes, read: Self.readTypes)
    }

    public func authorizationStatus() async throws -> HKAuthorizationRequestStatus {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        return try await healthStore.statusForAuthorizationRequest(toShare: Self.writeTypes, read: Self.readTypes)
    }

    // MARK: - Feature-Scoped Hydration Authorization, Idempotent Write & Owned Delete

    public func requestHydrationAuthorization() async throws {
        #if os(iOS) || os(watchOS)
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        try await healthStore.requestAuthorization(
            toShare: Self.hydrationWriteTypes,
            read: Self.hydrationReadTypes
        )
        #else
        return
        #endif
    }

    public func hydrationWriteAuthorizationStatus() -> HydrationWriteAuthorizationState {
        #if os(iOS) || os(watchOS)
        guard type(of: healthStore).isHealthDataAvailable else {
            return .unavailable
        }
        switch healthStore.authorizationStatus(for: HKQuantityType(.dietaryWater)) {
        case .sharingAuthorized:
            return .authorized
        case .sharingDenied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .unavailable
        }
        #else
        return .unavailable
        #endif
    }

    @discardableResult
    public func saveWaterIntake(
        milliliters: Double,
        date: Date = Date(),
        clientCommandID: UUID = UUID(),
        syncVersion: Int = 1
    ) async throws -> UUID {
        let sample = try Self.makeWaterIntakeSample(
            milliliters: milliliters,
            date: date,
            clientCommandID: clientCommandID,
            syncVersion: syncVersion
        )
        #if os(iOS) || os(watchOS)
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        do {
            try await healthStore.save(sample)
            logger.info("hk_hydration_save status=success")
            return sample.uuid
        } catch {
            logger.error("hk_hydration_save status=failed")
            throw HealthKitServiceError.saveFailed(underlying: error)
        }
        #else
        _ = sample
        logger.info("hk_hydration_save status=unavailable_platform")
        throw HealthKitServiceError.hydrationWriteUnavailable
        #endif
    }

    @discardableResult
    public func deleteOwnedWaterSample(
        id: UUID
    ) async throws -> Bool {
        try await deleteOwnedWaterSample(
            id: id,
            expectedBundleIdentifier: Bundle.main.bundleIdentifier
        )
    }

    @discardableResult
    internal func deleteOwnedWaterSample(
        id: UUID,
        expectedBundleIdentifier: String?
    ) async throws -> Bool {
        #if os(iOS) || os(watchOS)
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        guard let expectedBundleID = expectedBundleIdentifier, !expectedBundleID.isEmpty else {
            logger.info("hk_hydration_delete status=missing_bundle_id")
            return false
        }

        let predicate = HKQuery.predicateForObject(with: id)
        let samples: [HKSample]
        do {
            samples = try await healthStore.executeSampleQuery(
                type: HKQuantityType(.dietaryWater),
                predicate: predicate,
                limit: 1
            )
        } catch {
            logger.error("hk_hydration_delete status=query_failed")
            throw HealthKitServiceError.deleteFailed(underlying: error)
        }

        guard let sample = samples.first as? HKQuantitySample else {
            logger.info("hk_hydration_delete status=not_found")
            return false
        }

        let sampleBundleID = sample.sourceRevision.source.bundleIdentifier
        guard sampleBundleID == expectedBundleID else {
            logger.info("hk_hydration_delete status=source_mismatch")
            return false
        }

        do {
            try await healthStore.delete([sample])
            logger.info("hk_hydration_delete status=success")
            return true
        } catch {
            logger.error("hk_hydration_delete status=failed")
            throw HealthKitServiceError.deleteFailed(underlying: error)
        }
        #else
        _ = (id, expectedBundleIdentifier)
        logger.info("hk_hydration_delete status=unavailable_platform")
        return false
        #endif
    }

    public static let defaultFirstSyncWindow: TimeInterval = 30 * 24 * 3600

    private static let distanceQuantityTypes: [HKQuantityType] = [
        HKQuantityType(.distanceWalkingRunning),
        HKQuantityType(.distanceCycling),
        HKQuantityType(.distanceSwimming),
    ]

    public func fetchData(
        for sampleType: HealthSampleType,
        dateRange: DateInterval? = nil
    ) async throws -> HealthFetchResult {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }

        let hkType = sampleType.hkSampleType
        let status = try await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: [hkType]
        )
        guard status == .unnecessary else {
            throw HealthKitServiceError.authorizationNotDetermined
        }

        let start = ContinuousClock.now
        let capturedEpoch = currentPurgeEpoch
        let existingRecord = anchorStore.anchor(for: sampleType, deviceIdentifier: deviceIdentifier)
        let isFirstSync = existingRecord == nil

        let predicate: NSPredicate? = if let dateRange {
            HKQuery.predicateForSamples(withStart: dateRange.start, end: dateRange.end)
        } else {
            HKQuery.predicateForSamples(
                withStart: Date(timeIntervalSinceNow: -Self.defaultFirstSyncWindow),
                end: Date()
            )
        }

        let queryAnchor: HKQueryAnchor? = if dateRange == nil, let record = existingRecord {
            try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: HKQueryAnchor.self,
                from: record.anchorData
            )
        } else {
            nil
        }

        do {
            let result = try await healthStore.executeAnchoredQuery(
                type: hkType,
                predicate: predicate,
                anchor: queryAnchor,
                limit: HKObjectQueryNoLimit
            )

            if dateRange == nil, let newAnchor = result.newAnchor {
                saveAnchor(newAnchor, for: sampleType, expectedEpoch: capturedEpoch)
            }

            guard currentPurgeEpoch == capturedEpoch else {
                logger.info(
                    "query discarded due to purge epoch change type=\(sampleType.rawValue, privacy: .private)"
                )
                return HealthFetchResult(dataPoints: [], deletedObjectIDs: [])
            }

            let dataPoints = result.samples.compactMap { sample in
                convertToDataPoint(sample, sampleType: sampleType)
            }

            logQuery(sampleType: sampleType, count: dataPoints.count, start: start, isFirstSync: isFirstSync, error: nil)
            return HealthFetchResult(dataPoints: dataPoints, deletedObjectIDs: result.deletedObjectUUIDs)
        } catch {
            logQuery(sampleType: sampleType, count: 0, start: start, isFirstSync: isFirstSync, error: error)
            throw HealthKitServiceError.queryFailed(underlying: error)
        }
    }

    // MARK: - Fresh Bounded Body Composition Reads (No L2 Cache Writes)

    /// Executes a fresh, bounded, ascending sample query for a body composition sample type
    /// without mutating L1/L2 caches or anchor state.
    public func fetchBodyCompositionSamples(
        for sampleType: HealthSampleType,
        in dateRange: DateInterval
    ) async throws -> [HealthDataPoint] {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        let hkType = sampleType.hkSampleType
        let status = try await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: [hkType]
        )
        guard status == .unnecessary else {
            throw HealthKitServiceError.authorizationNotDetermined
        }

        let start = ContinuousClock.now
        let capturedEpoch = currentPurgeEpoch
        let predicate = HKQuery.predicateForSamples(withStart: dateRange.start, end: dateRange.end)

        do {
            let samples = try await healthStore.executeSortedSampleQuery(
                type: hkType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                ascending: true
            )
            guard currentPurgeEpoch == capturedEpoch else {
                logger.info(
                    "body_comp_query discarded due to purge epoch change type=\(sampleType.rawValue, privacy: .private)"
                )
                return []
            }
            let points = samples.compactMap { convertToDataPoint($0, sampleType: sampleType) }
            logQuery(sampleType: sampleType, count: points.count, start: start, isFirstSync: false, error: nil)
            return points
        } catch {
            logQuery(sampleType: sampleType, count: 0, start: start, isFirstSync: false, error: error)
            throw HealthKitServiceError.queryFailed(underlying: error)
        }
    }

    /// Fetches the single most recent sample (`startDate <= asOf`) using a descending sorted
    /// HealthKit query (`limit = 1`), without touching L1/L2 caches or anchors.
    public func fetchLatestBodyCompositionSample(
        for sampleType: HealthSampleType,
        upTo asOf: Date = Date()
    ) async throws -> HealthDataPoint? {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        let hkType = sampleType.hkSampleType
        let status = try await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: [hkType]
        )
        guard status == .unnecessary else {
            throw HealthKitServiceError.authorizationNotDetermined
        }

        let start = ContinuousClock.now
        let capturedEpoch = currentPurgeEpoch
        let predicate = HKQuery.predicateForSamples(withStart: nil, end: asOf)

        do {
            let samples = try await healthStore.executeSortedSampleQuery(
                type: hkType,
                predicate: predicate,
                limit: 1,
                ascending: false
            )
            guard currentPurgeEpoch == capturedEpoch else {
                logger.info(
                    "body_comp_latest discarded due to purge epoch change type=\(sampleType.rawValue, privacy: .private)"
                )
                return nil
            }
            let point = samples.first.flatMap { convertToDataPoint($0, sampleType: sampleType) }
            logQuery(sampleType: sampleType, count: point == nil ? 0 : 1, start: start, isFirstSync: false, error: nil)
            return point
        } catch {
            logQuery(sampleType: sampleType, count: 0, start: start, isFirstSync: false, error: error)
            throw HealthKitServiceError.queryFailed(underlying: error)
        }
    }

    /// Concurrently fetches bounded fresh history for all body composition sample types without
    /// writing empty buckets into L2 cache.
    public func fetchBodyCompositionBundle(
        in dateRange: DateInterval
    ) async throws -> [HealthSampleType: [HealthDataPoint]] {
        try await withThrowingTaskGroup(of: (HealthSampleType, [HealthDataPoint]).self) { group in
            for sampleType in Self.bodyCompositionSampleTypes {
                group.addTask {
                    let points = try await self.fetchBodyCompositionSamples(for: sampleType, in: dateRange)
                    return (sampleType, points)
                }
            }
            var bundle: [HealthSampleType: [HealthDataPoint]] = [:]
            for try await (sampleType, points) in group {
                bundle[sampleType] = points
            }
            return bundle
        }
    }

    public func fetchAllData(dateRange: DateInterval? = nil) async throws -> [HealthSampleType: HealthFetchResult] {
        try await withThrowingTaskGroup(of: (HealthSampleType, HealthFetchResult).self) { group in
            for sampleType in HealthSampleType.allCases {
                group.addTask {
                    let result = try await self.fetchData(for: sampleType, dateRange: dateRange)
                    return (sampleType, result)
                }
            }

            var results: [HealthSampleType: HealthFetchResult] = [:]
            for try await (sampleType, result) in group {
                results[sampleType] = result
            }
            return results
        }
    }

    // MARK: - Real-time Observation

    public func observeHeartRate() -> AsyncStream<HealthDataPoint> {
        let healthStore = self.healthStore
        let logger = self.logger
        let signposter = self.signposter

        return AsyncStream { continuation in
            guard type(of: healthStore).isHealthDataAvailable else {
                logger.info("heartrate_observe_stop reason=healthkit_unavailable")
                signposter.emitEvent("heartrate_observe_stop", "reason=healthkit_unavailable")
                continuation.finish()
                return
            }

            let hkType = HealthSampleType.heartRate.hkSampleType
            let hkUnit = HealthSampleType.heartRate.hkUnit
            let unitString = HealthSampleType.heartRate.unitString

            let observeTask = Task {
                let status: HKAuthorizationRequestStatus
                do {
                    status = try await healthStore.statusForAuthorizationRequest(
                        toShare: [],
                        read: [hkType]
                    )
                } catch {
                    logger.info("heartrate_observe_stop reason=permission_denied")
                    signposter.emitEvent("heartrate_observe_stop", "reason=permission_denied")
                    continuation.finish()
                    return
                }

                guard status == .unnecessary else {
                    logger.info("heartrate_observe_stop reason=permission_denied")
                    signposter.emitEvent("heartrate_observe_stop", "reason=permission_denied")
                    continuation.finish()
                    return
                }

                logger.info("heartrate_observe_start")
                let signpostID = signposter.makeSignpostID()
                let state = signposter.beginInterval("heartrate_observe", id: signpostID)

                let fiveMinutesAgo = Date().addingTimeInterval(-300)
                let timePredicate = HKQuery.predicateForSamples(
                    withStart: fiveMinutesAgo,
                    end: nil,
                    options: .strictStartDate
                )

                let stream = healthStore.executeObserverAnchoredQuery(
                    type: hkType,
                    predicate: timePredicate,
                    anchor: nil,
                    limit: HKObjectQueryNoLimit
                )

                for await result in stream {
                    let heartRateSamples = result.samples.compactMap { sample -> HealthDataPoint? in
                        guard let quantitySample = sample as? HKQuantitySample else { return nil }
                        let value = quantitySample.quantity.doubleValue(for: hkUnit)
                        return HealthDataPoint(
                            id: quantitySample.uuid,
                            sampleType: .heartRate,
                            startDate: quantitySample.startDate,
                            endDate: quantitySample.endDate,
                            value: value,
                            unit: unitString,
                            sleepStage: nil,
                            sourceName: quantitySample.sourceRevision.source.name,
                            sourceBundleIdentifier: quantitySample.sourceRevision.source.bundleIdentifier
                        )
                    }

                    if !heartRateSamples.isEmpty {
                        logger.info("heartrate_sample_received count=\(heartRateSamples.count)")
                        signposter.emitEvent("heartrate_sample_received", "\(heartRateSamples.count) samples")
                        if let latest = heartRateSamples.max(by: { $0.startDate < $1.startDate }) {
                            continuation.yield(latest)
                        }
                    }
                }

                let stopReason = Task.isCancelled ? "task_cancelled" : "stream_ended"
                logger.info("heartrate_observe_stop reason=\(stopReason)")
                signposter.endInterval("heartrate_observe", state)
                continuation.finish()
            }

            continuation.onTermination = { @Sendable _ in
                observeTask.cancel()
            }
        }
    }

    // MARK: - Workout Queries

    public func fetchWorkouts(dateRange: DateInterval? = nil) async throws -> WorkoutFetchResult {
        let prepared = try await prepareWorkoutSnapshot(dateRange: dateRange)
        return WorkoutFetchResult(
            workouts: prepared.workouts,
            deletedObjectIDs: prepared.deletedObjectIDs,
            coverage: prepared.coverage
        )
    }

    func prepareWorkoutSnapshot(dateRange: DateInterval? = nil) async throws -> PreparedWorkoutFetch {
        let capturedEpoch = currentPurgeEpoch
        let source: WorkoutAnchorSource = dateRange == nil ? .baselineSnapshot : .explicitRangeSnapshot
        return try await prepareWorkoutFetch(
            dateRange: dateRange,
            anchor: nil,
            source: source,
            capturedEpoch: capturedEpoch
        )
    }

    func prepareWorkoutChanges(dateRange: DateInterval? = nil) async throws -> PreparedWorkoutFetch {
        if let dateRange {
            return try await prepareWorkoutSnapshot(dateRange: dateRange)
        }

        let (capturedEpoch, resolvedAnchor) = captureEpochAndWorkoutAnchor()
        guard let resolvedAnchor else {
            return try await prepareWorkoutSnapshot(dateRange: nil)
        }

        return try await prepareWorkoutFetch(
            dateRange: nil,
            anchor: resolvedAnchor,
            source: .anchoredChanges,
            capturedEpoch: capturedEpoch
        )
    }

    private func prepareWorkoutFetch(
        dateRange: DateInterval? = nil,
        anchor: HKQueryAnchor? = nil,
        source: WorkoutAnchorSource,
        capturedEpoch: UInt64
    ) async throws -> PreparedWorkoutFetch {
        if source == .anchoredChanges && dateRange != nil {
            return try await prepareWorkoutSnapshot(dateRange: dateRange)
        }

        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }

        let hkType = HKWorkoutType.workoutType()
        let status = try await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: [hkType]
        )
        guard currentPurgeEpoch == capturedEpoch else {
            logger.info("healthkit_workout_fetch discarded due to purge epoch change before query")
            return PreparedWorkoutFetch(
                workouts: [],
                deletedObjectIDs: [],
                source: source,
                coverage: nil,
                checkpoint: nil,
                purgeEpoch: capturedEpoch
            )
        }
        guard status == .unnecessary else {
            throw HealthKitServiceError.authorizationNotDetermined
        }

        let start = ContinuousClock.now
        let effectiveCoverage: DateInterval
        if let dateRange {
            effectiveCoverage = dateRange
        } else {
            effectiveCoverage = DateInterval(
                start: Date(timeIntervalSinceNow: -Self.defaultFirstSyncWindow),
                end: Date()
            )
        }

        let predicate: NSPredicate? = if let dateRange {
            HKQuery.predicateForSamples(withStart: dateRange.start, end: dateRange.end)
        } else {
            HKQuery.predicateForSamples(
                withStart: effectiveCoverage.start,
                end: effectiveCoverage.end
            )
        }

        do {
            let result = try await healthStore.executeAnchoredQuery(
                type: hkType,
                predicate: predicate,
                anchor: source == .explicitRangeSnapshot ? nil : anchor,
                limit: HKObjectQueryNoLimit
            )

            guard currentPurgeEpoch == capturedEpoch else {
                logger.info("healthkit_workout_fetch discarded due to purge epoch change")
                return PreparedWorkoutFetch(
                    workouts: [],
                    deletedObjectIDs: [],
                    source: source,
                    coverage: nil,
                    checkpoint: nil,
                    purgeEpoch: capturedEpoch
                )
            }

            var workouts: [HealthWorkoutRecord] = []
            workouts.reserveCapacity(result.samples.count)
            for sample in result.samples {
                if let record = await convertToWorkoutRecord(sample) {
                    workouts.append(record)
                }
            }

            let checkpoint: WorkoutAnchorCheckpoint? = {
                guard source != .explicitRangeSnapshot, let newAnchor = result.newAnchor else {
                    return nil
                }
                return WorkoutAnchorCheckpoint(source: source, anchor: newAnchor)
            }()

            let deletedObjectIDs: [UUID] = source == .anchoredChanges ? result.deletedObjectUUIDs : []

            logWorkoutQuery(count: workouts.count, start: start, isFirstSync: false, error: nil)
            return PreparedWorkoutFetch(
                workouts: workouts,
                deletedObjectIDs: deletedObjectIDs,
                source: source,
                coverage: source == .explicitRangeSnapshot || source == .baselineSnapshot ? effectiveCoverage : nil,
                checkpoint: checkpoint,
                purgeEpoch: capturedEpoch
            )
        } catch {
            logWorkoutQuery(count: 0, start: start, isFirstSync: false, error: error)
            throw HealthKitServiceError.queryFailed(underlying: error)
        }
    }

    func acceptPreparedWorkoutFetch(_ prepared: PreparedWorkoutFetch) {
        guard let checkpoint = prepared.checkpoint,
              prepared.source == checkpoint.source,
              prepared.source != .explicitRangeSnapshot,
              (prepared.source == .baselineSnapshot || prepared.source == .anchoredChanges)
        else {
            return
        }
        let expectedEpoch = prepared.purgeEpoch ?? currentPurgeEpoch
        guard currentPurgeEpoch == expectedEpoch else { return }
        acceptWorkoutCheckpoint(checkpoint, expectedEpoch: expectedEpoch)
    }

    func rejectPreparedWorkoutFetch(_ prepared: PreparedWorkoutFetch) {
        _ = prepared
    }

    // MARK: - Workout Deletion

    public func deleteWorkout(healthKitUUID: String) async throws {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }

        guard let uuid = UUID(uuidString: healthKitUUID) else {
            logger.error("hk_workout_delete status=invalid_uuid uuid=\(healthKitUUID, privacy: .private)")
            return
        }

        let predicate = HKQuery.predicateForObject(with: uuid)
        let samples: [HKSample]
        do {
            samples = try await healthStore.executeSampleQuery(
                type: HKWorkoutType.workoutType(),
                predicate: predicate,
                limit: 1
            )
        } catch {
            throw HealthKitServiceError.deleteFailed(underlying: error)
        }

        guard !samples.isEmpty else {
            logger.info("hk_workout_delete uuid=\(healthKitUUID, privacy: .private) status=not_found")
            return
        }

        do {
            try await healthStore.delete(samples)
            logger.info("hk_workout_delete uuid=\(healthKitUUID, privacy: .private) status=success")
        } catch {
            throw HealthKitServiceError.deleteFailed(underlying: error)
        }
    }

    // MARK: - Private Helpers

    private func saveAnchor(
        _ anchor: HKQueryAnchor,
        for sampleType: HealthSampleType,
        expectedEpoch: UInt64
    ) {
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: anchor,
            requiringSecureCoding: true
        ) else { return }
        let record = AnchorRecord(anchorData: data, lastSyncDate: Date())
        purgeEpochLock.withLock { epoch in
            guard epoch == expectedEpoch else { return }
            anchorStore.setAnchor(record, for: sampleType, deviceIdentifier: deviceIdentifier)
        }
    }

    private func convertToDataPoint(_ sample: HKSample, sampleType: HealthSampleType) -> HealthDataPoint? {
        switch sampleType {
        case .sleepAnalysis:
            return convertSleepSample(sample)
        case .heartRate, .stepCount, .bodyMass, .activeEnergyBurned,
             .basalEnergyBurned, .distanceWalkingRunning, .distanceCycling,
             .appleExerciseTime, .appleStandTime, .flightsClimbed,
             .bodyFatPercentage, .leanBodyMass, .height, .bodyMassIndex,
             .restingHeartRate, .heartRateVariabilitySDNN, .vo2Max,
             .dietaryEnergyConsumed, .dietaryProtein, .dietaryCarbohydrates,
             .dietaryFatTotal, .dietaryWater:
            return convertQuantitySample(sample, sampleType: sampleType)
        }
    }

    private func convertQuantitySample(_ sample: HKSample, sampleType: HealthSampleType) -> HealthDataPoint? {
        guard let quantitySample = sample as? HKQuantitySample else { return nil }
        let value = quantitySample.quantity.doubleValue(for: sampleType.hkUnit)

        return HealthDataPoint(
            id: quantitySample.uuid,
            sampleType: sampleType,
            startDate: quantitySample.startDate,
            endDate: quantitySample.endDate,
            value: value,
            unit: sampleType.unitString,
            sleepStage: nil,
            sourceName: quantitySample.sourceRevision.source.name,
            sourceBundleIdentifier: quantitySample.sourceRevision.source.bundleIdentifier
        )
    }

    private func convertSleepSample(_ sample: HKSample) -> HealthDataPoint? {
        guard let categorySample = sample as? HKCategorySample else { return nil }
        let stage = HKCategoryValueSleepAnalysis(rawValue: categorySample.value)
            .flatMap { SleepStage(from: $0) }

        return HealthDataPoint(
            id: categorySample.uuid,
            sampleType: .sleepAnalysis,
            startDate: categorySample.startDate,
            endDate: categorySample.endDate,
            value: Double(categorySample.value),
            unit: "category",
            sleepStage: stage,
            sourceName: categorySample.sourceRevision.source.name,
            sourceBundleIdentifier: categorySample.sourceRevision.source.bundleIdentifier
        )
    }

    private func logQuery(
        sampleType: HealthSampleType,
        count: Int,
        start: ContinuousClock.Instant,
        isFirstSync: Bool,
        error: (any Error)?
    ) {
        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        let status = error == nil ? "success" : "failed"

        if error != nil {
            logger.error(
                "query type=\(sampleType.rawValue, privacy: .private) count=\(count, privacy: .private) ms=\(ms) firstSync=\(isFirstSync, privacy: .private) status=\(status)"
            )
        } else {
            logger.info(
                "query type=\(sampleType.rawValue, privacy: .private) count=\(count, privacy: .private) ms=\(ms) firstSync=\(isFirstSync, privacy: .private) status=\(status)"
            )
        }
    }

    private func convertToWorkoutRecord(_ sample: HKSample) async -> HealthWorkoutRecord? {
        guard let workout = sample as? HKWorkout else { return nil }
        let energyBurned = workout
            .statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie())
        let distance = Self.distanceQuantityTypes
            .lazy
            .compactMap { workout.statistics(for: $0)?.sumQuantity() }
            .first?
            .doubleValue(for: .meter())

        let productType = workout.sourceRevision.productType
        let deviceKind = SourceDeviceKind.from(productType: productType)
        let userEntered = healthWorkoutIsUserEntered(metadata: workout.metadata)
        let avgHR = await averageHeartRate(for: workout)

        return HealthWorkoutRecord(
            id: workout.uuid,
            activityTypeRawValue: workout.workoutActivityType.rawValue,
            duration: workout.duration,
            totalEnergyBurned: energyBurned,
            totalDistance: distance,
            startDate: workout.startDate,
            endDate: workout.endDate,
            sourceName: workout.sourceRevision.source.name,
            averageHeartRate: avgHR,
            sourceDeviceKind: deviceKind,
            isUserEntered: userEntered
        )
    }

    /// Fetches average heart rate for the workout window via
    /// `HKStatisticsQuery.discreteAverage`. `nil` when there are no samples or
    /// the query fails — avg HR is optional metadata and MUST NOT block
    /// workout record generation.
    ///
    /// Privacy red line: neither the returned value nor a failure reason is
    /// ever logged (constitution I).
    func averageHeartRate(for workout: HKWorkout) async -> Int? {
        let predicate = HKQuery.predicateForSamples(
            withStart: workout.startDate,
            end: workout.endDate,
            options: .strictStartDate
        )
        let quantity = await healthStore.executeAverageQuantityQuery(
            quantityType: HKQuantityType(.heartRate),
            predicate: predicate
        )
        guard let quantity else { return nil }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let bpm = quantity.doubleValue(for: unit)
        guard bpm.isFinite, bpm > 0 else { return nil }
        return Int(bpm.rounded())
    }

    private func captureEpochAndWorkoutAnchor() -> (UInt64, HKQueryAnchor?) {
        purgeEpochLock.withLock { epoch in
            guard let record = anchorStore.workoutAnchor(for: deviceIdentifier) else {
                return (epoch, nil)
            }
            let anchor = try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: HKQueryAnchor.self,
                from: record.anchorData
            )
            return (epoch, anchor)
        }
    }

    private func acceptWorkoutCheckpoint(
        _ checkpoint: WorkoutAnchorCheckpoint,
        expectedEpoch: UInt64
    ) {
        guard let anchor = checkpoint.anchor else { return }
        saveWorkoutAnchor(anchor, expectedEpoch: expectedEpoch)
    }

    private func saveWorkoutAnchor(
        _ anchor: HKQueryAnchor,
        expectedEpoch: UInt64
    ) {
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: anchor,
            requiringSecureCoding: true
        ) else { return }
        let record = AnchorRecord(anchorData: data, lastSyncDate: Date())
        purgeEpochLock.withLock { epoch in
            guard epoch == expectedEpoch else { return }
            anchorStore.setWorkoutAnchor(record, for: deviceIdentifier)
        }
    }

    private func logWorkoutQuery(
        count: Int,
        start: ContinuousClock.Instant,
        isFirstSync: Bool,
        error: (any Error)?
    ) {
        let elapsed = ContinuousClock.now - start
        let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        let status = error == nil ? "success" : "failed"

        if error != nil {
            logger.error(
                "healthkit_workout_fetch type=workout count=\(count, privacy: .private) ms=\(ms) firstSync=\(isFirstSync, privacy: .private) status=\(status)"
            )
        } else {
            logger.info(
                "healthkit_workout_fetch_duration_ms type=workout count=\(count, privacy: .private) ms=\(ms) firstSync=\(isFirstSync, privacy: .private) status=\(status)"
            )
        }
    }

    // MARK: - Workout Saving & Watch App Launch

    /// Persist a completed strength workout (`HKWorkoutActivityType.traditionalStrengthTraining`)
    /// to Apple Health over `[startDate, endDate]` using `HKWorkoutBuilder`.
    ///
    /// Returns the saved `HKWorkout.uuid.uuidString` on success, or `nil` when
    /// HealthKit is unavailable, write permission is not authorized, or the
    /// builder fails (never throws to callers so local SwiftData workout saving
    /// is never blocked).
    ///
    /// Privacy (Constitution §I): logs only duration status metadata — never
    /// heart rate, energy, or weight values.
    public func saveStrengthWorkout(startDate: Date, endDate: Date) async -> String? {
        guard type(of: healthStore).isHealthDataAvailable else {
            logger.info("hk_workout_save status=healthkit_unavailable")
            return nil
        }

        let workoutType = HKWorkoutType.workoutType()
        let writeStatus = healthStore.authorizationStatus(for: workoutType)
        if writeStatus == .notDetermined {
            try? await requestAuthorization()
        }
        guard healthStore.authorizationStatus(for: workoutType) == .sharingAuthorized else {
            logger.info("hk_workout_save status=skipped_unauthorized")
            return nil
        }

        let effectiveEndDate = max(startDate, endDate)
        do {
            guard let uuidString = try await healthStore.saveStrengthWorkout(
                startDate: startDate,
                endDate: effectiveEndDate
            ) else {
                logger.error("hk_workout_save status=nil_workout")
                return nil
            }
            logger.info("hk_workout_save status=success")
            return uuidString
        } catch {
            logger.error("hk_workout_save status=failed")
            return nil
        }
    }

    /// Fetches workout-attributed active energy burned (kcal) from the saved `HKWorkout`
    /// identified by `workoutUUID` using `HKWorkout.statistics(for: .activeEnergyBurned)`.
    /// Returns `nil` when HealthKit is unavailable, the UUID is invalid, or attributed
    /// statistics are absent — never summing raw overlapping multi-source samples.
    ///
    /// Privacy (Constitution §I): never logs energy values.
    public func fetchWorkoutActiveEnergyKcal(workoutUUID: String?) async -> Int? {
        guard let workoutUUID,
              let uuid = UUID(uuidString: workoutUUID),
              type(of: healthStore).isHealthDataAvailable else {
            return nil
        }
        let predicate = HKQuery.predicateForObject(with: uuid)
        do {
            let samples = try await healthStore.executeSampleQuery(
                type: HKWorkoutType.workoutType(),
                predicate: predicate,
                limit: 1
            )
            guard let workout = samples.first as? HKWorkout else {
                return nil
            }
            return Self.extractAttributedActiveEnergyKcal(
                from: resolveWorkoutEnergyProvider(workout)
            )
        } catch {
            return nil
        }
    }

    internal static func extractAttributedActiveEnergyKcal(
        from workout: any WorkoutEnergyStatisticsProviding
    ) -> Int? {
        let activeEnergyType = HKQuantityType(.activeEnergyBurned)
        guard let kcal = workout.energyStatistics(for: activeEnergyType)?
            .sumQuantity()?
            .doubleValue(for: .kilocalorie()),
              kcal.isFinite,
              kcal > 0,
              let rounded = Int(exactly: kcal.rounded()),
              rounded > 0 else {
            return nil
        }
        return rounded
    }

    /// Best-effort attempt to wake/launch the paired Apple Watch workout app
    /// with a strength-training configuration. Failures are logged privately
    /// and never block phone-side workout execution.
    @discardableResult
    public func startWatchAppForStrengthWorkout() async -> Bool {
        guard type(of: healthStore).isHealthDataAvailable else {
            logger.info("hk_start_watch_app status=unavailable")
            return false
        }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        do {
            try await healthStore.startWatchApp(with: configuration)
            logger.info("hk_start_watch_app status=success")
            return true
        } catch {
            logger.info("hk_start_watch_app status=failed")
            return false
        }
    }

    // MARK: - Heart Rate Zone Calibration

    /// Resolve the user's estimated maximum heart rate (`220 - age` clamped to
    /// `110...210`) from HealthKit date-of-birth when available and authorized,
    /// silently falling back to `HeartRateZoneCalculator.defaultFallbackMaxHR`
    /// (`190` BPM) otherwise.
    ///
    /// Privacy (Constitution §I): NEVER logs, caches, or persists birth year,
    /// age, or the derived maximum heart rate value.
    public func resolveUserMaxHeartRate(
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        guard type(of: healthStore).isHealthDataAvailable else {
            return HeartRateZoneCalculator.defaultFallbackMaxHR
        }
        let birthYear = healthStore.fetchBirthYear()
        let currentYear = calendar.component(.year, from: referenceDate)
        return HeartRateZoneCalculator.maxHeartRate(
            birthYear: birthYear,
            currentYear: currentYear
        )
    }

    /// Convenience overload matching `now:` parameter naming.
    public func resolveUserMaxHeartRate(
        now: Date,
        calendar: Calendar = .current
    ) -> Int {
        resolveUserMaxHeartRate(referenceDate: now, calendar: calendar)
    }

    // MARK: - Workout Session

    #if canImport(WatchConnectivity) && os(iOS)
    private static let sharedPhoneSessionManager = PhoneWorkoutSessionManager(
        session: DefaultWatchConnectivitySessionProvider.shared
    )
    #endif

    public func makeWorkoutSessionManager() -> any WorkoutSessionManaging {
        #if os(watchOS)
        guard let realStore = healthStore as? HKHealthStore else {
            return NoopWorkoutSessionManager()
        }
        if #available(watchOS 5.0, *) {
            #if canImport(WatchConnectivity)
            let inboundStore = WatchWorkoutInboundStore()
            let sender = DefaultWatchToPhoneSender.shared
            sender.setInboundReceiver(inboundStore)
            return WorkoutSessionManager(
                healthStore: realStore,
                sender: sender,
                inboundStore: inboundStore
            )
            #else
            return WorkoutSessionManager(healthStore: realStore)
            #endif
        }
        return NoopWorkoutSessionManager()
        #elseif canImport(WatchConnectivity) && os(iOS)
        return Self.sharedPhoneSessionManager
        #else
        return NoopWorkoutSessionManager()
        #endif
    }
}

// MARK: - HealthSampleType + HealthKit

extension HealthSampleType {
    public var hkSampleType: HKSampleType {
        switch self {
        case .heartRate: HKQuantityType(.heartRate)
        case .stepCount: HKQuantityType(.stepCount)
        case .bodyMass: HKQuantityType(.bodyMass)
        case .activeEnergyBurned: HKQuantityType(.activeEnergyBurned)
        case .sleepAnalysis: HKCategoryType(.sleepAnalysis)
        case .basalEnergyBurned: HKQuantityType(.basalEnergyBurned)
        case .distanceWalkingRunning: HKQuantityType(.distanceWalkingRunning)
        case .distanceCycling: HKQuantityType(.distanceCycling)
        case .appleExerciseTime: HKQuantityType(.appleExerciseTime)
        case .appleStandTime: HKQuantityType(.appleStandTime)
        case .flightsClimbed: HKQuantityType(.flightsClimbed)
        case .bodyFatPercentage: HKQuantityType(.bodyFatPercentage)
        case .leanBodyMass: HKQuantityType(.leanBodyMass)
        case .height: HKQuantityType(.height)
        case .bodyMassIndex: HKQuantityType(.bodyMassIndex)
        case .restingHeartRate: HKQuantityType(.restingHeartRate)
        case .heartRateVariabilitySDNN: HKQuantityType(.heartRateVariabilitySDNN)
        case .vo2Max: HKQuantityType(.vo2Max)
        case .dietaryEnergyConsumed: HKQuantityType(.dietaryEnergyConsumed)
        case .dietaryProtein: HKQuantityType(.dietaryProtein)
        case .dietaryCarbohydrates: HKQuantityType(.dietaryCarbohydrates)
        case .dietaryFatTotal: HKQuantityType(.dietaryFatTotal)
        case .dietaryWater: HKQuantityType(.dietaryWater)
        }
    }

    public var hkUnit: HKUnit {
        switch self {
        case .heartRate: HKUnit.count().unitDivided(by: .minute())
        case .stepCount: .count()
        case .bodyMass: .gramUnit(with: .kilo)
        case .activeEnergyBurned: .kilocalorie()
        case .sleepAnalysis: .count()
        case .basalEnergyBurned: .kilocalorie()
        case .distanceWalkingRunning: .meterUnit(with: .kilo)
        case .distanceCycling: .meterUnit(with: .kilo)
        case .appleExerciseTime: .minute()
        case .appleStandTime: .minute()
        case .flightsClimbed: .count()
        case .bodyFatPercentage: .percent()
        case .leanBodyMass: .gramUnit(with: .kilo)
        case .height: .meterUnit(with: .centi)
        case .bodyMassIndex: .count()
        case .restingHeartRate: HKUnit.count().unitDivided(by: .minute())
        case .heartRateVariabilitySDNN: .secondUnit(with: .milli)
        case .vo2Max: HKUnit.literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case .dietaryEnergyConsumed: .kilocalorie()
        case .dietaryProtein: .gram()
        case .dietaryCarbohydrates: .gram()
        case .dietaryFatTotal: .gram()
        case .dietaryWater: .literUnit(with: .milli)
        }
    }

    public var unitString: String {
        switch self {
        case .heartRate: "bpm"
        case .stepCount: "count"
        case .bodyMass: "kg"
        case .activeEnergyBurned: "kcal"
        case .sleepAnalysis: "category"
        case .basalEnergyBurned: "kcal"
        case .distanceWalkingRunning: "km"
        case .distanceCycling: "km"
        case .appleExerciseTime: "min"
        case .appleStandTime: "min"
        case .flightsClimbed: "count"
        case .bodyFatPercentage: "%"
        case .leanBodyMass: "kg"
        case .height: "cm"
        case .bodyMassIndex: "count"
        case .restingHeartRate: "bpm"
        case .heartRateVariabilitySDNN: "ms"
        case .vo2Max: "mL/kg·min"
        case .dietaryEnergyConsumed: "kcal"
        case .dietaryProtein: "g"
        case .dietaryCarbohydrates: "g"
        case .dietaryFatTotal: "g"
        case .dietaryWater: "mL"
        }
    }
}

// MARK: - SleepStage + HealthKit

extension SleepStage {
    public init?(from value: HKCategoryValueSleepAnalysis) {
        switch value {
        case .inBed: self = .inBed
        case .asleepUnspecified: self = .asleepUnspecified
        case .asleepCore: self = .asleepCore
        case .asleepDeep: self = .asleepDeep
        case .asleepREM: self = .asleepREM
        case .awake: self = .awake
        @unknown default: return nil
        }
    }
}
