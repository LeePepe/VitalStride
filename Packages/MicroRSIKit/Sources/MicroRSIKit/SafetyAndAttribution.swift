import Foundation

public struct AttributionPill: Sendable, Codable, Equatable, Hashable {
    public var id: String
    public var label: String
    public var source: InstinctSource

    public init(id: String, label: String, source: InstinctSource) {
        self.id = id
        self.label = label
        self.source = source
    }
}

public enum AppliedRuleSanitizer {
    public static func sanitize(
        llmRuleIDs: [String],
        candidateRules: [InstinctRecord]
    ) -> [AttributionPill] {
        let candidatesByID = Dictionary(candidateRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return llmRuleIDs.compactMap { id in
            guard seen.insert(id).inserted, let record = candidatesByID[id] else { return nil }
            return AttributionPill(id: record.id, label: record.statement, source: record.source)
        }
    }
}

public struct ClampedValue<T: Comparable & Sendable>: Sendable, Equatable {
    public var value: T
    public var originalValue: T
    public var wasClamped: Bool
    public var bounds: ClosedRange<T>

    public init(value: T, originalValue: T, wasClamped: Bool, bounds: ClosedRange<T>) {
        self.value = value
        self.originalValue = originalValue
        self.wasClamped = wasClamped
        self.bounds = bounds
    }
}

extension ClampedValue: Codable where T: Codable {}

public enum SafetyClamp {
    public static func clamp<T: Comparable & Sendable>(
        _ value: T,
        range: ClosedRange<T>
    ) -> ClampedValue<T> {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return ClampedValue(
            value: clamped,
            originalValue: value,
            wasClamped: clamped != value,
            bounds: range
        )
    }

    public static func clamp(
        _ value: Double,
        range: ClosedRange<Double>
    ) -> ClampedValue<Double> {
        guard value.isFinite else {
            let fallback = value == .infinity ? range.upperBound : range.lowerBound
            return ClampedValue(
                value: fallback,
                originalValue: value,
                wasClamped: true,
                bounds: range
            )
        }
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return ClampedValue(
            value: clamped,
            originalValue: value,
            wasClamped: clamped != value,
            bounds: range
        )
    }

    public static func clampFinite(
        _ value: Double,
        range: ClosedRange<Double>,
        fallback: Double
    ) -> ClampedValue<Double> {
        guard range.contains(fallback), fallback.isFinite else {
            return clamp(range.lowerBound, range: range)
        }
        guard value.isFinite else {
            return ClampedValue(value: fallback, originalValue: value, wasClamped: true, bounds: range)
        }
        return clamp(value, range: range)
    }
}

public struct NightlyReflectionInput: Sendable, Equatable {
    public var snapshot: InstinctSnapshot
    public var now: Date

    public init(snapshot: InstinctSnapshot, now: Date) {
        self.snapshot = snapshot
        self.now = now
    }
}

public struct NightlyReflectionOutcome: Sendable, Equatable {
    public var reviewedInstinctIDs: [String]
    public var archivedInstinctIDs: [String]

    public init(reviewedInstinctIDs: [String] = [], archivedInstinctIDs: [String] = []) {
        self.reviewedInstinctIDs = reviewedInstinctIDs
        self.archivedInstinctIDs = archivedInstinctIDs
    }
}

public protocol NightlyReflectionEvaluator: Sendable {
    func evaluate(_ input: NightlyReflectionInput) async throws -> NightlyReflectionOutcome
}

public struct NoopNightlyReflectionEvaluator: NightlyReflectionEvaluator {
    public init() {}

    public func evaluate(_ input: NightlyReflectionInput) async throws -> NightlyReflectionOutcome {
        NightlyReflectionOutcome()
    }
}
