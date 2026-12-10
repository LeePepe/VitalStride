import Foundation
import Testing
@testable import MicroRSIKit

@Suite("MicroRSIKit behavior contracts")
struct MicroRSIKitTests {
    private static let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Instinct ledger boundary buckets", arguments: BoundaryBucket.allCases)
    fileprivate func instinctLedgerBoundaryBuckets(_ bucket: BoundaryBucket) {
        switch bucket {
        case .normal:
            var snapshot = InstinctSnapshot()
            snapshot = InstinctReducer.recordImplicit(
                snapshot,
                id: "hydration",
                conflictKey: "hydration",
                statement: "Drink water after riding",
                observation: .init(timestamp: Self.epoch, metricValue: 0.1, isPositive: true)
            )
            snapshot = InstinctReducer.recordImplicit(
                snapshot,
                id: "hydration",
                conflictKey: "hydration",
                statement: "Drink water after riding",
                observation: .init(timestamp: Self.epoch.addingTimeInterval(1), metricValue: 0.2, isPositive: true)
            )
            snapshot = InstinctReducer.recordImplicit(
                snapshot,
                id: "hydration",
                conflictKey: "hydration",
                statement: "Drink water after riding",
                observation: .init(timestamp: Self.epoch.addingTimeInterval(2), metricValue: 0.3, isPositive: false)
            )
            snapshot = InstinctReducer.recordImplicit(
                snapshot,
                id: "hydration",
                conflictKey: "hydration",
                statement: "Drink water after riding",
                observation: .init(timestamp: Self.epoch.addingTimeInterval(3), metricValue: 0.4, isPositive: true)
            )
            #expect(InstinctReducer.activeInstincts(in: snapshot, now: Self.epoch).first?.id == "hydration")

        case .empty:
            let snapshot = InstinctReducer.recordImplicit(
                InstinctSnapshot(),
                id: "missing",
                conflictKey: "sensor",
                statement: "Prefer measured recovery",
                observation: .init(timestamp: Self.epoch, metricValue: nil, isPositive: true)
            )
            #expect(snapshot == InstinctSnapshot())

        case .extreme:
            let explicit = InstinctReducer.recordExplicit(
                InstinctSnapshot(),
                id: "long",
                conflictKey: "long-copy",
                statement: String(repeating: "x", count: 200),
                now: Self.epoch
            )
            #expect(explicit.records.first?.statement.count == 50)

        case .invalid:
            let snapshot = InstinctReducer.recordImplicit(
                InstinctSnapshot(),
                id: "nan",
                conflictKey: "sensor",
                statement: "Keep a finite baseline",
                observation: .init(timestamp: Self.epoch, metricValue: .nan, isPositive: true)
            )
            #expect(snapshot.records.isEmpty)

        case .regression:
            var snapshot = InstinctReducer.recordExplicit(
                InstinctSnapshot(),
                id: "zombie",
                conflictKey: "jump-preference",
                statement: "Avoid burpees",
                now: Self.epoch
            )
            snapshot = InstinctReducer.forget(snapshot, id: "zombie", now: Self.epoch.addingTimeInterval(10))
            let replayed = InstinctReducer.recordImplicit(
                snapshot,
                id: "zombie-copy",
                conflictKey: "jump-preference",
                statement: "Avoid burpees",
                observation: .init(timestamp: Self.epoch.addingTimeInterval(5), metricValue: 1, isPositive: true)
            )
            #expect(replayed.records.count == 1 && replayed.records.first?.status == .archived)
        }
    }

    @Test("Explicit instincts dominate the same conflict key")
    func explicitConflictDominanceAndExpiration() {
        var snapshot = InstinctSnapshot()
        snapshot = InstinctReducer.recordImplicit(
            snapshot,
            id: "implicit",
            conflictKey: "exercise",
            statement: "Learn exercise preference",
            observation: .init(timestamp: Self.epoch, metricValue: 1, isPositive: true)
        )
        snapshot = InstinctReducer.recordImplicit(
            snapshot,
            id: "implicit",
            conflictKey: "exercise",
            statement: "Learn exercise preference",
            observation: .init(timestamp: Self.epoch.addingTimeInterval(1), metricValue: 1, isPositive: true)
        )
        snapshot = InstinctReducer.recordImplicit(
            snapshot,
            id: "implicit",
            conflictKey: "exercise",
            statement: "Learn exercise preference",
            observation: .init(timestamp: Self.epoch.addingTimeInterval(2), metricValue: 1, isPositive: true)
        )
        snapshot = InstinctReducer.recordExplicit(
            snapshot,
            id: "explicit",
            conflictKey: "exercise",
            statement: "Do not include burpees",
            now: Self.epoch,
            expiresAt: Self.epoch.addingTimeInterval(60)
        )
        let active = InstinctReducer.activeInstincts(in: snapshot, now: Self.epoch.addingTimeInterval(1))
        let expired = InstinctReducer.activeInstincts(in: snapshot, now: Self.epoch.addingTimeInterval(60))
        #expect(active.map(\.id) == ["explicit"] && expired.map(\.id) == ["implicit"])
    }

    @Test("The latest four valid observations require three positive hits")
    func threeOfFourWindowAndHalfLife() {
        var snapshot = InstinctSnapshot()
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "window", conflictKey: "window", statement: "Use measured effort", observation: .init(timestamp: Self.epoch, metricValue: 1, isPositive: true))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "window", conflictKey: "window", statement: "Use measured effort", observation: .init(timestamp: Self.epoch.addingTimeInterval(1), metricValue: 1, isPositive: true))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "window", conflictKey: "window", statement: "Use measured effort", observation: .init(timestamp: Self.epoch.addingTimeInterval(2), metricValue: 1, isPositive: false))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "window", conflictKey: "window", statement: "Use measured effort", observation: .init(timestamp: Self.epoch.addingTimeInterval(3), metricValue: 1, isPositive: true))
        let record = snapshot.records[0]
        let decayed = InstinctReducer.decayedConfidence(
            for: record,
            now: record.updatedAt.addingTimeInterval(45 * 86_400)
        )
        #expect(record.status == .active && record.observations.count == 4)
        #expect(abs(decayed - record.confidence * 0.5) < 0.000_001)
    }

    @Test("Post-tombstone evidence can form a fresh instinct")
    func postAnchorEvidenceCanReturn() {
        var snapshot = InstinctReducer.recordExplicit(
            InstinctSnapshot(),
            id: "fresh",
            conflictKey: "fresh",
            statement: "Old preference",
            now: Self.epoch
        )
        snapshot = InstinctReducer.forget(snapshot, id: "fresh", now: Self.epoch.addingTimeInterval(10))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "fresh", conflictKey: "fresh", statement: "New preference", observation: .init(timestamp: Self.epoch.addingTimeInterval(11), metricValue: 1, isPositive: true))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "fresh", conflictKey: "fresh", statement: "New preference", observation: .init(timestamp: Self.epoch.addingTimeInterval(12), metricValue: 1, isPositive: true))
        snapshot = InstinctReducer.recordImplicit(snapshot, id: "fresh", conflictKey: "fresh", statement: "New preference", observation: .init(timestamp: Self.epoch.addingTimeInterval(13), metricValue: 1, isPositive: true))
        #expect(snapshot.records.first?.status == .active)
        #expect(snapshot.records.first?.source == .implicitObserved)
    }

    @Test("One-session suppression does not suppress other sessions")
    func suppressOnceIsSessionScoped() {
        let explicit = InstinctReducer.recordExplicit(
            InstinctSnapshot(),
            id: "tempo",
            conflictKey: "tempo",
            statement: "Keep an easy tempo",
            now: Self.epoch
        )
        let suppressed = InstinctReducer.suppressOnce(explicit, id: "tempo", sessionID: "A")
        #expect(InstinctReducer.activeInstincts(in: suppressed, now: Self.epoch, sessionID: "A").isEmpty)
        #expect(InstinctReducer.activeInstincts(in: suppressed, now: Self.epoch, sessionID: "B").count == 1)
    }

    @Test("All history is cleared on full revocation")
    func revokeAllClearsRecordsAndAnchors() {
        let snapshot = InstinctReducer.forget(
            InstinctReducer.recordExplicit(
                InstinctSnapshot(),
                id: "one",
                conflictKey: "one",
                statement: "Remember one instruction",
                now: Self.epoch
            ),
            id: "one",
            now: Self.epoch.addingTimeInterval(1)
        )
        #expect(InstinctReducer.revokeAll(snapshot) == InstinctSnapshot())
    }

    @Test("Prompt formatting is deterministic and bounded")
    func promptFormattingBoundsOutput() {
        let explicit = InstinctReducer.recordExplicit(
            InstinctSnapshot(),
            id: "b",
            conflictKey: "b",
            statement: String(repeating: "高强度安全提示", count: 8),
            now: Self.epoch
        )
        let output = PromptInstinctFormatter.formatTopActive(explicit, now: Self.epoch, maxCharacters: 20)
        #expect(!output.isEmpty && output.count <= 20)
    }

    @Test("Attribution strips hallucinations and preserves unique order")
    func sanitizerIntersection() {
        let candidates = [makeRecord(id: "a", statement: "Use alpha"), makeRecord(id: "b", statement: "Use beta")]
        let pills = AppliedRuleSanitizer.sanitize(
            llmRuleIDs: ["missing", "b", "b", "a"],
            candidateRules: candidates
        )
        #expect(pills.map(\.id) == ["b", "a"] && pills.map(\.label) == ["Use beta", "Use alpha"])
    }

    @Test("Safety clamp hard-locks finite and non-finite values")
    func safetyClamp() {
        let over = SafetyClamp.clamp(250.0, range: 40.0...180.0)
        let nan = SafetyClamp.clampFinite(.nan, range: 40.0...180.0, fallback: 100)
        #expect(over.value == 180 && over.wasClamped)
        #expect(nan.value == 100 && nan.wasClamped)
    }

    @Test("No-op nightly reflection returns an empty result")
    func nightlyReflectionNoop() async throws {
        let outcome = try await NoopNightlyReflectionEvaluator().evaluate(
            .init(snapshot: InstinctSnapshot(), now: Self.epoch)
        )
        #expect(outcome == NightlyReflectionOutcome())
    }

    @Test("Ambiguous negation is ephemeral while persistent horizons are persistent")
    func lexicalRouting() async throws {
        let backend = LexicalRuleJevBackend()
        let session = try await backend.judge("去掉波比跳")
        let permanent = try await backend.judge("以后都不要推荐波比跳")
        let temporary = try await backend.judge("这两周不要波比跳")
        let setting = try await backend.judge("把单位换成公里")
        #expect(session.track == .ephemeralSessionAction(canPromoteToPersistent: true))
        #expect(permanent.track == .persistentInstinct(isTemporary: false))
        #expect(temporary.track == .persistentInstinct(isTemporary: true) && temporary.suggestedDurationDays == 14)
        #expect(setting.track == .deterministicSettingMutation(settingKey: "unit"))
    }

    @Test("JevArena returns primary before a blocked shadow completes")
    func arenaPrimaryAndAgreementLedger() async throws {
        let primary = StableJevBackend(id: "primary", track: .ephemeralSessionAction(canPromoteToPersistent: true))
        let shadow = BlockingJevBackend(
            id: "shadow",
            verdict: JevVerdict(
                track: .ephemeralSessionAction(canPromoteToPersistent: true),
                normalizedIntent: "skip burpees",
                confidence: 0.9,
                rationale: "shadow"
            )
        )
        let arena = JevArena(primary: primary, shadowBackends: [shadow])

        let verdict = try await arena.judge("skip burpees")
        await shadow.waitUntilStarted()
        #expect(verdict.track == primary.track)
        #expect(await arena.recentRecords().count == 1)

        await shadow.release()
        await arena.awaitPendingShadows()
        let records = await arena.recentRecords()
        let summaries = await arena.agreementSummaries()
        #expect(records.first?.shadowOutcomes.first?.verdict != nil)
        #expect(summaries.first?.backendID == "shadow")
        #expect(summaries.first?.agreementCount == 1)
        #expect(summaries.first?.agreementRate == 1)
    }

    @Test("Prompt formatting ranking and budgets", arguments: PromptFormatterCase.allCases)
    fileprivate func promptFormattingCases(_ testCase: PromptFormatterCase) {
        let output = PromptInstinctFormatter.formatTopActive(
            testCase.snapshot,
            now: testCase.now,
            limit: testCase.limit,
            maxCharacters: testCase.maxCharacters
        )
        #expect(output == testCase.expectedOutput)
    }

    @Test("Applied-rule sanitization boundaries", arguments: SanitizerCase.allCases)
    fileprivate func sanitizerCases(_ testCase: SanitizerCase) {
        let output = AppliedRuleSanitizer.sanitize(
            llmRuleIDs: testCase.llmRuleIDs,
            candidateRules: testCase.candidates
        )
        #expect(output == testCase.expectedPills)
    }

    @Test("SafetyClamp Double boundaries", arguments: SafetyClampDoubleCase.allCases)
    fileprivate func safetyClampDoubleCases(_ testCase: SafetyClampDoubleCase) {
        let output = SafetyClamp.clamp(testCase.input, range: testCase.range)
        #expect(output.value == testCase.expectedValue && output.wasClamped == testCase.wasClamped)
    }

    @Test("SafetyClamp Comparable overload boundaries", arguments: SafetyClampIntegerCase.allCases)
    fileprivate func safetyClampIntegerCases(_ testCase: SafetyClampIntegerCase) {
        let output = SafetyClamp.clamp(testCase.input, range: testCase.range)
        #expect(output.value == testCase.expectedValue && output.wasClamped == testCase.wasClamped)
    }

    @Test("IntentTruthTable persistence scopes", arguments: IntentTruthTableCase.allCases)
    fileprivate func intentTruthTableCases(_ testCase: IntentTruthTableCase) {
        #expect(IntentTruthTable.track(for: testCase.signal) == testCase.expectedTrack)
    }

    @Test("Lexical Jev routing boundaries", arguments: LexicalRoutingCase.allCases)
    fileprivate func lexicalRoutingCases(_ testCase: LexicalRoutingCase) async throws {
        let verdict = try await LexicalRuleJevBackend().judge(testCase.input)
        #expect(
            verdict.track == testCase.expectedTrack
                && verdict.suggestedDurationDays == testCase.expectedDurationDays
                && verdict.normalizedIntent == testCase.input.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    @Test("Finite Jev fallbacks never fabricate confidence or latency")
    func jevFiniteFallbacks() {
        let confidence = JevVerdict(
            track: .ephemeralSessionAction(canPromoteToPersistent: true),
            normalizedIntent: "invalid",
            confidence: .nan,
            rationale: "invalid"
        ).confidence
        let latency = JevShadowOutcome(backendID: "shadow", verdict: nil, latencyMs: .infinity).latencyMs
        #expect(confidence == 0 && latency == 0)
    }

    @Test("Ledger keeps equal-time observation order and monotonic anchors")
    func ledgerOrderingAnchorAndStatusRegression() {
        var snapshot = InstinctReducer.recordImplicit(
            InstinctSnapshot(),
            id: "tie",
            conflictKey: "tie",
            statement: "Keep stable ordering",
            observation: .init(timestamp: Self.epoch, metricValue: 1, isPositive: true)
        )
        snapshot = InstinctReducer.recordImplicit(
            snapshot,
            id: "tie",
            conflictKey: "tie",
            statement: "Keep stable ordering",
            observation: .init(timestamp: Self.epoch, metricValue: 1, isPositive: false)
        )
        snapshot = InstinctReducer.recordImplicit(
            snapshot,
            id: "tie",
            conflictKey: "tie",
            statement: "Keep stable ordering",
            observation: .init(timestamp: Self.epoch.addingTimeInterval(1), metricValue: 1, isPositive: true)
        )
        let newer = InstinctReducer.recordExplicit(
            InstinctSnapshot(),
            id: "anchor",
            conflictKey: "anchor",
            statement: "Keep a newer tombstone",
            now: Self.epoch
        )
        let firstForget = InstinctReducer.forget(newer, id: "anchor", now: Self.epoch.addingTimeInterval(10))
        let regressedForget = InstinctReducer.forget(firstForget, id: "anchor", now: Self.epoch.addingTimeInterval(5))
        let suppressed = InstinctReducer.suppressOnce(newer, id: "anchor", sessionID: "A")
        let statuses = [
            InstinctReducer.effectiveStatus(for: suppressed.records[0], now: Self.epoch, sessionID: "A"),
            InstinctReducer.effectiveStatus(
                for: suppressed.records[0],
                now: Self.epoch.addingTimeInterval(11),
                sessionID: "A"
            )
        ]
        let observations = snapshot.records.first?.observations.map(\.isPositive)
        #expect(
            observations == [true, false, true]
                && regressedForget.records.first?.resetAnchorDate == Self.epoch.addingTimeInterval(10)
                && regressedForget.resetAnchors.values.allSatisfy { $0 == Self.epoch.addingTimeInterval(10) }
                && statuses == [.suppressedOnce, .suppressedOnce]
        )
    }

    @Test("Effective status represents session suppression and expiration", arguments: EffectiveStatusCase.allCases)
    fileprivate func effectiveStatusCases(_ testCase: EffectiveStatusCase) {
        let status = InstinctReducer.effectiveStatus(
            for: testCase.record,
            now: testCase.now,
            sessionID: testCase.sessionID
        )
        #expect(status == testCase.expectedStatus)
    }

    @Test("JevArena controlled-shadow scenarios", arguments: JevArenaScenario.allCases)
    fileprivate func jevArenaScenarios(_ scenario: JevArenaScenario) async throws {
        switch scenario {
        case .referenceBackendCompletesLast:
            let normalizedIntent = "skip burpees"
            let primary = StableJevBackend(
                id: "primary",
                track: .ephemeralSessionAction(canPromoteToPersistent: true)
            )
            let falconVerdict = JevVerdict(
                track: .ephemeralSessionAction(canPromoteToPersistent: true),
                normalizedIntent: normalizedIntent,
                confidence: 0.9,
                rationale: "falcon reference"
            )
            let falcon = ControlledJevBackend(id: "falcon_jev", verdict: falconVerdict)
            let other = ControlledJevBackend(id: "other_shadow", verdict: falconVerdict)
            let arena = JevArena(
                primary: primary,
                shadowBackends: [other, falcon],
                referenceBackendID: "falcon_jev"
            )
            _ = try await arena.judge(normalizedIntent)
            await other.waitUntilStarted()
            await falcon.waitUntilStarted()
            await other.release()
            await other.waitUntilFinished()
            await falcon.release()
            await arena.awaitPendingShadows()
            let summaries = await arena.agreementSummaries()
            let otherSummary = summaries.first(where: { $0.backendID == "other_shadow" })
            #expect(
                otherSummary?.referenceBackendID == "falcon_jev"
                    && otherSummary?.agreementRate == 1
                    && otherSummary?.agreementCount == 1
            )

        case .failedReference:
            let primary = StableJevBackend(
                id: "primary",
                track: .ephemeralSessionAction(canPromoteToPersistent: true)
            )
            let arena = JevArena(
                primary: primary,
                shadowBackends: [
                    StableJevBackend(
                        id: "available_shadow",
                        track: .ephemeralSessionAction(canPromoteToPersistent: true)
                    ),
                    FailingJevBackend(id: "falcon_jev")
                ],
                referenceBackendID: "falcon_jev"
            )
            _ = try await arena.judge("skip burpees")
            await arena.awaitPendingShadows()
            let summaries = await arena.agreementSummaries()
            let records = await arena.recentRecords()
            let failed = summaries.first(where: { $0.backendID == "falcon_jev" })
            let failedOutcome = records.first?.shadowOutcomes.first(where: { $0.backendID == "falcon_jev" })
            let available = summaries.first(where: { $0.backendID == "available_shadow" })
            #expect(
                failed?.errorCount == 1
                    && failedOutcome?.errorDescription != nil
                    && available?.agreementRate == nil
            )

        case .boundedLedgerEviction:
            let arena = JevArena(
                primary: StableJevBackend(
                    id: "primary",
                    track: .ephemeralSessionAction(canPromoteToPersistent: true)
                ),
                maxLedgerEntries: 2
            )
            _ = try await arena.judge("one")
            _ = try await arena.judge("two")
            _ = try await arena.judge("three")
            let records = await arena.recentRecords()
            #expect(records.map(\.primaryVerdict.normalizedIntent) == ["two", "three"])

        case .cooperativeCancellation:
            let blocked = ControlledJevBackend(
                id: "blocked_shadow",
                verdict: JevVerdict(
                    track: .ephemeralSessionAction(canPromoteToPersistent: true),
                    normalizedIntent: "skip burpees",
                    confidence: 1,
                    rationale: "blocked"
                )
            )
            let arena = JevArena(
                primary: StableJevBackend(
                    id: "primary",
                    track: .ephemeralSessionAction(canPromoteToPersistent: true)
                ),
                shadowBackends: [blocked]
            )
            _ = try await arena.judge("skip burpees")
            await blocked.waitUntilStarted()
            await arena.cancelPendingShadows()
            let summary = await arena.agreementSummaries().first
            let wasCancelled = await blocked.observedCancellation()
            #expect(wasCancelled && summary?.errorCount == 1 && summary?.agreementRate == nil)
        }
    }

    private func makeRecord(id: String, statement: String) -> InstinctRecord {
        InstinctRecord(
            id: id,
            conflictKey: id,
            statement: statement,
            source: .userExplicit,
            status: .active,
            confidence: 1,
            createdAt: Self.epoch,
            updatedAt: Self.epoch
        )
    }
}

private enum BoundaryBucket: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case normal
    case empty
    case extreme
    case invalid
    case regression

    var testDescription: String { rawValue }
}

private struct PromptFormatterCase: CustomTestStringConvertible, Sendable {
    let name: String
    let snapshot: InstinctSnapshot
    let now: Date
    let limit: Int
    let maxCharacters: Int
    let expectedOutput: String

    var testDescription: String { name }

    static let allCases: [Self] = {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        let later = epoch.addingTimeInterval(45 * 86_400)
        let a = String(repeating: "A", count: 50)
        let b = String(repeating: "B", count: 50)
        let c = String(repeating: "C", count: 50)
        let rankedSnapshot = InstinctSnapshot(records: [
            record(id: "c", statement: c, source: .userExplicit, confidence: 0.9, updatedAt: epoch),
            record(id: "a", statement: a, source: .userExplicit, confidence: 0.9, updatedAt: epoch),
            record(id: "b", statement: b, source: .userExplicit, confidence: 0.9, updatedAt: epoch)
        ])
        return [
            Self(
                name: "explicit-before-implicit",
                snapshot: InstinctSnapshot(records: [
                    record(
                        id: "a-implicit",
                        statement: "Implicit instruction",
                        source: .implicitObserved,
                        confidence: 1,
                        updatedAt: epoch
                    ),
                    record(
                        id: "z-explicit",
                        statement: "Explicit instruction",
                        source: .userExplicit,
                        confidence: 0.1,
                        updatedAt: epoch
                    )
                ]),
                now: epoch,
                limit: 3,
                maxCharacters: 240,
                expectedOutput: "• Explicit instruction\n• Implicit instruction"
            ),
            Self(
                name: "decayed-confidence-ordering",
                snapshot: InstinctSnapshot(records: [
                    record(id: "old", statement: "Older full confidence", source: .userExplicit, confidence: 1, updatedAt: epoch),
                    record(id: "fresh", statement: "Fresh lower confidence", source: .userExplicit, confidence: 0.75, updatedAt: later)
                ]),
                now: later,
                limit: 3,
                maxCharacters: 240,
                expectedOutput: "• Fresh lower confidence\n• Older full confidence"
            ),
            Self(
                name: "max-characters-240",
                snapshot: rankedSnapshot,
                now: epoch,
                limit: 3,
                maxCharacters: 240,
                expectedOutput: "• \(a)\n• \(b)\n• \(c)"
            ),
            Self(
                name: "max-characters-150",
                snapshot: rankedSnapshot,
                now: epoch,
                limit: 3,
                maxCharacters: 150,
                expectedOutput: "• \(a)\n• \(b)\n• \(c.prefix(42))"
            ),
            Self(
                name: "zero-limit",
                snapshot: rankedSnapshot,
                now: epoch,
                limit: 0,
                maxCharacters: 240,
                expectedOutput: ""
            ),
            Self(
                name: "zero-character-budget",
                snapshot: rankedSnapshot,
                now: epoch,
                limit: 3,
                maxCharacters: 0,
                expectedOutput: ""
            )
        ]
    }()

    private static func record(
        id: String,
        statement: String,
        source: InstinctSource,
        confidence: Double,
        updatedAt: Date
    ) -> InstinctRecord {
        InstinctRecord(
            id: id,
            conflictKey: id,
            statement: statement,
            source: source,
            status: .active,
            confidence: confidence,
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }
}

private struct SanitizerCase: CustomTestStringConvertible, Sendable {
    let name: String
    let llmRuleIDs: [String]
    let candidates: [InstinctRecord]
    let expectedPills: [AttributionPill]

    var testDescription: String { name }

    static let allCases: [Self] = {
        let explicitA = record(id: "a", statement: "Alpha", source: .userExplicit)
        let implicitB = record(id: "b", statement: "Beta", source: .implicitObserved)
        return [
            Self(name: "empty", llmRuleIDs: [], candidates: [], expectedPills: []),
            Self(name: "all-hallucinated", llmRuleIDs: ["missing"], candidates: [explicitA], expectedPills: []),
            Self(
                name: "duplicates",
                llmRuleIDs: ["a", "a", "a"],
                candidates: [explicitA],
                expectedPills: [AttributionPill(id: "a", label: "Alpha", source: .userExplicit)]
            ),
            Self(
                name: "preserves-llm-order",
                llmRuleIDs: ["b", "a"],
                candidates: [explicitA, implicitB],
                expectedPills: [
                    AttributionPill(id: "b", label: "Beta", source: .implicitObserved),
                    AttributionPill(id: "a", label: "Alpha", source: .userExplicit)
                ]
            ),
            Self(
                name: "mixed-explicit-implicit-with-gap",
                llmRuleIDs: ["missing", "b", "a", "b"],
                candidates: [explicitA, implicitB],
                expectedPills: [
                    AttributionPill(id: "b", label: "Beta", source: .implicitObserved),
                    AttributionPill(id: "a", label: "Alpha", source: .userExplicit)
                ]
            )
        ]
    }()

    private static func record(id: String, statement: String, source: InstinctSource) -> InstinctRecord {
        InstinctRecord(
            id: id,
            conflictKey: id,
            statement: statement,
            source: source,
            status: .active,
            confidence: 1,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }
}

private struct SafetyClampDoubleCase: CustomTestStringConvertible, Sendable {
    let name: String
    let input: Double
    let range: ClosedRange<Double>
    let expectedValue: Double
    let wasClamped: Bool

    var testDescription: String { name }

    static let allCases = [
        Self(name: "in-range", input: 100, range: 40...180, expectedValue: 100, wasClamped: false),
        Self(name: "below-lower", input: 20, range: 40...180, expectedValue: 40, wasClamped: true),
        Self(name: "above-upper", input: 220, range: 40...180, expectedValue: 180, wasClamped: true),
        Self(name: "positive-infinity", input: .infinity, range: 40...180, expectedValue: 180, wasClamped: true),
        Self(name: "negative-infinity", input: -.infinity, range: 40...180, expectedValue: 40, wasClamped: true),
        Self(name: "nan-conservative-floor", input: .nan, range: 40...180, expectedValue: 40, wasClamped: true)
    ]
}

private struct SafetyClampIntegerCase: CustomTestStringConvertible, Sendable {
    let name: String
    let input: Int
    let range: ClosedRange<Int>
    let expectedValue: Int
    let wasClamped: Bool

    var testDescription: String { name }

    static let allCases = [
        Self(name: "integer-in-range", input: 4, range: 1...5, expectedValue: 4, wasClamped: false),
        Self(name: "integer-below", input: 0, range: 1...5, expectedValue: 1, wasClamped: true),
        Self(name: "integer-above", input: 6, range: 1...5, expectedValue: 5, wasClamped: true)
    ]
}

private struct IntentTruthTableCase: CustomTestStringConvertible, Sendable {
    let name: String
    let signal: IntentSignal
    let expectedTrack: IntentTrack

    var testDescription: String { name }

    static let allCases = [
        Self(
            name: "session-action",
            signal: .init(scope: .session),
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true)
        ),
        Self(
            name: "session-action-non-promotable",
            signal: .init(scope: .session, canPromoteToPersistent: false),
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: false)
        ),
        Self(
            name: "persistent",
            signal: .init(scope: .persistent),
            expectedTrack: .persistentInstinct(isTemporary: false)
        ),
        Self(
            name: "bounded-temporary",
            signal: .init(scope: .boundedTemporary),
            expectedTrack: .persistentInstinct(isTemporary: true)
        ),
        Self(
            name: "setting-mutation",
            signal: .init(scope: .session, isSettingMutation: true, settingKey: "theme"),
            expectedTrack: .deterministicSettingMutation(settingKey: "theme")
        )
    ]
}

private struct LexicalRoutingCase: CustomTestStringConvertible, Sendable {
    let name: String
    let input: String
    let expectedTrack: IntentTrack
    let expectedDurationDays: Int?

    var testDescription: String { name }

    static let allCases = [
        Self(
            name: "zh-ambiguous-negation",
            input: "去掉波比跳",
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true),
            expectedDurationDays: nil
        ),
        Self(
            name: "zh-explicit-session",
            input: "今天别做深蹲",
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true),
            expectedDurationDays: nil
        ),
        Self(
            name: "zh-permanent",
            input: "以后都不要推荐波比跳",
            expectedTrack: .persistentInstinct(isTemporary: false),
            expectedDurationDays: nil
        ),
        Self(
            name: "zh-two-weeks",
            input: "这两周不要波比跳",
            expectedTrack: .persistentInstinct(isTemporary: true),
            expectedDurationDays: 14
        ),
        Self(
            name: "zh-this-month",
            input: "本月不要推荐深蹲",
            expectedTrack: .persistentInstinct(isTemporary: true),
            expectedDurationDays: 30
        ),
        Self(
            name: "zh-setting",
            input: "把单位换成公里",
            expectedTrack: .deterministicSettingMutation(settingKey: "unit"),
            expectedDurationDays: nil
        ),
        Self(
            name: "en-explicit-session",
            input: "today skip squats",
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true),
            expectedDurationDays: nil
        ),
        Self(
            name: "en-permanent",
            input: "always avoid burpees",
            expectedTrack: .persistentInstinct(isTemporary: false),
            expectedDurationDays: nil
        ),
        Self(
            name: "en-two-weeks",
            input: "next two weeks avoid burpees",
            expectedTrack: .persistentInstinct(isTemporary: true),
            expectedDurationDays: 14
        ),
        Self(
            name: "en-setting-theme",
            input: "use dark mode",
            expectedTrack: .deterministicSettingMutation(settingKey: "theme"),
            expectedDurationDays: nil
        ),
        Self(
            name: "empty",
            input: "",
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true),
            expectedDurationDays: nil
        ),
        Self(
            name: "whitespace",
            input: "   \n",
            expectedTrack: .ephemeralSessionAction(canPromoteToPersistent: true),
            expectedDurationDays: nil
        )
    ]
}

private struct EffectiveStatusCase: CustomTestStringConvertible, Sendable {
    let name: String
    let record: InstinctRecord
    let now: Date
    let sessionID: String?
    let expectedStatus: InstinctStatus

    var testDescription: String { name }

    static let allCases: [Self] = {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        let active = record(status: .active, at: epoch)
        return [
            Self(name: "active", record: active, now: epoch, sessionID: nil, expectedStatus: .active),
            Self(name: "candidate", record: record(status: .candidate, at: epoch), now: epoch, sessionID: nil, expectedStatus: .candidate),
            Self(
                name: "suppressed-once",
                record: record(status: .active, at: epoch, suppressedSessionIDs: ["A"]),
                now: epoch,
                sessionID: "A",
                expectedStatus: .suppressedOnce
            ),
            Self(
                name: "expired-before-suppression",
                record: record(
                    status: .active,
                    at: epoch,
                    expiresAt: epoch.addingTimeInterval(10),
                    suppressedSessionIDs: ["A"]
                ),
                now: epoch.addingTimeInterval(10),
                sessionID: "A",
                expectedStatus: .archived
            )
        ]
    }()

    private static func record(
        status: InstinctStatus,
        at date: Date,
        expiresAt: Date? = nil,
        suppressedSessionIDs: Set<String> = []
    ) -> InstinctRecord {
        InstinctRecord(
            id: "status",
            conflictKey: "status",
            statement: "Status test",
            source: .userExplicit,
            status: status,
            confidence: 1,
            createdAt: date,
            updatedAt: date,
            expiresAt: expiresAt,
            suppressedSessionIDs: suppressedSessionIDs
        )
    }
}

private enum JevArenaScenario: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case referenceBackendCompletesLast
    case failedReference
    case boundedLedgerEviction
    case cooperativeCancellation

    var testDescription: String { rawValue }
}

private struct StableJevBackend: JevBackend {
    let id: String
    let track: IntentTrack

    func judge(_ text: String) async throws -> JevVerdict {
        JevVerdict(
            track: track,
            normalizedIntent: text,
            confidence: 1,
            rationale: "primary"
        )
    }
}

private struct FailingJevBackend: JevBackend {
    struct Failure: Error {}

    let id: String

    func judge(_ text: String) async throws -> JevVerdict {
        throw Failure()
    }
}

private actor ControlledJevBackend: JevBackend {
    nonisolated let id: String
    private let verdict: JevVerdict
    private var started = false
    private var finished = false
    private var cancelled = false
    private var released = false
    private var pendingVerdict: CheckedContinuation<JevVerdict, any Error>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []

    init(id: String, verdict: JevVerdict) {
        self.id = id
        self.verdict = verdict
    }

    func judge(_ text: String) async throws -> JevVerdict {
        started = true
        resumeWaiters(&startWaiters)
        do {
            let result = try await waitForRelease()
            finished = true
            resumeWaiters(&finishWaiters)
            return result
        } catch {
            finished = true
            resumeWaiters(&finishWaiters)
            throw error
        }
    }

    private func waitForRelease() async throws -> JevVerdict {
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled {
                        cancelled = true
                        continuation.resume(throwing: CancellationError())
                    } else if released {
                        continuation.resume(returning: verdict)
                    } else {
                        pendingVerdict = continuation
                    }
                }
            },
            onCancel: {
                Task { await self.cancelPending() }
            }
        )
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func waitUntilFinished() async {
        guard !finished else { return }
        await withCheckedContinuation { finishWaiters.append($0) }
    }

    func release() {
        released = true
        pendingVerdict?.resume(returning: verdict)
        pendingVerdict = nil
    }

    func observedCancellation() -> Bool {
        cancelled
    }

    private func cancelPending() {
        cancelled = true
        pendingVerdict?.resume(throwing: CancellationError())
        pendingVerdict = nil
    }

    private func resumeWaiters(_ waiters: inout [CheckedContinuation<Void, Never>]) {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private actor BlockingJevBackend: JevBackend {
    nonisolated let id: String
    let verdict: JevVerdict
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    init(id: String, verdict: JevVerdict) {
        self.id = id
        self.verdict = verdict
    }

    func judge(_ text: String) async throws -> JevVerdict {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
        return verdict
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}
