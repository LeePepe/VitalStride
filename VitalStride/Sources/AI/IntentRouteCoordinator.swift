import AIService
import Foundation
import MicroRSIKit

// MARK: - 3-Track Intent Routing Outcome

enum IntentRouteOutcome: Sendable, Equatable {
    /// Track 1: Session-scoped workout swap/adjustment (`.ephemeralSession`).
    /// Offers a lightweight `[设为以后都不排]` promotion payload.
    case ephemeralSession(
        intent: String,
        conflictKey: String,
        canPromoteToPersistent: Bool
    )
    /// Track 2: Direct deterministic app setting mutation applied immediately.
    case settingMutated(
        settingKey: String,
        appliedValue: String
    )
    /// Track 3: Long-tail injury/equipment preference written to `.userExplicit`
    /// (sharing the same ledger pool as `.implicitObserved`).
    case persistentInstinctRecorded(
        recordID: String,
        conflictKey: String,
        statement: String,
        expiresAt: Date?
    )
}

/// Injectable target settings store for Track 2 direct app-setting mutations.
protocol IntentSettingsMutating: Sendable {
    func applySettingMutation(settingKey: String, utterance: String) -> String
}

/// Production settings mutator backed by `UserDefaults`.
struct UserDefaultsIntentSettingsMutator: IntentSettingsMutating, Sendable {
    private let suiteName: String?

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    // Lexical setting-value matcher tokens (not rendered UI text).
    // swiftlint:disable no_hardcoded_chinese
    func applySettingMutation(settingKey: String, utterance: String) -> String {
        let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        let folded = utterance.lowercased()

        switch settingKey {
        case "unit":
            if folded.contains("lb") || folded.contains("磅") || folded.contains("pound") {
                defaults.set("lb", forKey: "weightUnit")
                return "weightUnit=lb"
            }
            if folded.contains("kg") || folded.contains("公斤") || folded.contains("千克") {
                defaults.set("kg", forKey: "weightUnit")
                return "weightUnit=kg"
            }
            if folded.contains("mi") || folded.contains("英里") {
                defaults.set("mi", forKey: "distanceUnit")
                return "distanceUnit=mi"
            }
            if folded.contains("km") || folded.contains("公里") {
                defaults.set("km", forKey: "distanceUnit")
                return "distanceUnit=km"
            }
            defaults.set("kg", forKey: "weightUnit")
            return "weightUnit=kg"

        case "theme":
            let value = (folded.contains("dark") || folded.contains("深色") || folded.contains("暗")) ? "dark" : "light"
            defaults.set(value, forKey: "preferredColorScheme")
            return "preferredColorScheme=\(value)"

        case "language":
            let value = (folded.contains("en") || folded.contains("英")) ? "en" : "zh-Hans"
            defaults.set(value, forKey: "preferredLanguage")
            return "preferredLanguage=\(value)"

        case "notifications":
            let enabled = !(folded.contains("关闭") || folded.contains("关掉") || folded.contains("disable") || folded.contains("off"))
            defaults.set(enabled, forKey: "restNotificationsEnabled")
            return "restNotificationsEnabled=\(enabled)"

        default:
            defaults.set(utterance, forKey: "intent.setting.\(settingKey)")
            return "\(settingKey)=updated"
        }
    }
    // swiftlint:enable no_hardcoded_chinese
}

/// Unified natural-language voice/text 3-track router using `IntentTruthTable`
/// and `JevArenaCoordinator`.
actor IntentRouteCoordinator {
    private let arena: JevArenaCoordinator
    private let instinctStore: InstinctLedgerStore
    private let settingsMutator: any IntentSettingsMutating

    init(
        arena: JevArenaCoordinator = JevArenaCoordinator(),
        instinctStore: InstinctLedgerStore,
        settingsMutator: any IntentSettingsMutating = UserDefaultsIntentSettingsMutator()
    ) {
        self.arena = arena
        self.instinctStore = instinctStore
        self.settingsMutator = settingsMutator
    }

    /// Evaluates natural-language input through `JevArenaCoordinator` + `IntentTruthTable`
    /// and dispatches into the corresponding track.
    func route(
        _ utterance: String,
        now: Date = Date()
    ) async throws -> IntentRouteOutcome {
        let verdict = try await arena.judge(utterance)
        let resolvedTrack = Self.normalizeTrack(verdict: verdict)
        let statement = InstinctReducer.truncatedStatement(verdict.normalizedIntent)
        let conflictKey = Self.derivedConflictKey(from: verdict)

        switch resolvedTrack {
        case let .ephemeralSessionAction(canPromoteToPersistent):
            return .ephemeralSession(
                intent: statement,
                conflictKey: conflictKey,
                canPromoteToPersistent: canPromoteToPersistent
            )

        case let .deterministicSettingMutation(settingKey):
            let applied = settingsMutator.applySettingMutation(
                settingKey: settingKey,
                utterance: utterance
            )
            return .settingMutated(settingKey: settingKey, appliedValue: applied)

        case let .persistentInstinct(isTemporary):
            let expiresAt: Date?
            if isTemporary, let days = verdict.suggestedDurationDays, days > 0 {
                expiresAt = now.addingTimeInterval(Double(days) * 86_400)
            } else {
                expiresAt = nil
            }
            let id = "explicit.\(conflictKey)"
            _ = await instinctStore.recordExplicit(
                id: id,
                conflictKey: conflictKey,
                statement: statement,
                now: now,
                expiresAt: expiresAt
            )
            return .persistentInstinctRecorded(
                recordID: id,
                conflictKey: conflictKey,
                statement: statement,
                expiresAt: expiresAt
            )
        }
    }

    /// Promotes a Track-1 `.ephemeralSession` action when the user taps
    /// `[设为以后都不排]` into a `.userExplicit` persistent instinct.
    func promoteEphemeralToPersistent(
        intent: String,
        conflictKey: String,
        now: Date = Date()
    ) async -> IntentRouteOutcome {
        let id = "explicit.\(conflictKey)"
        let statement = InstinctReducer.truncatedStatement(intent)
        _ = await instinctStore.recordExplicit(
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            now: now,
            expiresAt: nil
        )
        return .persistentInstinctRecorded(
            recordID: id,
            conflictKey: conflictKey,
            statement: statement,
            expiresAt: nil
        )
    }

    private static func normalizeTrack(verdict: JevVerdict) -> IntentTrack {
        switch verdict.track {
        case let .ephemeralSessionAction(canPromote):
            return IntentTruthTable.track(
                for: IntentSignal(scope: .session, canPromoteToPersistent: canPromote)
            )
        case let .deterministicSettingMutation(settingKey):
            return IntentTruthTable.track(
                for: IntentSignal(scope: .session, isSettingMutation: true, settingKey: settingKey)
            )
        case let .persistentInstinct(isTemporary):
            return IntentTruthTable.track(
                for: IntentSignal(scope: isTemporary ? .boundedTemporary : .persistent)
            )
        }
    }

    private static func derivedConflictKey(from verdict: JevVerdict) -> String {
        if let key = verdict.conflictKey, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let slug = verdict.normalizedIntent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        return slug.isEmpty ? "preference" : String(slug.prefix(32))
    }
}
