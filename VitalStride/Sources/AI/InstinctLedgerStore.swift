import AIService
import Foundation
import MicroRSIKit
import OSLog
import SwiftData
import SwiftUI
import VitalModels

private let logger = Logger(subsystem: "com.vitalstride", category: "InstinctLedgerStore")

/// Persistence bridge between SwiftData's local `.none` `"Instinct"` partition
/// (`UserInstinctEntry`) and `MicroRSIKit`'s pure-value `InstinctSnapshot` /
/// `InstinctReducer`.
///
/// Privacy contract (`AT-004`, Constitution §I):
/// - Never syncs to CloudKit (`cloudKitDatabase: .none`).
/// - Logs only structural operation categories; never logs health metrics or user preference text.
public actor InstinctLedgerStore: ModelActor {
    public nonisolated let modelExecutor: any ModelExecutor
    public nonisolated let modelContainer: ModelContainer

    public init(modelContainer: ModelContainer) {
        let context = ModelContext(modelContainer)
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        self.modelContainer = modelContainer
    }

    // MARK: - Snapshot Read / Write

    public func loadSnapshot() -> InstinctSnapshot {
        let descriptor = FetchDescriptor<UserInstinctEntry>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        let entries: [UserInstinctEntry]
        do {
            entries = try modelContext.fetch(descriptor)
        } catch {
            logger.error("instinct_fetch_failed category=\(String(describing: type(of: error)), privacy: .public)")
            return InstinctSnapshot()
        }

        var records: [InstinctRecord] = []
        var resetAnchors: [String: Date] = [:]

        for entry in entries {
            let record = Self.toRecord(entry)
            records.append(record)
            if let anchor = entry.resetAnchorDate {
                let idKey = "id:\(entry.instinctID)"
                let conflictKey = "conflict:\(entry.conflictKey)"
                resetAnchors[idKey] = max(resetAnchors[idKey] ?? anchor, anchor)
                resetAnchors[conflictKey] = max(resetAnchors[conflictKey] ?? anchor, anchor)
            }
        }
        return InstinctSnapshot(records: records, resetAnchors: resetAnchors)
    }

    public func activeInstincts(now: Date = Date(), sessionID: String? = nil) -> [InstinctRecord] {
        InstinctReducer.activeInstincts(in: loadSnapshot(), now: now, sessionID: sessionID)
    }

    public func formattedTopActive(
        now: Date = Date(),
        sessionID: String? = nil,
        limit: Int = 3,
        maxCharacters: Int = 240
    ) -> String {
        PromptInstinctFormatter.formatTopActive(
            loadSnapshot(),
            now: now,
            sessionID: sessionID,
            limit: limit,
            maxCharacters: maxCharacters
        )
    }

    // MARK: - Mutations via Pure InstinctReducer

    @discardableResult
    public func recordExplicit(
        id: String,
        conflictKey: String,
        statement: String,
        now: Date = Date(),
        expiresAt: Date? = nil
    ) -> InstinctSnapshot {
        let next = InstinctReducer.recordExplicit(
            loadSnapshot(),
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            now: now,
            expiresAt: expiresAt
        )
        persist(next)
        return next
    }

    @discardableResult
    public func recordImplicit(
        id: String,
        conflictKey: String,
        statement: String,
        observation: ImplicitObservation
    ) -> InstinctSnapshot {
        let next = InstinctReducer.recordImplicit(
            loadSnapshot(),
            id: id,
            conflictKey: conflictKey,
            statement: statement,
            observation: observation
        )
        persist(next)
        return next
    }

    /// Tier-1 Undo: suppress an instinct for a single session only (`.skipOnce`).
    @discardableResult
    public func suppressOnce(id: String, sessionID: String) -> InstinctSnapshot {
        let next = InstinctReducer.suppressOnce(loadSnapshot(), id: id, sessionID: sessionID)
        persist(next)
        return next
    }

    /// Tier-2 Undo: archive rule and write monotonic `resetAnchorDate` tombstone so
    /// prior observations cannot re-promote it.
    @discardableResult
    public func forget(id: String, now: Date = Date()) -> InstinctSnapshot {
        let next = InstinctReducer.forget(loadSnapshot(), id: id, now: now)
        persist(next)
        return next
    }

    /// Authorization revocation (`AT-004`): invoke `InstinctReducer.revokeAll()` and
    /// purge every `UserInstinctEntry` row from the local `.none` `"Instinct"` partition.
    @discardableResult
    public func revokeAll() -> InstinctSnapshot {
        let empty = InstinctReducer.revokeAll(loadSnapshot())
        deleteAllEntries()
        logger.info("instinct_entries_revoked")
        return empty
    }

    // MARK: - Persistence Helpers

    private func persist(_ snapshot: InstinctSnapshot) {
        let existing: [UserInstinctEntry]
        do {
            existing = try modelContext.fetch(FetchDescriptor<UserInstinctEntry>())
        } catch {
            logger.error("instinct_persist_fetch_failed category=\(String(describing: type(of: error)), privacy: .public)")
            return
        }

        let byID = Dictionary(existing.map { ($0.instinctID, $0) }, uniquingKeysWith: { first, _ in first })
        let incomingIDs = Set(snapshot.records.map(\.id))

        for entry in existing where !incomingIDs.contains(entry.instinctID) {
            modelContext.delete(entry)
        }

        for record in snapshot.records {
            let suppressedJSON = Self.encodeJSON(Array(record.suppressedSessionIDs).sorted())
            let observationsJSON = Self.encodeJSON(record.observations)
            let anchor = [
                record.resetAnchorDate,
                snapshot.resetAnchors["id:\(record.id)"],
                snapshot.resetAnchors["conflict:\(record.conflictKey)"],
            ].compactMap { $0 }.max()

            if let entry = byID[record.id] {
                entry.conflictKey = record.conflictKey
                entry.statement = InstinctReducer.truncatedStatement(record.statement)
                entry.sourceRaw = record.source.rawValue
                entry.statusRaw = record.status.rawValue
                entry.confidence = SafetyClamp.clampFinite(record.confidence, range: 0...1, fallback: 0).value
                entry.createdAt = record.createdAt
                entry.updatedAt = record.updatedAt
                entry.expiresAt = record.expiresAt
                entry.suppressedSessionIDsJSON = suppressedJSON
                entry.resetAnchorDate = anchor
                entry.observationsJSON = observationsJSON
            } else {
                let entry = UserInstinctEntry(
                    instinctID: record.id,
                    conflictKey: record.conflictKey,
                    statement: record.statement,
                    sourceRaw: record.source.rawValue,
                    statusRaw: record.status.rawValue,
                    confidence: record.confidence,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt,
                    expiresAt: record.expiresAt,
                    suppressedSessionIDsJSON: suppressedJSON,
                    resetAnchorDate: anchor,
                    observationsJSON: observationsJSON
                )
                modelContext.insert(entry)
            }
        }

        do {
            try modelContext.save()
        } catch {
            logger.error("instinct_save_failed category=\(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func deleteAllEntries() {
        do {
            let entries = try modelContext.fetch(FetchDescriptor<UserInstinctEntry>())
            for entry in entries {
                modelContext.delete(entry)
            }
            try modelContext.save()
        } catch {
            logger.error("instinct_revoke_save_failed category=\(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private static func toRecord(_ entry: UserInstinctEntry) -> InstinctRecord {
        let source = InstinctSource(rawValue: entry.sourceRaw) ?? .userExplicit
        let status = InstinctStatus(rawValue: entry.statusRaw) ?? .candidate
        let suppressedIDs: [String] = decodeJSON(entry.suppressedSessionIDsJSON) ?? []
        let observations: [ImplicitObservation] = decodeJSON(entry.observationsJSON) ?? []

        return InstinctRecord(
            id: entry.instinctID,
            conflictKey: entry.conflictKey,
            statement: entry.statement,
            source: source,
            status: status,
            confidence: entry.confidence,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
            expiresAt: entry.expiresAt,
            suppressedSessionIDs: Set(suppressedIDs),
            resetAnchorDate: entry.resetAnchorDate,
            observations: observations
        )
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        do {
            let data = try JSONEncoder().encode(value)
            return String(decoding: data, as: UTF8.self)
        } catch {
            return "[]"
        }
    }

    private static func decodeJSON<T: Decodable>(_ raw: String) -> T? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - SwiftUI Environment Keys

private struct InstinctLedgerStoreKey: EnvironmentKey {
    static let defaultValue: InstinctLedgerStore? = nil
}

private struct JevArenaCoordinatorKey: EnvironmentKey {
    static let defaultValue: JevArenaCoordinator? = nil
}

extension EnvironmentValues {
    var instinctLedgerStore: InstinctLedgerStore? {
        get { self[InstinctLedgerStoreKey.self] }
        set { self[InstinctLedgerStoreKey.self] = newValue }
    }

    var jevArenaCoordinator: JevArenaCoordinator? {
        get { self[JevArenaCoordinatorKey.self] }
        set { self[JevArenaCoordinatorKey.self] = newValue }
    }
}
