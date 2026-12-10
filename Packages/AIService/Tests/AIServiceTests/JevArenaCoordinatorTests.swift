import Foundation
import MicroRSIKit
import Testing
@testable import AIService

private actor AsyncLatch {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private struct StubAIProvider: AIProvider, Sendable {
    let responseText: String
    let latch: AsyncLatch?

    init(responseText: String, latch: AsyncLatch? = nil) {
        self.responseText = responseText
        self.latch = latch
    }

    func chat(messages: [ChatMessage], model: String?) async throws -> ChatResponse {
        if let latch {
            await latch.wait()
        }
        return ChatResponse(content: responseText, model: model)
    }

    func chatStream(messages: [ChatMessage], model: String?) -> AsyncThrowingStream<ChatStreamChunk, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private actor SpyBanditRepo: BanditArmStateRepository {
    private(set) var arms: [BanditArmState] = []

    func loadAll() async -> [BanditArmState] {
        arms
    }

    func upsert(
        kind: AITaskKind,
        deviceTier: DeviceTier,
        provider: String,
        deltaCount: Int,
        deltaReward: Double
    ) async throws {
        if let index = arms.firstIndex(where: { $0.kind == kind && $0.deviceTier == deviceTier && $0.provider == provider }) {
            let current = arms[index]
            arms[index] = BanditArmState(
                kind: kind,
                deviceTier: deviceTier,
                provider: provider,
                count: current.count + deltaCount,
                rewardSum: current.rewardSum + deltaReward,
                updatedAt: Date()
            )
        } else {
            arms.append(BanditArmState(
                kind: kind,
                deviceTier: deviceTier,
                provider: provider,
                count: deltaCount,
                rewardSum: deltaReward,
                updatedAt: Date()
            ))
        }
    }

    func resetAll() async throws {
        arms.removeAll()
    }
}

@Suite("5-Way JevArena Coordinator Tests (AT-010)")
struct JevArenaCoordinatorTests {

    @Test("Primary contender returns immediately without blocking on slow shadow contenders")
    func primaryReturnsWithoutBlockingOnShadows() async throws {
        let slowLatch = AsyncLatch()
        let falconJSON = """
        {"track":"ephemeral","normalizedIntent":"今天换掉波比跳","canPromoteToPersistent":true,"confidence":0.95,"rationale":"session swap"}
        """
        let appleFMJSON = """
        {"track":"ephemeral","normalizedIntent":"今天换掉波比跳","canPromoteToPersistent":true,"confidence":0.92,"rationale":"apple fm"}
        """

        let coordinator = JevArenaCoordinator(
            ruleBackend: LexicalRuleJevBackend(),
            coreMLBackend: CoreMLIntentJevBackend(),
            appleFMBackend: AppleFMJevBackend(
                provider: StubAIProvider(responseText: appleFMJSON, latch: slowLatch),
                isAvailable: { true }
            ),
            falconJevBackend: FalconJevBackend(
                provider: StubAIProvider(responseText: falconJSON, latch: slowLatch),
                isAvailable: { true }
            ),
            mlxTinyBackend: MLXTinyJevBackend(isFlightEnabled: { false }),
            shadowSampler: AlwaysShadowSampler()
        )

        // Must resolve immediately even though apple_fm and falcon_jev are still blocked on slowLatch.
        let verdict = try await coordinator.judge("今天换掉波比跳")
        #expect(verdict.track == .ephemeralSessionAction(canPromoteToPersistent: true))
        #expect(await coordinator.currentPrimaryBackendID() == JevContenderID.rule.rawValue)

        await slowLatch.release()
        await coordinator.awaitPendingShadows()

        let snapshot = await coordinator.dashboardSnapshot()
        #expect(snapshot.totalEvaluations == 1)
        #expect(snapshot.contenders.count == 5)
        #expect(snapshot.contenders.map(\.backendID) == ["rule", "coreml", "apple_fm", "falcon_jev", "mlx_tiny"])

        let appleSummary = try #require(snapshot.contenders.first { $0.backendID == "apple_fm" })
        #expect(appleSummary.successCount == 1)
        #expect(appleSummary.agreementRate == 1.0)

        let mlxSummary = try #require(snapshot.contenders.first { $0.backendID == "mlx_tiny" })
        #expect(mlxSummary.errorCount == 1)
        #expect(mlxSummary.successCount == 0)
    }

    @Test("5-way agreement reconciles against falcon_jev reference and enables mlx_tiny when flight flag is on")
    func fiveWayAgreementAndFlightGate() async throws {
        let persistentJSON = """
        {"track":"persistent","normalizedIntent":"以后都不要安排深蹲","isTemporary":false,"confidence":0.98,"rationale":"explicit persistent"}
        """
        let repo = SpyBanditRepo()

        let coordinator = JevArenaCoordinator(
            ruleBackend: LexicalRuleJevBackend(),
            coreMLBackend: CoreMLIntentJevBackend(),
            appleFMBackend: AppleFMJevBackend(
                provider: StubAIProvider(responseText: persistentJSON),
                isAvailable: { true }
            ),
            falconJevBackend: FalconJevBackend(
                provider: StubAIProvider(responseText: persistentJSON),
                isAvailable: { true }
            ),
            mlxTinyBackend: MLXTinyJevBackend(
                isFlightEnabled: { true },
                evaluator: { text in
                    JevVerdict(
                        track: .persistentInstinct(isTemporary: false),
                        normalizedIntent: text,
                        confidence: 0.89,
                        rationale: "mlx_tiny"
                    )
                }
            ),
            shadowSampler: AlwaysShadowSampler(),
            banditRepo: repo
        )

        let verdict = try await coordinator.judge("以后都不要安排深蹲")
        #expect(verdict.track == .persistentInstinct(isTemporary: false))
        await coordinator.awaitPendingShadows()

        let snapshot = await coordinator.dashboardSnapshot()
        let mlxSummary = try #require(snapshot.contenders.first { $0.backendID == "mlx_tiny" })
        #expect(mlxSummary.successCount == 1)
        #expect(mlxSummary.errorCount == 0)
        #expect(mlxSummary.agreementRate == 1.0)

        let coremlSummary = try #require(snapshot.contenders.first { $0.backendID == "coreml" })
        #expect(coremlSummary.successCount == 1)
        #expect(coremlSummary.agreementRate == 1.0)
    }

    @Test("NeverShadowSampler skips shadow racing while returning primary verdict")
    func neverShadowSamplerSkipsShadows() async throws {
        let coordinator = JevArenaCoordinator(
            shadowSampler: NeverShadowSampler()
        )
        let verdict = try await coordinator.judge("把单位改成磅")
        #expect(verdict.track == .deterministicSettingMutation(settingKey: "unit"))
        await coordinator.awaitPendingShadows()

        let records = await coordinator.recentRecords()
        #expect(records.isEmpty)
    }
}
