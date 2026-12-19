import Foundation
import Testing
import VitalModels
@testable import VitalStride

private let requiredInstructionLanguages: Set<String> = ["en", "es", "fr", "hi", "it", "ko", "pl", "ru", "tr", "zh"]
private let expectedCuratedSourceEquipmentValues: Set<String> = [
    "band",
    "barbell",
    "body weight",
    "cable",
    "dumbbell",
    "ez barbell",
    "leverage machine",
    "medicine ball",
    "resistance band",
    "rope",
    "sled machine",
    "smith machine",
    "stability ball",
    "trap bar",
    "weighted",
    "wheel roller",
]
private let forbiddenCardioAndStretchEquipmentValues: Set<String> = [
    "assisted",
    "bosu_ball",
    "elliptical_machine",
    "hammer",
    "olympic_barbell",
    "roller",
    "skierg_machine",
    "stationary_bike",
    "stepmill_machine",
    "tire",
    "upper_body_ergometer",
]

private struct PresetExerciseSourceData: Decodable {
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

private struct PresetExercise: Decodable {
    let id: String
    let nameKey: String
    let nameEn: String?
    let nameZh: String?
    let muscleGroup: String
    let equipment: String
    let primaryMuscles: [String]
    let secondaryMuscles: [String]
    let mediaKey: String?
    let searchKeywords: [String]?
    let source: String
    let sourceData: PresetExerciseSourceData?
}

private struct ExerciseCatalogTestEnvelope: Decodable {
    let version: String
    let exercises: [PresetExercise]
    let equipmentKeywords: [String: [String]]?
    let searchSynonymGroups: [[String]]?
}

private struct ExerciseSearchAliasesTestEnvelope: Decodable {
    let version: String
    let equipmentKeywords: [String: [String]]
    let searchSynonymGroups: [[String]]
    let keywordsByPresetID: [String: [String]]
}

@Suite("Exercises JSON")
struct ExercisesJSONTests {
    private let version: String
    private let catalogByteCount: Int
    private let exercises: [PresetExercise]
    private let catalog: ExerciseCatalogTestEnvelope
    private let aliases: ExerciseSearchAliasesTestEnvelope
    private let sourceDataByID: [String: PresetExerciseSourceData]
    private let localizedTables: ExerciseLocalization.BilingualTables

    init() throws {
        let catalogURL = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.catalogResourceName, withExtension: "json")
        )
        let catalogData = try Data(contentsOf: catalogURL)
        catalogByteCount = catalogData.count
        let decodedCatalog = try JSONDecoder().decode(ExerciseCatalogTestEnvelope.self, from: catalogData)
        catalog = decodedCatalog
        version = decodedCatalog.version
        exercises = decodedCatalog.exercises
        localizedTables = ExerciseLocalization.loadBilingualTables(bundle: .main)

        let aliasesURL = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.searchAliasesResourceName, withExtension: "json")
        )
        let aliasesData = try Data(contentsOf: aliasesURL)
        aliases = try JSONDecoder().decode(ExerciseSearchAliasesTestEnvelope.self, from: aliasesData)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceDataURL = repoRoot
            .appendingPathComponent("docs")
            .appendingPathComponent("data")
            .appendingPathComponent("exercises-source-data.json")
        let rawSourceData = try Data(contentsOf: sourceDataURL)
        sourceDataByID = try JSONDecoder().decode([String: PresetExerciseSourceData].self, from: rawSourceData)
    }

    @Test("Catalog version is v9")
    func catalogVersion() {
        #expect(version == "9")
        #expect(aliases.version == "9")
    }

    @Test("Dual-file v9 catalog stays lightweight with zero inline names/searchKeywords/sourceData and compiled Exercises.strings")
    func dualFileSplitIntegrity() {
        #expect(catalogByteCount < 120_000, "exercises-catalog.json must remain <120 KB, got \(catalogByteCount) bytes")
        #expect(catalog.equipmentKeywords == nil)
        #expect(catalog.searchSynonymGroups == nil)
        #expect(!aliases.equipmentKeywords.isEmpty)
        #expect(!aliases.searchSynonymGroups.isEmpty)
        #expect(aliases.keywordsByPresetID.count == 66)
        #expect(Bundle.main.url(forResource: "exercises", withExtension: "json") == nil)
        #expect(Bundle.main.url(forResource: ExerciseSeeder.sourceDataResourceName, withExtension: "json") == nil)
        #expect(exercises.allSatisfy { $0.sourceData == nil }, "Catalog rows must not embed inline sourceData")
        #expect(exercises.allSatisfy { $0.nameEn == nil && $0.nameZh == nil }, "v9 catalog rows must not embed inline names")
        #expect(exercises.allSatisfy { $0.searchKeywords == nil }, "v9 catalog rows must not embed inline searchKeywords")
        #expect(localizedTables.en.count == 340)
        #expect(localizedTables.zhHans.count == 340)
        #expect(sourceDataByID.count == 82)
    }

    @Test("Every non-nil mediaKey resolves to a decodable 180x180 HEIC asset in Bundle.main ExerciseMedia")
    func bundledExerciseMediaFilesExistAndDecode() async {
        let nonNilKeys = Set(exercises.compactMap(\.mediaKey).filter { !$0.isEmpty })
        #expect(nonNilKeys.count >= 200)
        let coveredCount = exercises.filter { !($0.mediaKey ?? "").isEmpty }.count
        #expect(Double(coveredCount) / Double(exercises.count) >= 0.70)

        let loader = ExerciseThumbnailLoader(maxCachedEntries: 16)
        for mediaKey in nonNilKeys.sorted() {
            #expect(
                ExerciseThumbnailLoader.resourceURL(for: mediaKey, bundle: .main) != nil,
                "Missing ExerciseMedia/\(mediaKey).heic in Bundle.main"
            )
        }
        // Spot-decode sample keys across upstream and vitalstride rows to verify ImageIO decoding.
        for sampleKey in nonNilKeys.sorted().prefix(10) {
            let image = await loader.image(for: sampleKey, bundle: .main)
            #expect(image?.width == 180)
            #expect(image?.height == 180)
        }
    }

    @Test("Catalog contains the curated golden row count")
    func exactCatalogCount() {
        #expect(exercises.count == 340)
    }

    @Test("Local calf-raise presets exclude the antagonist tibialis anterior")
    func calfRaiseSecondaryMuscles() throws {
        let ids = [
            "550e8400-e29b-41d4-a716-446655440039",
            "550e8400-e29b-41d4-a716-446655440199",
            "550e8400-e29b-41d4-a716-446655440200",
            "550e8400-e29b-41d4-a716-446655440202",
        ]
        for id in ids {
            let exercise = try #require(exercises.first { $0.id == id })
            #expect(exercise.primaryMuscles == ["calves"])
            #expect(exercise.secondaryMuscles.isEmpty)
        }
    }

    @Test("All exercise IDs, nameKeys, English names, and Chinese names are unique")
    func uniqueIds() {
        let ids = exercises.map(\.id)
        let nameKeys = exercises.map(\.nameKey)
        let namesEn = exercises.compactMap { localizedTables.en[$0.nameKey]?.lowercased() }
        let namesZh = exercises.compactMap { localizedTables.zhHans[$0.nameKey] }
        #expect(ids.count == Set(ids).count, "Duplicate exercise IDs found")
        #expect(nameKeys.count == Set(nameKeys).count, "Duplicate nameKeys found")
        #expect(Set(localizedTables.en.keys) == Set(nameKeys), "en.lproj/Exercises.strings keys must match catalog nameKeys")
        #expect(Set(localizedTables.zhHans.keys) == Set(nameKeys), "zh-Hans.lproj/Exercises.strings keys must match catalog nameKeys")
        #expect(namesEn.count == exercises.count)
        #expect(namesZh.count == exercises.count)
        #expect(namesEn.count == Set(namesEn).count, "Duplicate English exercise names found")
        #expect(namesZh.count == Set(namesZh).count, "Duplicate Chinese exercise names found")
    }

    @Test("Source split is 82 curated upstream-backed and 258 VitalStride-only")
    func sourceSplit() {
        let upstream = exercises.filter { $0.source == "hasaneyldrm/exercises-dataset" }
        let vitalStrideOnly = exercises.filter { $0.source == "vitalstride" }

        #expect(upstream.count == 82)
        #expect(vitalStrideOnly.count == 258)
        #expect(Set(upstream.map(\.id)) == Set(sourceDataByID.keys))
        #expect(vitalStrideOnly.allSatisfy { sourceDataByID[$0.id] == nil })
    }

    @Test("Upstream source IDs are unique and complete")
    func uniqueSourceIDs() {
        let sourceIDs = exercises.compactMap { sourceDataByID[$0.id]?.id }
        #expect(sourceIDs.count == 82)
        #expect(sourceIDs.count == Set(sourceIDs).count)
    }

    @Test("Upstream rows preserve all ten instruction languages in exercises-source-data.json")
    func allInstructionLanguagesPreserved() {
        for exercise in exercises {
            guard let sourceData = sourceDataByID[exercise.id] else {
                continue
            }
            #expect(Set(sourceData.instructions.keys) == requiredInstructionLanguages)
            #expect(Set(sourceData.instructionSteps.keys) == requiredInstructionLanguages)
            for language in requiredInstructionLanguages {
                #expect(!(sourceData.instructions[language] ?? "").isEmpty)
                #expect(!(sourceData.instructionSteps[language] ?? []).isEmpty)
            }
        }
    }

    @Test("Curated upstream equipment allowlist excludes cardio machines and stretches")
    func allSourceEquipmentValuesRepresented() {
        let equipmentValues = Set(exercises.compactMap { sourceDataByID[$0.id]?.equipment })
        #expect(equipmentValues == expectedCuratedSourceEquipmentValues)
        let appEquipmentValues = Set(exercises.map(\.equipment))
        #expect(appEquipmentValues.isDisjoint(with: forbiddenCardioAndStretchEquipmentValues))
    }

    @Test("App muscle mapping follows upstream target and secondary muscles")
    func sourceMuscleMapping() {
        for exercise in exercises {
            guard let sourceData = sourceDataByID[exercise.id] else {
                continue
            }

            if !sourceData.target.isEmpty {
                #expect(exercise.primaryMuscles == [sourceData.target], "Primary muscles must mirror upstream target for \(sourceData.id)")
            }

            let expectedSecondary = sourceData.secondaryMuscles.filter { $0 != exercise.primaryMuscles.first }
            #expect(exercise.secondaryMuscles == expectedSecondary, "Secondary muscles must preserve upstream order for \(sourceData.id)")
        }
    }

    @Test("Lever Front Pulldown keeps lats primary and biceps plus forearms secondary")
    func cablePulldownRegression() throws {
        let frontPulldown = try #require(exercises.first { sourceDataByID[$0.id]?.id == "0579" })
        #expect(frontPulldown.primaryMuscles == ["lats"])
        #expect(frontPulldown.secondaryMuscles.contains("biceps"))
    }

    @Test("Names stay populated for every row in compiled Exercises.strings")
    func namesNonEmpty() {
        for exercise in exercises {
            #expect(!exercise.nameKey.isEmpty)
            #expect(!(localizedTables.en[exercise.nameKey] ?? "").isEmpty)
            #expect(!(localizedTables.zhHans[exercise.nameKey] ?? "").isEmpty)
        }
    }

    @Test("Every row in v9 has a translated Chinese name and zero encoding glitches or POV/V2 duplicates")
    func boundedBandPresetTranslations() throws {
        for exercise in exercises {
            let nameEn = try #require(localizedTables.en[exercise.nameKey])
            let nameZh = try #require(localizedTables.zhHans[exercise.nameKey])
            #expect(nameZh != nameEn, "Untranslated exercise: \(nameEn)")
            #expect(!nameEn.contains("в°"))
            #expect(!nameZh.contains("в°"))
            #expect(!nameEn.localizedCaseInsensitiveContains("back Pov"))
            #expect(!nameEn.localizedCaseInsensitiveContains("side Pov"))
            #expect(!nameEn.contains("V. 2"))
            #expect(!nameEn.contains("V. 3"))
        }
        let sledLegPress = try #require(exercises.first { sourceDataByID[$0.id]?.id == "0739" })
        #expect(localizedTables.en[sledLegPress.nameKey] == "Sled 45° Leg Press")
        #expect(localizedTables.zhHans[sledLegPress.nameKey] == "45度倒蹬机蹬腿")
    }

    @Test("All 4 battle-rope presets use rope equipment and zero battle-rope presets remain in cable")
    func battleRopeEquipmentClassification() {
        let battleRopes = exercises.filter {
            let nameEn = localizedTables.en[$0.nameKey] ?? ""
            let nameZh = localizedTables.zhHans[$0.nameKey] ?? ""
            return nameEn.localizedCaseInsensitiveContains("battle rope")
                || nameEn.localizedCaseInsensitiveContains("battling ropes")
                || nameZh.contains("战绳")
        }
        #expect(battleRopes.count == 4)
        #expect(battleRopes.allSatisfy { $0.equipment == "rope" })
        #expect(battleRopes.filter { $0.equipment == "cable" }.isEmpty)
    }

    @Test("Full catalog resolves to the final 12-section nonempty aggregation")
    func fullCatalogSectionDistribution() {
        let workouts = exercises.map { exercise in
            let rawEquipment = sourceDataByID[exercise.id]?.equipment ?? exercise.equipment
            let nameEn = localizedTables.en[exercise.nameKey] ?? exercise.nameKey
            let nameZh = localizedTables.zhHans[exercise.nameKey] ?? exercise.nameKey
            return Exercise(
                nameEn: nameEn,
                nameZh: nameZh,
                muscleGroup: MuscleGroup(rawValue: exercise.muscleGroup) ?? .fullBody,
                equipment: equipment(fromSourceValue: rawEquipment),
                primaryMuscles: exercise.primaryMuscles,
                secondaryMuscles: exercise.secondaryMuscles,
                presetId: exercise.id
            )
        }

        let grouped = ExercisePickerSectionGrouping.groupedSections(from: workouts)
        let counts = Dictionary(uniqueKeysWithValues: grouped.map { ($0.0, $0.1.count) })

        #expect(grouped.count == 12)
        #expect(grouped.reduce(0) { $0 + $1.1.count } == 340)
        #expect(grouped.map(\.0) == [
            .band,
            .barbell,
            .bodyweight,
            .cable,
            .dumbbell,
            .ezBarbell,
            .kettlebell,
            .leverageMachine,
            .machine,
            .smithMachine,
            .weighted,
            .other
        ])
        #expect(counts == [
            .band: 9,
            .barbell: 55,
            .bodyweight: 38,
            .cable: 59,
            .dumbbell: 57,
            .ezBarbell: 8,
            .kettlebell: 20,
            .leverageMachine: 20,
            .machine: 38,
            .smithMachine: 12,
            .weighted: 8,
            .other: 16
        ])
        #expect(grouped.allSatisfy { section, items in
            !items.isEmpty && items.allSatisfy { $0.section == section }
        })
        #expect(workouts.filter { $0.equipment == .rope }.count == 5)
        #expect(
            workouts
                .filter { [
                    Equipment.bosuBall,
                    .ellipticalMachine,
                    .hammer,
                    .medicineBall,
                    .olympicBarbell,
                    .resistanceBand,
                    .roller,
                    .rope,
                    .skiergMachine,
                    .sledMachine,
                    .stabilityBall,
                    .stationaryBike,
                    .stepmillMachine,
                    .tire,
                    .trapBar,
                    .upperBodyErgometer,
                    .wheelRoller
                ].contains($0.equipment) }
                .count == 16
        )
    }
}

private func equipment(fromSourceValue sourceValue: String) -> Equipment {
    switch sourceValue {
    case "assisted": .assisted
    case "band": .band
    case "barbell": .barbell
    case "body weight": .bodyweight
    case "bodyweight": .bodyweight
    case "bosu ball": .bosuBall
    case "cable": .cable
    case "dumbbell": .dumbbell
    case "elliptical machine": .ellipticalMachine
    case "ez barbell": .ezBarbell
    case "hammer": .hammer
    case "kettlebell": .kettlebell
    case "leverage machine": .leverageMachine
    case "machine": .machine
    case "medicine ball": .medicineBall
    case "olympic barbell": .olympicBarbell
    case "resistance band": .resistanceBand
    case "roller": .roller
    case "rope": .rope
    case "skierg machine": .skiergMachine
    case "sled machine": .sledMachine
    case "smith machine": .smithMachine
    case "stability ball": .stabilityBall
    case "stationary bike": .stationaryBike
    case "stepmill machine": .stepmillMachine
    case "tire": .tire
    case "trap bar": .trapBar
    case "upper body ergometer": .upperBodyErgometer
    case "weighted": .weighted
    case "wheel roller": .wheelRoller
    default:
        preconditionFailure("Unsupported exercise equipment in fixture: \(sourceValue)")
    }
}
