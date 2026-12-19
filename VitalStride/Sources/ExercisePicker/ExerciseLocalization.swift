import Foundation
import Synchronization
import VitalModels

/// Loads compiled `Exercises.strings` localization tables (generated from
/// `Exercises.xcstrings`) for bilingual seeding, search parity, and system-locale display.
///
/// Uses explicit `.lproj/Exercises.strings` plist lookups rather than
/// `String(localized:locale:)` because Foundation's `locale` parameter does not
/// switch `.lproj` bundles at runtime for cross-language snapshots.
enum ExerciseLocalization {
    static let tableName = "Exercises"
    static let englishLocalization = "en"
    static let simplifiedChineseLocalization = "zh-Hans"

    struct BilingualTables: Sendable {
        let en: [String: String]
        let zhHans: [String: String]
    }

    private struct TableCacheKey: Hashable, Sendable {
        let bundlePath: String
        let localization: String
    }

    private struct PresetMapEntry: Decodable {
        let id: String
        let nameKey: String?
    }

    private struct PresetMapEnvelope: Decodable {
        let exercises: [PresetMapEntry]
    }

    private static let tableCache = Mutex<[TableCacheKey: [String: String]]>([:])
    private static let presetNameKeyCache = Mutex<[String: [String: String]]>([:])

    /// Returns the full key-to-string dictionary from `<localization>.lproj/Exercises.strings`.
    static func localizedTable(
        language: String,
        bundle: Bundle = .main
    ) -> [String: String] {
        let key = TableCacheKey(
            bundlePath: bundle.bundleURL.standardizedFileURL.path,
            localization: language
        )
        if let cached = tableCache.withLock({ $0[key] }) {
            return cached
        }

        guard let url = bundle.url(
            forResource: tableName,
            withExtension: "strings",
            subdirectory: nil,
            localization: language
        ) else {
            return [:]
        }

        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ),
              let table = plist as? [String: String] else {
            return [:]
        }

        tableCache.withLock { $0[key] = table }
        return table
    }

    static func loadBilingualTables(bundle: Bundle = .main) -> BilingualTables {
        BilingualTables(
            en: localizedTable(language: englishLocalization, bundle: bundle),
            zhHans: localizedTable(language: simplifiedChineseLocalization, bundle: bundle)
        )
    }

    /// Resolves both English and Simplified Chinese display names for a catalog `nameKey`.
    /// Returns `nil` if either language is missing or empty.
    static func resolveBilingualNames(
        forNameKey nameKey: String,
        bundle: Bundle = .main
    ) -> (en: String, zhHans: String)? {
        let tables = loadBilingualTables(bundle: bundle)
        guard let rawEn = tables.en[nameKey],
              let rawZh = tables.zhHans[nameKey] else {
            return nil
        }
        let en = rawEn.trimmingCharacters(in: .whitespacesAndNewlines)
        let zh = rawZh.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !en.isEmpty, !zh.isEmpty else {
            return nil
        }
        return (en, zh)
    }

    /// Resolves a catalog `nameKey` using Apple's system-locale `Exercises` string table,
    /// falling back to `fallback` when the key is missing or resolves back to the raw key.
    static func displayName(
        forNameKey nameKey: String,
        fallback: String,
        bundle: Bundle = .main
    ) -> String {
        let trimmedKey = nameKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return fallback
        }
        let localized = String(
            localized: String.LocalizationValue(trimmedKey),
            table: tableName,
            bundle: bundle
        )
        if localized.isEmpty || localized == trimmedKey {
            return fallback
        }
        return localized
    }

    /// Resolves a display name for an `Exercise`.
    /// - Custom exercises (`isCustom == true`), retired presets, and unknown keys gracefully
    ///   fall back to the persisted `exercise.localizedName`.
    /// - Known catalog presets resolve via Apple's native `Exercises` String Catalog table.
    static func displayName(
        for exercise: Exercise,
        nameKeyByPresetID: [String: String]? = nil,
        bundle: Bundle = .main
    ) -> String {
        guard !exercise.isCustom,
              let presetID = exercise.presetId,
              !presetID.isEmpty else {
            return exercise.localizedName
        }
        let lookupMap = nameKeyByPresetID ?? presetNameKeyMap(bundle: bundle)
        guard let nameKey = lookupMap[presetID] else {
            return exercise.localizedName
        }
        return displayName(
            forNameKey: nameKey,
            fallback: exercise.localizedName,
            bundle: bundle
        )
    }

    /// Returns a cached `[presetId: nameKey]` map loaded from the bundle's catalog JSON.
    static func presetNameKeyMap(bundle: Bundle = .main) -> [String: String] {
        let cacheKey = bundle.bundleURL.standardizedFileURL.path
        if let cached = presetNameKeyCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        guard let url = bundle.url(
            forResource: ExerciseSeeder.catalogResourceName,
            withExtension: "json"
        ),
              let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(PresetMapEnvelope.self, from: data) else {
            return [:]
        }
        var map: [String: String] = [:]
        map.reserveCapacity(envelope.exercises.count)
        for entry in envelope.exercises {
            if let nameKey = entry.nameKey, !nameKey.isEmpty {
                map[entry.id] = nameKey
            }
        }
        presetNameKeyCache.withLock { $0[cacheKey] = map }
        return map
    }
}
