import Foundation
import VitalModels

/// Lightweight in-memory search alias index loaded from `exercises-catalog.json`.
/// Avoids any SwiftData `Exercise` schema change while letting users search
/// bilingual gym vocabulary (grips, attachments, equipment synonyms).
struct ExerciseSearchAliasIndex: Sendable {
    private let keywordsByPresetID: [String: [String]]
    private let equipmentKeywords: [Equipment: [String]]
    private let synonymMap: [String: [String]]

    static let shared: ExerciseSearchAliasIndex = loadFromBundle()

    static let empty = ExerciseSearchAliasIndex(
        keywordsByPresetID: [:],
        equipmentKeywords: [:],
        synonymGroups: []
    )

    init(
        keywordsByPresetID: [String: [String]],
        equipmentKeywords: [Equipment: [String]],
        synonymGroups: [[String]]
    ) {
        self.keywordsByPresetID = keywordsByPresetID
        self.equipmentKeywords = equipmentKeywords

        var map: [String: [String]] = [:]
        for group in synonymGroups {
            let normalizedGroup = group
                .map { Self.normalize($0) }
                .filter { !$0.isEmpty }
            guard normalizedGroup.count > 1 else { continue }
            for term in normalizedGroup {
                var existing = map[term] ?? []
                for candidate in normalizedGroup where !existing.contains(candidate) {
                    existing.append(candidate)
                }
                map[term] = existing
            }
        }
        self.synonymMap = map
    }

    init(catalogData: Data) throws {
        let catalog = try JSONDecoder().decode(ExerciseSeeder.ExerciseCatalog.self, from: catalogData)

        var byID: [String: [String]] = [:]
        byID.reserveCapacity(catalog.exercises.count)
        for dto in catalog.exercises {
            if let keywords = dto.searchKeywords, !keywords.isEmpty {
                byID[dto.id] = keywords
            }
        }

        var byEquipment: [Equipment: [String]] = [:]
        if let rawEquipmentKeywords = catalog.equipmentKeywords {
            for (rawKey, keywords) in rawEquipmentKeywords where !keywords.isEmpty {
                if let equipment = Equipment(rawValue: rawKey) {
                    byEquipment[equipment] = keywords
                }
            }
        }

        self.init(
            keywordsByPresetID: byID,
            equipmentKeywords: byEquipment,
            synonymGroups: catalog.searchSynonymGroups ?? []
        )
    }

    static func loadFromBundle(_ bundle: Bundle = .main) -> ExerciseSearchAliasIndex {
        guard let url = bundle.url(
            forResource: ExerciseSeeder.catalogResourceName,
            withExtension: "json"
        ),
              let data = try? Data(contentsOf: url),
              let index = try? ExerciseSearchAliasIndex(catalogData: data) else {
            return .empty
        }
        return index
    }

    func matches(
        query: String,
        nameEn: String,
        nameZh: String,
        equipment: Equipment,
        presetId: String?
    ) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if nameEn.localizedCaseInsensitiveContains(trimmed)
            || nameZh.localizedCaseInsensitiveContains(trimmed) {
            return true
        }

        let normalizedQuery = Self.normalize(trimmed)
        let candidateTerms = synonymMap[normalizedQuery] ?? [normalizedQuery]

        let presetKeywords = presetId.flatMap { keywordsByPresetID[$0] } ?? []
        let equipKeywords = equipmentKeywords[equipment] ?? []

        for term in candidateTerms {
            if term != normalizedQuery {
                if nameEn.localizedCaseInsensitiveContains(term)
                    || nameZh.localizedCaseInsensitiveContains(term) {
                    return true
                }
            }
            if presetKeywords.contains(where: { $0.localizedCaseInsensitiveContains(term) }) {
                return true
            }
            if equipKeywords.contains(where: { $0.localizedCaseInsensitiveContains(term) }) {
                return true
            }
        }

        return false
    }

    private static func normalize(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}
