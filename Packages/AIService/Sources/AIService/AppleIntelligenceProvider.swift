#if canImport(FoundationModels)
import FoundationModels
#endif
import Foundation
import MicroRSIKit
import OSLog

private let logger = Logger(subsystem: "com.vitalstride.aiservice", category: "AppleIntelligenceProvider")

public struct AttributedTrainingAdvice: Sendable, Codable, Equatable {
    public let recommendation: TrainingRecommendation
    public let attributionPills: [AttributionPill]

    public init(
        recommendation: TrainingRecommendation,
        attributionPills: [AttributionPill]
    ) {
        self.recommendation = recommendation
        self.attributionPills = attributionPills
    }
}

public struct AppleIntelligenceProvider: AIProvider, Sendable {

    public static var isAvailable: Bool {
        guard #available(iOS 26, macOS 26, *) else { return false }
        #if canImport(FoundationModels)
        return SystemLanguageModel.default.isAvailable
        #else
        return false
        #endif
    }

    public init() {}

    public static func sanitizeAppliedRules(
        llmRuleIDs: [String],
        snapshot: InstinctSnapshot,
        now: Date = Date(),
        sessionID: String? = nil
    ) -> [AttributionPill] {
        let activeCandidates = InstinctReducer.activeInstincts(
            in: snapshot,
            now: now,
            sessionID: sessionID
        )
        return AppliedRuleSanitizer.sanitize(
            llmRuleIDs: llmRuleIDs,
            candidateRules: activeCandidates
        )
    }

    public static func makeAttributedAdvice(
        recommendation: TrainingRecommendation,
        snapshot: InstinctSnapshot,
        now: Date = Date(),
        sessionID: String? = nil
    ) -> AttributedTrainingAdvice {
        let pills = sanitizeAppliedRules(
            llmRuleIDs: recommendation.appliedRuleIDs,
            snapshot: snapshot,
            now: now,
            sessionID: sessionID
        )
        let sanitizedRecommendation = TrainingRecommendation(
            title: recommendation.title,
            muscleGroups: recommendation.muscleGroups,
            exercises: recommendation.exercises,
            reasoning: recommendation.reasoning,
            appliedRuleIDs: pills.map(\.id)
        )
        return AttributedTrainingAdvice(
            recommendation: sanitizedRecommendation,
            attributionPills: pills
        )
    }

    public func chat(messages: [ChatMessage], model: String?) async throws -> ChatResponse {
        #if canImport(FoundationModels)
        guard #available(iOS 26, macOS 26, *) else {
            throw AIServiceError.noProviderAvailable
        }
        return try await performChat(messages: messages)
        #else
        throw AIServiceError.noProviderAvailable
        #endif
    }

    public func chatStream(messages: [ChatMessage], model: String?) -> AsyncThrowingStream<ChatStreamChunk, Error> {
        #if canImport(FoundationModels)
        guard #available(iOS 26, macOS 26, *) else {
            return AsyncThrowingStream { $0.finish(throwing: AIServiceError.noProviderAvailable) }
        }
        return performChatStream(messages: messages)
        #else
        return AsyncThrowingStream { $0.finish(throwing: AIServiceError.noProviderAvailable) }
        #endif
    }
}

// MARK: - FoundationModels Implementation

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
@Generable
public struct StructuredTrainingAdviceOutput: Sendable {
    @Guide(description: "Short workout recommendation headline.")
    public var title: String

    @Guide(description: "Target muscle group identifiers: chest, back, shoulders, legs, arms, core, or fullBody.")
    public var muscleGroups: [String]

    @Guide(description: "Recommended exercise names for today's session.")
    public var exercises: [String]

    @Guide(description: "Concise coaching rationale without disclosing raw health numbers.")
    public var reasoning: String

    @Guide(description: "Exact IDs of active user instincts from fetchUserInstincts that influenced this recommendation.")
    public var appliedRuleIDs: [String]
}

extension AppleIntelligenceProvider {

    @available(iOS 26, macOS 26, *)
    public func generateStructuredTrainingAdvice(
        prompt: String,
        instructions: String?,
        instinctSnapshot: InstinctSnapshot,
        sessionID: String? = nil,
        now: Date = Date()
    ) async throws -> AttributedTrainingAdvice {
        guard Self.isAvailable else {
            throw AIServiceError.noProviderAvailable
        }
        let tool = FetchUserInstinctsTool(snapshot: instinctSnapshot)
        let formattedInstincts = PromptInstinctFormatter.formatTopActive(
            instinctSnapshot,
            now: now,
            sessionID: sessionID,
            limit: 3,
            maxCharacters: 240
        )
        let combinedInstructions = Self.mergeInstructions(instructions, formattedInstincts: formattedInstincts)
        let session = LanguageModelSession(tools: [tool], instructions: combinedInstructions)
        let response = try await session.respond(to: prompt, generating: StructuredTrainingAdviceOutput.self)
        let output = response.content
        let rawRecommendation = TrainingRecommendation(
            title: output.title,
            muscleGroups: output.muscleGroups,
            exercises: output.exercises,
            reasoning: output.reasoning,
            appliedRuleIDs: output.appliedRuleIDs
        )
        return Self.makeAttributedAdvice(
            recommendation: rawRecommendation,
            snapshot: instinctSnapshot,
            now: now,
            sessionID: sessionID
        )
    }

    @available(iOS 26, macOS 26, *)
    private func performChat(messages: [ChatMessage]) async throws -> ChatResponse {
        let (instructions, prompt) = Self.formatMessages(messages)
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: prompt)

        return ChatResponse(content: response.content, model: "apple-intelligence")
    }

    @available(iOS 26, macOS 26, *)
    private func performChatStream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatStreamChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (instructions, prompt) = Self.formatMessages(messages)
                    let session = LanguageModelSession(instructions: instructions)
                    let stream = session.streamResponse(to: prompt)
                    var previousContent = ""

                    for try await snapshot in stream {
                        let currentContent = snapshot.content
                        let delta = String(currentContent.dropFirst(previousContent.count))
                        if !delta.isEmpty {
                            continuation.yield(ChatStreamChunk(content: delta))
                        }
                        previousContent = currentContent
                    }

                    continuation.yield(ChatStreamChunk(content: "", isFinished: true))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
}
#endif

// MARK: - Message Formatting

extension AppleIntelligenceProvider {

    static func mergeInstructions(_ base: String?, formattedInstincts: String) -> String? {
        let trimmedInstincts = formattedInstincts.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInstincts.isEmpty else { return base }
        let block = "Active user preferences:\n\(trimmedInstincts)"
        guard let base, !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return block
        }
        return "\(base)\n\n\(block)"
    }

    static func formatMessages(_ messages: [ChatMessage]) -> (instructions: String?, prompt: String) {
        let systemParts = messages.filter { $0.role == "system" }.map(\.content)
        let conversationMessages = messages.filter { $0.role != "system" }

        let instructions: String? = systemParts.isEmpty ? nil : systemParts.joined(separator: "\n")

        if conversationMessages.count == 1, conversationMessages[0].role == "user" {
            return (instructions, conversationMessages[0].content)
        }

        let prompt = conversationMessages
            .map { "\($0.role): \($0.content)" }
            .joined(separator: "\n")

        return (instructions, prompt.isEmpty ? "" : prompt)
    }
}
