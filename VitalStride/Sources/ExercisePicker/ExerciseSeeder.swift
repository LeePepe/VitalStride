import Foundation
import OSLog
import SwiftData
import VitalModels

enum ExerciseSeeder {
    private static let logger = Logger(subsystem: "com.vitalstride", category: "ExerciseSeeder")
    private static let upstreamSource = "hasaneyldrm/exercises-dataset"
    private static let vitalStrideSource = "vitalstride"
    private static let validatedCatalogVersions: Set<String> = ["5", "6", "7", "8", "9", "10"]
    private static let pruningCatalogVersions: Set<String> = ["6", "7", "8", "9", "10"]
    private static let vitalStrideEquipmentSyncVersions: Set<String> = ["7", "8", "9", "10"]
    private static let mediaKeySyncVersions: Set<String> = ["8", "9", "10"]
    private static let splitSourceDataVersions: Set<String> = ["7", "8", "9", "10"]
    private static let requiredInstructionLanguages: Set<String> = ["en", "es", "fr", "hi", "it", "ko", "pl", "ru", "tr", "zh"]
    static let currentCatalogVersion = "10"
    static let expectedPresetCount = 340
    static let catalogResourceName = "exercises-catalog"
    static let searchAliasesResourceName = "exercises-search-aliases"
    static let sourceDataResourceName = "exercises-source-data"

    static func isLocalizedCatalogVersion(_ version: String) -> Bool {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numeric = Int(trimmed) else { return false }
        return numeric >= 9
    }
    private static let boundedV5ChineseNameIDs: Set<String> = [
        "bb6fc1a3-3e20-557f-99ff-60748b8e9e4e",
        "965212cf-b562-5e0b-b3c5-6af8c49b3562",
        "f277a5ec-4f64-5a57-a4dd-f825573bcd06",
        "3a42aaea-1d48-5332-bbc1-a31fba717b97",
        "85b5e236-656e-510d-9eb1-754f32a2e6b8",
        "b559a6f2-e257-5c16-9871-476c26d4eacb",
        "7c5349ea-6e2c-5a21-8b2f-614bdb7e27c5",
        "15eedfc8-e571-5189-8d34-f945fef183b6",
    ]

    static let seedVersionKey = "com.vitalstride.exerciseSeedVersion"
    static let seedPresetCountKey = "com.vitalstride.exerciseSeedPresetCount"
    static let seedStoreIdentifierKey = "com.vitalstride.exerciseSeedStoreIdentifier"
    static let seedPresetIDsKey = "com.vitalstride.exerciseSeedPresetIDs"
    static let seedMediaPresetIDsKey = "com.vitalstride.exerciseSeedMediaPresetIDs"
    static let seedMediaKeysByPresetIDKey = "com.vitalstride.exerciseSeedMediaKeysByPresetID"
    static let seedAppliedMediaKeysByStoreKey = "com.vitalstride.exerciseSeedAppliedMediaKeysByStore"
    private static let retiredCatalogMediaKeysByPresetID: [String: Set<String>] = [
        "1298bc08-d1f2-5836-a923-81f4c2e019fa": ["0756-CqhoytW"],
        "550e8400-e29b-41d4-a716-446655440017": ["0606-aaXr7ld"],
        "550e8400-e29b-41d4-a716-446655440076": ["0334-DsgkuIt"],
        "550e8400-e29b-41d4-a716-446655440087": ["0979-9pa4H5m"],
        "550e8400-e29b-41d4-a716-446655440088": ["0972-tZkGYZ9"],
        "550e8400-e29b-41d4-a716-446655440090": ["3544-5VXmnV5"],
        "550e8400-e29b-41d4-a716-446655440093": ["0648-SiWCcTN"],
        "550e8400-e29b-41d4-a716-446655440094": ["1700-FS63wTN"],
        "550e8400-e29b-41d4-a716-446655440095": ["0551-Ha7SZ3y"],
        "550e8400-e29b-41d4-a716-446655440106": ["0662-I4hDWkc"],
        "550e8400-e29b-41d4-a716-446655440112": ["0025-EIeI8Vf"],
        "550e8400-e29b-41d4-a716-446655440113": ["0289-SpYC0Kp"],
        "550e8400-e29b-41d4-a716-446655440114": ["0340-7gdLIXa"],
        "550e8400-e29b-41d4-a716-446655440118": ["1262-w4dLzSx"],
        "550e8400-e29b-41d4-a716-446655440127": ["0047-3TZduzM"],
        "550e8400-e29b-41d4-a716-446655440130": ["0818-rkg41Fb"],
        "550e8400-e29b-41d4-a716-446655440131": ["0673-ecpY0rH"],
        "550e8400-e29b-41d4-a716-446655440135": ["1313-oROuvrX"],
        "550e8400-e29b-41d4-a716-446655440146": ["3541-PbzNu7c"],
        "550e8400-e29b-41d4-a716-446655440152": ["0293-BJ0Hz5L"],
        "550e8400-e29b-41d4-a716-446655440153": ["0027-eZyBC3j"],
        "550e8400-e29b-41d4-a716-446655440164": ["0091-kTbSH9h"],
        "550e8400-e29b-41d4-a716-446655440165": ["0041-b2Uoz54"],
        "550e8400-e29b-41d4-a716-446655440166": ["0546-BkxB8LW"],
        "550e8400-e29b-41d4-a716-446655440168": ["0546-BkxB8LW"],
        "550e8400-e29b-41d4-a716-446655440171": ["0383-EAs3xL9"],
        "550e8400-e29b-41d4-a716-446655440172": ["0376-c9MnDRp"],
        "550e8400-e29b-41d4-a716-446655440174": ["0162-u2X71Np"],
        "550e8400-e29b-41d4-a716-446655440181": ["1436-Gnfo4FM"],
        "550e8400-e29b-41d4-a716-446655440186": ["0743-Qa55kX1"],
        "550e8400-e29b-41d4-a716-446655440189": ["3543-wfotm7S"],
        "550e8400-e29b-41d4-a716-446655440192": ["1410-py1HSzx"],
        "550e8400-e29b-41d4-a716-446655440193": ["0710-7WaDzyL"],
        "550e8400-e29b-41d4-a716-446655440196": ["3193-Vvwjz6N"],
        "550e8400-e29b-41d4-a716-446655440208": ["1757-gKozT8X"],
        "550e8400-e29b-41d4-a716-446655440213": ["0624-sVQCCeG"],
        "550e8400-e29b-41d4-a716-446655440215": ["1675-6sMAmNv"],
        "550e8400-e29b-41d4-a716-446655440217": ["0190-YTur5nR"],
        "550e8400-e29b-41d4-a716-446655440231": ["2186-CQHoDm0"],
        "550e8400-e29b-41d4-a716-446655440241": ["0190-YTur5nR"],
        "550e8400-e29b-41d4-a716-446655440242": ["1761-BaE7O6U"],
        "550e8400-e29b-41d4-a716-446655440244": ["3303-pQ0Mx1Z"],
        "550e8400-e29b-41d4-a716-446655440246": ["1014-H6ETwO9"],
        "550e8400-e29b-41d4-a716-446655440251": ["0979-9pa4H5m"],
        "550e8400-e29b-41d4-a716-446655440262": ["0243-aVs3BR3"],
        "550e8400-e29b-41d4-a716-446655440272": ["0067-xHKN2s8"],
        "550e8400-e29b-41d4-a716-446655440273": ["0028-SGY8Zui"],
        "550e8400-e29b-41d4-a716-446655440274": ["0776-dG5Smob"],
        "550e8400-e29b-41d4-a716-446655440278": ["0295-7Hg55JG"],
        "550e8400-e29b-41d4-a716-446655440286": ["1374-iPm26QU"],
        "550e8400-e29b-41d4-a716-446655440291": ["0521-b9kqlBy"],
        "550e8400-e29b-41d4-a716-446655440292": ["0648-SiWCcTN"],
        "550e8400-e29b-41d4-a716-446655440293": ["0431-aXtJhlg"],
        "550e8400-e29b-41d4-a716-446655440303": ["0213-pwt0pnM"],
        "550e8400-e29b-41d4-a716-446655440306": ["0861-fUBheHs"],
        "550e8400-e29b-41d4-a716-446655440307": ["0155-0CXGHya"],
        "550e8400-e29b-41d4-a716-446655440308": ["0188-xLYSdtg"],
        "550e8400-e29b-41d4-a716-446655440309": ["1265-GKEH6jj"],
        "550e8400-e29b-41d4-a716-446655440316": ["0178-goJ6ezq"],
        "550e8400-e29b-41d4-a716-446655440317": ["0162-u2X71Np"],
        "550e8400-e29b-41d4-a716-446655440324": ["0710-7WaDzyL"],
        "f1b2e5c0-a086-5231-9dcd-828ded8ec72d": ["0852-JZuApnB"],
    ]

    enum SeedError: Error, Equatable {
        case duplicateExerciseID(String)
        case duplicateUpstreamSourceID(String)
        case missingSource(String)
        case unknownSource(String)
        case missingSourceData(String)
        case invalidInstructionLanguages(String)
        case invalidInstructionSteps(String)
        case emptyInstruction(String)
        case emptyInstructionSteps(String)
        case invalidPrimaryMuscles(String)
        case invalidSecondaryMuscles(String)
        case missingNameKey(String)
        case unexpectedInlineNames(String)
        case missingInlineNames(String)
        case missingLocalizedName(id: String, nameKey: String, language: String)
    }

    struct ExerciseCatalog: Decodable {
        let version: String
        let exercises: [ExerciseDTO]
        let equipmentKeywords: [String: [String]]?
        let searchSynonymGroups: [[String]]?
    }

    struct ExerciseDTO: Decodable {
        let id: String
        let nameKey: String?
        let nameEn: String?
        let nameZh: String?
        let muscleGroup: MuscleGroup
        let equipment: Equipment
        let primaryMuscles: [String]
        let secondaryMuscles: [String]
        let defaultWeightLow: Double?
        let defaultWeightMid: Double?
        let defaultWeightHigh: Double?
        let mediaKey: String?
        let legacyNames: [String]?
        let searchKeywords: [String]?
        let source: String?
        let sourceData: ExerciseSourceDTO?
    }

    private struct ResolvedExerciseDTO {
        let id: String
        let nameKey: String?
        let nameEn: String
        let nameZh: String
        let muscleGroup: MuscleGroup
        let equipment: Equipment
        let primaryMuscles: [String]
        let secondaryMuscles: [String]
        let defaultWeightLow: Double?
        let defaultWeightMid: Double?
        let defaultWeightHigh: Double?
        let mediaKey: String?
        let legacyNames: [String]?
        let searchKeywords: [String]?
        let source: String?
        let sourceData: ExerciseSourceDTO?
    }

    struct ExerciseSourceDTO: Decodable {
        let id: String
        let name: String
        let category: String
        let bodyPart: String
        let equipment: String
        let target: String
        let muscleGroup: String
        let secondaryMuscles: [String]
        let instructions: [String: String]
        let instructionSteps: [String: [String]]
        let mediaID: String
        let image: String
        let gifURL: String
        let attribution: String
        let createdAt: String

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case category
            case bodyPart = "body_part"
            case equipment
            case target
            case muscleGroup = "muscle_group"
            case secondaryMuscles = "secondary_muscles"
            case instructions
            case instructionSteps = "instruction_steps"
            case mediaID = "media_id"
            case image
            case gifURL = "gif_url"
            case attribution
            case createdAt = "created_at"
        }
    }

    static func seedIfNeeded(
        context: ModelContext,
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main
    ) {
        if canShortCircuitColdStart(context: context, userDefaults: userDefaults) {
            logger.debug("Seed short-circuited: version \(currentCatalogVersion) already populated")
            return
        }
        guard let url = bundle.url(forResource: catalogResourceName, withExtension: "json") else {
            logger.error("exercises-catalog.json not found in bundle")
            return
        }
        do {
            let data = try Data(contentsOf: url)
            try seed(context: context, userDefaults: userDefaults, catalogData: data, bundle: bundle)
        } catch {
            logger.error("Seed failed: \(type(of: error))")
        }
    }

    static func canShortCircuitColdStart(
        context: ModelContext,
        userDefaults: UserDefaults
    ) -> Bool {
        guard userDefaults.string(forKey: seedVersionKey) == currentCatalogVersion else {
            return false
        }
        let currentStoreID = storeIdentifier(for: context)
        guard userDefaults.string(forKey: seedStoreIdentifierKey) == currentStoreID else {
            return false
        }
        guard let expectedIDsArray = userDefaults.stringArray(forKey: seedPresetIDsKey),
              !expectedIDsArray.isEmpty else {
            return false
        }
        let expectedIDs = Set(expectedIDsArray)
        let recordedCount = userDefaults.integer(forKey: seedPresetCountKey)
        let minimumExpected = recordedCount > 0 ? recordedCount : expectedPresetCount
        guard expectedIDs.count >= minimumExpected else {
            return false
        }
        guard let expectedMediaKeysByID = userDefaults.dictionary(forKey: seedMediaKeysByPresetIDKey) as? [String: String] else {
            return false
        }
        let appliedMediaKeysByPresetID = appliedCatalogMediaKeys(
            for: currentStoreID,
            userDefaults: userDefaults
        )
        let knownCatalogMediaKeys = Set(expectedMediaKeysByID.values)

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        guard let existingPresets = try? context.fetch(descriptor) else {
            return false
        }

        var seenActiveIDs = Set<String>()
        for exercise in existingPresets {
            guard let presetID = exercise.presetId else { continue }
            if expectedIDs.contains(presetID) {
                // Duplicate active preset row (e.g. CloudKit merge) requires full seed/repair path.
                if !seenActiveIDs.insert(presetID).inserted {
                    return false
                }
                let canonicalMediaKey = expectedMediaKeysByID[presetID]
                if needsCatalogMediaKeySync(
                    existing: exercise.mediaKey,
                    canonical: canonicalMediaKey,
                    presetID: presetID,
                    appliedMediaKeysByPresetID: appliedMediaKeysByPresetID,
                    knownCatalogMediaKeys: knownCatalogMediaKeys
                ) {
                    return false
                }
            } else if pruningCatalogVersions.contains(currentCatalogVersion) {
                // Unpruned retired preset without references requires pruning pass.
                if (exercise.workoutExercises ?? []).isEmpty
                    && (exercise.templateExercises ?? []).isEmpty {
                    return false
                }
            }
        }

        return seenActiveIDs == expectedIDs
    }

    static func isCatalogManagedMediaKey(
        _ mediaKey: String,
        for presetID: String,
        appliedMediaKeysByPresetID: [String: String],
        knownCatalogMediaKeys: Set<String>
    ) -> Bool {
        if appliedMediaKeysByPresetID[presetID] == mediaKey {
            return true
        }
        if retiredCatalogMediaKeysByPresetID[presetID]?.contains(mediaKey) == true {
            return true
        }
        return knownCatalogMediaKeys.contains(mediaKey)
    }

    static func appliedCatalogMediaKeys(
        for storeID: String,
        userDefaults: UserDefaults
    ) -> [String: String] {
        let byStore = userDefaults.dictionary(forKey: seedAppliedMediaKeysByStoreKey) as? [String: [String: String]]
        return byStore?[storeID] ?? [:]
    }

    private static func needsCatalogMediaKeySync(
        existing: String?,
        canonical: String?,
        presetID: String,
        appliedMediaKeysByPresetID: [String: String],
        knownCatalogMediaKeys: Set<String>
    ) -> Bool {
        guard let existing, !existing.isEmpty else {
            return canonical != nil
        }
        guard isCatalogManagedMediaKey(
            existing,
            for: presetID,
            appliedMediaKeysByPresetID: appliedMediaKeysByPresetID,
            knownCatalogMediaKeys: knownCatalogMediaKeys
        ) else {
            return false
        }
        return existing != canonical
    }

    static func storeIdentifier(for context: ModelContext) -> String {
        let configs = context.container.configurations
        let persistentURLs = configs
            .filter { !$0.isStoredInMemoryOnly }
            .map { $0.url.standardizedFileURL.path }
            .sorted()
        if !persistentURLs.isEmpty {
            return "file:" + persistentURLs.joined(separator: "|")
        }
        return "memory:\(ObjectIdentifier(context.container).hashValue)"
    }

    private static func persistSeedStamp(
        catalog: ExerciseCatalog,
        context: ModelContext,
        userDefaults: UserDefaults
    ) {
        let catalogIDs = catalog.exercises.map(\.id)
        let mediaIDs = catalog.exercises.compactMap { dto -> String? in
            guard let mediaKey = dto.mediaKey, !mediaKey.isEmpty else { return nil }
            return dto.id
        }
        let mediaKeysByID = Dictionary(
            catalog.exercises.compactMap { dto -> (String, String)? in
                guard let mediaKey = dto.mediaKey, !mediaKey.isEmpty else { return nil }
                return (dto.id, mediaKey)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let currentStoreID = storeIdentifier(for: context)
        userDefaults.set(catalog.version, forKey: seedVersionKey)
        userDefaults.set(Set(catalogIDs).count, forKey: seedPresetCountKey)
        userDefaults.set(currentStoreID, forKey: seedStoreIdentifierKey)
        userDefaults.set(catalogIDs, forKey: seedPresetIDsKey)
        userDefaults.set(mediaIDs, forKey: seedMediaPresetIDsKey)
        userDefaults.set(mediaKeysByID, forKey: seedMediaKeysByPresetIDKey)
        if mediaKeySyncVersions.contains(catalog.version) {
            var appliedByStore = (userDefaults.dictionary(forKey: seedAppliedMediaKeysByStoreKey) as? [String: [String: String]]) ?? [:]
            appliedByStore[currentStoreID] = mediaKeysByID
            userDefaults.set(appliedByStore, forKey: seedAppliedMediaKeysByStoreKey)
        }
    }

    static func seed(
        context: ModelContext,
        userDefaults: UserDefaults,
        catalogData: Data,
        sourceData: Data? = nil,
        bundle: Bundle = .main
    ) throws {
        try seed(
            context: context,
            userDefaults: userDefaults,
            catalogData: catalogData,
            sourceData: sourceData,
            bundle: bundle,
            save: { try $0.save() }
        )
    }

    static func seed(
        context: ModelContext,
        userDefaults: UserDefaults,
        catalogData: Data,
        sourceData: Data? = nil,
        bundle: Bundle = .main,
        save: (ModelContext) throws -> Void
    ) throws {
        let storedVersion = userDefaults.string(forKey: seedVersionKey)
        let catalog = try JSONDecoder().decode(ExerciseCatalog.self, from: catalogData)
        let externalSourceDataByID = try sourceData.map {
            try JSONDecoder().decode([String: ExerciseSourceDTO].self, from: $0)
        }
        try validateCatalogIfNeeded(catalog, externalSourceDataByID: externalSourceDataByID)
        let resolvedDTOs = try resolveCatalogDTOs(catalog: catalog, bundle: bundle)
        let catalogIDs = Set(resolvedDTOs.map(\.id))

        do {
            var migratedExistingPresets = false
            if storedVersion == nil {
                migratedExistingPresets = try migrateExistingPresets(context: context, dtos: resolvedDTOs)
            }

            // Run before the same-version fast path so existing installations
            // and later CloudKit arrivals receive narrowly scoped corrections.
            let deduplicatedActivePresets = try deduplicateActivePresets(
                context: context,
                catalog: catalog,
                userDefaults: userDefaults
            )
            let repairedCalfMuscles = try repairCalfRaiseMuscles(context: context, catalog: catalog)
            let repairedChineseNames = try repairBoundedV5ChineseNames(
                context: context,
                version: catalog.version,
                dtos: resolvedDTOs
            )
            let repairedVitalStrideEquipment = try syncVitalStrideEquipment(context: context, catalog: catalog)
            let repairedMediaKeys = try syncCatalogMediaKeys(
                context: context,
                catalog: catalog,
                userDefaults: userDefaults
            )
            if storedVersion == catalog.version {
                let presetDescriptor = FetchDescriptor<Exercise>(
                    predicate: #Predicate { $0.presetId != nil }
                )
                let existingPresets = try context.fetch(presetDescriptor)
                let existingIDs = Set(existingPresets.compactMap(\.presetId))
                let isSameVersionReady: Bool
                if pruningCatalogVersions.contains(catalog.version) {
                    let hasUnprunedRetiredPresets = existingPresets.contains { exercise in
                        guard !exercise.isCustom,
                              let presetID = exercise.presetId,
                              !catalogIDs.contains(presetID) else {
                            return false
                        }
                        return (exercise.workoutExercises ?? []).isEmpty
                            && (exercise.templateExercises ?? []).isEmpty
                    }
                    isSameVersionReady = existingIDs.count == existingPresets.count
                        && existingIDs.isSuperset(of: catalogIDs)
                        && !hasUnprunedRetiredPresets
                } else {
                    isSameVersionReady = existingPresets.count == catalogIDs.count
                        && existingIDs == catalogIDs
                }
                if isSameVersionReady {
                    if deduplicatedActivePresets
                        || repairedCalfMuscles
                        || repairedChineseNames
                        || repairedVitalStrideEquipment
                        || repairedMediaKeys {
                        try save(context)
                    }
                    persistSeedStamp(catalog: catalog, context: context, userDefaults: userDefaults)
                    logger.debug("Seed skipped: version \(catalog.version) unchanged")
                    return
                }
            }

            var updatedUpstream = false
            if validatedCatalogVersions.contains(catalog.version) {
                updatedUpstream = try updateExistingUpstreamExercises(
                    context: context,
                    dtos: resolvedDTOs,
                    version: catalog.version
                )
            }

            let insertedCount = try insertNewExercises(context: context, dtos: resolvedDTOs)

            // Legacy catalogs use nil-only backfill semantics on upgrade. V5+
            // preserves all non-canonical fields exactly and skips this phase.
            var backfilledDefaults = false
            if storedVersion != catalog.version, !validatedCatalogVersions.contains(catalog.version) {
                backfilledDefaults = try backfillDefaults(context: context, dtos: resolvedDTOs)
            }

            var prunedRetiredPresets = false
            if pruningCatalogVersions.contains(catalog.version) {
                prunedRetiredPresets = try pruneUnusedRetiredPresets(context: context, catalogIDs: catalogIDs)
            }

            let didMutate = migratedExistingPresets
                || deduplicatedActivePresets
                || repairedCalfMuscles
                || repairedChineseNames
                || repairedVitalStrideEquipment
                || repairedMediaKeys
                || updatedUpstream
                || insertedCount > 0
                || backfilledDefaults
                || prunedRetiredPresets
            if didMutate || context.hasChanges {
                try save(context)
            }
            persistSeedStamp(catalog: catalog, context: context, userDefaults: userDefaults)

            logger.info("Seed completed: version \(catalog.version), inserted \(insertedCount) exercises")
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func resolveCatalogDTOs(
        catalog: ExerciseCatalog,
        bundle: Bundle
    ) throws -> [ResolvedExerciseDTO] {
        let usesLocalizedTable = isLocalizedCatalogVersion(catalog.version)
        let tables = usesLocalizedTable ? ExerciseLocalization.loadBilingualTables(bundle: bundle) : nil

        var resolved: [ResolvedExerciseDTO] = []
        resolved.reserveCapacity(catalog.exercises.count)

        for dto in catalog.exercises {
            let nameEn: String
            let nameZh: String
            let resolvedKey: String?

            if usesLocalizedTable {
                if dto.nameEn != nil || dto.nameZh != nil {
                    throw SeedError.unexpectedInlineNames(dto.id)
                }
                guard let rawKey = dto.nameKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawKey.isEmpty else {
                    throw SeedError.missingNameKey(dto.id)
                }
                guard let rawEn = tables?.en[rawKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawEn.isEmpty else {
                    throw SeedError.missingLocalizedName(
                        id: dto.id,
                        nameKey: rawKey,
                        language: ExerciseLocalization.englishLocalization
                    )
                }
                guard let rawZh = tables?.zhHans[rawKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawZh.isEmpty else {
                    throw SeedError.missingLocalizedName(
                        id: dto.id,
                        nameKey: rawKey,
                        language: ExerciseLocalization.simplifiedChineseLocalization
                    )
                }
                resolvedKey = rawKey
                nameEn = rawEn
                nameZh = rawZh
            } else {
                guard let inlineEn = dto.nameEn, let inlineZh = dto.nameZh else {
                    throw SeedError.missingInlineNames(dto.id)
                }
                resolvedKey = dto.nameKey
                nameEn = inlineEn
                nameZh = inlineZh
            }

            resolved.append(
                ResolvedExerciseDTO(
                    id: dto.id,
                    nameKey: resolvedKey,
                    nameEn: nameEn,
                    nameZh: nameZh,
                    muscleGroup: dto.muscleGroup,
                    equipment: dto.equipment,
                    primaryMuscles: dto.primaryMuscles,
                    secondaryMuscles: dto.secondaryMuscles,
                    defaultWeightLow: dto.defaultWeightLow,
                    defaultWeightMid: dto.defaultWeightMid,
                    defaultWeightHigh: dto.defaultWeightHigh,
                    mediaKey: dto.mediaKey,
                    legacyNames: dto.legacyNames,
                    searchKeywords: dto.searchKeywords,
                    source: dto.source,
                    sourceData: dto.sourceData
                )
            )
        }
        return resolved
    }

    private static func repairCalfRaiseMuscles(context: ModelContext, catalog: ExerciseCatalog) throws -> Bool {
        guard validatedCatalogVersions.contains(catalog.version) else { return false }
        let affectedIDs: Set<String> = [
            "550e8400-e29b-41d4-a716-446655440039",
            "550e8400-e29b-41d4-a716-446655440199",
            "550e8400-e29b-41d4-a716-446655440200",
            "550e8400-e29b-41d4-a716-446655440202",
        ]
        let correctedIDs = Set(catalog.exercises.filter {
            affectedIDs.contains($0.id) && $0.source == vitalStrideSource
                && !$0.secondaryMuscles.contains("tibialis anterior")
        }.map(\.id))
        guard !correctedIDs.isEmpty else { return false }

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        var changed = false
        for exercise in try context.fetch(descriptor) {
            guard let presetID = exercise.presetId, correctedIDs.contains(presetID),
                  exercise.secondaryMuscles.contains("tibialis anterior") else { continue }
            exercise.secondaryMuscles = exercise.secondaryMuscles.filter { $0 != "tibialis anterior" }
            changed = true
        }
        return changed
    }

    private static func repairBoundedV5ChineseNames(
        context: ModelContext,
        version: String,
        dtos: [ResolvedExerciseDTO]
    ) throws -> Bool {
        guard validatedCatalogVersions.contains(version) else { return false }

        let canonicalDTOs = Dictionary(
            dtos.compactMap { dto -> (String, ResolvedExerciseDTO)? in
                if version == "5" {
                    guard boundedV5ChineseNameIDs.contains(dto.id) else { return nil }
                } else {
                    guard dto.source == upstreamSource else { return nil }
                }
                return (dto.id, dto)
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard !canonicalDTOs.isEmpty else { return false }

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        var changed = false
        for exercise in try context.fetch(descriptor) {
            guard let presetID = exercise.presetId,
                  let dto = canonicalDTOs[presetID],
                  !(exercise.workoutExercises ?? []).contains(where: { workoutExercise in
                      guard let source = workoutExercise.workout?.source else { return false }
                      return source == .imported || source == .healthkit
                  }) else {
                continue
            }
            if version == "5" {
                guard exercise.nameEn == dto.nameEn,
                      exercise.nameZh == exercise.nameEn else { continue }
                exercise.nameZh = dto.nameZh
                changed = true
            } else if exercise.nameZh == exercise.nameEn || exercise.nameZh.contains("в°") || exercise.nameEn.contains("в°") {
                if exercise.nameEn.contains("в°") {
                    exercise.nameEn = dto.nameEn
                }
                exercise.nameZh = dto.nameZh
                changed = true
            }
        }
        return changed
    }

    private static func migrateExistingPresets(
        context: ModelContext,
        dtos: [ResolvedExerciseDTO]
    ) throws -> Bool {
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == false && $0.presetId == nil }
        )
        let existingPresets = try context.fetch(descriptor)
        guard !existingPresets.isEmpty else { return false }

        var dtosByKnownName: [String: [ResolvedExerciseDTO]] = [:]
        for dto in dtos {
            let knownNames = Set([dto.nameEn] + (dto.legacyNames ?? []))
            for name in knownNames {
                dtosByKnownName[name, default: []].append(dto)
            }
        }
        var remainingDTOsByID = Dictionary(
            uniqueKeysWithValues: dtos.map { ($0.id, $0) }
        )

        var changed = false
        for exercise in existingPresets {
            if let dto = uniqueRemainingNameMatch(
                for: exercise,
                dtosByKnownName: dtosByKnownName,
                remainingDTOsByID: remainingDTOsByID
            ) {
                exercise.presetId = dto.id
                remainingDTOsByID.removeValue(forKey: dto.id)
                changed = true
                continue
            }
        }
        return changed
    }

    private static func uniqueRemainingNameMatch(
        for exercise: Exercise,
        dtosByKnownName: [String: [ResolvedExerciseDTO]],
        remainingDTOsByID: [String: ResolvedExerciseDTO]
    ) -> ResolvedExerciseDTO? {
        onlyElement(
            from: dtosByKnownName[exercise.nameEn]?
                .filter { remainingDTOsByID[$0.id] != nil }
        )
    }

    private static func onlyElement<T>(from values: [T]?) -> T? {
        guard let values, values.count == 1 else { return nil }
        return values[0]
    }

    private static func updateExistingUpstreamExercises(
        context: ModelContext,
        dtos: [ResolvedExerciseDTO],
        version: String
    ) throws -> Bool {
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        let existing = try context.fetch(descriptor)
        guard !existing.isEmpty else { return false }

        let existingByID = Dictionary(
            existing.compactMap { exercise in
                exercise.presetId.map { ($0, exercise) }
            },
            uniquingKeysWith: { first, _ in first }
        )

        var changed = false
        for dto in dtos where dto.source == upstreamSource {
            guard let exercise = existingByID[dto.id] else { continue }
            let hasProtectedWorkoutSource = (exercise.workoutExercises ?? []).contains(where: { workoutExercise in
                guard let source = workoutExercise.workout?.source else { return false }
                return source == .imported || source == .healthkit
            })
            if version == "5" && boundedV5ChineseNameIDs.contains(dto.id) {
                guard exercise.nameEn == dto.nameEn, !hasProtectedWorkoutSource else {
                    continue
                }
            }
            if pruningCatalogVersions.contains(version), !hasProtectedWorkoutSource,
               (exercise.nameZh == exercise.nameEn || exercise.nameZh.contains("в°") || exercise.nameEn.contains("в°")),
               exercise.nameZh != dto.nameZh {
                exercise.nameZh = dto.nameZh
                changed = true
            }
            if exercise.nameEn != dto.nameEn {
                exercise.nameEn = dto.nameEn
                changed = true
            }
            if exercise.muscleGroup != dto.muscleGroup {
                exercise.muscleGroup = dto.muscleGroup
                changed = true
            }
            if exercise.equipment != dto.equipment {
                exercise.equipment = dto.equipment
                changed = true
            }
            if exercise.primaryMuscles != dto.primaryMuscles {
                exercise.primaryMuscles = dto.primaryMuscles
                changed = true
            }
            if exercise.secondaryMuscles != dto.secondaryMuscles {
                exercise.secondaryMuscles = dto.secondaryMuscles
                changed = true
            }
        }
        return changed
    }

    private static func pruneUnusedRetiredPresets(
        context: ModelContext,
        catalogIDs: Set<String>
    ) throws -> Bool {
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        let existingPresets = try context.fetch(descriptor)
        var changed = false
        for exercise in existingPresets {
            guard let presetID = exercise.presetId, !catalogIDs.contains(presetID) else {
                continue
            }
            let hasWorkouts = !(exercise.workoutExercises ?? []).isEmpty
            let hasTemplates = !(exercise.templateExercises ?? []).isEmpty
            if !hasWorkouts && !hasTemplates {
                context.delete(exercise)
                changed = true
            }
        }
        return changed
    }

    private static func insertNewExercises(
        context: ModelContext,
        dtos: [ResolvedExerciseDTO]
    ) throws -> Int {
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil }
        )
        let existingPresets = try context.fetch(descriptor)
        var existingIDs = Set(existingPresets.compactMap(\.presetId))

        var insertedCount = 0
        for dto in dtos where !existingIDs.contains(dto.id) {
            let exercise = Exercise(
                nameEn: dto.nameEn,
                nameZh: dto.nameZh,
                muscleGroup: dto.muscleGroup,
                equipment: dto.equipment,
                primaryMuscles: dto.primaryMuscles,
                secondaryMuscles: dto.secondaryMuscles,
                isCustom: false,
                presetId: dto.id,
                mediaKey: dto.mediaKey,
                defaultWeightLow: dto.defaultWeightLow,
                defaultWeightMid: dto.defaultWeightMid,
                defaultWeightHigh: dto.defaultWeightHigh
            )
            context.insert(exercise)
            existingIDs.insert(dto.id)
            insertedCount += 1
        }

        return insertedCount
    }

    private static func syncVitalStrideEquipment(
        context: ModelContext,
        catalog: ExerciseCatalog
    ) throws -> Bool {
        guard vitalStrideEquipmentSyncVersions.contains(catalog.version) else { return false }

        let equipmentByID = Dictionary(
            catalog.exercises.compactMap { dto -> (String, Equipment)? in
                guard dto.source == vitalStrideSource else { return nil }
                return (dto.id, dto.equipment)
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard !equipmentByID.isEmpty else { return false }

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        var changed = false
        for exercise in try context.fetch(descriptor) {
            guard let presetID = exercise.presetId,
                  let canonicalEquipment = equipmentByID[presetID],
                  exercise.equipment != canonicalEquipment else {
                continue
            }
            exercise.equipment = canonicalEquipment
            changed = true
        }
        return changed
    }

    private static func deduplicateActivePresets(
        context: ModelContext,
        catalog: ExerciseCatalog,
        userDefaults: UserDefaults
    ) throws -> Bool {
        let catalogIDs = Set(catalog.exercises.map(\.id))
        let currentStoreID = storeIdentifier(for: context)
        let appliedMediaKeysByPresetID = appliedCatalogMediaKeys(
            for: currentStoreID,
            userDefaults: userDefaults
        )
        let knownCatalogMediaKeys = Set(
            catalog.exercises.compactMap { dto -> String? in
                guard let mediaKey = dto.mediaKey, !mediaKey.isEmpty else { return nil }
                return mediaKey
            }
        )

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        let existingPresets = try context.fetch(descriptor)
        var groupedByPresetID: [String: [Exercise]] = [:]
        for exercise in existingPresets {
            guard let presetID = exercise.presetId, catalogIDs.contains(presetID) else {
                continue
            }
            groupedByPresetID[presetID, default: []].append(exercise)
        }

        var changed = false
        for (presetID, group) in groupedByPresetID where group.count > 1 {
            let sorted = group.sorted { lhs, rhs in
                let lhsRefs = (lhs.workoutExercises ?? []).count + (lhs.templateExercises ?? []).count
                let rhsRefs = (rhs.workoutExercises ?? []).count + (rhs.templateExercises ?? []).count
                if lhsRefs != rhsRefs {
                    return lhsRefs > rhsRefs
                }
                let lhsHasMedia = lhs.mediaKey != nil
                let rhsHasMedia = rhs.mediaKey != nil
                if lhsHasMedia != rhsHasMedia {
                    return lhsHasMedia
                }
                return String(describing: lhs.persistentModelID) < String(describing: rhs.persistentModelID)
            }
            guard let primary = sorted.first else { continue }
            let isCustomKey: (String?) -> Bool = { mediaKey in
                guard let mediaKey, !mediaKey.isEmpty else { return false }
                return !isCatalogManagedMediaKey(
                    mediaKey,
                    for: presetID,
                    appliedMediaKeysByPresetID: appliedMediaKeysByPresetID,
                    knownCatalogMediaKeys: knownCatalogMediaKeys
                )
            }
            for duplicate in sorted.dropFirst() {
                if isCustomKey(duplicate.mediaKey), !isCustomKey(primary.mediaKey) {
                    primary.mediaKey = duplicate.mediaKey
                } else if primary.mediaKey == nil, let duplicateMediaKey = duplicate.mediaKey {
                    primary.mediaKey = duplicateMediaKey
                }
                for workoutExercise in duplicate.workoutExercises ?? [] {
                    workoutExercise.exercise = primary
                }
                for templateExercise in duplicate.templateExercises ?? [] {
                    templateExercise.exercise = primary
                }
                context.delete(duplicate)
                changed = true
            }
        }
        return changed
    }

    private static func syncCatalogMediaKeys(
        context: ModelContext,
        catalog: ExerciseCatalog,
        userDefaults: UserDefaults
    ) throws -> Bool {
        guard mediaKeySyncVersions.contains(catalog.version) else { return false }

        let catalogMediaKeyByID = Dictionary(
            catalog.exercises.map { dto -> (String, String?) in
                let normalized = dto.mediaKey.flatMap { $0.isEmpty ? nil : $0 }
                return (dto.id, normalized)
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard !catalogMediaKeyByID.isEmpty else { return false }
        let currentStoreID = storeIdentifier(for: context)
        let appliedMediaKeysByPresetID = appliedCatalogMediaKeys(
            for: currentStoreID,
            userDefaults: userDefaults
        )
        let knownCatalogMediaKeys = Set(catalogMediaKeyByID.values.compactMap { $0 })

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }
        )
        var changed = false
        for exercise in try context.fetch(descriptor) {
            guard let presetID = exercise.presetId,
                  let canonicalMediaKey = catalogMediaKeyByID[presetID],
                  needsCatalogMediaKeySync(
                      existing: exercise.mediaKey,
                      canonical: canonicalMediaKey,
                      presetID: presetID,
                      appliedMediaKeysByPresetID: appliedMediaKeysByPresetID,
                      knownCatalogMediaKeys: knownCatalogMediaKeys
                  ) else {
                continue
            }
            exercise.mediaKey = canonicalMediaKey
            changed = true
        }
        return changed
    }

    private static func validateCatalogIfNeeded(
        _ catalog: ExerciseCatalog,
        externalSourceDataByID: [String: ExerciseSourceDTO]?
    ) throws {
        guard validatedCatalogVersions.contains(catalog.version) else { return }

        var seenExerciseIDs = Set<String>()
        var seenSourceIDs = Set<String>()
        let allowsSplitSourceData = splitSourceDataVersions.contains(catalog.version)

        for dto in catalog.exercises {
            guard seenExerciseIDs.insert(dto.id).inserted else {
                throw SeedError.duplicateExerciseID(dto.id)
            }

            guard let source = dto.source else {
                throw SeedError.missingSource(dto.id)
            }

            switch source {
            case upstreamSource:
                let resolvedSourceData = dto.sourceData ?? externalSourceDataByID?[dto.id]
                guard let sourceData = resolvedSourceData else {
                    if allowsSplitSourceData && externalSourceDataByID == nil {
                        continue
                    }
                    throw SeedError.missingSourceData(dto.id)
                }

                guard seenSourceIDs.insert(sourceData.id).inserted else {
                    throw SeedError.duplicateUpstreamSourceID(sourceData.id)
                }

                guard Set(sourceData.instructions.keys) == requiredInstructionLanguages else {
                    throw SeedError.invalidInstructionLanguages(dto.id)
                }
                guard Set(sourceData.instructionSteps.keys) == requiredInstructionLanguages else {
                    throw SeedError.invalidInstructionSteps(dto.id)
                }

                for language in requiredInstructionLanguages {
                    guard let instruction = sourceData.instructions[language], !instruction.isEmpty else {
                        throw SeedError.emptyInstruction(dto.id)
                    }
                    guard let steps = sourceData.instructionSteps[language], !steps.isEmpty else {
                        throw SeedError.emptyInstructionSteps(dto.id)
                    }
                }

                guard dto.primaryMuscles == [sourceData.target] else {
                    throw SeedError.invalidPrimaryMuscles(dto.id)
                }

                let expectedSecondary = sourceData.secondaryMuscles.filter { $0 != dto.primaryMuscles.first }
                guard dto.secondaryMuscles == expectedSecondary else {
                    throw SeedError.invalidSecondaryMuscles(dto.id)
                }

            case vitalStrideSource:
                break

            default:
                throw SeedError.unknownSource(source)
            }
        }
    }

    /// Look up a preset `Exercise` by its exact `presetId`. Returns `nil` when
    /// no match exists or when the SwiftData fetch fails, so callers can
    /// gracefully fall back to manual selection without crashing.
    static func findByPresetId(_ presetId: String, context: ModelContext) -> Exercise? {
        var descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId == presetId }
        )
        descriptor.fetchLimit = 1
        do {
            return try context.fetch(descriptor).first
        } catch {
            logger.error("findByPresetId fetch failed: \(type(of: error))")
            return nil
        }
    }

    /// Backfill preset Exercise fields when advancing to a newer catalog
    /// version. `defaultWeight*` / `mediaKey` are written only when currently
    /// nil (never overwrites user-modified values). `nameZh` is backfilled only
    /// when the stored value was never translated (still equals `nameEn`) —
    /// catalog v4 added Chinese names for ~1135 previously-English presets.
    /// `isCustom` exercises are excluded via the presetId predicate.
    private static func backfillDefaults(context: ModelContext, dtos: [ResolvedExerciseDTO]) throws -> Bool {
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId != nil }
        )
        let existing = try context.fetch(descriptor)
        guard !existing.isEmpty else { return false }

        let idToDTO = Dictionary(
            dtos.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var changed = false
        for exercise in existing {
            guard let presetId = exercise.presetId, let dto = idToDTO[presetId] else { continue }
            if exercise.defaultWeightLow == nil, let low = dto.defaultWeightLow {
                exercise.defaultWeightLow = low
                changed = true
            }
            if exercise.defaultWeightMid == nil, let mid = dto.defaultWeightMid {
                exercise.defaultWeightMid = mid
                changed = true
            }
            if exercise.defaultWeightHigh == nil, let high = dto.defaultWeightHigh {
                exercise.defaultWeightHigh = high
                changed = true
            }
            if exercise.mediaKey == nil, let mediaKey = dto.mediaKey {
                exercise.mediaKey = mediaKey
                changed = true
            }
            // Catalog v4: backfill Chinese names for preset exercises whose
            // stored `nameZh` was never translated (still equal to `nameEn`).
            // Guard on that equality so we never clobber a name a user may have
            // customized, nor an already-good translation from a later catalog.
            if exercise.nameZh == exercise.nameEn, dto.nameZh != dto.nameEn {
                exercise.nameZh = dto.nameZh
                changed = true
            }
        }
        return changed
    }
}
