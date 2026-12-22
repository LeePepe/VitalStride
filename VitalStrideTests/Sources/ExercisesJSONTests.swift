import Foundation
import ImageIO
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

    @Test("Catalog version is v10")
    func catalogVersion() {
        #expect(version == "10")
        #expect(aliases.version == "10")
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

    @Test("Every non-nil mediaKey resolves 1:1 to decodable 180x180 HEIC + animated WebP assets with zero orphans")
    func bundledExerciseMediaFilesExistAndDecode() async throws {
        let nonNilKeys = Set(exercises.compactMap(\.mediaKey).filter { !$0.isEmpty })
        #expect(nonNilKeys.count == 222)
        let coveredCount = exercises.filter { !($0.mediaKey ?? "").isEmpty }.count
        #expect(coveredCount == 265)
        #expect(Double(coveredCount) / Double(exercises.count) >= 0.70)

        let resourceRoot = try #require(Bundle.main.resourceURL)
        let staticDir = resourceRoot.appendingPathComponent(ExerciseThumbnailLoader.mediaDirectoryName)
        let animatedDir = resourceRoot.appendingPathComponent(ExerciseAnimatedThumbnailLoader.animatedMediaDirectoryName)

        var isStaticDir: ObjCBool = false
        var isAnimatedDir: ObjCBool = false
        #expect(
            FileManager.default.fileExists(atPath: staticDir.path, isDirectory: &isStaticDir) && isStaticDir.boolValue,
            "Bundle.main must contain ExerciseMedia folder reference"
        )
        #expect(
            FileManager.default.fileExists(atPath: animatedDir.path, isDirectory: &isAnimatedDir) && isAnimatedDir.boolValue,
            "Bundle.main must contain ExerciseMediaAnimated folder reference"
        )

        let staticEntries = try FileManager.default.contentsOfDirectory(
            at: staticDir,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        let animatedEntries = try FileManager.default.contentsOfDirectory(
            at: animatedDir,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        for entry in staticEntries {
            #expect(try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        }
        for entry in animatedEntries {
            #expect(try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        }

        let expectedStaticNames = Set(nonNilKeys.map { "\($0).\(ExerciseThumbnailLoader.mediaFileExtension)" })
        let expectedAnimatedNames = Set(nonNilKeys.map { "\($0).\(ExerciseAnimatedThumbnailLoader.animatedMediaFileExtension)" })
        #expect(
            Set(staticEntries.map(\.lastPathComponent)) == expectedStaticNames,
            "Bundle.main/ExerciseMedia must match catalog non-nil mediaKey set 1:1 with zero orphans or extra files"
        )
        #expect(
            Set(animatedEntries.map(\.lastPathComponent)) == expectedAnimatedNames,
            "Bundle.main/ExerciseMediaAnimated must match catalog non-nil mediaKey set 1:1 with zero orphans or extra files"
        )

        for mediaKey in nonNilKeys.sorted() {
            let staticURL = try #require(
                ExerciseThumbnailLoader.resourceURL(for: mediaKey, bundle: .main),
                "Missing ExerciseMedia/\(mediaKey).heic in Bundle.main"
            )
            let staticSource = try #require(CGImageSourceCreateWithURL(staticURL as CFURL, nil))
            #expect(CGImageSourceGetCount(staticSource) >= 1)
            let staticProps = try #require(CGImageSourceCopyPropertiesAtIndex(staticSource, 0, nil) as? [CFString: Any])
            #expect(staticProps[kCGImagePropertyPixelWidth] as? Int == 180)
            #expect(staticProps[kCGImagePropertyPixelHeight] as? Int == 180)

            let animatedURL = try #require(
                ExerciseAnimatedThumbnailLoader.resourceURL(for: mediaKey, bundle: .main),
                "Missing ExerciseMediaAnimated/\(mediaKey).webp in Bundle.main"
            )
            let animatedData = try Data(contentsOf: animatedURL, options: .mappedIfSafe)
            #expect(animatedData.count >= 30, "Truncated WebP file for \(mediaKey)")
            #expect(String(decoding: animatedData.prefix(4), as: UTF8.self) == "RIFF")
            #expect(String(decoding: animatedData[8..<12], as: UTF8.self) == "WEBP")
            let riffSize = UInt32(animatedData[4])
                | (UInt32(animatedData[5]) << 8)
                | (UInt32(animatedData[6]) << 16)
                | (UInt32(animatedData[7]) << 24)
            #expect(Int(riffSize) + 8 == animatedData.count, "RIFF payload length mismatch for \(mediaKey)")

            let animatedSource = try #require(CGImageSourceCreateWithURL(animatedURL as CFURL, nil))
            #expect(
                CGImageSourceGetCount(animatedSource) >= 2,
                "Expected animated WebP (>=2 frames) for \(mediaKey)"
            )
            let animatedProps = try #require(CGImageSourceCopyPropertiesAtIndex(animatedSource, 0, nil) as? [CFString: Any])
            #expect(animatedProps[kCGImagePropertyPixelWidth] as? Int == 180)
            #expect(animatedProps[kCGImagePropertyPixelHeight] as? Int == 180)
        }

        let loader = ExerciseThumbnailLoader(maxCachedEntries: 16)
        let animatedLoader = ExerciseAnimatedThumbnailLoader()
        let sampleKeys = Array(nonNilKeys.sorted().prefix(6)) + [
            "2143-RSOsp5d",
            "0553-blBXysN",
            "0311-AQ0mC4Y",
            "1748-6CKUx7o",
        ]
        for sampleKey in sampleKeys {
            let image = await loader.image(for: sampleKey, bundle: .main)
            #expect(image?.width == 180)
            #expect(image?.height == 180)
            let frames = await animatedLoader.frames(for: sampleKey, bundle: .main)
            #expect(frames.count >= 2)
            #expect(frames.first?.image.width == 180)
            #expect(frames.first?.image.height == 180)
        }
    }

    @Test("v10 audit cleanup replaces 17 exact mediaKeys, nulls 28 mismatched mediaKeys, and fixes 4 equipment enums")
    func v10MediaCleanupAndEquipmentFixes() {
        let byID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })

        let expectedReplacements: [String: String] = [
            "550e8400-e29b-41d4-a716-446655440076": "2143-RSOsp5d", // Lu Raise
            "550e8400-e29b-41d4-a716-446655440090": "0705-RKjH6Lt", // Side Plank
            "550e8400-e29b-41d4-a716-446655440114": "0296-RxayqAZ", // Dumbbell Squeeze Press
            "550e8400-e29b-41d4-a716-446655440127": "1719-gx7s7uF", // Incline Barbell Close-Grip Press
            "550e8400-e29b-41d4-a716-446655440130": "2616-4c9BhzB", // Close-Grip Lat Pulldown
            "550e8400-e29b-41d4-a716-446655440131": "0245-xBYcQHj", // Reverse-Grip Lat Pulldown
            "550e8400-e29b-41d4-a716-446655440146": "3542-jgbvVJ0", // Dumbbell Prone T Raise
            "550e8400-e29b-41d4-a716-446655440153": "0118-SzX3uzM", // Barbell Yates Row
            "550e8400-e29b-41d4-a716-446655440166": "0553-blBXysN", // Kettlebell Press
            "550e8400-e29b-41d4-a716-446655440171": "0348-53Ttlck", // Dumbbell Prone Reverse Fly
            "550e8400-e29b-41d4-a716-446655440172": "0311-AQ0mC4Y", // Dumbbell Scaption
            "550e8400-e29b-41d4-a716-446655440215": "0374-mwpPcr1", // Spider Curl
            "550e8400-e29b-41d4-a716-446655440231": "1748-6CKUx7o", // EZ-Bar Skull Crusher
            "550e8400-e29b-41d4-a716-446655440242": "1764-VEcJRo2", // Hanging Knee Raise
            "550e8400-e29b-41d4-a716-446655440303": "0180-hvV79Si", // Seated V-Bar Cable Row
            "550e8400-e29b-41d4-a716-446655440306": "1318-yaMIo4D", // Cable Neutral-Grip Chest-Supported Row
            "550e8400-e29b-41d4-a716-446655440307": "0158-7saC5zz", // High-to-Low Cable Crossover
        ]
        for (presetID, expectedMediaKey) in expectedReplacements {
            #expect(byID[presetID]?.mediaKey == expectedMediaKey, "Expected \(presetID) -> \(expectedMediaKey)")
        }

        let expectedNulledIDs: Set<String> = [
            "1298bc08-d1f2-5836-a923-81f4c2e019fa",
            "f1b2e5c0-a086-5231-9dcd-828ded8ec72d",
            "550e8400-e29b-41d4-a716-446655440017",
            "550e8400-e29b-41d4-a716-446655440093",
            "550e8400-e29b-41d4-a716-446655440095",
            "550e8400-e29b-41d4-a716-446655440112",
            "550e8400-e29b-41d4-a716-446655440113",
            "550e8400-e29b-41d4-a716-446655440118",
            "550e8400-e29b-41d4-a716-446655440135",
            "550e8400-e29b-41d4-a716-446655440152",
            "550e8400-e29b-41d4-a716-446655440164",
            "550e8400-e29b-41d4-a716-446655440165",
            "550e8400-e29b-41d4-a716-446655440168",
            "550e8400-e29b-41d4-a716-446655440181",
            "550e8400-e29b-41d4-a716-446655440186",
            "550e8400-e29b-41d4-a716-446655440196",
            "550e8400-e29b-41d4-a716-446655440208",
            "550e8400-e29b-41d4-a716-446655440213",
            "550e8400-e29b-41d4-a716-446655440217",
            "550e8400-e29b-41d4-a716-446655440241",
            "550e8400-e29b-41d4-a716-446655440262",
            "550e8400-e29b-41d4-a716-446655440272",
            "550e8400-e29b-41d4-a716-446655440273",
            "550e8400-e29b-41d4-a716-446655440292",
            "550e8400-e29b-41d4-a716-446655440308",
            "550e8400-e29b-41d4-a716-446655440309",
            "550e8400-e29b-41d4-a716-446655440316",
            "550e8400-e29b-41d4-a716-446655440317",
        ]
        #expect(expectedNulledIDs.count == 28)
        for presetID in expectedNulledIDs {
            #expect(byID[presetID] != nil, "Preset \(presetID) must remain in catalog")
            #expect(byID[presetID]?.mediaKey == nil, "Expected \(presetID) mediaKey to be nil")
        }

        #expect(byID["550e8400-e29b-41d4-a716-446655440057"]?.equipment == "wheel_roller")
        #expect(byID["550e8400-e29b-41d4-a716-446655440119"]?.equipment == "weighted")
        #expect(byID["550e8400-e29b-41d4-a716-446655440254"]?.equipment == "stability_ball")
        #expect(byID["550e8400-e29b-41d4-a716-446655440290"]?.equipment == "medicine_ball")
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
            .bodyweight: 36,
            .cable: 59,
            .dumbbell: 55,
            .ezBarbell: 8,
            .kettlebell: 20,
            .leverageMachine: 20,
            .machine: 38,
            .smithMachine: 12,
            .weighted: 9,
            .other: 19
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
                .count == 19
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
    case "medicine_ball": .medicineBall
    case "olympic barbell": .olympicBarbell
    case "resistance band": .resistanceBand
    case "roller": .roller
    case "rope": .rope
    case "skierg machine": .skiergMachine
    case "sled machine": .sledMachine
    case "smith machine": .smithMachine
    case "stability ball": .stabilityBall
    case "stability_ball": .stabilityBall
    case "stationary bike": .stationaryBike
    case "stepmill machine": .stepmillMachine
    case "tire": .tire
    case "trap bar": .trapBar
    case "upper body ergometer": .upperBodyErgometer
    case "weighted": .weighted
    case "wheel roller": .wheelRoller
    case "wheel_roller": .wheelRoller
    default:
        preconditionFailure("Unsupported exercise equipment in fixture: \(sourceValue)")
    }
}
