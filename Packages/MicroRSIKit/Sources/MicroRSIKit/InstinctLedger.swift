import Foundation

public enum InstinctSource: String, Sendable, Codable, Equatable, Hashable {
    case userExplicit
    case implicitObserved
}

public enum InstinctStatus: String, Sendable, Codable, Equatable, Hashable {
    case candidate
    case active
    case suppressedOnce
    case archived
}

public struct ImplicitObservation: Sendable, Codable, Equatable, Hashable {
    public var timestamp: Date
    public var metricValue: Double?
    public var isPositive: Bool

    public init(timestamp: Date, metricValue: Double?, isPositive: Bool) {
        self.timestamp = timestamp
        self.metricValue = metricValue
        self.isPositive = isPositive
    }
}

public struct InstinctRecord: Sendable, Codable, Equatable, Hashable {
    public var id: String
    public var conflictKey: String
    public var statement: String
    public var source: InstinctSource
    public var status: InstinctStatus
    public var confidence: Double
    public var createdAt: Date
    public var updatedAt: Date
    public var expiresAt: Date?
    public var suppressedSessionIDs: Set<String>
    public var resetAnchorDate: Date?
    public var observations: [ImplicitObservation]

    public init(
        id: String,
        conflictKey: String,
        statement: String,
        source: InstinctSource,
        status: InstinctStatus,
        confidence: Double,
        createdAt: Date,
        updatedAt: Date,
        expiresAt: Date? = nil,
        suppressedSessionIDs: Set<String> = [],
        resetAnchorDate: Date? = nil,
        observations: [ImplicitObservation] = []
    ) {
        self.id = id
        self.conflictKey = conflictKey
        self.statement = InstinctReducer.truncatedStatement(statement)
        self.source = source
        self.status = status
        self.confidence = Self.finiteUnitConfidence(confidence)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.expiresAt = expiresAt
        self.suppressedSessionIDs = suppressedSessionIDs
        self.resetAnchorDate = resetAnchorDate
        self.observations = observations
    }

    private static func finiteUnitConfidence(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

public struct InstinctSnapshot: Sendable, Codable, Equatable {
    public var records: [InstinctRecord]
    public var resetAnchors: [String: Date]

    public init(records: [InstinctRecord] = [], resetAnchors: [String: Date] = [:]) {
        self.records = records
        self.resetAnchors = resetAnchors
    }
}

public enum InstinctReducer {
    public static let halfLifeDays = 45.0

    public static func truncatedStatement(_ statement: String) -> String {
        String(statement.prefix(50))
    }

    public static func recordExplicit(
        _ snapshot: InstinctSnapshot,
        id: String,
        conflictKey: String,
        statement: String,
        now: Date,
        expiresAt: Date? = nil
    ) -> InstinctSnapshot {
        var next = snapshot
        let record = InstinctRecord(
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            source: .userExplicit,
            status: .active,
            confidence: 1,
            createdAt: existingRecord(id: id, in: snapshot)?.createdAt ?? now,
            updatedAt: now,
            expiresAt: expiresAt,
            resetAnchorDate: latestAnchor(id: id, conflictKey: conflictKey, in: snapshot),
            observations: []
        )
        upsert(record, in: &next)
        return next
    }

    public static func recordImplicit(
        _ snapshot: InstinctSnapshot,
        id: String,
        conflictKey: String,
        statement: String,
        observation: ImplicitObservation
    ) -> InstinctSnapshot {
        guard let metricValue = observation.metricValue, metricValue.isFinite else {
            return snapshot
        }

        let anchor = latestAnchor(id: id, conflictKey: conflictKey, in: snapshot)
        guard observation.timestamp > (anchor ?? .distantPast) else {
            return snapshot
        }

        var next = snapshot
        var record = existingRecord(id: id, in: snapshot) ?? InstinctRecord(
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            source: .implicitObserved,
            status: .candidate,
            confidence: 0,
            createdAt: observation.timestamp,
            updatedAt: observation.timestamp
        )
        if record.source == .userExplicit {
            guard record.status == .archived else { return snapshot }
            record = InstinctRecord(
                id: id,
                conflictKey: conflictKey,
                statement: statement,
                source: .implicitObserved,
                status: .candidate,
                confidence: 0,
                createdAt: observation.timestamp,
                updatedAt: observation.timestamp,
                resetAnchorDate: anchor
            )
        }

        let validObservations = (record.observations + [
            ImplicitObservation(
                timestamp: observation.timestamp,
                metricValue: metricValue,
                isPositive: observation.isPositive
            )
        ])
        .filter { sample in
            sample.timestamp > (anchor ?? .distantPast)
                && sample.metricValue?.isFinite == true
        }
        .enumerated()
        .sorted { lhs, rhs in
            if lhs.element.timestamp != rhs.element.timestamp {
                return lhs.element.timestamp < rhs.element.timestamp
            }
            return lhs.offset < rhs.offset
        }
        .map { $0.element }
        .suffix(4)

        record.conflictKey = conflictKey
        record.statement = truncatedStatement(statement)
        record.observations = Array(validObservations)
        record.updatedAt = observation.timestamp
        record.resetAnchorDate = anchor
        let positives = validObservations.filter(\.isPositive).count
        record.confidence = Double(positives) / Double(validObservations.count)
        record.status = positives >= 3 ? .active : .candidate
        upsert(record, in: &next)
        return next
    }

    public static func activeInstincts(
        in snapshot: InstinctSnapshot,
        now: Date,
        sessionID: String? = nil
    ) -> [InstinctRecord] {
        let globallyActiveExplicitKeys = Set(snapshot.records.compactMap { record -> String? in
            guard record.source == .userExplicit,
                  record.status == .active,
                  record.expiresAt.map({ $0 > now }) ?? true else {
                return nil
            }
            return record.conflictKey
        })

        return snapshot.records.filter { record in
            guard record.status == .active,
                  record.expiresAt.map({ $0 > now }) ?? true else {
                return false
            }
            if let sessionID, record.suppressedSessionIDs.contains(sessionID) {
                return false
            }
            if record.source == .implicitObserved,
               globallyActiveExplicitKeys.contains(record.conflictKey) {
                return false
            }
            return true
        }
    }

    public static func decayedConfidence(for record: InstinctRecord, now: Date) -> Double {
        guard record.confidence.isFinite else { return 0 }
        let elapsedDays = max(0, now.timeIntervalSince(record.updatedAt) / 86_400)
        return min(max(record.confidence * pow(0.5, elapsedDays / halfLifeDays), 0), 1)
    }

    public static func effectiveStatus(
        for record: InstinctRecord,
        now: Date,
        sessionID: String? = nil
    ) -> InstinctStatus {
        if record.status == .archived || record.expiresAt.map({ $0 <= now }) == true {
            return .archived
        }
        if let sessionID, record.suppressedSessionIDs.contains(sessionID) {
            return .suppressedOnce
        }
        return record.status == .candidate ? .candidate : .active
    }

    public static func suppressOnce(
        _ snapshot: InstinctSnapshot,
        id: String,
        sessionID: String
    ) -> InstinctSnapshot {
        guard !sessionID.isEmpty else { return snapshot }
        var next = snapshot
        guard let index = next.records.firstIndex(where: { $0.id == id }) else { return snapshot }
        next.records[index].suppressedSessionIDs.insert(sessionID)
        return next
    }

    public static func forget(
        _ snapshot: InstinctSnapshot,
        id: String,
        now: Date
    ) -> InstinctSnapshot {
        guard let record = existingRecord(id: id, in: snapshot) else { return snapshot }
        var next = snapshot
        guard let index = next.records.firstIndex(where: { $0.id == id }) else { return snapshot }
        let anchor = max(latestAnchor(id: id, conflictKey: record.conflictKey, in: snapshot) ?? now, now)
        next.records[index].status = .archived
        next.records[index].resetAnchorDate = anchor
        next.records[index].suppressedSessionIDs.removeAll()
        next.resetAnchors[idAnchorKey(id)] = max(next.resetAnchors[idAnchorKey(id)] ?? anchor, anchor)
        next.resetAnchors[conflictAnchorKey(record.conflictKey)] = max(
            next.resetAnchors[conflictAnchorKey(record.conflictKey)] ?? anchor,
            anchor
        )
        return next
    }

    public static func revokeAll() -> InstinctSnapshot {
        InstinctSnapshot()
    }

    public static func revokeAll(_ snapshot: InstinctSnapshot) -> InstinctSnapshot {
        InstinctSnapshot()
    }

    private static func existingRecord(id: String, in snapshot: InstinctSnapshot) -> InstinctRecord? {
        snapshot.records.first { $0.id == id }
    }

    private static func upsert(_ record: InstinctRecord, in snapshot: inout InstinctSnapshot) {
        if let index = snapshot.records.firstIndex(where: { $0.id == record.id }) {
            snapshot.records[index] = record
        } else {
            snapshot.records.append(record)
        }
    }

    private static func latestAnchor(id: String, conflictKey: String, in snapshot: InstinctSnapshot) -> Date? {
        let anchors = [snapshot.resetAnchors[idAnchorKey(id)], snapshot.resetAnchors[conflictAnchorKey(conflictKey)]].compactMap { $0 }
        return anchors.max()
    }

    private static func idAnchorKey(_ id: String) -> String { "id:\(id)" }
    private static func conflictAnchorKey(_ conflictKey: String) -> String { "conflict:\(conflictKey)" }
}
