import AIService
import FlightKit
import Foundation
import MicroRSIKit
import SwiftData
import Testing
import VitalModels

@testable import VitalStride

private final class InMemorySettingsMutator: IntentSettingsMutating, @unchecked Sendable {
    private let lock = NSLock()
    private var mutations: [(key: String, value: String)] = []

    func applySettingMutation(settingKey: String, utterance: String) -> String {
        let value = "\(settingKey):\(utterance)"
        lock.withLock {
            mutations.append((settingKey, value))
        }
        return value
    }

    func snapshot() -> [(key: String, value: String)] {
        lock.withLock { mutations }
    }
}

@Suite("MicroRSIKit Wave 2 & 5-Way JevArena App Integration Tests")
struct MicroRSIIntegrationTests {

    // MARK: - AT-004: Local Instinct Partition & Revocation Purge

    @Test("AT-004: AICacheRevocationHandler.purgeOnAuthorizationRevoked purges all UserInstinctEntry rows while keeping Training data intact")
    func revocationPurgesInstinctsWithoutTouchingTraining() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let exercise = Exercise(
            nameEn: "Barbell Row",
            nameZh: "杠铃划船",
            muscleGroup: .back,
            equipment: .barbell
        )
        context.insert(exercise)
        context.insert(TrainingAdviceCache(contentJSON: "{}", expiresAt: Date().addingTimeInterval(3600)))
        try context.save()

        let instinctStore = InstinctLedgerStore(modelContainer: container)
        _ = await instinctStore.recordExplicit(
            id: "explicit.shoulder",
            conflictKey: "injury.shoulder",
            statement: "Avoid overhead press",
            now: Date()
        )
        let beforeRevoke = await instinctStore.activeInstincts(now: Date())
        #expect(beforeRevoke.count == 1)

        let revocationHandler = AICacheRevocationHandler(container: container)
        try await revocationHandler.purgeOnAuthorizationRevoked()

        let afterRevoke = await instinctStore.loadSnapshot()
        #expect(afterRevoke.records.isEmpty)
        #expect(afterRevoke.resetAnchors.isEmpty)

        let verifyContext = ModelContext(container)
        let remainingInstincts = try verifyContext.fetch(FetchDescriptor<UserInstinctEntry>())
        let remainingCaches = try verifyContext.fetch(FetchDescriptor<TrainingAdviceCache>())
        let remainingExercises = try verifyContext.fetch(FetchDescriptor<Exercise>())

        #expect(remainingInstincts.isEmpty)
        #expect(remainingCaches.isEmpty)
        #expect(remainingExercises.count == 1)
    }

    // MARK: - AT-015: RPE Volume Adaptation Skipping nil RPE via SafetyClamp

    @Test("AT-015: RPEVolumeAdapter skips nil RPE sets cleanly and never coerces nil to 0")
    func rpeAdapterSkipsNilRPENeverCoercesToZero() {
        let allNilSets = [
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: nil),
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: nil),
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: nil),
        ]
        let noAdjustment = RPEVolumeAdapter.adapt(baselineSets: 4, recentSetInputs: allNilSets)
        #expect(noAdjustment.averageRPE == nil)
        #expect(noAdjustment.sampledRPECount == 0)
        #expect(noAdjustment.skippedNilRPECount == 3)
        #expect(noAdjustment.adjustmentApplied == false)
        #expect(noAdjustment.recommendedSets.value == 4)
        #expect(noAdjustment.volumeMultiplier.value == 1.0)

        // Mixed nil + high RPE (9, 10): only valid RPEs average to 9.5 -> deload -1 set, 0.85x
        let mixedHighSets = [
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: nil),
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: 9),
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: 10),
            RPEVolumeAdapter.SetInput(setType: .warmup, isCompleted: true, rpe: 4),
        ]
        let deload = RPEVolumeAdapter.adapt(baselineSets: 4, recentSetInputs: mixedHighSets)
        #expect(deload.sampledRPECount == 2)
        #expect(deload.skippedNilRPECount == 1)
        #expect(deload.averageRPE == 9.5)
        #expect(deload.adjustmentApplied == true)
        #expect(deload.recommendedSets.value == 3)
        #expect(deload.volumeMultiplier.value == 0.85)

        // SafetyClamp enforces upper bound of 8 sets even on low RPE progression
        let lowRPESets = [
            RPEVolumeAdapter.SetInput(setType: .working, isCompleted: true, rpe: 6),
        ]
        let clampedUpper = RPEVolumeAdapter.adapt(baselineSets: 8, recentSetInputs: lowRPESets)
        #expect(clampedUpper.recommendedSets.value == 8)
        #expect(clampedUpper.recommendedSets.wasClamped == true)
        #expect(clampedUpper.volumeMultiplier.value == 1.10)
    }

    @Test("Manual exercise swaps promote from candidate to active after 3-of-4 observations")
    func exerciseSwapPromotesAfterThreeOfFour() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let store = InstinctLedgerStore(modelContainer: container)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        for offset in 0..<2 {
            _ = await RPEVolumeAdapter.recordExerciseSwap(
                store: store,
                fromExerciseKey: "barbell-bench-press",
                toExerciseKey: "dumbbell-bench-press",
                statement: "Prefer dumbbell bench over barbell bench",
                timestamp: baseDate.addingTimeInterval(Double(offset) * 86_400)
            )
        }
        let afterTwo = await store.activeInstincts(now: baseDate.addingTimeInterval(86_400 * 2))
        #expect(afterTwo.isEmpty)

        _ = await RPEVolumeAdapter.recordExerciseSwap(
            store: store,
            fromExerciseKey: "barbell-bench-press",
            toExerciseKey: "dumbbell-bench-press",
            statement: "Prefer dumbbell bench over barbell bench",
            timestamp: baseDate.addingTimeInterval(86_400 * 3)
        )
        let afterThree = await store.activeInstincts(now: baseDate.addingTimeInterval(86_400 * 3 + 60))
        #expect(afterThree.count == 1)
        #expect(afterThree[0].source == .implicitObserved)
        #expect(afterThree[0].id == "swap.barbell-bench-press.to.dumbbell-bench-press")
    }

    // MARK: - 3-Track Natural-Language Intent Router

    @Test("3-track intent router separates ephemeral session swap, direct settings mutation, and persistent explicit preference")
    func threeTrackIntentRouting() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let store = InstinctLedgerStore(modelContainer: container)
        let settingsMutator = InMemorySettingsMutator()
        let arena = JevArenaCoordinator(shadowSampler: AlwaysShadowSampler())
        let router = IntentRouteCoordinator(
            arena: arena,
            instinctStore: store,
            settingsMutator: settingsMutator
        )
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        // Track 1: Session-scoped swap defaults to .ephemeralSession (not persisted until promoted)
        let ephemeral = try await router.route("今天把波比跳换成登山跑", now: now)
        guard case let .ephemeralSession(intent, conflictKey, canPromote) = ephemeral else {
            Issue.record("Expected ephemeralSession outcome, got \(ephemeral)")
            return
        }
        #expect(canPromote == true)
        #expect((await store.activeInstincts(now: now)).isEmpty)

        // Lightweight promotion [设为以后都不排] -> writes .userExplicit
        let promoted = await router.promoteEphemeralToPersistent(
            intent: intent,
            conflictKey: conflictKey,
            now: now
        )
        if case let .persistentInstinctRecorded(recordID, _, _, _) = promoted {
            #expect(recordID.hasPrefix("explicit."))
        } else {
            Issue.record("Expected persistentInstinctRecorded after promotion")
        }

        // Track 2: Direct settings mutation mutates store immediately
        let setting = try await router.route("把重量单位改成磅", now: now)
        #expect(setting == .settingMutated(settingKey: "unit", appliedValue: "unit:把重量单位改成磅"))
        #expect(settingsMutator.snapshot().count == 1)

        // Track 3: Long-tail bounded temporary preference writes .userExplicit with expiresAt
        let temporary = try await router.route("两周内避免深蹲", now: now)
        guard case let .persistentInstinctRecorded(_, _, _, expiresAt) = temporary else {
            Issue.record("Expected persistentInstinctRecorded for bounded temporary preference")
            return
        }
        #expect(expiresAt != nil)

        await arena.awaitPendingShadows()
        let dashboard = await arena.dashboardSnapshot()
        #expect(dashboard.totalEvaluations == 3)
        #expect(dashboard.contenders.count == 5)
    }

    // MARK: - 2-Tier Undo (.skipOnce & resetAnchorDate tombstone)

    @Test("2-tier undo: suppressOnce scopes to one session; forget writes resetAnchorDate tombstone preventing re-promotion")
    func twoTierUndoBehavior() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let store = InstinctLedgerStore(modelContainer: container)
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        // Promote an implicit habit with 3 observations
        for idx in 0..<3 {
            _ = await store.recordImplicit(
                id: "swap.squat.to.leg-press",
                conflictKey: "swap.squat",
                statement: "Prefer leg press over barbell squat",
                observation: ImplicitObservation(
                    timestamp: t0.addingTimeInterval(Double(idx) * 3_600),
                    metricValue: 1.0,
                    isPositive: true
                )
            )
        }

        // Tier 1: .skipOnce suppresses only session-today
        _ = await store.suppressOnce(id: "swap.squat.to.leg-press", sessionID: "session-today")
        let todayActive = await store.activeInstincts(now: t0.addingTimeInterval(10_800), sessionID: "session-today")
        let tomorrowActive = await store.activeInstincts(now: t0.addingTimeInterval(10_800), sessionID: "session-tomorrow")
        #expect(todayActive.isEmpty)
        #expect(tomorrowActive.count == 1)

        // Tier 2: forget sets resetAnchorDate tombstone; older observations cannot resurrect it
        let forgetTime = t0.addingTimeInterval(20_000)
        _ = await store.forget(id: "swap.squat.to.leg-press", now: forgetTime)
        _ = await store.recordImplicit(
            id: "swap.squat.to.leg-press",
            conflictKey: "swap.squat",
            statement: "Prefer leg press over barbell squat",
            observation: ImplicitObservation(
                timestamp: forgetTime.addingTimeInterval(-60),
                metricValue: 1.0,
                isPositive: true
            )
        )
        let afterStaleReplay = await store.activeInstincts(now: forgetTime.addingTimeInterval(60))
        #expect(afterStaleReplay.isEmpty)
    }

    // MARK: - JevArena FlightKit Descriptors

    @Test("JevArenaFlight registers mlx_tiny off by default and shadow_racing on by default")
    func jevArenaFlightDescriptors() {
        #expect(JevArenaFlight.mlxTinyContender.key == "ai.jev_arena.mlx_tiny_enabled")
        #expect(JevArenaFlight.mlxTinyContender.defaultValue == false)
        #expect(JevArenaFlight.shadowRacing.key == "ai.jev_arena.shadow_racing_enabled")
        #expect(JevArenaFlight.shadowRacing.defaultValue == true)
        #expect(JevArenaFlight.all.count == 2)
    }
}
