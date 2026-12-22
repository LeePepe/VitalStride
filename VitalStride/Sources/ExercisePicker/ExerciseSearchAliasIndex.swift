import Foundation
import OSLog
import VitalModels

/// Lightweight in-memory search alias index loaded from `exercises-search-aliases.json`
/// (with fallback compatibility for monolithic catalog JSON payloads).
/// Avoids any SwiftData `Exercise` schema change while letting users search
/// bilingual gym vocabulary (grips, attachments, equipment synonyms).
struct ExerciseSearchAliasIndex: Sendable {
    private static let logger = Logger(subsystem: "com.vitalstride", category: "ExerciseSearchAliasIndex")

    enum LoadError: Error, Equatable, Sendable {
        case invalidVersion(String)
        case missingRequiredField(String)
    }

    static let supportedSidecarVersions: Set<String> = ["8", "9", "10"]

    private struct SearchAliasesDTO: Decodable {
        let version: String
        let equipmentKeywords: [String: [String]]
        let searchSynonymGroups: [[String]]
        let keywordsByPresetID: [String: [String]]
    }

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

    init(aliasesData: Data) throws {
        let dto = try JSONDecoder().decode(SearchAliasesDTO.self, from: aliasesData)
        let normalizedVersion = dto.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.supportedSidecarVersions.contains(normalizedVersion) else {
            throw LoadError.invalidVersion(dto.version)
        }

        var byID: [String: [String]] = [:]
        byID.reserveCapacity(dto.keywordsByPresetID.count)
        for (rawPresetID, keywords) in dto.keywordsByPresetID {
            let presetID = rawPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !presetID.isEmpty else { continue }
            let cleanedKeywords = keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleanedKeywords.isEmpty {
                byID[presetID] = cleanedKeywords
            }
        }

        var byEquipment: [Equipment: [String]] = [:]
        for (rawKey, keywords) in dto.equipmentKeywords {
            guard let equipment = Equipment(rawValue: rawKey) else { continue }
            let cleanedKeywords = keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleanedKeywords.isEmpty {
                byEquipment[equipment] = cleanedKeywords
            }
        }

        let cleanedSynonymGroups: [[String]] = dto.searchSynonymGroups.compactMap { group in
            let normalized = group
                .map { Self.normalize($0) }
                .filter { !$0.isEmpty }
            return normalized.count > 1 ? normalized : nil
        }

        guard !byEquipment.isEmpty else {
            throw LoadError.missingRequiredField("equipmentKeywords")
        }
        guard !cleanedSynonymGroups.isEmpty else {
            throw LoadError.missingRequiredField("searchSynonymGroups")
        }
        guard !byID.isEmpty else {
            throw LoadError.missingRequiredField("keywordsByPresetID")
        }

        self.init(
            keywordsByPresetID: byID,
            equipmentKeywords: byEquipment,
            synonymGroups: cleanedSynonymGroups
        )
    }

    static func loadFromBundle(_ bundle: Bundle = .main) -> ExerciseSearchAliasIndex {
        if let aliasesURL = bundle.url(
            forResource: ExerciseSeeder.searchAliasesResourceName,
            withExtension: "json"
        ) {
            do {
                let aliasesData = try Data(contentsOf: aliasesURL)
                return try ExerciseSearchAliasIndex(aliasesData: aliasesData)
            } catch {
                logger.error("Failed to load exercises-search-aliases.json: \(type(of: error))")
                return loadLegacyMonolithicCatalogIfPresent(bundle: bundle)
            }
        }
        return loadLegacyMonolithicCatalogIfPresent(bundle: bundle)
    }

    private static func loadLegacyMonolithicCatalogIfPresent(bundle: Bundle) -> ExerciseSearchAliasIndex {
        guard let url = bundle.url(
            forResource: ExerciseSeeder.catalogResourceName,
            withExtension: "json"
        ) else {
            logger.error("exercises-search-aliases.json not found in bundle")
            return .empty
        }
        do {
            let data = try Data(contentsOf: url)
            let catalog = try JSONDecoder().decode(ExerciseSeeder.ExerciseCatalog.self, from: data)
            if ExerciseSeeder.isLocalizedCatalogVersion(catalog.version) {
                logger.error("exercises-search-aliases.json unavailable for catalog v\(catalog.version); search aliases disabled")
                return .empty
            }
            return try ExerciseSearchAliasIndex(catalogData: data)
        } catch {
            logger.error("Failed to load legacy catalog search aliases: \(type(of: error))")
            return .empty
        }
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
