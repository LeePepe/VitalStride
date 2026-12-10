import Foundation

public struct JevShadowOutcome: Sendable, Codable, Equatable {
    public var backendID: String
    public var verdict: JevVerdict?
    public var latencyMs: Double
    public var errorDescription: String?
    public var agreedWithReference: Bool?

    public init(
        backendID: String,
        verdict: JevVerdict?,
        latencyMs: Double,
        errorDescription: String? = nil,
        agreedWithReference: Bool? = nil
    ) {
        self.backendID = backendID
        self.verdict = verdict
        if latencyMs.isFinite {
            self.latencyMs = max(0, latencyMs)
        } else {
            self.latencyMs = 0
        }
        self.errorDescription = errorDescription
        self.agreedWithReference = agreedWithReference
    }
}

public struct JevArenaRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var primaryBackendID: String
    public var referenceBackendID: String
    public var primaryVerdict: JevVerdict
    public var shadowOutcomes: [JevShadowOutcome]

    public init(
        id: UUID = UUID(),
        primaryBackendID: String,
        referenceBackendID: String,
        primaryVerdict: JevVerdict,
        shadowOutcomes: [JevShadowOutcome] = []
    ) {
        self.id = id
        self.primaryBackendID = primaryBackendID
        self.referenceBackendID = referenceBackendID
        self.primaryVerdict = primaryVerdict
        self.shadowOutcomes = shadowOutcomes
    }
}

public struct JevBackendAgreementSummary: Sendable, Equatable {
    public var backendID: String
    public var totalRuns: Int
    public var successCount: Int
    public var errorCount: Int
    public var agreementCount: Int
    public var agreementRate: Double?
    public var averageLatencyMs: Double?
    public var referenceBackendID: String

    public init(
        backendID: String,
        totalRuns: Int,
        successCount: Int,
        errorCount: Int,
        agreementCount: Int,
        agreementRate: Double?,
        averageLatencyMs: Double?,
        referenceBackendID: String
    ) {
        self.backendID = backendID
        self.totalRuns = totalRuns
        self.successCount = successCount
        self.errorCount = errorCount
        self.agreementCount = agreementCount
        self.agreementRate = agreementRate
        self.averageLatencyMs = averageLatencyMs
        self.referenceBackendID = referenceBackendID
    }
}

public actor JevShadowLedger {
    private let maxEntries: Int
    private var records: [JevArenaRecord]

    public init(maxEntries: Int = 256) {
        self.maxEntries = max(1, maxEntries)
        self.records = []
        self.records.reserveCapacity(self.maxEntries)
    }

    public func begin(_ record: JevArenaRecord) {
        records.append(record)
        if records.count > maxEntries {
            records.removeFirst(records.count - maxEntries)
        }
    }

    public func record(_ outcome: JevShadowOutcome, invocationID: UUID) {
        guard let index = records.firstIndex(where: { $0.id == invocationID }) else { return }
        records[index].shadowOutcomes.append(outcome)
        recomputeAgreement(at: index)
    }

    public func recentRecords() -> [JevArenaRecord] {
        records
    }

    public func agreementSummaries() -> [JevBackendAgreementSummary] {
        var backendIDs = Set<String>()
        for record in records {
            record.shadowOutcomes.forEach { backendIDs.insert($0.backendID) }
        }

        return backendIDs.sorted().map { backendID in
            let outcomes = records.flatMap(\.shadowOutcomes).filter { $0.backendID == backendID }
            let successes = outcomes.filter { $0.errorDescription == nil && $0.verdict != nil }
            let agreements = outcomes.compactMap(\.agreedWithReference)
            let latencyTotal = outcomes.reduce(0.0) { $0 + $1.latencyMs }
            let referenceID = records.first(where: {
                $0.shadowOutcomes.contains(where: { $0.backendID == backendID })
            })?.referenceBackendID ?? "primary"
            return JevBackendAgreementSummary(
                backendID: backendID,
                totalRuns: outcomes.count,
                successCount: successes.count,
                errorCount: outcomes.count - successes.count,
                agreementCount: agreements.filter { $0 }.count,
                agreementRate: agreements.isEmpty ? nil : Double(agreements.filter { $0 }.count) / Double(agreements.count),
                averageLatencyMs: outcomes.isEmpty ? nil : latencyTotal / Double(outcomes.count),
                referenceBackendID: referenceID
            )
        }
    }

    private func recomputeAgreement(at index: Int) {
        let referenceVerdict = records[index].referenceVerdict
        records[index].shadowOutcomes = records[index].shadowOutcomes.map { outcome in
            var next = outcome
            if let verdict = outcome.verdict, let referenceVerdict {
                next.agreedWithReference = verdict.agrees(with: referenceVerdict)
            } else {
                next.agreedWithReference = nil
            }
            return next
        }
    }
}

public actor JevArena {
    private let primary: any JevBackend
    private let shadowBackends: [any JevBackend]
    private let ledger: JevShadowLedger
    private let referenceBackendID: String?
    private var pendingShadows: [UUID: Task<Void, Never>] = [:]

    public init(
        primary: any JevBackend,
        shadowBackends: [any JevBackend] = [],
        referenceBackendID: String? = nil,
        maxLedgerEntries: Int = 256
    ) {
        self.primary = primary
        self.shadowBackends = shadowBackends
        self.referenceBackendID = referenceBackendID
        self.ledger = JevShadowLedger(maxEntries: maxLedgerEntries)
    }

    public func judge(_ text: String) async throws -> JevVerdict {
        let verdict = try await primary.judge(text)
        let invocationID = UUID()
        let effectiveReferenceID = effectiveReferenceBackendID()
        await ledger.begin(
            JevArenaRecord(
                id: invocationID,
                primaryBackendID: primary.id,
                referenceBackendID: effectiveReferenceID,
                primaryVerdict: verdict
            )
        )
        launchShadows(text: text, invocationID: invocationID)
        return verdict
    }

    public func awaitPendingShadows() async {
        let tasks = Array(pendingShadows.values)
        for task in tasks {
            await task.value
        }
    }

    public func cancelPendingShadows() async {
        let tasks = Array(pendingShadows.values)
        for task in tasks {
            task.cancel()
        }
        for task in tasks {
            await task.value
        }
    }

    public func agreementSummaries() async -> [JevBackendAgreementSummary] {
        await ledger.agreementSummaries()
    }

    public func recentRecords() async -> [JevArenaRecord] {
        await ledger.recentRecords()
    }

    private func effectiveReferenceBackendID() -> String {
        guard let requested = referenceBackendID,
              shadowBackends.contains(where: { $0.id == requested }) else {
            return primary.id
        }
        return requested
    }

    private func launchShadows(text: String, invocationID: UUID) {
        for backend in shadowBackends {
            let taskID = UUID()
            let ledger = self.ledger
            let task = Task { [weak self] in
                let start = ContinuousClock.now
                do {
                    try Task.checkCancellation()
                    let verdict = try await backend.judge(text)
                    try Task.checkCancellation()
                    let latency = start.duration(to: .now).milliseconds
                    await ledger.record(
                        JevShadowOutcome(backendID: backend.id, verdict: verdict, latencyMs: latency),
                        invocationID: invocationID
                    )
                } catch {
                    let latency = start.duration(to: .now).milliseconds
                    await ledger.record(
                        JevShadowOutcome(
                            backendID: backend.id,
                            verdict: nil,
                            latencyMs: latency,
                            errorDescription: String(describing: error)
                        ),
                        invocationID: invocationID
                    )
                }
                await self?.finishShadow(taskID)
            }
            pendingShadows[taskID] = task
        }
    }

    private func finishShadow(_ taskID: UUID) {
        pendingShadows[taskID] = nil
    }

}

private extension JevVerdict {
    func agrees(with other: JevVerdict) -> Bool {
        track == other.track
            && normalizedIntent == other.normalizedIntent
            && conflictKey == other.conflictKey
            && suggestedDurationDays == other.suggestedDurationDays
    }
}

private extension JevArenaRecord {
    var referenceVerdict: JevVerdict? {
        if referenceBackendID == primaryBackendID {
            return primaryVerdict
        }
        return shadowOutcomes.first(where: { $0.backendID == referenceBackendID })?.verdict
    }
}

private extension Duration {
    var milliseconds: Double {
        let components = self.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}
