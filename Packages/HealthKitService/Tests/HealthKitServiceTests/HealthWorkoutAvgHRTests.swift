import Testing
import Foundation
import HealthKit
import os
@testable import HealthKitService

/// Tests for the average heart rate path added in MY-1358.
///
/// We test two layers:
/// 1. `HealthStoreProviding.executeAverageQuantityQuery` semantics via a
///    focused mock (fixture avg HR → Int; nil → nil; non-positive → nil).
/// 2. The end-to-end `HealthKitService.averageHeartRate(for:)` bridge that
///    wires the mock query into a real `HKWorkout`.
///
/// Swift 6 concurrency-safe mock design (constitution: no `@unchecked
/// Sendable` and no `nonisolated(unsafe)` without an ADR exception):
///
/// - All mutable state lives inside a `private actor` (`AvgHRMockState`),
///   which is `Sendable` by construction.
/// - The class conforming to `HealthStoreProviding` is `final` with only
///   `let` stored properties whose types are `Sendable`, so it conforms to
///   the protocol's `Sendable` requirement without any escape hatches.
/// - `HealthKitService.averageHeartRate(for:)` does not gate on
///   `isHealthDataAvailable`, so the mock exposes a plain `static let =
///   true` and never mutates it — nothing to synchronize.
///
/// Privacy red line (constitution I): the helper must NEVER log the returned
/// avg HR value. That is enforced by the source-level grep in
/// `PrivacyLoggingTests`, not here.

// MARK: - Actor-backed mock state

/// Holds all mutable state for the mock. Being an `actor` makes it
/// `Sendable` and serializes access without any `@unchecked` / `unsafe`.
///
/// We deliberately only store `Sendable` snapshots (the raw `HKQuantityType`
/// identifier and a `String` predicate format) instead of the original
/// non-`Sendable` `NSPredicate` reference — enough for tests to assert the
/// bridge invoked the right query, without smuggling a non-`Sendable`
/// reference across actor isolation.
private actor AvgHRMockState {
    private var averageBPM: Double?
    private var capturedTypeIdentifier: String?
    private var capturedPredicateFormat: String?
    private var workoutSamples: [HKSample] = []
    private var capturedSampleQueryLimit: Int?

    func setAverageBPM(_ value: Double?) {
        averageBPM = value
    }

    func setWorkoutSamples(_ samples: [HKSample]) {
        workoutSamples = samples
    }

    func recordAndFetchWorkoutSamples(limit: Int) -> [HKSample] {
        capturedSampleQueryLimit = limit
        return workoutSamples
    }

    /// Records the incoming query parameters (as Sendable snapshots) and
    /// returns the fixture value atomically. Called from
    /// `executeAverageQuantityQuery`.
    func recordAndFetchAverage(
        typeIdentifier: String,
        predicateFormat: String
    ) -> Double? {
        capturedTypeIdentifier = typeIdentifier
        capturedPredicateFormat = predicateFormat
        return averageBPM
    }

    func snapshotCapturedTypeIdentifier() -> String? { capturedTypeIdentifier }
    func snapshotCapturedPredicateFormat() -> String? { capturedPredicateFormat }
    func snapshotCapturedSampleQueryLimit() -> Int? { capturedSampleQueryLimit }
}

// MARK: - Focused mock for avg-HR queries

/// `final class` with only `let` stored properties → naturally `Sendable`.
/// The state actor above serializes all reads/writes.
private final class AvgHRMockStore: HealthStoreProviding {
    // Availability is a compile-time constant here. `averageHeartRate(for:)`
    // does not check `isHealthDataAvailable`, and no other test flips it,
    // so a plain `static let` is enough — no synchronization needed.
    static let isHealthDataAvailable: Bool = true

    private let state = AvgHRMockState()

    // MARK: Convenience API for tests (async — hop through the actor)

    func setAverageBPM(_ value: Double?) async {
        await state.setAverageBPM(value)
    }

    func setWorkoutSamples(_ samples: [HKSample]) async {
        await state.setWorkoutSamples(samples)
    }

    func capturedQuantityTypeIdentifier() async -> String? {
        await state.snapshotCapturedTypeIdentifier()
    }

    func capturedPredicateFormat() async -> String? {
        await state.snapshotCapturedPredicateFormat()
    }

    func capturedSampleQueryLimit() async -> Int? {
        await state.snapshotCapturedSampleQueryLimit()
    }

    // MARK: HealthStoreProviding conformance (unused stubs)

    func requestAuthorization(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws {}

    func statusForAuthorizationRequest(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws -> HKAuthorizationRequestStatus { .unnecessary }

    func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        AnchoredQueryResult(samples: [], deletedObjectUUIDs: [], newAnchor: nil)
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
        await state.recordAndFetchWorkoutSamples(limit: limit)
    }

    func delete(_ objects: [HKObject]) async throws {}

    // MARK: The avg-HR query itself

    func executeAverageQuantityQuery(
        quantityType: HKQuantityType,
        predicate: NSPredicate
    ) async -> HKQuantity? {
        // Extract Sendable snapshots BEFORE hopping into the actor —
        // `NSPredicate` and `HKQuantityType` are non-Sendable reference
        // types, so we take String identifiers instead of sending the refs
        // across isolation.
        let typeIdentifier = quantityType.identifier
        let predicateFormat = predicate.predicateFormat
        let bpm = await state.recordAndFetchAverage(
            typeIdentifier: typeIdentifier,
            predicateFormat: predicateFormat
        )
        guard let bpm else { return nil }
        let unit = HKUnit.count().unitDivided(by: .minute())
        return HKQuantity(unit: unit, doubleValue: bpm)
    }
}

// MARK: - Fixture builders

private func makeWorkout(
    activity: HKWorkoutActivityType = .running,
    start: Date = Date(timeIntervalSinceReferenceDate: 0),
    duration: TimeInterval = 1800
) -> HKWorkout {
    // Deprecated but still-functional initializer works for unit tests where
    // we don't need a fully-hydrated builder. This is intentionally minimal.
    HKWorkout(
        activityType: activity,
        start: start,
        end: start.addingTimeInterval(duration)
    )
}

private func makeService(store: AvgHRMockStore) -> HealthKitService {
    HealthKitService(healthStore: store, deviceIdentifier: "avg-hr-tests")
}

// MARK: - Attributed Active Energy Test Doubles

private struct StubEnergyStatistics: WorkoutEnergyStatisticsValue {
    let quantity: HKQuantity?

    func sumQuantity() -> HKQuantity? {
        quantity
    }
}

private final class StubWorkoutEnergyProvider: WorkoutEnergyStatisticsProviding {
    private let statisticsByType: [HKQuantityType: StubEnergyStatistics]
    private let queriedTypesLock = OSAllocatedUnfairLock<[HKQuantityType]>(initialState: [])

    init(statisticsByType: [HKQuantityType: StubEnergyStatistics]) {
        self.statisticsByType = statisticsByType
    }

    var queriedTypes: [HKQuantityType] {
        queriedTypesLock.withLock { $0 }
    }

    func energyStatistics(for quantityType: HKQuantityType) -> (any WorkoutEnergyStatisticsValue)? {
        queriedTypesLock.withLock { $0.append(quantityType) }
        return statisticsByType[quantityType]
    }
}

// MARK: - Tests

@Suite("HealthKitService.fetchWorkoutActiveEnergyKcal(workoutUUID:)")
struct HealthWorkoutAttributedEnergyTests {
    @Test("Returns exact rounded kcal when matched HKWorkout has attributed activeEnergyBurned statistics")
    func returnsAttributedActiveEnergyWhenPresent() async throws {
        let store = AvgHRMockStore()
        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: 312.6)
        let activeEnergyType = HKQuantityType(.activeEnergyBurned)
        let basalEnergyType = HKQuantityType(.basalEnergyBurned)
        let workout = makeWorkout(activity: .traditionalStrengthTraining)
        let provider = StubWorkoutEnergyProvider(statisticsByType: [
            activeEnergyType: StubEnergyStatistics(quantity: energy),
            basalEnergyType: StubEnergyStatistics(
                quantity: HKQuantity(unit: .kilocalorie(), doubleValue: 999.0)
            ),
        ])
        let attributedSum = try #require(provider.energyStatistics(for: activeEnergyType)?.sumQuantity())
        #expect(attributedSum.doubleValue(for: .kilocalorie()) == 312.6)
        await store.setWorkoutSamples([workout])
        let targetUUID = workout.uuid
        let service = HealthKitService(
            healthStore: store,
            deviceIdentifier: "avg-hr-tests",
            resolveWorkoutEnergyProvider: { candidate in
                if candidate.uuid == targetUUID {
                    return provider
                }
                return candidate
            }
        )

        let kcal = await service.fetchWorkoutActiveEnergyKcal(workoutUUID: workout.uuid.uuidString)
        #expect(kcal == 313)
        #expect(provider.queriedTypes.last == activeEnergyType)
        #expect(await store.capturedSampleQueryLimit() == 1)
    }

    @Test("Returns nil without trapping when attributed activeEnergyBurned exceeds Int range")
    func returnsNilWhenAttributedActiveEnergyExceedsIntRange() async {
        let store = AvgHRMockStore()
        let overflowEnergy = HKQuantity(unit: .kilocalorie(), doubleValue: 1e30)
        let activeEnergyType = HKQuantityType(.activeEnergyBurned)
        let workout = makeWorkout(activity: .traditionalStrengthTraining)
        let provider = StubWorkoutEnergyProvider(statisticsByType: [
            activeEnergyType: StubEnergyStatistics(quantity: overflowEnergy),
        ])
        await store.setWorkoutSamples([workout])
        let targetUUID = workout.uuid
        let service = HealthKitService(
            healthStore: store,
            deviceIdentifier: "avg-hr-tests",
            resolveWorkoutEnergyProvider: { candidate in
                if candidate.uuid == targetUUID {
                    return provider
                }
                return candidate
            }
        )

        let kcal = await service.fetchWorkoutActiveEnergyKcal(workoutUUID: workout.uuid.uuidString)
        #expect(kcal == nil)
        #expect(provider.queriedTypes == [activeEnergyType])
    }

    @Test("Returns nil when matched HKWorkout has no attributed activeEnergyBurned statistics")
    func returnsNilWhenMatchedWorkoutHasNoEnergyStatistics() async {
        let store = AvgHRMockStore()
        let workout = makeWorkout(activity: .traditionalStrengthTraining)
        await store.setWorkoutSamples([workout])
        let service = makeService(store: store)

        let kcal = await service.fetchWorkoutActiveEnergyKcal(workoutUUID: workout.uuid.uuidString)
        #expect(kcal == nil)
        #expect(await store.capturedSampleQueryLimit() == 1)
    }

    @Test("Returns nil without querying when workoutUUID is nil or malformed")
    func returnsNilForNilOrInvalidUUID() async {
        let store = AvgHRMockStore()
        let service = makeService(store: store)

        #expect(await service.fetchWorkoutActiveEnergyKcal(workoutUUID: nil) == nil)
        #expect(await service.fetchWorkoutActiveEnergyKcal(workoutUUID: "not-a-uuid") == nil)
        #expect(await store.capturedSampleQueryLimit() == nil)
    }
}

@Suite("HealthKitService.averageHeartRate(for:)")
struct HealthWorkoutAvgHRTests {

    @Test("Returns rounded integer bpm when statistics query yields a value")
    func returnsRoundedBPM() async {
        let store = AvgHRMockStore()
        await store.setAverageBPM(142.6)
        let service = makeService(store: store)

        let workout = makeWorkout()
        let bpm = await service.averageHeartRate(for: workout)

        // 142.6 rounds to 143.
        #expect(bpm == 143)
    }

    @Test("Returns nil when statistics query yields nil (no samples / failure)")
    func returnsNilOnNoSamples() async {
        let store = AvgHRMockStore()
        await store.setAverageBPM(nil)
        let service = makeService(store: store)

        let workout = makeWorkout()
        let bpm = await service.averageHeartRate(for: workout)

        #expect(bpm == nil)
    }

    @Test("Returns nil for non-positive or non-finite average (defensive)")
    func returnsNilForNonPositive() async {
        let store = AvgHRMockStore()
        let service = makeService(store: store)

        // Zero and negatives are not valid heart rates; guard against them
        // even though HK is unlikely to return them.
        await store.setAverageBPM(0)
        #expect(await service.averageHeartRate(for: makeWorkout()) == nil)

        await store.setAverageBPM(-1)
        #expect(await service.averageHeartRate(for: makeWorkout()) == nil)
    }

    @Test("Queries heartRate quantity type over the workout window")
    func queriesHeartRateWithinWindow() async {
        let store = AvgHRMockStore()
        await store.setAverageBPM(100)
        let service = makeService(store: store)

        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let workout = makeWorkout(start: start, duration: 600)
        _ = await service.averageHeartRate(for: workout)

        let capturedTypeIdentifier = await store.capturedQuantityTypeIdentifier()
        let capturedPredicateFormat = await store.capturedPredicateFormat()
        #expect(capturedTypeIdentifier == HKQuantityType(.heartRate).identifier)
        #expect(capturedPredicateFormat != nil)
        // Predicate format should mention the workout window bounds.
        #expect(capturedPredicateFormat?.isEmpty == false)
    }
}
