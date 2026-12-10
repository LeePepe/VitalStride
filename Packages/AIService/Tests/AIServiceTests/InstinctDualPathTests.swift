import Foundation
import MicroRSIKit
import Testing
@testable import AIService

@Suite("Dual-Path Instinct Injection & AppliedRuleSanitizer Tests (AT-010)")
struct InstinctDualPathTests {

    private func makeSampleSnapshot(now: Date) -> InstinctSnapshot {
        var snapshot = InstinctSnapshot()
        snapshot = InstinctReducer.recordExplicit(
            snapshot,
            id: "rule-shoulder",
            conflictKey: "injury.shoulder",
            statement: "Avoid overhead pressing due to shoulder strain",
            now: now.addingTimeInterval(-600)
        )
        snapshot = InstinctReducer.recordExplicit(
            snapshot,
            id: "rule-dumbbell",
            conflictKey: "equip.press",
            statement: "Prefer dumbbell press over barbell bench",
            now: now.addingTimeInterval(-300)
        )
        snapshot = InstinctReducer.recordExplicit(
            snapshot,
            id: "rule-tempo",
            conflictKey: "style.tempo",
            statement: "Keep controlled 3s eccentric on squats",
            now: now.addingTimeInterval(-120)
        )
        snapshot = InstinctReducer.recordExplicit(
            snapshot,
            id: "rule-fourth",
            conflictKey: "style.rest",
            statement: "Prefer 90s rest between compound sets",
            now: now.addingTimeInterval(-900)
        )
        return snapshot
    }

    @Test("AppliedRuleSanitizer strips hallucinated rule IDs and preserves active candidate order")
    func sanitizesHallucinatedRuleIDs() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let snapshot = makeSampleSnapshot(now: now)
        let rawRecommendation = TrainingRecommendation(
            title: "Upper Body Push",
            muscleGroups: ["chest", "arms"],
            exercises: ["Dumbbell Bench Press", "Cable Fly"],
            reasoning: "Adjusted for shoulder comfort.",
            appliedRuleIDs: ["rule-hallucinated", "rule-dumbbell", "rule-shoulder", "rule-dumbbell", "rule-ghost"]
        )

        let attributed = AppleIntelligenceProvider.makeAttributedAdvice(
            recommendation: rawRecommendation,
            snapshot: snapshot,
            now: now
        )

        #expect(attributed.attributionPills.map(\.id) == ["rule-dumbbell", "rule-shoulder"])
        #expect(attributed.recommendation.appliedRuleIDs == ["rule-dumbbell", "rule-shoulder"])
    }

    @Test("TrainingRecommendation decodes legacy JSON without appliedRuleIDs cleanly")
    func legacyTrainingRecommendationDecoding() throws {
        let legacyJSON = """
        {"title":"Back Day","muscleGroups":["back"],"exercises":["Pull-Up"],"reasoning":"Well rested."}
        """
        let decoded = try JSONDecoder().decode(TrainingRecommendation.self, from: Data(legacyJSON.utf8))
        #expect(decoded.title == "Back Day")
        #expect(decoded.appliedRuleIDs.isEmpty)
    }

    @Test("DeterministicFourLayerEngine injects Top-3 active instincts and honors skipOnce + forget tombstones (AT-010)")
    func deterministicFourLayerTop3InstinctParity() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        var snapshot = makeSampleSnapshot(now: now)
        let physiological = PhysiologicalSnapshot(
            heart: HeartDomainSnapshot(
                restingHeartRate: RestingHeartRateSummary(averageBPM: 58, minimumBPM: 54, maximumBPM: 62),
                hrvCorridor: HRVCorridorSnapshot(baselineMilliseconds: 48, lowerBoundMilliseconds: 35, upperBoundMilliseconds: 61),
                zoneDistribution: HeartRateZoneDistribution(zone1: 60, zone2: 120, zone3: 30, zone4: 20, zone5: 5),
                recovery: HeartRateRecoveryMetric(baselineBPM: 170, oneMinuteBPM: 125)
            ),
            sleep: SleepDomainSnapshot(
                architecture: SleepArchitectureSnapshot(deepDuration: 4_800, remDuration: 5_400, coreDuration: 18_000, totalSleepDuration: 28_200, sleepEfficiency: 0.96),
                debt: SleepDebtSummary(sevenDayDebt: 3_600, fourteenDayDebt: 7_200, baselineSleepDuration: 25_200, targetSleepDuration: 28_800)
            ),
            neat: NEATActivitySnapshot(dailySteps: 8_000, nonExerciseActiveEnergy: 420, basalEnergy: 1_600, hourlyMovementConsistency: 0.75, flightsClimbed: 8),
            aerobic: AerobicEfficiencySnapshot(efficiencyFactor: 0.12, aerobicDecouplingPercentage: 3.2, vo2Max: 48, vo2MaxTrend: 1.1, sampleCount: 5),
            trainingLoad: TrainingLoadSnapshot(acuteTrainingLoad: 80, chronicTrainingLoad: 70, trainingStressBalance: -10, acuteChronicWorkloadRatio: 1.14, trimp: 50, tss: 30),
            generatedAt: now
        )
        let engine = DeterministicFourLayerEngine()

        let baseline = engine.makeAttributedReport(
            from: physiological,
            generatedAt: now,
            instinctSnapshot: snapshot,
            sessionID: "session-A"
        )
        #expect(baseline.attributionPills.count == 3)
        #expect(!baseline.formattedInstincts.isEmpty)
        #expect(baseline.report.l3.contributingInsights.count >= 3)

        // Tier 1 undo: skipOnce suppresses rule only for session-A
        snapshot = InstinctReducer.suppressOnce(snapshot, id: "rule-tempo", sessionID: "session-A")
        let suppressedSessionA = engine.makeAttributedReport(
            from: physiological,
            generatedAt: now,
            instinctSnapshot: snapshot,
            sessionID: "session-A"
        )
        #expect(!suppressedSessionA.attributionPills.contains { $0.id == "rule-tempo" })

        let sessionB = engine.makeAttributedReport(
            from: physiological,
            generatedAt: now,
            instinctSnapshot: snapshot,
            sessionID: "session-B"
        )
        #expect(sessionB.attributionPills.contains { $0.id == "rule-tempo" })

        // Tier 2 undo: forget writes resetAnchorDate tombstone
        snapshot = InstinctReducer.forget(snapshot, id: "rule-shoulder", now: now)
        let afterForget = engine.makeAttributedReport(
            from: physiological,
            generatedAt: now.addingTimeInterval(60),
            instinctSnapshot: snapshot,
            sessionID: "session-B"
        )
        #expect(!afterForget.attributionPills.contains { $0.id == "rule-shoulder" })
    }
}
