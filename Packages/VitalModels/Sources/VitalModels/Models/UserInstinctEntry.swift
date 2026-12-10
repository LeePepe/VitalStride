import Foundation
import SwiftData

/// Local-only SwiftData model backing the `"Instinct"` `.none` partition.
///
/// Mirrors `MicroRSIKit.InstinctRecord` plus its monotonic `resetAnchorDate`
/// tombstone without adding any package dependency from `VitalModels` on
/// `MicroRSIKit`. Never synced to CloudKit (`AT-004`, Constitution §I).
@Model
public final class UserInstinctEntry {
    public var instinctID: String = ""
    public var conflictKey: String = ""
    public var statement: String = ""
    public var sourceRaw: String = "userExplicit"
    public var statusRaw: String = "candidate"
    public var confidence: Double = 0
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()
    public var expiresAt: Date?
    public var suppressedSessionIDsJSON: String = "[]"
    public var resetAnchorDate: Date?
    public var observationsJSON: String = "[]"

    public init(
        instinctID: String,
        conflictKey: String,
        statement: String,
        sourceRaw: String = "userExplicit",
        statusRaw: String = "candidate",
        confidence: Double = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        expiresAt: Date? = nil,
        suppressedSessionIDsJSON: String = "[]",
        resetAnchorDate: Date? = nil,
        observationsJSON: String = "[]"
    ) {
        self.instinctID = instinctID
        self.conflictKey = conflictKey
        self.statement = String(statement.prefix(50))
        self.sourceRaw = sourceRaw
        self.statusRaw = statusRaw
        self.confidence = Self.sanitizedConfidence(confidence)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
        self.suppressedSessionIDsJSON = suppressedSessionIDsJSON
        self.resetAnchorDate = resetAnchorDate
        self.observationsJSON = observationsJSON
    }

    private static func sanitizedConfidence(_ raw: Double) -> Double {
        guard raw.isFinite else { return .zero }
        return min(max(raw, .zero), 1)
    }
}
