import Foundation

public enum IntentTrack: Sendable, Codable, Equatable, Hashable {
    case ephemeralSessionAction(canPromoteToPersistent: Bool)
    case deterministicSettingMutation(settingKey: String)
    case persistentInstinct(isTemporary: Bool)
}

public struct JevVerdict: Sendable, Codable, Equatable, Hashable {
    public var track: IntentTrack
    public var normalizedIntent: String
    public var conflictKey: String?
    public var confidence: Double
    public var suggestedDurationDays: Int?
    public var rationale: String

    public init(
        track: IntentTrack,
        normalizedIntent: String,
        conflictKey: String? = nil,
        confidence: Double,
        suggestedDurationDays: Int? = nil,
        rationale: String
    ) {
        self.track = track
        self.normalizedIntent = normalizedIntent
        self.conflictKey = conflictKey
        if confidence.isFinite {
            self.confidence = min(max(confidence, 0), 1)
        } else {
            self.confidence = 0
        }
        self.suggestedDurationDays = suggestedDurationDays
        self.rationale = rationale
    }
}

public enum IntentPersistenceScope: String, Sendable, Codable, Equatable, Hashable {
    case session
    case persistent
    case boundedTemporary
}

public struct IntentSignal: Sendable, Equatable {
    public var scope: IntentPersistenceScope
    public var isSettingMutation: Bool
    public var settingKey: String?
    public var canPromoteToPersistent: Bool

    public init(
        scope: IntentPersistenceScope,
        isSettingMutation: Bool = false,
        settingKey: String? = nil,
        canPromoteToPersistent: Bool = true
    ) {
        self.scope = scope
        self.isSettingMutation = isSettingMutation
        self.settingKey = settingKey
        self.canPromoteToPersistent = canPromoteToPersistent
    }
}

public enum IntentTruthTable {
    public static func track(for signal: IntentSignal) -> IntentTrack {
        if signal.isSettingMutation {
            return .deterministicSettingMutation(settingKey: signal.settingKey ?? "setting")
        }
        switch signal.scope {
        case .session:
            return .ephemeralSessionAction(canPromoteToPersistent: signal.canPromoteToPersistent)
        case .persistent:
            return .persistentInstinct(isTemporary: false)
        case .boundedTemporary:
            return .persistentInstinct(isTemporary: true)
        }
    }
}

public protocol JevBackend: Sendable {
    var id: String { get }
    func judge(_ text: String) async throws -> JevVerdict
}

public struct LexicalRuleJevBackend: JevBackend {
    // swiftlint:disable no_hardcoded_chinese
    public let id = "rule"

    public init() {}

    public func judge(_ text: String) async throws -> JevVerdict {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = normalized.lowercased()

        if let settingKey = detectedSettingKey(in: folded) {
            return JevVerdict(
                track: .deterministicSettingMutation(settingKey: settingKey),
                normalizedIntent: normalized,
                conflictKey: settingKey,
                confidence: 0.99,
                rationale: "deterministic setting mutation"
            )
        }

        if let duration = detectedTemporaryDuration(in: folded) {
            return JevVerdict(
                track: .persistentInstinct(isTemporary: true),
                normalizedIntent: normalized,
                confidence: 0.96,
                suggestedDurationDays: duration,
                rationale: "bounded temporary prohibition or preference"
            )
        }

        if containsAny(["以后都", "永远不要", "永久禁用", "always avoid", "never recommend", "permanently"], in: folded) {
            return JevVerdict(
                track: .persistentInstinct(isTemporary: false),
                normalizedIntent: normalized,
                confidence: 0.98,
                rationale: "explicit long-term preference"
            )
        }

        return JevVerdict(
            track: .ephemeralSessionAction(canPromoteToPersistent: true),
            normalizedIntent: normalized,
            confidence: 0.9,
            rationale: containsAny(["今天", "现在", "这次", "today", "right now"], in: folded)
                ? "explicit session horizon"
                : "ambiguous or session-local negation"
        )
    }

    private func detectedSettingKey(in text: String) -> String? {
        let settings: [(phrases: [String], key: String)] = [
            (["单位", "unit", "units"], "unit"),
            (["主题", "theme", "dark mode", "light mode"], "theme"),
            (["语言", "language"], "language"),
            (["通知", "notification", "notifications"], "notifications")
        ]
        return settings.first(where: { containsAny($0.phrases, in: text) })?.key
    }

    private func detectedTemporaryDuration(in text: String) -> Int? {
        if text.contains("两周") || text.contains("next 2 weeks") || text.contains("next two weeks") {
            return 14
        }
        if text.contains("本月") || text.contains("this month") {
            return 30
        }
        return nil
    }

    private func containsAny(_ phrases: [String], in text: String) -> Bool {
        phrases.contains { text.contains($0) }
    }
    // swiftlint:enable no_hardcoded_chinese
}
