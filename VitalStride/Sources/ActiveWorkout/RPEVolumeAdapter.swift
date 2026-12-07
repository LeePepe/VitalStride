import Foundation
import MicroRSIKit
import VitalModels

/// Result of adapting recommended working set count and volume scale from recent
/// completed working sets (`AT-015`).
struct RPEVolumeAdaptation: Sendable, Equatable {
    let recommendedSets: ClampedValue<Int>
    let volumeMultiplier: ClampedValue<Double>
    let sampledRPECount: Int
    let skippedNilRPECount: Int
    let averageRPE: Double?
    let adjustmentApplied: Bool
}

/// Adapts recommended working-set volume from completed sets using `SafetyClamp`.
///
/// `AT-015` Anti-Fabrication Contract:
/// - When `ExerciseSet.rpe == nil`, that set is cleanly skipped — NEVER coerced
///   to `0` (which would falsely signal effortless sets and inflate volume).
/// - When all completed working sets have `rpe == nil`, no RPE adjustment is
///   applied and `averageRPE` remains `nil`.
/// - All adjusted set counts and volume multipliers are hard-clamped through
///   `MicroRSIKit.SafetyClamp`.
enum RPEVolumeAdapter {
    static let safeSetCountRange: ClosedRange<Int> = 1...8
    static let safeVolumeMultiplierRange: ClosedRange<Double> = 0.70...1.20
    static let validRPERange: ClosedRange<Int> = 1...10

    /// Pure value projection so adaptation can be tested and invoked across actors
    /// without crossing `@Model` boundaries.
    struct SetInput: Sendable, Equatable {
        let setType: SetType
        let isCompleted: Bool
        let rpe: Int?

        init(setType: SetType, isCompleted: Bool, rpe: Int?) {
            self.setType = setType
            self.isCompleted = isCompleted
            self.rpe = rpe
        }

        init(from set: ExerciseSet) {
            self.setType = set.setType
            self.isCompleted = set.isCompleted
            self.rpe = set.rpe
        }
    }

    static func adapt(
        baselineSets: Int,
        recentSets: [ExerciseSet]
    ) -> RPEVolumeAdaptation {
        adapt(baselineSets: baselineSets, recentSetInputs: recentSets.map(SetInput.init(from:)))
    }

    static func adapt(
        baselineSets: Int,
        recentSetInputs: [SetInput]
    ) -> RPEVolumeAdaptation {
        let completedWorking = recentSetInputs.filter { $0.setType == .working && $0.isCompleted }
        var validRPEs: [Int] = []
        var skippedNilCount = 0

        for item in completedWorking {
            guard let rpe = item.rpe else {
                skippedNilCount += 1
                continue
            }
            guard validRPERange.contains(rpe) else { continue }
            validRPEs.append(rpe)
        }

        guard !validRPEs.isEmpty else {
            return RPEVolumeAdaptation(
                recommendedSets: SafetyClamp.clamp(baselineSets, range: safeSetCountRange),
                volumeMultiplier: SafetyClamp.clamp(1.0, range: safeVolumeMultiplierRange),
                sampledRPECount: 0,
                skippedNilRPECount: skippedNilCount,
                averageRPE: nil,
                adjustmentApplied: false
            )
        }

        let avgRPE = Double(validRPEs.reduce(0, +)) / Double(validRPEs.count)
        let rawSetDelta: Int
        let rawMultiplier: Double

        if avgRPE >= 9.0 {
            rawSetDelta = -1
            rawMultiplier = 0.85
        } else if avgRPE <= 6.5 {
            rawSetDelta = 1
            rawMultiplier = 1.10
        } else {
            rawSetDelta = 0
            rawMultiplier = 1.0
        }

        let clampedSets = SafetyClamp.clamp(baselineSets + rawSetDelta, range: safeSetCountRange)
        let clampedMultiplier = SafetyClamp.clamp(rawMultiplier, range: safeVolumeMultiplierRange)

        return RPEVolumeAdaptation(
            recommendedSets: clampedSets,
            volumeMultiplier: clampedMultiplier,
            sampledRPECount: validRPEs.count,
            skippedNilRPECount: skippedNilCount,
            averageRPE: avgRPE,
            adjustmentApplied: rawSetDelta != 0
        )
    }

    // MARK: - Exercise Substitution Implicit Observation (3-of-4 Promotion)

    /// Records a manual exercise swap as an `ImplicitObservation` into `InstinctSnapshot`.
    /// Repeating the same swap 3 times within the trailing 4 observations automatically
    /// promotes the rule from `.candidate` to `.active` via `InstinctReducer`.
    static func recordExerciseSwap(
        in snapshot: InstinctSnapshot,
        fromExerciseKey: String,
        toExerciseKey: String,
        statement: String,
        timestamp: Date = Date()
    ) -> InstinctSnapshot {
        let normalizedFrom = normalizeKey(fromExerciseKey)
        let normalizedTo = normalizeKey(toExerciseKey)
        guard !normalizedFrom.isEmpty, !normalizedTo.isEmpty, normalizedFrom != normalizedTo else {
            return snapshot
        }

        let id = "swap.\(normalizedFrom).to.\(normalizedTo)"
        let conflictKey = "swap.\(normalizedFrom)"
        let observation = ImplicitObservation(
            timestamp: timestamp,
            metricValue: 1.0,
            isPositive: true
        )
        return InstinctReducer.recordImplicit(
            snapshot,
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            observation: observation
        )
    }

    static func recordExerciseSwap(
        store: InstinctLedgerStore,
        fromExerciseKey: String,
        toExerciseKey: String,
        statement: String,
        timestamp: Date = Date()
    ) async -> InstinctSnapshot {
        let normalizedFrom = normalizeKey(fromExerciseKey)
        let normalizedTo = normalizeKey(toExerciseKey)
        guard !normalizedFrom.isEmpty, !normalizedTo.isEmpty, normalizedFrom != normalizedTo else {
            return await store.loadSnapshot()
        }

        let id = "swap.\(normalizedFrom).to.\(normalizedTo)"
        let conflictKey = "swap.\(normalizedFrom)"
        let observation = ImplicitObservation(
            timestamp: timestamp,
            metricValue: 1.0,
            isPositive: true
        )
        return await store.recordImplicit(
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            observation: observation
        )
    }

    private static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
    }
}
