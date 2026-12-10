import Foundation

public struct TrainingRecommendation: Codable, Sendable, Equatable {
    public let title: String
    public let muscleGroups: [String]
    public let exercises: [String]
    public let reasoning: String
    public let appliedRuleIDs: [String]

    public init(
        title: String,
        muscleGroups: [String],
        exercises: [String],
        reasoning: String,
        appliedRuleIDs: [String] = []
    ) {
        self.title = title
        self.muscleGroups = muscleGroups
        self.exercises = exercises
        self.reasoning = reasoning
        self.appliedRuleIDs = appliedRuleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case muscleGroups
        case exercises
        case reasoning
        case appliedRuleIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        muscleGroups = try container.decode([String].self, forKey: .muscleGroups)
        exercises = try container.decode([String].self, forKey: .exercises)
        reasoning = try container.decode(String.self, forKey: .reasoning)
        appliedRuleIDs = try container.decodeIfPresent([String].self, forKey: .appliedRuleIDs) ?? []
    }
}
