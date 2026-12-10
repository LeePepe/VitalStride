import Foundation

public enum PromptInstinctFormatter {
    public static func formatTopActive(
        _ snapshot: InstinctSnapshot,
        now: Date,
        sessionID: String? = nil,
        limit: Int = 3,
        maxCharacters: Int = 240
    ) -> String {
        guard limit > 0, maxCharacters > 0 else { return "" }

        let ranked = InstinctReducer.activeInstincts(in: snapshot, now: now, sessionID: sessionID)
            .sorted { lhs, rhs in
                if lhs.source != rhs.source {
                    return lhs.source == .userExplicit
                }
                let lhsConfidence = InstinctReducer.decayedConfidence(for: lhs, now: now)
                let rhsConfidence = InstinctReducer.decayedConfidence(for: rhs, now: now)
                if lhsConfidence != rhsConfidence {
                    return lhsConfidence > rhsConfidence
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id < rhs.id
            }
            .prefix(limit)

        var lines: [String] = []
        var remainingCharacters = maxCharacters
        for record in ranked {
            let separatorCount = lines.isEmpty ? 0 : 1
            guard remainingCharacters > separatorCount + 2 else { break }
            let allowedStatementCount = remainingCharacters - separatorCount - 2
            let statement = String(record.statement.prefix(allowedStatementCount))
            guard !statement.isEmpty else { continue }
            let line = "• \(statement)"
            lines.append(line)
            remainingCharacters -= separatorCount + line.count
        }
        return lines.joined(separator: "\n")
    }
}

public struct FetchUserInstinctsQuery: Sendable, Equatable {
    public var sessionID: String?
    public var limit: Int
    public var maxCharacters: Int

    public init(sessionID: String? = nil, limit: Int = 3, maxCharacters: Int = 240) {
        self.sessionID = sessionID
        self.limit = limit
        self.maxCharacters = maxCharacters
    }
}

public struct InstinctRetrievalService: Sendable {
    public var snapshot: InstinctSnapshot

    public init(snapshot: InstinctSnapshot) {
        self.snapshot = snapshot
    }

    public func fetch(_ query: FetchUserInstinctsQuery, now: Date = Date()) -> String {
        PromptInstinctFormatter.formatTopActive(
            snapshot,
            now: now,
            sessionID: query.sessionID,
            limit: query.limit,
            maxCharacters: query.maxCharacters
        )
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, macOS 26.0, visionOS 26.0, watchOS 27.0, *)
public struct FetchUserInstinctsTool: Tool {
    @Generable
    public struct Arguments: Sendable {
        @Guide(description: "The current opaque session identifier, if one exists.")
        public var sessionID: String?

        @Guide(description: "Maximum active instincts to include; defaults to three.")
        public var limit: Int?

        @Guide(description: "Maximum output characters; defaults to 240.")
        public var maxCharacters: Int?
    }

    public let service: InstinctRetrievalService
    public let name = "fetchUserInstincts"
    public let description = "Fetch the user's currently active, privacy-safe instinct instructions."

    public init(snapshot: InstinctSnapshot) {
        self.service = InstinctRetrievalService(snapshot: snapshot)
    }

    @concurrent
    public func call(arguments: Arguments) async throws -> String {
        service.fetch(
            FetchUserInstinctsQuery(
                sessionID: arguments.sessionID,
                limit: arguments.limit ?? 3,
                maxCharacters: arguments.maxCharacters ?? 240
            )
        )
    }
}
#endif
