import Foundation
import MicroRSIKit

// MARK: - Contender Identity & Errors

public enum JevContenderID: String, CaseIterable, Sendable, Codable, Hashable {
    case rule = "rule"
    case coreml = "coreml"
    case appleFM = "apple_fm"
    case falconJev = "falcon_jev"
    case mlxTiny = "mlx_tiny"
}

public enum JevBackendError: Error, Sendable, Equatable {
    case unavailable(String)
    case disabledByFlightFlag(String)
    case malformedVerdict(String)
}

// MARK: - Provider-Backed Verdict Wire Format

private struct WireJevVerdict: Decodable {
    let track: String
    let normalizedIntent: String?
    let conflictKey: String?
    let confidence: Double?
    let suggestedDurationDays: Int?
    let settingKey: String?
    let canPromoteToPersistent: Bool?
    let isTemporary: Bool?
    let rationale: String?

    func toJevVerdict(fallbackText: String) -> JevVerdict? {
        let intent = (normalizedIntent ?? fallbackText).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTrack: IntentTrack
        switch track.lowercased() {
        case "ephemeral", "ephemeralsessionaction", "session":
            resolvedTrack = .ephemeralSessionAction(canPromoteToPersistent: canPromoteToPersistent ?? true)
        case "setting", "deterministicsettingmutation":
            resolvedTrack = .deterministicSettingMutation(settingKey: settingKey ?? conflictKey ?? "setting")
        case "persistent", "persistentinstinct", "temporary", "boundedtemporary":
            let temporary = isTemporary ?? (track.lowercased().contains("temp") || suggestedDurationDays != nil)
            resolvedTrack = .persistentInstinct(isTemporary: temporary)
        default:
            return nil
        }

        return JevVerdict(
            track: resolvedTrack,
            normalizedIntent: intent,
            conflictKey: conflictKey,
            confidence: confidence ?? 0.85,
            suggestedDurationDays: suggestedDurationDays,
            rationale: rationale ?? "provider-classified"
        )
    }
}

enum JevVerdictParser {
    static func classificationMessages(for text: String) -> [ChatMessage] {
        let system = ChatMessage(
            role: "system",
            content: """
            Classify the user's training/app utterance into a 3-track intent JSON object only (no markdown):
            {"track":"ephemeral|setting|persistent","normalizedIntent":"...","conflictKey":null,"settingKey":null,"canPromoteToPersistent":true,"isTemporary":false,"suggestedDurationDays":null,"confidence":0.9,"rationale":"..."}
            Rules:
            - App settings (unit, theme, language, notifications) -> track="setting" with settingKey.
            - Explicit permanent/long-term injury or equipment rules -> track="persistent", isTemporary=false.
            - Bounded temporary rules (e.g. next 2 weeks / this month) -> track="persistent", isTemporary=true, suggestedDurationDays=14|30.
            - Today/now/session-local or ambiguous negation -> track="ephemeral", canPromoteToPersistent=true.
            """
        )
        let user = ChatMessage(role: "user", content: text)
        return [system, user]
    }

    static func parse(_ raw: String, fallbackText: String) throws -> JevVerdict {
        let cleaned = stripCodeFence(raw)
        guard let data = cleaned.data(using: .utf8),
              let wire = try? JSONDecoder().decode(WireJevVerdict.self, from: data),
              let verdict = wire.toJevVerdict(fallbackText: fallbackText) else {
            throw JevBackendError.malformedVerdict("invalid_jev_verdict_json")
        }
        return verdict
    }

    private static func stripCodeFence(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else { return text }
        if let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        } else {
            text = String(text.dropFirst(3))
        }
        if text.hasSuffix("```") {
            text = String(text.dropLast(3))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 5 Peer JevBackend Implementations

/// Slot 2 (`coreml`): local CoreML intent classifier slot with deterministic availability fallback.
public struct CoreMLIntentJevBackend: JevBackend, Sendable {
    public let id = JevContenderID.coreml.rawValue
    private let isAvailable: @Sendable () -> Bool
    private let classifier: (@Sendable (String) async throws -> JevVerdict)?

    public init(
        isAvailable: @escaping @Sendable () -> Bool = { true },
        classifier: (@Sendable (String) async throws -> JevVerdict)? = nil
    ) {
        self.isAvailable = isAvailable
        self.classifier = classifier
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        guard isAvailable() else {
            throw JevBackendError.unavailable(id)
        }
        if let classifier {
            return try await classifier(text)
        }
        return Self.deterministicFallbackVerdict(for: text)
    }

    // Lexical NLU matcher tokens (not UI strings rendered to the user).
    // swiftlint:disable no_hardcoded_chinese
    private static func deterministicFallbackVerdict(for text: String) -> JevVerdict {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = normalized.lowercased()

        let settingSignals: [(tokens: [String], key: String)] = [
            (["kg", "lb", "磅", "公斤", "单位", "unit"], "unit"),
            (["主题", "深色", "浅色", "theme", "dark mode", "light mode"], "theme"),
            (["语言", "language"], "language"),
            (["通知", "提醒", "notification"], "notifications"),
        ]
        if let setting = settingSignals.first(where: { pair in pair.tokens.contains { folded.contains($0) } }) {
            return JevVerdict(
                track: IntentTruthTable.track(for: IntentSignal(scope: .session, isSettingMutation: true, settingKey: setting.key)),
                normalizedIntent: normalized,
                conflictKey: setting.key,
                confidence: 0.94,
                rationale: "coreml_deterministic_fallback_setting"
            )
        }

        if folded.contains("两周") || folded.contains("next 2 weeks") || folded.contains("next two weeks") {
            return JevVerdict(
                track: IntentTruthTable.track(for: IntentSignal(scope: .boundedTemporary)),
                normalizedIntent: normalized,
                confidence: 0.91,
                suggestedDurationDays: 14,
                rationale: "coreml_deterministic_fallback_temporary"
            )
        }

        if folded.contains("本月") || folded.contains("this month") {
            return JevVerdict(
                track: IntentTruthTable.track(for: IntentSignal(scope: .boundedTemporary)),
                normalizedIntent: normalized,
                confidence: 0.90,
                suggestedDurationDays: 30,
                rationale: "coreml_deterministic_fallback_temporary"
            )
        }

        let persistentTokens = ["以后都", "永远不要", "永久", "膝伤", "肩伤", "腰伤", "无杠铃", "always avoid", "never recommend", "permanently", "injury"]
        if persistentTokens.contains(where: { folded.contains($0) }) {
            return JevVerdict(
                track: IntentTruthTable.track(for: IntentSignal(scope: .persistent)),
                normalizedIntent: normalized,
                confidence: 0.93,
                rationale: "coreml_deterministic_fallback_persistent"
            )
        }

        return JevVerdict(
            track: IntentTruthTable.track(for: IntentSignal(scope: .session, canPromoteToPersistent: true)),
            normalizedIntent: normalized,
            confidence: 0.87,
            rationale: "coreml_deterministic_fallback_session"
        )
    }
    // swiftlint:enable no_hardcoded_chinese
}

/// Slot 3 (`apple_fm`): Apple Intelligence FoundationModels-backed JevBackend.
public struct AppleFMJevBackend: JevBackend, Sendable {
    public let id = JevContenderID.appleFM.rawValue
    private let provider: any AIProvider
    private let isAvailable: @Sendable () -> Bool

    public init(
        provider: any AIProvider = AppleIntelligenceProvider(),
        isAvailable: @escaping @Sendable () -> Bool = { AppleIntelligenceProvider.isAvailable }
    ) {
        self.provider = provider
        self.isAvailable = isAvailable
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        guard isAvailable() else {
            throw JevBackendError.unavailable(id)
        }
        let response = try await provider.chat(
            messages: JevVerdictParser.classificationMessages(for: text),
            model: "apple-intelligence"
        )
        return try JevVerdictParser.parse(response.content, fallbackText: text)
    }
}

/// Slot 4 (`falcon_jev`): JevGatewayProvider-backed JevBackend.
public struct FalconJevBackend: JevBackend, Sendable {
    public let id = JevContenderID.falconJev.rawValue
    private let provider: any AIProvider
    private let model: String?
    private let isAvailable: @Sendable () -> Bool

    public init(
        provider: any AIProvider,
        model: String? = "falcon-jev",
        isAvailable: @escaping @Sendable () -> Bool = { true }
    ) {
        self.provider = provider
        self.model = model
        self.isAvailable = isAvailable
    }

    public init(
        baseURL: URL,
        model: String = "falcon-jev",
        token: String? = nil,
        allowsUnauthenticated: Bool = false,
        keychainService: String? = nil,
        keychain: KeychainHelper = KeychainHelper(),
        session: URLSession = .shared,
        isAvailable: @escaping @Sendable () -> Bool = { true }
    ) {
        self.provider = JevGatewayProvider(
            baseURL: baseURL,
            model: model,
            token: token,
            allowsUnauthenticated: allowsUnauthenticated,
            keychainService: keychainService,
            keychain: keychain,
            session: session
        )
        self.model = model
        self.isAvailable = isAvailable
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        guard isAvailable() else {
            throw JevBackendError.unavailable(id)
        }
        let response = try await provider.chat(
            messages: JevVerdictParser.classificationMessages(for: text),
            model: model
        )
        return try JevVerdictParser.parse(response.content, fallbackText: text)
    }
}

/// Slot 5 (`mlx_tiny`): Experimental on-device MLX contender gated by FlightKit descriptor.
public struct MLXTinyJevBackend: JevBackend, Sendable {
    public let id = JevContenderID.mlxTiny.rawValue
    private let isFlightEnabled: @Sendable () -> Bool
    private let evaluator: (@Sendable (String) async throws -> JevVerdict)?

    public init(
        isFlightEnabled: @escaping @Sendable () -> Bool = { false },
        evaluator: (@Sendable (String) async throws -> JevVerdict)? = nil
    ) {
        self.isFlightEnabled = isFlightEnabled
        self.evaluator = evaluator
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        guard isFlightEnabled() else {
            throw JevBackendError.disabledByFlightFlag(id)
        }
        if let evaluator {
            return try await evaluator(text)
        }
        throw JevBackendError.unavailable(id)
    }
}

// MARK: - Arena Dashboard Telemetry (Privacy-Safe Metadata Only)

public struct JevArenaContenderSummary: Sendable, Codable, Equatable, Identifiable {
    public var id: String { backendID }
    public let backendID: String
    public let totalRuns: Int
    public let successCount: Int
    public let errorCount: Int
    public let agreementCount: Int
    public let agreementRate: Double?
    public let averageLatencyMs: Double?
    public let referenceBackendID: String
    public let isPrimary: Bool

    public init(
        backendID: String,
        totalRuns: Int,
        successCount: Int,
        errorCount: Int,
        agreementCount: Int,
        agreementRate: Double?,
        averageLatencyMs: Double?,
        referenceBackendID: String,
        isPrimary: Bool
    ) {
        self.backendID = backendID
        self.totalRuns = totalRuns
        self.successCount = successCount
        self.errorCount = errorCount
        self.agreementCount = agreementCount
        self.agreementRate = agreementRate
        self.averageLatencyMs = averageLatencyMs
        self.referenceBackendID = referenceBackendID
        self.isPrimary = isPrimary
    }
}

public struct JevArenaDashboardSnapshot: Sendable, Codable, Equatable {
    public let primaryBackendID: String
    public let referenceBackendID: String
    public let totalEvaluations: Int
    public let contenders: [JevArenaContenderSummary]

    public init(
        primaryBackendID: String,
        referenceBackendID: String,
        totalEvaluations: Int,
        contenders: [JevArenaContenderSummary]
    ) {
        self.primaryBackendID = primaryBackendID
        self.referenceBackendID = referenceBackendID
        self.totalEvaluations = totalEvaluations
        self.contenders = contenders
    }
}

// MARK: - 5-Way JevArena Coordinator

/// Coordinates the 5-contender flat `JevArena` (`rule`, `coreml`, `apple_fm`,
/// `falcon_jev`, `mlx_tiny`) reusing `AlwaysShadowSampler`, `JevGatewayProvider`,
/// and `AIRoutingBandit`. Primary contender always returns immediately with zero
/// wait on shadows; shadows run concurrently and record latency, errors, and
/// agreement rate into `JevShadowLedger`.
public actor JevArenaCoordinator {
    private let contendersByID: [String: any JevBackend]
    private let contenderOrder: [String]
    private let referenceBackendID: String
    private let shadowSampler: any ShadowSampler
    private let isShadowRacingEnabled: @Sendable () -> Bool
    private let bandit: AIRoutingBandit
    private let banditRepo: any BanditArmStateRepository
    private let deviceTierProvider: @Sendable () -> DeviceTier
    private let arena: JevArena
    private let primaryBackendID: String
    private var pendingBanditTasks: [UUID: Task<Void, Never>] = [:]

    public static func defaultBandit(
        explorationEpsilon: Double = 0.0,
        sampler: any DeterministicSampler = SystemDeterministicSampler()
    ) -> AIRoutingBandit {
        let priorWeights: [String: Double] = [
            JevContenderID.rule.rawValue: 1.0,
            JevContenderID.coreml.rawValue: 0.75,
            JevContenderID.appleFM.rawValue: 0.70,
            JevContenderID.falconJev.rawValue: 0.85,
            JevContenderID.mlxTiny.rawValue: 0.50,
        ]
        var prior: AIRoutingBandit.StaticPrior = [:]
        for kind in AITaskKind.allCases {
            prior[kind] = [
                .appleIntelligenceCapable: priorWeights,
                .cloudOnly: priorWeights,
            ]
        }
        return AIRoutingBandit(
            explorationEpsilon: explorationEpsilon,
            staticPrior: prior,
            deterministicSampler: sampler
        )
    }

    public init(
        ruleBackend: any JevBackend = LexicalRuleJevBackend(),
        coreMLBackend: any JevBackend = CoreMLIntentJevBackend(),
        appleFMBackend: any JevBackend = AppleFMJevBackend(),
        falconJevBackend: any JevBackend = FalconJevBackend(
            baseURL: URL(string: "http://127.0.0.1:3425/v1") ?? URL(fileURLWithPath: "/"),
            model: "falcon-jev",
            allowsUnauthenticated: false,
            isAvailable: { false }
        ),
        mlxTinyBackend: any JevBackend = MLXTinyJevBackend(),
        primaryBackendID: String? = nil,
        referenceBackendID: String = JevContenderID.falconJev.rawValue,
        shadowSampler: any ShadowSampler = AlwaysShadowSampler(),
        isShadowRacingEnabled: @escaping @Sendable () -> Bool = { true },
        bandit: AIRoutingBandit = JevArenaCoordinator.defaultBandit(),
        banditRepo: any BanditArmStateRepository = NoOpBanditArmStateRepository(),
        deviceTier: @escaping @Sendable () -> DeviceTier = { DeviceTier.detect() },
        maxLedgerEntries: Int = 256
    ) {
        let orderedBackends: [any JevBackend] = [
            ruleBackend,
            coreMLBackend,
            appleFMBackend,
            falconJevBackend,
            mlxTinyBackend,
        ]
        let map = Dictionary(uniqueKeysWithValues: orderedBackends.map { ($0.id, $0) })
        let ids = orderedBackends.map(\.id)
        let tier = deviceTier()
        let selectedPrimaryID: String
        if let explicit = primaryBackendID, map[explicit] != nil {
            selectedPrimaryID = explicit
        } else {
            let banditChoice = bandit.selectProvider(
                kind: .chat,
                deviceTier: tier,
                arms: [],
                availableProviders: ids
            )
            selectedPrimaryID = map[banditChoice] != nil ? banditChoice : ruleBackend.id
        }

        let primary = map[selectedPrimaryID] ?? ruleBackend
        let shadows = orderedBackends.filter { $0.id != primary.id }

        self.contendersByID = map
        self.contenderOrder = ids
        self.primaryBackendID = primary.id
        self.referenceBackendID = referenceBackendID
        self.shadowSampler = shadowSampler
        self.isShadowRacingEnabled = isShadowRacingEnabled
        self.bandit = bandit
        self.banditRepo = banditRepo
        self.deviceTierProvider = deviceTier
        self.arena = JevArena(
            primary: primary,
            shadowBackends: shadows,
            referenceBackendID: referenceBackendID,
            maxLedgerEntries: maxLedgerEntries
        )
    }

    public func currentPrimaryBackendID() -> String {
        primaryBackendID
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        let shouldRaceShadows = isShadowRacingEnabled() && shadowSampler.shouldSample(kind: .chat)
        if shouldRaceShadows {
            let verdict = try await arena.judge(text)
            recordBanditFeedback(provider: primaryBackendID, succeeded: true)
            return verdict
        }

        guard let primary = contendersByID[primaryBackendID] else {
            throw JevBackendError.unavailable(primaryBackendID)
        }
        let verdict = try await primary.judge(text)
        recordBanditFeedback(provider: primaryBackendID, succeeded: true)
        return verdict
    }

    public func awaitPendingShadows() async {
        await arena.awaitPendingShadows()
        let tasks = Array(pendingBanditTasks.values)
        for task in tasks {
            await task.value
        }
    }

    public func cancelPendingShadows() async {
        await arena.cancelPendingShadows()
        let tasks = Array(pendingBanditTasks.values)
        for task in tasks {
            task.cancel()
        }
        for task in tasks {
            await task.value
        }
    }

    public func agreementSummaries() async -> [JevBackendAgreementSummary] {
        await arena.agreementSummaries()
    }

    public func recentRecords() async -> [JevArenaRecord] {
        await arena.recentRecords()
    }

    public func dashboardSnapshot() async -> JevArenaDashboardSnapshot {
        let records = await arena.recentRecords()
        let shadowSummaries = await arena.agreementSummaries()
        let byID = Dictionary(uniqueKeysWithValues: shadowSummaries.map { ($0.backendID, $0) })

        let contenders: [JevArenaContenderSummary] = contenderOrder.map { id in
            if id == primaryBackendID {
                let total = records.count
                let agreedCount = records.compactMap { record -> Bool? in
                    guard record.referenceBackendID != record.primaryBackendID else { return true }
                    guard let refOutcome = record.shadowOutcomes.first(where: { $0.backendID == record.referenceBackendID }),
                          let refVerdict = refOutcome.verdict else {
                        return nil
                    }
                    return record.primaryVerdict.track == refVerdict.track
                        && record.primaryVerdict.normalizedIntent == refVerdict.normalizedIntent
                        && record.primaryVerdict.conflictKey == refVerdict.conflictKey
                        && record.primaryVerdict.suggestedDurationDays == refVerdict.suggestedDurationDays
                }
                let matches = agreedCount.filter { $0 }.count
                let rate: Double? = agreedCount.isEmpty ? nil : Double(matches) / Double(agreedCount.count)
                return JevArenaContenderSummary(
                    backendID: id,
                    totalRuns: total,
                    successCount: total,
                    errorCount: 0,
                    agreementCount: matches,
                    agreementRate: rate,
                    averageLatencyMs: total > 0 ? 0.1 : nil,
                    referenceBackendID: referenceBackendID,
                    isPrimary: true
                )
            }
            if let summary = byID[id] {
                return JevArenaContenderSummary(
                    backendID: summary.backendID,
                    totalRuns: summary.totalRuns,
                    successCount: summary.successCount,
                    errorCount: summary.errorCount,
                    agreementCount: summary.agreementCount,
                    agreementRate: summary.agreementRate,
                    averageLatencyMs: summary.averageLatencyMs,
                    referenceBackendID: summary.referenceBackendID,
                    isPrimary: false
                )
            }
            return JevArenaContenderSummary(
                backendID: id,
                totalRuns: 0,
                successCount: 0,
                errorCount: 0,
                agreementCount: 0,
                agreementRate: nil,
                averageLatencyMs: nil,
                referenceBackendID: referenceBackendID,
                isPrimary: false
            )
        }

        return JevArenaDashboardSnapshot(
            primaryBackendID: primaryBackendID,
            referenceBackendID: referenceBackendID,
            totalEvaluations: records.count,
            contenders: contenders
        )
    }

    private func recordBanditFeedback(provider: String, succeeded: Bool) {
        let tier = deviceTierProvider()
        let repo = banditRepo
        let reward = bandit.computeReward(schemaValid: succeeded, accepted: nil, offlineScore: nil)
        let taskID = UUID()
        let task = Task(priority: .background) { [weak self] in
            try? await repo.upsert(
                kind: .chat,
                deviceTier: tier,
                provider: provider,
                deltaCount: 1,
                deltaReward: reward
            )
            await self?.finishBanditTask(taskID)
        }
        pendingBanditTasks[taskID] = task
    }

    private func finishBanditTask(_ id: UUID) {
        pendingBanditTasks[id] = nil
    }
}
