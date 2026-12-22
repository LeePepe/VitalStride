import Foundation
import SwiftData
import Testing
import VitalModels

@testable import VitalStride

@Suite("ExerciseSeeder")
struct ExerciseSeederTests {
    private let requiredInstructionLanguages = ["en", "es", "fr", "hi", "it", "ko", "pl", "ru", "tr", "zh"]
    private let suiteName = "com.vitalstride.test.ExerciseSeeder.\(UUID().uuidString)"

    private enum SaveBoundaryError: Error {
        case forced
    }

    private struct ExerciseSnapshot: Equatable {
        let nameEn: String
        let nameZh: String
        let muscleGroup: MuscleGroup
        let equipment: Equipment
        let primaryMuscles: [String]
        let secondaryMuscles: [String]
        let isCustom: Bool
        let presetId: String?
        let mediaKey: String?
        let defaultWeightLow: Double?
        let defaultWeightMid: Double?
        let defaultWeightHigh: Double?
        let defaultRepsLow: Int
        let defaultRepsMid: Int
        let defaultRepsHigh: Int

        init(_ exercise: Exercise) {
            nameEn = exercise.nameEn
            nameZh = exercise.nameZh
            muscleGroup = exercise.muscleGroup
            equipment = exercise.equipment
            primaryMuscles = exercise.primaryMuscles
            secondaryMuscles = exercise.secondaryMuscles
            isCustom = exercise.isCustom
            presetId = exercise.presetId
            mediaKey = exercise.mediaKey
            defaultWeightLow = exercise.defaultWeightLow
            defaultWeightMid = exercise.defaultWeightMid
            defaultWeightHigh = exercise.defaultWeightHigh
            defaultRepsLow = exercise.defaultRepsLow
            defaultRepsMid = exercise.defaultRepsMid
            defaultRepsHigh = exercise.defaultRepsHigh
        }
    }

    private func makeUserDefaults() -> UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    private func cleanUp(_ userDefaults: UserDefaults) {
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    private func makeCatalogData(version: String, exercises: [[String: Any]]) -> Data {
        let catalog: [String: Any] = ["version": version, "exercises": exercises]
        return (try? JSONSerialization.data(withJSONObject: catalog)) ?? Data()
    }

    private func makeExerciseJSON(
        id: String,
        nameEn: String,
        nameZh: String = "",
        muscleGroup: String = "chest",
        equipment: String = "barbell",
        primaryMuscles: [String] = [],
        secondaryMuscles: [String] = [],
        defaultWeightLow: Double? = nil,
        defaultWeightMid: Double? = nil,
        defaultWeightHigh: Double? = nil,
        mediaKey: String? = nil,
        legacyNames: [String]? = nil,
        source: String? = nil,
        sourceData: [String: Any]? = nil
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "id": id,
            "nameEn": nameEn,
            "nameZh": nameZh,
            "muscleGroup": muscleGroup,
            "equipment": equipment,
            "primaryMuscles": primaryMuscles,
            "secondaryMuscles": secondaryMuscles,
        ]
        if let low = defaultWeightLow { payload["defaultWeightLow"] = low }
        if let mid = defaultWeightMid { payload["defaultWeightMid"] = mid }
        if let high = defaultWeightHigh { payload["defaultWeightHigh"] = high }
        if let mediaKey { payload["mediaKey"] = mediaKey }
        if let legacyNames { payload["legacyNames"] = legacyNames }
        if let source { payload["source"] = source }
        if let sourceData { payload["sourceData"] = sourceData }
        return payload
    }

    private func makeInstructionMap(
        base: String,
        omitting omittedLanguages: Set<String> = [],
        emptyLanguages: Set<String> = []
    ) -> [String: String] {
        Dictionary(uniqueKeysWithValues: requiredInstructionLanguages.compactMap { language in
            guard !omittedLanguages.contains(language) else { return nil }
            if emptyLanguages.contains(language) {
                return (language, "")
            }
            return (language, "\(base)-\(language)")
        })
    }

    private func makeInstructionStepsMap(
        base: String,
        omitting omittedLanguages: Set<String> = [],
        emptyLanguages: Set<String> = []
    ) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: requiredInstructionLanguages.compactMap { language in
            guard !omittedLanguages.contains(language) else { return nil }
            if emptyLanguages.contains(language) {
                return (language, [])
            }
            return (language, ["\(base)-\(language)-step-1", "\(base)-\(language)-step-2"])
        })
    }

    private func makeSourceDataJSON(
        id: String,
        name: String,
        equipment: String = "barbell",
        target: String = "pectoralis major",
        muscleGroup: String = "anterior deltoid",
        secondaryMuscles: [String] = ["anterior deltoid", "triceps"],
        omittingInstructionLanguages: Set<String> = [],
        emptyInstructionLanguages: Set<String> = [],
        omittingInstructionStepLanguages: Set<String> = [],
        emptyInstructionStepLanguages: Set<String> = []
    ) -> [String: Any] {
        [
            "id": id,
            "name": name,
            "category": "strength",
            "body_part": "chest",
            "equipment": equipment,
            "target": target,
            "muscle_group": muscleGroup,
            "secondary_muscles": secondaryMuscles,
            "instructions": makeInstructionMap(
                base: id,
                omitting: omittingInstructionLanguages,
                emptyLanguages: emptyInstructionLanguages
            ),
            "instruction_steps": makeInstructionStepsMap(
                base: id,
                omitting: omittingInstructionStepLanguages,
                emptyLanguages: emptyInstructionStepLanguages
            ),
            "media_id": "media-\(id)",
            "image": "images/\(id).jpg",
            "gif_url": "videos/\(id).gif",
            "attribution": "Source attribution \(id)",
            "created_at": "2026-08-17T00:00:00Z",
        ]
    }

    private func expectSeedError(
        _ expected: ExerciseSeeder.SeedError,
        catalogData: Data,
        context: ModelContext,
        userDefaults: UserDefaults
    ) {
        do {
            try ExerciseSeeder.seed(context: context, userDefaults: userDefaults, catalogData: catalogData)
            Issue.record("Expected seed to throw \(expected)")
        } catch let error as ExerciseSeeder.SeedError {
            #expect(error == expected)
        } catch {
            Issue.record("Expected ExerciseSeeder.SeedError, got \(error)")
        }
    }

    private func fetchExercise(presetId: String, context: ModelContext) throws -> Exercise? {
        try context.fetch(FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.presetId == presetId }
        )).first
    }

    private struct BundledCatalogEnvelope: Decodable {
        struct BundledExercise: Decodable { let id: String }
        let version: String
        let exercises: [BundledExercise]
    }

    private func loadBundledCatalog() throws -> BundledCatalogEnvelope {
        let url = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.catalogResourceName, withExtension: "json")
        )
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(BundledCatalogEnvelope.self, from: data)
    }

    private func bundledCatalogPresetCount() throws -> Int {
        try loadBundledCatalog().exercises.count
    }

    private func bundledCatalogVersion() -> String {
        (try? loadBundledCatalog().version) ?? ""
    }

    @Test("Calf correction repairs existing presets without changing identity or user fields", arguments: ["4", "5"])
    func repairsExistingCalfPresets(storedVersion: String) throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }
        let ids = [
            "550e8400-e29b-41d4-a716-446655440039",
            "550e8400-e29b-41d4-a716-446655440199",
            "550e8400-e29b-41d4-a716-446655440200",
            "550e8400-e29b-41d4-a716-446655440202",
        ]
        let catalog = makeCatalogData(version: "5", exercises: ids.map {
            makeExerciseJSON(id: $0, nameEn: "Calf Raise", muscleGroup: "legs",
                             primaryMuscles: ["calves"], source: "vitalstride")
        })
        var expectedSnapshots: [ExerciseSnapshot] = []
        var presets: [Exercise] = []
        for id in ids {
            let exercise = Exercise(
                nameEn: "User Renamed", nameZh: "", muscleGroup: .legs, equipment: .machine,
                primaryMuscles: ["calves"], secondaryMuscles: ["soleus"],
                isCustom: false, presetId: id, mediaKey: "user-media",
                defaultWeightLow: 12, defaultWeightMid: 24, defaultWeightHigh: 36,
                defaultRepsLow: 6, defaultRepsMid: 8, defaultRepsHigh: 10
            )
            expectedSnapshots.append(ExerciseSnapshot(exercise))
            exercise.secondaryMuscles = ["tibialis anterior", "soleus"]
            context.insert(exercise)
            presets.append(exercise)
        }
        let first = try #require(presets.first)
        let workout = Workout(type: .strength, startDate: .now,
                              exercises: [WorkoutExercise(order: 0, exercise: first)])
        let template = WorkoutTemplate(name: "Calves",
                                       exercises: [TemplateExercise(exercise: first, targetSets: 3, order: 0)])
        let custom = Exercise(nameEn: "Calf Raise", nameZh: "", muscleGroup: .legs,
                              equipment: .machine, secondaryMuscles: ["tibialis anterior"], isCustom: true)
        context.insert(workout)
        context.insert(template)
        context.insert(custom)
        try context.save()
        let modelIDs = presets.map(\.persistentModelID)
        let customSnapshot = ExerciseSnapshot(custom)
        defaults.set(storedVersion, forKey: ExerciseSeeder.seedVersionKey)

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog)
        let reloaded = ModelContext(container)
        for (index, id) in ids.enumerated() {
            let exercise = try #require(try fetchExercise(presetId: id, context: reloaded))
            #expect(exercise.persistentModelID == modelIDs[index])
            #expect(ExerciseSnapshot(exercise) == expectedSnapshots[index])
        }
        #expect(first.workoutExercises?.first?.workout?.persistentModelID == workout.persistentModelID)
        #expect(first.templateExercises?.first?.template?.persistentModelID == template.persistentModelID)
        #expect(ExerciseSnapshot(custom) == customSnapshot)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "5")

        var saveCount = 0
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog) {
            saveCount += 1
            try $0.save()
        }
        #expect(saveCount == 0)
    }

    @Test("Calf correction rolls back a failed same-version save and retries")
    func calfCorrectionRollsBackAndRetries() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }
        let id = "550e8400-e29b-41d4-a716-446655440039"
        let catalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(id: id, nameEn: "Machine Calf Raise", source: "vitalstride"),
        ])
        let exercise = Exercise(nameEn: "Machine Calf Raise", nameZh: "", muscleGroup: .legs,
                                equipment: .machine, secondaryMuscles: ["tibialis anterior"],
                                isCustom: false, presetId: id)
        context.insert(exercise)
        try context.save()
        defaults.set("5", forKey: ExerciseSeeder.seedVersionKey)
        do {
            try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog) { _ in
                throw SaveBoundaryError.forced
            }
            Issue.record("Expected the correction save to fail")
        } catch SaveBoundaryError.forced {
            // SwiftData may invalidate cached model values during rollback.
            // Verify the same-context fetch, persisted state, and retry below.
            let rolledBack = try #require(try fetchExercise(presetId: id, context: context))
            #expect(rolledBack.secondaryMuscles == ["tibialis anterior"])
        }
        let persisted = try #require(try fetchExercise(presetId: id, context: ModelContext(container)))
        #expect(persisted.secondaryMuscles == ["tibialis anterior"])
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "5")
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog)
        let repaired = try #require(try fetchExercise(presetId: id, context: ModelContext(container)))
        #expect(repaired.secondaryMuscles.isEmpty)
    }

    @Test("Calf correction leaves unrelated and custom presets untouched")
    func calfCorrectionExclusions() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }
        let customID = "550e8400-e29b-41d4-a716-446655440039"
        let donkeyID = "550e8400-e29b-41d4-a716-446655440201"
        let catalog = makeCatalogData(version: "5", exercises: [customID, donkeyID].map {
            makeExerciseJSON(id: $0, nameEn: "Calf Raise", source: "vitalstride")
        })
        for id in [customID, donkeyID] {
            context.insert(Exercise(nameEn: "Calf Raise", nameZh: "", muscleGroup: .legs,
                                    equipment: .machine, secondaryMuscles: ["tibialis anterior"],
                                    isCustom: id == customID, presetId: id))
        }
        try context.save()
        defaults.set("5", forKey: ExerciseSeeder.seedVersionKey)
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog)
        for id in [customID, donkeyID] {
            let exercise = try #require(try fetchExercise(presetId: id, context: context))
            #expect(exercise.secondaryMuscles == ["tibialis anterior"])
        }
    }

    // MARK: - Full Bundle Tests

    @Test("Seeds full bundled catalog into empty container with presetId")
    func seedsIntoEmptyContainer() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let expectedCount = try bundledCatalogPresetCount()

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == false }
        )
        let exercises = try context.fetch(descriptor)
        #expect(exercises.count == expectedCount)

        let withPresetId = exercises.filter { $0.presetId != nil }
        #expect(withPresetId.count == expectedCount)
    }

    @Test("Idempotent — same version does not duplicate")
    func idempotent() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let expectedCount = try bundledCatalogPresetCount()

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == false }
        )
        let count = try context.fetchCount(descriptor)
        #expect(count == expectedCount)
    }

    @Test("Does not affect custom exercises")
    func doesNotAffectCustomExercises() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let expectedCount = try bundledCatalogPresetCount()

        let custom = Exercise(
            nameEn: "My Custom Exercise",
            nameZh: "自定义动作",
            muscleGroup: .chest,
            equipment: .bodyweight,
            isCustom: true
        )
        context.insert(custom)
        try context.save()

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let customDescriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == true }
        )
        let customCount = try context.fetchCount(customDescriptor)
        #expect(customCount == 1)

        let presetDescriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == false }
        )
        let presetCount = try context.fetchCount(presetDescriptor)
        #expect(presetCount == expectedCount)
    }

    @Test("Seeded data matches JSON source")
    func dataMatchesJSON() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.nameEn == "Barbell Bench Press" }
        )
        let results = try context.fetch(descriptor)
        #expect(results.count == 1)

        let benchPress = try #require(results.first)
        #expect(benchPress.nameZh == "杠铃卧推")
        #expect(benchPress.muscleGroup == .chest)
        #expect(benchPress.equipment == .barbell)
        #expect(benchPress.primaryMuscles == ["pectorals"])
        #expect(benchPress.secondaryMuscles == ["triceps", "shoulders"])
        #expect(benchPress.isCustom == false)
        #expect(benchPress.presetId == "550e8400-e29b-41d4-a716-446655440001")
    }

    @Test("Stores version after successful seed")
    func storesVersion() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == bundledCatalogVersion())
    }

    @Test("V5 bounded repair handles existing rows and preserves protected provenance")
    func boundedV5ChineseRepair() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let rows: [(id: String, sourceID: String, nameEn: String, nameZh: String)] = [
            ("bb6fc1a3-3e20-557f-99ff-60748b8e9e4e", "0968", "Band Alternating Biceps Curl", "弹力带交替二头肌弯举"),
            ("965212cf-b562-5e0b-b3c5-6af8c49b3562", "0969", "Band Alternating V-Up", "弹力带交替V字卷腹"),
            ("f277a5ec-4f64-5a57-a4dd-f825573bcd06", "0970", "Band Assisted Pull-Up", "弹力带辅助引体向上"),
            ("3a42aaea-1d48-5332-bbc1-a31fba717b97", "0971", "Band Assisted Wheel Rollerout", "弹力带辅助健腹轮滚动"),
            ("85b5e236-656e-510d-9eb1-754f32a2e6b8", "1254", "Band Bench Press", "弹力带卧推"),
            ("b559a6f2-e257-5c16-9871-476c26d4eacb", "0980", "Band Bent-Over Hip Extension", "弹力带俯身髋部伸展"),
            ("7c5349ea-6e2c-5a21-8b2f-614bdb7e27c5", "0974", "Band Close-Grip Pulldown", "弹力带窄握下拉"),
            ("15eedfc8-e571-5189-8d34-f945fef183b6", "0975", "Band Close-Grip Push-Up", "弹力带窄握俯卧撑"),
        ]
        let catalogV5 = makeCatalogData(
            version: "5",
            exercises: rows.map { row in
                makeExerciseJSON(
                    id: row.id,
                    nameEn: row.nameEn,
                    nameZh: row.nameZh,
                    equipment: "band",
                    primaryMuscles: ["biceps"],
                    secondaryMuscles: ["forearms"],
                    source: "hasaneyldrm/exercises-dataset",
                    sourceData: makeSourceDataJSON(
                        id: row.sourceID,
                        name: row.nameEn.lowercased(),
                        equipment: "band",
                        target: "biceps",
                        muscleGroup: "forearms",
                        secondaryMuscles: ["forearms"]
                    )
                )
            }
        )

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)
        let ids = rows.map(\.id)
        let expectedNames = rows.map(\.nameZh)
        let exercises = try ids.map { try #require(try fetchExercise(presetId: $0, context: context)) }
        for exercise in exercises {
            exercise.nameZh = exercise.nameEn
        }
        exercises[1].nameZh = "已有翻译"
        exercises[2].nameEn = "用户改名"
        exercises[3].isCustom = true
        let importedWorkout = Workout(type: .strength, startDate: .now, source: .imported,
                                      exercises: [WorkoutExercise(order: 0, exercise: exercises[4])])
        context.insert(importedWorkout)
        try context.save()
        defaults.set("5", forKey: ExerciseSeeder.seedVersionKey)

        var saveCount = 0
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5) {
            saveCount += 1
            try $0.save()
        }

        let repaired = try ids.map { try #require(try fetchExercise(presetId: $0, context: context)) }
        #expect(repaired[0].nameZh == expectedNames[0])
        #expect(repaired[1].nameZh == "已有翻译")
        #expect(repaired[2].nameEn == "用户改名")
        #expect(repaired[2].nameZh == "Band Assisted Pull-Up")
        #expect(repaired[3].nameZh == repaired[3].nameEn)
        #expect(repaired[4].nameZh == repaired[4].nameEn)
        #expect(repaired[5].nameZh == expectedNames[5])
        #expect(repaired[6].nameZh == expectedNames[6])
        #expect(repaired[7].nameZh == expectedNames[7])
        #expect(saveCount == 1)

        var repeatSaveCount = 0
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5) {
            repeatSaveCount += 1
            try $0.save()
        }
        #expect(repeatSaveCount == 0)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == rows.count)
    }

    @Test("Catalog v6 prunes unused retired presets while preserving WorkoutExercise and TemplateExercise references")
    func v6PrunesUnusedRetiredPresetsAndPreservesReferencedRows() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "kept-sled",
                nameEn: "Sled 45в° Leg Press",
                nameZh: "Sled 45в° Leg Press",
                muscleGroup: "legs",
                equipment: "sled_machine",
                primaryMuscles: ["glutes"],
                secondaryMuscles: ["quads"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "0739",
                    name: "sled 45° leg press",
                    equipment: "sled machine",
                    target: "glutes",
                    muscleGroup: "quads",
                    secondaryMuscles: ["quads"]
                )
            ),
            makeExerciseJSON(
                id: "retired-unused",
                nameEn: "Cycle Cross Trainer",
                nameZh: "椭圆机",
                muscleGroup: "fullBody",
                equipment: "leverage_machine",
                primaryMuscles: ["quads"],
                secondaryMuscles: ["calves"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "2331",
                    name: "cycle cross trainer",
                    equipment: "leverage machine",
                    target: "quads",
                    muscleGroup: "calves",
                    secondaryMuscles: ["calves"]
                )
            ),
            makeExerciseJSON(
                id: "retired-workout-ref",
                nameEn: "Stationary Bike Walk",
                nameZh: "动感单车慢骑",
                muscleGroup: "fullBody",
                equipment: "leverage_machine",
                primaryMuscles: ["quads"],
                secondaryMuscles: ["calves"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "0798",
                    name: "stationary bike walk",
                    equipment: "leverage machine",
                    target: "quads",
                    muscleGroup: "calves",
                    secondaryMuscles: ["calves"]
                )
            ),
            makeExerciseJSON(
                id: "retired-template-ref",
                nameEn: "Walking On Incline Treadmill",
                nameZh: "跑步机爬坡快走",
                muscleGroup: "fullBody",
                equipment: "leverage_machine",
                primaryMuscles: ["quads"],
                secondaryMuscles: ["calves"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "3666",
                    name: "walking on incline treadmill",
                    equipment: "leverage machine",
                    target: "quads",
                    muscleGroup: "calves",
                    secondaryMuscles: ["calves"]
                )
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        let workoutReferenced = try #require(try fetchExercise(presetId: "retired-workout-ref", context: context))
        let templateReferenced = try #require(try fetchExercise(presetId: "retired-template-ref", context: context))
        let custom = Exercise(
            nameEn: "Custom Hold",
            nameZh: "自定义动作",
            muscleGroup: .core,
            equipment: .bodyweight,
            isCustom: true
        )
        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [WorkoutExercise(order: 0, exercise: workoutReferenced)]
        )
        let template = WorkoutTemplate(
            name: "Warmup Template",
            exercises: [TemplateExercise(exercise: templateReferenced, targetSets: 3, order: 0)]
        )
        context.insert(custom)
        context.insert(workout)
        context.insert(template)
        try context.save()

        let catalogV6 = makeCatalogData(version: "6", exercises: [
            makeExerciseJSON(
                id: "kept-sled",
                nameEn: "Sled 45° Leg Press",
                nameZh: "45度倒蹬机蹬腿",
                muscleGroup: "legs",
                equipment: "sled_machine",
                primaryMuscles: ["glutes"],
                secondaryMuscles: ["quads"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "0739",
                    name: "sled 45° leg press",
                    equipment: "sled machine",
                    target: "glutes",
                    muscleGroup: "quads",
                    secondaryMuscles: ["quads"]
                )
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV6)

        #expect(try fetchExercise(presetId: "retired-unused", context: context) == nil)
        let preservedWorkoutRef = try #require(try fetchExercise(presetId: "retired-workout-ref", context: context))
        let preservedTemplateRef = try #require(try fetchExercise(presetId: "retired-template-ref", context: context))
        let updatedSled = try #require(try fetchExercise(presetId: "kept-sled", context: context))
        #expect(preservedWorkoutRef.workoutExercises?.count == 1)
        #expect(preservedTemplateRef.templateExercises?.count == 1)
        #expect(updatedSled.nameEn == "Sled 45° Leg Press")
        #expect(updatedSled.nameZh == "45度倒蹬机蹬腿")
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "6")

        var repeatSaveCount = 0
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV6) {
            repeatSaveCount += 1
            try $0.save()
        }
        #expect(repeatSaveCount == 0)
    }

    @Test("Catalog v6 to v7 upgrade inserts 24 new presets, reclassifies battle ropes to rope, and preserves workouts/templates")
    func v6ToV7UpgradeReclassifiesBattleRopesAndInsertsNewPresets() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogURL = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.catalogResourceName, withExtension: "json")
        )
        let v7Data = try Data(contentsOf: catalogURL)
        let v7Object = try #require(JSONSerialization.jsonObject(with: v7Data) as? [String: Any])
        let v7Rows = try #require(v7Object["exercises"] as? [[String: Any]])
        #expect(v7Rows.count == 340)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceDataURL = repoRoot
            .appendingPathComponent("docs")
            .appendingPathComponent("data")
            .appendingPathComponent("exercises-source-data.json")
        let sourceDataBytes = try Data(contentsOf: sourceDataURL)
        let sourceDataMap = try #require(JSONSerialization.jsonObject(with: sourceDataBytes) as? [String: Any])

        let battleRopeIDs: Set<String> = [
            "550e8400-e29b-41d4-a716-446655440280",
            "550e8400-e29b-41d4-a716-446655440281",
            "550e8400-e29b-41d4-a716-446655440282",
        ]
        // Construct a realistic v6 store: original 316 presets with the 3 battle ropes still marked `cable`
        // and inline `sourceData` on upstream rows.
        let localizedTables = ExerciseLocalization.loadBilingualTables(bundle: .main)
        let v6Rows: [[String: Any]] = v7Rows.prefix(316).map { row in
            var copy = row
            if let nameKey = copy["nameKey"] as? String {
                copy["nameEn"] = localizedTables.en[nameKey]
                copy["nameZh"] = localizedTables.zhHans[nameKey]
                copy.removeValue(forKey: "nameKey")
            }
            if let id = copy["id"] as? String {
                if battleRopeIDs.contains(id) {
                    copy["equipment"] = "cable"
                }
                if let sd = sourceDataMap[id] {
                    copy["sourceData"] = sd
                }
            }
            copy.removeValue(forKey: "searchKeywords")
            return copy
        }
        let v6Data = makeCatalogData(version: "6", exercises: v6Rows)
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: v6Data)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 316)
        let slamBefore = try #require(try fetchExercise(presetId: "550e8400-e29b-41d4-a716-446655440280", context: context))
        #expect(slamBefore.equipment == .cable)
        let slamModelID = slamBefore.persistentModelID

        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [WorkoutExercise(order: 0, exercise: slamBefore)]
        )
        let template = WorkoutTemplate(
            name: "Conditioning",
            exercises: [TemplateExercise(exercise: slamBefore, targetSets: 4, order: 0)]
        )
        let custom = Exercise(
            nameEn: "Custom Cable Move",
            nameZh: "自定义绳索动作",
            muscleGroup: .back,
            equipment: .cable,
            isCustom: true
        )
        context.insert(workout)
        context.insert(template)
        context.insert(custom)
        try context.save()

        // Upgrade to bundled dual-file v7 catalog (validating split sourceData as well).
        try ExerciseSeeder.seed(
            context: context,
            userDefaults: defaults,
            catalogData: v7Data,
            sourceData: sourceDataBytes
        )

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == ExerciseSeeder.currentCatalogVersion)
        let presets = try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.isCustom == false }))
        #expect(presets.count == 340)

        for id in battleRopeIDs {
            let rope = try #require(try fetchExercise(presetId: id, context: context))
            #expect(rope.equipment == .rope)
            #expect(rope.section == .other)
        }

        let slamAfter = try #require(try fetchExercise(presetId: "550e8400-e29b-41d4-a716-446655440280", context: context))
        #expect(slamAfter.persistentModelID == slamModelID)
        #expect(slamAfter.workoutExercises?.count == 1)
        #expect(slamAfter.templateExercises?.count == 1)

        let neutralPulldown = try #require(try fetchExercise(presetId: "550e8400-e29b-41d4-a716-446655440301", context: context))
        #expect(neutralPulldown.nameEn == "Neutral-Grip Lat Pulldown")
        #expect(neutralPulldown.nameZh == "对握高位下拉")
        #expect(neutralPulldown.equipment == .cable)

        let customs = try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.isCustom == true }))
        #expect(customs.count == 1)
        #expect(customs.first?.equipment == .cable)

        // Second v7 pass is idempotent with zero saves.
        var repeatSaveCount = 0
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: v7Data) {
            repeatSaveCount += 1
            try $0.save()
        }
        #expect(repeatSaveCount == 0)
    }

    // MARK: - Version Skip + Empty DB Recovery

    @Test("Skips seed when version unchanged and presets exist")
    func skipsWhenVersionUnchangedAndPresetsExist() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)
        let countAfterFirst = try context.fetchCount(FetchDescriptor<Exercise>())
        #expect(countAfterFirst == 2)

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)
        let countAfterSecond = try context.fetchCount(FetchDescriptor<Exercise>())
        #expect(countAfterSecond == 2)
    }

    @Test("Seeds into empty DB even when UserDefaults has matching version")
    func seedsEmptyDBDespiteMatchingVersion() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        defaults.set("1", forKey: ExerciseSeeder.seedVersionKey)

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let count = try context.fetchCount(FetchDescriptor<Exercise>())
        #expect(count == 2)
    }

    // MARK: - Incremental Seed with Fixtures

    @Test("New version inserts only added exercises")
    func newVersionInsertsOnlyAdded() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
            makeExerciseJSON(id: "ex-3", nameEn: "Exercise C", muscleGroup: "back"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let allDescriptor = FetchDescriptor<Exercise>()
        let all = try context.fetch(allDescriptor)
        #expect(all.count == 3)

        let newExercise = all.first { $0.presetId == "ex-3" }
        #expect(newExercise?.nameEn == "Exercise C")
        #expect(newExercise?.muscleGroup == .back)

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "2")
    }

    @Test("New version does not delete exercises removed from JSON")
    func newVersionDoesNotDeleteRemoved() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
            makeExerciseJSON(id: "ex-3", nameEn: "Exercise C"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 3)

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-3", nameEn: "Exercise C"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.count == 3)

        let removed = all.first { $0.presetId == "ex-2" }
        #expect(removed != nil)
        #expect(removed?.nameEn == "Exercise B")
    }

    @Test("Does not overwrite existing exercises on version upgrade")
    func doesNotOverwriteExisting() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A", nameZh: "动作A"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A Renamed", nameZh: "动作A改名"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.count == 1)
        #expect(all.first?.nameEn == "Exercise A")
        #expect(all.first?.nameZh == "动作A")
    }

    // MARK: - Migration

    @Test("Catalog v4 backfills nameZh for presets whose Chinese name was never translated")
    func backfillsUntranslatedChineseName() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // v3: a preset whose nameZh was never translated (equals nameEn), plus
        // one that already has a Chinese name (nameZh differs).
        let catalogV3 = makeCatalogData(version: "3", exercises: [
            makeExerciseJSON(id: "ex-en", nameEn: "Air Bike", nameZh: "Air Bike"),
            makeExerciseJSON(id: "ex-zh", nameEn: "Bench Press", nameZh: "卧推"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV3)

        // v4: the untranslated one now has a Chinese name; the other unchanged.
        let catalogV4 = makeCatalogData(version: "4", exercises: [
            makeExerciseJSON(id: "ex-en", nameEn: "Air Bike", nameZh: "空中蹬车卷腹"),
            makeExerciseJSON(id: "ex-zh", nameEn: "Bench Press", nameZh: "卧推"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV4)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        let byId = Dictionary(uniqueKeysWithValues: all.compactMap { ex in ex.presetId.map { ($0, ex) } })
        #expect(byId["ex-en"]?.nameZh == "空中蹬车卷腹")  // untranslated → backfilled
        #expect(byId["ex-zh"]?.nameZh == "卧推")           // already translated → untouched
    }

    @Test("Catalog v4 does not clobber an already-translated preset name")
    func backfillSkipsAlreadyTranslated() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV3 = makeCatalogData(version: "3", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Squat", nameZh: "深蹲"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV3)

        // v4 changes the catalog nameZh — backfill must NOT overwrite, because
        // the stored value was already translated (nameZh != nameEn).
        let catalogV4 = makeCatalogData(version: "4", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Squat", nameZh: "杠铃深蹲"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV4)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.first?.nameZh == "深蹲")  // unchanged
    }

    @Test("Migration backfills presetId on existing preset exercises")
    func migrationBackfillsPresetId() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let legacy = Exercise(
            nameEn: "Exercise A",
            nameZh: "动作A",
            muscleGroup: .chest,
            equipment: .barbell,
            isCustom: false
        )
        context.insert(legacy)
        try context.save()

        #expect(legacy.presetId == nil)

        let catalog = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog)

        #expect(legacy.presetId == "ex-1")

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.count == 2)

        let exerciseB = all.first { $0.presetId == "ex-2" }
        #expect(exerciseB?.nameEn == "Exercise B")
    }

    @Test("Migration assigns renamed upstream v5 preset in place from nil-version legacy rows")
    func migrationBackfillsRenamedUpstreamPresetInPlace() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let legacy = Exercise(
            nameEn: "Legacy Bench Press",
            nameZh: "旧卧推",
            muscleGroup: .chest,
            equipment: .barbell,
            primaryMuscles: ["pectoralis major"],
            secondaryMuscles: ["triceps"],
            isCustom: false,
            mediaKey: "user-media",
            defaultWeightLow: 81,
            defaultWeightMid: 96,
            defaultWeightHigh: 121,
            defaultRepsLow: 6,
            defaultRepsMid: 10,
            defaultRepsHigh: 14
        )
        context.insert(legacy)

        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [WorkoutExercise(order: 0, exercise: legacy)]
        )
        let template = WorkoutTemplate(
            name: "Legacy Push Day",
            exercises: [TemplateExercise(exercise: legacy, targetSets: 4, order: 0)]
        )
        context.insert(workout)
        context.insert(template)
        try context.save()

        let legacyModelID = legacy.persistentModelID

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Canonical Incline Press",
                nameZh: "旧卧推",
                muscleGroup: "shoulders",
                equipment: "dumbbell",
                primaryMuscles: ["upper chest"],
                secondaryMuscles: ["front delts", "triceps"],
                defaultWeightLow: 10,
                defaultWeightMid: 20,
                defaultWeightHigh: 30,
                mediaKey: "catalog-media",
                legacyNames: ["Legacy Bench Press"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-0001",
                    name: "canonical incline press",
                    equipment: "dumbbell",
                    target: "upper chest",
                    muscleGroup: "front delts",
                    secondaryMuscles: ["front delts", "triceps"]
                )
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        let migrated = try #require(try fetchExercise(presetId: "upstream-1", context: context))
        #expect(migrated.persistentModelID == legacyModelID)
        #expect(migrated.nameEn == "Canonical Incline Press")
        #expect(migrated.nameZh == "旧卧推")
        #expect(migrated.muscleGroup == .shoulders)
        #expect(migrated.equipment == .dumbbell)
        #expect(migrated.primaryMuscles == ["upper chest"])
        #expect(migrated.secondaryMuscles == ["front delts", "triceps"])
        #expect(migrated.mediaKey == "user-media")
        #expect(migrated.defaultWeightLow == 81)
        #expect(migrated.defaultWeightMid == 96)
        #expect(migrated.defaultWeightHigh == 121)
        #expect(migrated.defaultRepsLow == 6)
        #expect(migrated.defaultRepsMid == 10)
        #expect(migrated.defaultRepsHigh == 14)
        #expect((migrated.workoutExercises ?? []).count == 1)
        #expect((migrated.templateExercises ?? []).count == 1)
        #expect(migrated.workoutExercises?.first?.workout?.persistentModelID == workout.persistentModelID)
        #expect(migrated.templateExercises?.first?.template?.persistentModelID == template.persistentModelID)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 1)
        #expect(try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId == nil })).isEmpty)
    }

    @Test("Migration does not guess when a legacy English alias is ambiguous")
    func migrationDoesNotGuessAmbiguousLegacyAlias() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let legacy = Exercise(
            nameEn: "Shared Legacy Name",
            nameZh: "旧动作一",
            muscleGroup: .chest,
            equipment: .barbell,
            isCustom: false,
            mediaKey: "catalog-media-1",
            defaultWeightLow: 10,
            defaultWeightMid: 20,
            defaultWeightHigh: 30
        )
        context.insert(legacy)
        try context.save()

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Canonical Move One",
                nameZh: "旧动作一",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                defaultWeightLow: 10,
                defaultWeightMid: 20,
                defaultWeightHigh: 30,
                mediaKey: "catalog-media-1",
                legacyNames: ["Shared Legacy Name"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "canonical move one",
                    target: "pectoralis major",
                    secondaryMuscles: ["triceps"]
                )
            ),
            makeExerciseJSON(
                id: "upstream-2",
                nameEn: "Canonical Move Two",
                nameZh: "旧动作二",
                muscleGroup: "back",
                equipment: "cable",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                legacyNames: ["Shared Legacy Name"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-2",
                    name: "canonical move two",
                    equipment: "cable",
                    target: "lats",
                    muscleGroup: "biceps",
                    secondaryMuscles: ["biceps"]
                )
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        #expect(legacy.presetId == nil)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 3)
        #expect(try fetchExercise(presetId: "upstream-1", context: context) != nil)
        #expect(try fetchExercise(presetId: "upstream-2", context: context) != nil)
    }

    @Test("Custom exercises not affected by migration or incremental seed")
    func customExercisesUnaffectedWithFixtures() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let custom = Exercise(
            nameEn: "My Move",
            nameZh: "自定义",
            muscleGroup: .arms,
            equipment: .bodyweight,
            isCustom: true
        )
        context.insert(custom)
        try context.save()

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let customDescriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == true }
        )
        let customs = try context.fetch(customDescriptor)
        #expect(customs.count == 1)
        #expect(customs.first?.nameEn == "My Move")
        #expect(customs.first?.presetId == nil)
    }

    // MARK: - v1 → v2 backfill (defaultWeight)

    @Test("Seeds new exercises with defaultWeight from JSON on fresh install")
    func seedsWithDefaultWeightOnFreshInstall() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalog = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(
                id: "bench",
                nameEn: "Bench Press",
                defaultWeightLow: 80,
                defaultWeightMid: 60,
                defaultWeightHigh: 40
            ),
            makeExerciseJSON(
                id: "plank",
                nameEn: "Plank",
                muscleGroup: "core",
                equipment: "bodyweight"
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalog)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.count == 2)

        let bench = try #require(all.first { $0.presetId == "bench" })
        #expect(bench.defaultWeightLow == 80)
        #expect(bench.defaultWeightMid == 60)
        #expect(bench.defaultWeightHigh == 40)

        let plank = try #require(all.first { $0.presetId == "plank" })
        #expect(plank.defaultWeightLow == nil)
        #expect(plank.defaultWeightMid == nil)
        #expect(plank.defaultWeightHigh == nil)
    }

    @Test("v1 → v2 upgrade backfills defaultWeight on existing presets")
    func backfillsDefaultsOnV2Upgrade() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // v1: no defaultWeight fields → presets stored with nil
        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "bench", nameEn: "Bench Press"),
            makeExerciseJSON(id: "plank", nameEn: "Plank",
                             muscleGroup: "core", equipment: "bodyweight"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let benchV1 = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "bench" }
            )).first
        )
        #expect(benchV1.defaultWeightLow == nil)

        // v2: same presets now carry weights → backfill should populate them
        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(
                id: "bench",
                nameEn: "Bench Press",
                defaultWeightLow: 80,
                defaultWeightMid: 60,
                defaultWeightHigh: 40
            ),
            makeExerciseJSON(id: "plank", nameEn: "Plank",
                             muscleGroup: "core", equipment: "bodyweight"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let benchV2 = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "bench" }
            )).first
        )
        #expect(benchV2.defaultWeightLow == 80)
        #expect(benchV2.defaultWeightMid == 60)
        #expect(benchV2.defaultWeightHigh == 40)

        // Plank preset stays nil (core / bodyweight — no baseline)
        let plankV2 = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "plank" }
            )).first
        )
        #expect(plankV2.defaultWeightLow == nil)

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "2")
    }

    @Test("v1 → v2 backfill does not overwrite user-modified weight values")
    func backfillDoesNotOverwriteUserValues() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV1 = makeCatalogData(version: "1", exercises: [
            makeExerciseJSON(id: "bench", nameEn: "Bench Press"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV1)

        let bench = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "bench" }
            )).first
        )
        // Simulate user overriding the low bucket only
        bench.defaultWeightLow = 100
        try context.save()

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(
                id: "bench",
                nameEn: "Bench Press",
                defaultWeightLow: 80,
                defaultWeightMid: 60,
                defaultWeightHigh: 40
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let benchAfter = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "bench" }
            )).first
        )
        // User's Low value preserved; nil Mid/High filled from DTO
        #expect(benchAfter.defaultWeightLow == 100)
        #expect(benchAfter.defaultWeightMid == 60)
        #expect(benchAfter.defaultWeightHigh == 40)
    }

    @Test("Backfill leaves isCustom exercises alone")
    func backfillIgnoresCustomExercises() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let custom = Exercise(
            nameEn: "My Move",
            nameZh: "自定义",
            muscleGroup: .chest,
            equipment: .barbell,
            isCustom: true
        )
        context.insert(custom)
        try context.save()

        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(
                id: "bench",
                nameEn: "Bench Press",
                defaultWeightLow: 80,
                defaultWeightMid: 60,
                defaultWeightHigh: 40
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let customs = try context.fetch(FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == true }
        ))
        #expect(customs.count == 1)
        #expect(customs.first?.defaultWeightLow == nil)
        #expect(customs.first?.defaultWeightMid == nil)
        #expect(customs.first?.defaultWeightHigh == nil)
    }

    // MARK: - v2 → v3 mediaKey + incremental upsert

    @Test("DTO tolerates JSON without mediaKey (v2 back-compat)")
    func dtoDecodesWithoutMediaKey() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // Payload without a `mediaKey` field at all — simulates v2 JSON.
        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let bench = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-1" }
            )).first
        )
        #expect(bench.mediaKey == nil)
    }

    @Test("DTO decodes mediaKey when present in v3 JSON")
    func dtoDecodesMediaKeyWhenPresent() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV3 = makeCatalogData(version: "3", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A", mediaKey: "bench-001"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV3)

        let a = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-1" }
            )).first
        )
        #expect(a.mediaKey == "bench-001")

        let b = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-2" }
            )).first
        )
        #expect(b.mediaKey == nil)
    }

    @Test("v2 → v3 upgrade preserves existing presets, inserts new, leaves custom alone")
    func v2ToV3IncrementalUpsert() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // v2: two presets + one user custom action already in DB.
        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let custom = Exercise(
            nameEn: "My Move",
            nameZh: "自定义",
            muscleGroup: .arms,
            equipment: .bodyweight,
            isCustom: true
        )
        context.insert(custom)
        try context.save()

        // Simulate user having edited Exercise A after v2 seeded it — v3
        // must not overwrite user-authored fields.
        let aBefore = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-1" }
            )).first
        )
        aBefore.defaultWeightLow = 999
        try context.save()

        // v3: same two presets (now with mediaKey) + one net-new preset.
        let catalogV3 = makeCatalogData(version: "3", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A", mediaKey: "a-001"),
            makeExerciseJSON(id: "ex-2", nameEn: "Exercise B", mediaKey: "b-001"),
            makeExerciseJSON(id: "ex-3", nameEn: "Exercise C",
                             muscleGroup: "back", mediaKey: "c-001"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV3)

        // Presets: 2 preserved + 1 inserted = 3.
        let presets = try context.fetch(FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == false }
        ))
        #expect(presets.count == 3)

        // Existing presets preserved (identity + user-authored field kept).
        let aAfter = try #require(presets.first { $0.presetId == "ex-1" })
        #expect(aAfter.nameEn == "Exercise A")
        #expect(aAfter.defaultWeightLow == 999)
        // mediaKey was nil pre-upgrade → backfilled from v3 DTO.
        #expect(aAfter.mediaKey == "a-001")

        let bAfter = try #require(presets.first { $0.presetId == "ex-2" })
        #expect(bAfter.mediaKey == "b-001")

        // Net-new preset inserted with its mediaKey.
        let cAfter = try #require(presets.first { $0.presetId == "ex-3" })
        #expect(cAfter.nameEn == "Exercise C")
        #expect(cAfter.muscleGroup == .back)
        #expect(cAfter.mediaKey == "c-001")

        // Custom untouched.
        let customs = try context.fetch(FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.isCustom == true }
        ))
        #expect(customs.count == 1)
        #expect(customs.first?.nameEn == "My Move")
        #expect(customs.first?.presetId == nil)
        #expect(customs.first?.mediaKey == nil)

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "3")
    }

    @Test("v2 → v3 backfill does not overwrite user-set mediaKey")
    func v3BackfillPreservesUserMediaKey() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // v2 seed with no mediaKey.
        let catalogV2 = makeCatalogData(version: "2", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV2)

        let a = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-1" }
            )).first
        )
        // Simulate a user- or migration-set mediaKey before v3.
        a.mediaKey = "user-set"
        try context.save()

        let catalogV3 = makeCatalogData(version: "3", exercises: [
            makeExerciseJSON(id: "ex-1", nameEn: "Exercise A", mediaKey: "catalog-a"),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV3)

        let aAfter = try #require(
            try context.fetch(FetchDescriptor<Exercise>(
                predicate: #Predicate { $0.presetId == "ex-1" }
            )).first
        )
        #expect(aAfter.mediaKey == "user-set")
    }

    @Test("Catalog v5 updates only canonical upstream fields in place")
    func v5UpdatesOnlyCanonicalUpstreamFieldsInPlace() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV4 = makeCatalogData(version: "4", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Legacy Bench Press",
                nameZh: "旧卧推",
                muscleGroup: "chest",
                equipment: "barbell",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                defaultWeightLow: 80,
                defaultWeightHigh: 120
            ),
            makeExerciseJSON(
                id: "vital-1",
                nameEn: "Vital Original",
                nameZh: "原生动作",
                muscleGroup: "core",
                equipment: "bodyweight",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                mediaKey: "vital-media"
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV4)

        let upstreamBefore = try #require(try fetchExercise(presetId: "upstream-1", context: context))
        upstreamBefore.defaultWeightMid = nil
        upstreamBefore.defaultRepsLow = 6
        upstreamBefore.defaultRepsMid = 11
        upstreamBefore.defaultRepsHigh = 17
        upstreamBefore.mediaKey = nil

        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [WorkoutExercise(order: 0, exercise: upstreamBefore)]
        )
        let template = WorkoutTemplate(
            name: "Push Day",
            exercises: [TemplateExercise(exercise: upstreamBefore, targetSets: 4, order: 0)]
        )
        let custom = Exercise(
            nameEn: "My Custom Move",
            nameZh: "我的自定义动作",
            muscleGroup: .legs,
            equipment: .bodyweight,
            primaryMuscles: ["quads"],
            secondaryMuscles: ["glutes"],
            isCustom: true,
            mediaKey: "custom-media",
            defaultWeightLow: 25,
            defaultWeightMid: 35,
            defaultWeightHigh: 45,
            defaultRepsLow: 8,
            defaultRepsMid: 12,
            defaultRepsHigh: 16
        )
        context.insert(workout)
        context.insert(template)
        context.insert(custom)
        try context.save()

        let upstreamModelID = upstreamBefore.persistentModelID
        let upstreamSnapshot = ExerciseSnapshot(upstreamBefore)

        let vitalBefore = try #require(try fetchExercise(presetId: "vital-1", context: context))
        let vitalModelID = vitalBefore.persistentModelID
        let vitalSnapshot = ExerciseSnapshot(vitalBefore)

        let customModelID = custom.persistentModelID
        let customSnapshot = ExerciseSnapshot(custom)

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Canonical Incline Press",
                nameZh: "新中文不应覆盖",
                muscleGroup: "shoulders",
                equipment: "dumbbell",
                primaryMuscles: ["upper chest"],
                secondaryMuscles: ["front delts", "triceps"],
                defaultWeightLow: 1,
                defaultWeightMid: 2,
                defaultWeightHigh: 3,
                mediaKey: "catalog-media",
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-0001",
                    name: "canonical incline press",
                    equipment: "dumbbell",
                    target: "upper chest",
                    muscleGroup: "front delts",
                    secondaryMuscles: ["front delts", "triceps"]
                )
            ),
            makeExerciseJSON(
                id: "vital-1",
                nameEn: "Vital Renamed",
                nameZh: "新中文也不应覆盖",
                muscleGroup: "back",
                equipment: "cable",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                defaultWeightLow: 10,
                defaultWeightMid: 20,
                defaultWeightHigh: 30,
                mediaKey: "catalog-vital-media",
                source: "vitalstride"
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        let upstreamAfter = try #require(try fetchExercise(presetId: "upstream-1", context: context))
        #expect(upstreamAfter.persistentModelID == upstreamModelID)
        #expect(upstreamAfter.nameEn == "Canonical Incline Press")
        #expect(upstreamAfter.muscleGroup == .shoulders)
        #expect(upstreamAfter.equipment == .dumbbell)
        #expect(upstreamAfter.primaryMuscles == ["upper chest"])
        #expect(upstreamAfter.secondaryMuscles == ["front delts", "triceps"])
        #expect(upstreamAfter.nameZh == upstreamSnapshot.nameZh)
        #expect(upstreamAfter.defaultWeightLow == upstreamSnapshot.defaultWeightLow)
        #expect(upstreamAfter.defaultWeightMid == upstreamSnapshot.defaultWeightMid)
        #expect(upstreamAfter.defaultWeightHigh == upstreamSnapshot.defaultWeightHigh)
        #expect(upstreamAfter.mediaKey == upstreamSnapshot.mediaKey)
        #expect(upstreamAfter.defaultRepsLow == upstreamSnapshot.defaultRepsLow)
        #expect(upstreamAfter.defaultRepsMid == upstreamSnapshot.defaultRepsMid)
        #expect(upstreamAfter.defaultRepsHigh == upstreamSnapshot.defaultRepsHigh)
        #expect((upstreamAfter.workoutExercises ?? []).count == 1)
        #expect((upstreamAfter.templateExercises ?? []).count == 1)
        #expect(upstreamAfter.workoutExercises?.first?.workout?.persistentModelID == workout.persistentModelID)
        #expect(upstreamAfter.templateExercises?.first?.template?.persistentModelID == template.persistentModelID)

        let vitalAfter = try #require(try fetchExercise(presetId: "vital-1", context: context))
        #expect(vitalAfter.persistentModelID == vitalModelID)
        #expect(ExerciseSnapshot(vitalAfter) == vitalSnapshot)

        let customAfter = try #require(
            try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.isCustom == true })).first
        )
        #expect(customAfter.persistentModelID == customModelID)
        #expect(ExerciseSnapshot(customAfter) == customSnapshot)
    }

    @Test("Catalog v5 rejects duplicate stable IDs before mutating")
    func v5RejectsDuplicateStableIDs() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "dup-id",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["chest"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "source-1", name: "source one", target: "chest", secondaryMuscles: ["triceps"])
            ),
            makeExerciseJSON(
                id: "dup-id",
                nameEn: "Canonical Two",
                nameZh: "动作二",
                muscleGroup: "back",
                equipment: "cable",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "source-2", name: "source two", equipment: "cable", target: "lats", muscleGroup: "biceps", secondaryMuscles: ["biceps"])
            ),
        ])

        expectSeedError(.duplicateExerciseID("dup-id"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)
    }

    @Test("Catalog v5 rejects duplicate upstream source IDs before mutating")
    func v5RejectsDuplicateUpstreamSourceIDs() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["chest"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "shared-source", name: "source one", target: "chest", secondaryMuscles: ["triceps"])
            ),
            makeExerciseJSON(
                id: "stable-2",
                nameEn: "Canonical Two",
                nameZh: "动作二",
                muscleGroup: "back",
                equipment: "cable",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "shared-source", name: "source two", equipment: "cable", target: "lats", muscleGroup: "biceps", secondaryMuscles: ["biceps"])
            ),
        ])

        expectSeedError(.duplicateUpstreamSourceID("shared-source"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects incomplete instruction language maps")
    func v5RejectsIncompleteInstructionLanguageMaps() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "source one",
                    equipment: "body weight",
                    target: "abs",
                    muscleGroup: "obliques",
                    secondaryMuscles: ["obliques"],
                    omittingInstructionLanguages: ["fr"]
                )
            ),
        ])

        expectSeedError(.invalidInstructionLanguages("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects upstream rows missing sourceData")
    func v5RejectsMissingSourceData() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset"
            ),
        ])

        expectSeedError(.missingSourceData("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects incomplete instruction step language maps")
    func v5RejectsIncompleteInstructionStepLanguageMaps() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "source one",
                    equipment: "body weight",
                    target: "abs",
                    muscleGroup: "obliques",
                    secondaryMuscles: ["obliques"],
                    omittingInstructionStepLanguages: ["fr"]
                )
            ),
        ])

        expectSeedError(.invalidInstructionSteps("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects empty instruction step lists")
    func v5RejectsEmptyInstructionSteps() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "source one",
                    equipment: "body weight",
                    target: "abs",
                    muscleGroup: "obliques",
                    secondaryMuscles: ["obliques"],
                    emptyInstructionStepLanguages: ["fr"]
                )
            ),
        ])

        expectSeedError(.emptyInstructionSteps("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects invalid primary muscle mirrors")
    func v5RejectsInvalidPrimaryMuscles() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["triceps"],
                secondaryMuscles: ["obliques"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "source one",
                    equipment: "body weight",
                    target: "abs",
                    muscleGroup: "obliques",
                    secondaryMuscles: ["obliques"]
                )
            ),
        ])

        expectSeedError(.invalidPrimaryMuscles("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects invalid secondary muscle mirrors")
    func v5RejectsInvalidSecondaryMuscles() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-1",
                    name: "source one",
                    equipment: "body weight",
                    target: "abs",
                    muscleGroup: "obliques",
                    secondaryMuscles: ["obliques"]
                )
            ),
        ])

        expectSeedError(.invalidSecondaryMuscles("stable-1"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 rejects unknown sources")
    func v5RejectsUnknownSources() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let invalidCatalog = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "stable-1",
                nameEn: "Unknown Source Move",
                nameZh: "未知来源动作",
                source: "third-party-source"
            ),
        ])

        expectSeedError(.unknownSource("third-party-source"), catalogData: invalidCatalog, context: context, userDefaults: defaults)

        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("Catalog v5 same-version recovery inserts missing preset IDs")
    func v5SameVersionRecoveryInsertsMissingPresetIDs() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        defaults.set("5", forKey: ExerciseSeeder.seedVersionKey)

        let existing = Exercise(
            nameEn: "Existing Upstream",
            nameZh: "已存在上游",
            muscleGroup: .chest,
            equipment: .barbell,
            primaryMuscles: ["pectoralis major"],
            secondaryMuscles: ["triceps"],
            isCustom: false,
            presetId: "upstream-1"
        )
        let stale = Exercise(
            nameEn: "Stale Preset",
            nameZh: "陈旧预设",
            muscleGroup: .back,
            equipment: .cable,
            primaryMuscles: ["lats"],
            secondaryMuscles: ["biceps"],
            isCustom: false,
            presetId: "stale-only"
        )
        context.insert(existing)
        context.insert(stale)
        try context.save()

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Recovered Upstream",
                nameZh: "恢复上游",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "source-1", name: "recovered upstream", target: "pectoralis major", secondaryMuscles: ["triceps"])
            ),
            makeExerciseJSON(
                id: "vital-1",
                nameEn: "Recovered Vital",
                nameZh: "恢复原生",
                muscleGroup: "core",
                equipment: "bodyweight",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "vitalstride"
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        let presets = try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil }))
        #expect(presets.count == 3)
        #expect(presets.contains { $0.presetId == "upstream-1" })
        #expect(presets.contains { $0.presetId == "vital-1" })
        #expect(presets.contains { $0.presetId == "stale-only" })
    }

    @Test("Catalog v5 repeated seed is idempotent once all presets exist")
    func v5RepeatedSeedIsIdempotent() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Canonical One",
                nameZh: "动作一",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(id: "source-1", name: "canonical one", target: "pectoralis major", secondaryMuscles: ["triceps"])
            ),
            makeExerciseJSON(
                id: "vital-1",
                nameEn: "Vital One",
                nameZh: "原生动作一",
                muscleGroup: "core",
                equipment: "bodyweight",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "vitalstride"
            ),
        ])

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)
        let firstIDs = Set(try context.fetch(FetchDescriptor<Exercise>()).compactMap(\.presetId))

        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV5)

        let all = try context.fetch(FetchDescriptor<Exercise>())
        #expect(all.count == 2)
        #expect(Set(all.compactMap(\.presetId)) == firstIDs)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "5")
    }

    @Test("Catalog v5 rolls back mutations and version when save boundary throws")
    func v5RollsBackWhenSaveBoundaryThrows() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV4 = makeCatalogData(version: "4", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Legacy Bench Press",
                nameZh: "旧卧推",
                muscleGroup: "chest",
                equipment: "barbell",
                primaryMuscles: ["pectoralis major"],
                secondaryMuscles: ["triceps"],
                defaultWeightLow: 80,
                defaultWeightHigh: 120
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV4)

        let upstreamBefore = try #require(try fetchExercise(presetId: "upstream-1", context: context))
        upstreamBefore.defaultWeightMid = nil
        upstreamBefore.defaultRepsLow = 7
        upstreamBefore.defaultRepsMid = 12
        upstreamBefore.defaultRepsHigh = 18
        upstreamBefore.mediaKey = nil
        try context.save()

        let modelID = upstreamBefore.persistentModelID
        let snapshot = ExerciseSnapshot(upstreamBefore)

        let catalogV5 = makeCatalogData(version: "5", exercises: [
            makeExerciseJSON(
                id: "upstream-1",
                nameEn: "Canonical Incline Press",
                nameZh: "新中文不应覆盖",
                muscleGroup: "shoulders",
                equipment: "dumbbell",
                primaryMuscles: ["upper chest"],
                secondaryMuscles: ["front delts", "triceps"],
                defaultWeightLow: 1,
                defaultWeightMid: 2,
                defaultWeightHigh: 3,
                mediaKey: "catalog-media",
                source: "hasaneyldrm/exercises-dataset",
                sourceData: makeSourceDataJSON(
                    id: "source-0001",
                    name: "canonical incline press",
                    equipment: "dumbbell",
                    target: "upper chest",
                    muscleGroup: "front delts",
                    secondaryMuscles: ["front delts", "triceps"]
                )
            ),
            makeExerciseJSON(
                id: "vital-1",
                nameEn: "Recovered Vital",
                nameZh: "恢复原生",
                muscleGroup: "core",
                equipment: "bodyweight",
                primaryMuscles: ["abs"],
                secondaryMuscles: ["obliques"],
                source: "vitalstride"
            ),
        ])

        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "4")

        #expect(throws: SaveBoundaryError.self) {
            try ExerciseSeeder.seed(
                context: context,
                userDefaults: defaults,
                catalogData: catalogV5,
                save: { _ in throw SaveBoundaryError.forced }
            )
        }

        let upstreamAfter = try #require(try fetchExercise(presetId: "upstream-1", context: context))
        #expect(upstreamAfter.persistentModelID == modelID)
        #expect(ExerciseSnapshot(upstreamAfter) == snapshot)
        #expect(try fetchExercise(presetId: "vital-1", context: context) == nil)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "4")
    }

    @Test("Pre-mutation decode failure preserves unrelated caller pending changes")
    func preMutationDecodeFailurePreservesUnrelatedPendingChanges() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let unrelated = Exercise(
            nameEn: "Caller Exercise",
            nameZh: "调用方动作",
            muscleGroup: .back,
            equipment: .barbell,
            primaryMuscles: ["lats"],
            secondaryMuscles: ["biceps"],
            isCustom: false,
            presetId: "caller-owned"
        )
        context.insert(unrelated)
        try context.save()

        unrelated.nameEn = "Caller Exercise Pending Rename"
        unrelated.defaultWeightMid = 52.5
        unrelated.secondaryMuscles = ["biceps", "rear delts"]
        let pendingSnapshot = ExerciseSnapshot(unrelated)

        let invalidJSON = Data("{".utf8)

        do {
            try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: invalidJSON)
            Issue.record("Expected invalid JSON to throw a DecodingError")
        } catch is DecodingError {
            // Expected: decoding fails before the seeder mutates the context.
        } catch {
            Issue.record("Expected DecodingError, got \(error)")
        }

        let unrelatedAfter = try #require(try fetchExercise(presetId: "caller-owned", context: context))
        #expect(ExerciseSnapshot(unrelatedAfter) == pendingSnapshot)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)
    }

    @Test("Upgrading v7 to v8 backfills nil mediaKey on upstream and vitalstride presets while preserving existing user mediaKey and relationships")
    func upgradingV7ToV8BackfillsNilMediaKeysAndPreservesExisting() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let catalogV7 = makeCatalogData(version: "7", exercises: [
            makeExerciseJSON(
                id: "upstream-media-1",
                nameEn: "Assisted Pull-Up",
                nameZh: "辅助引体向上",
                muscleGroup: "back",
                equipment: "leverage_machine",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                source: "hasaneyldrm/exercises-dataset"
            ),
            makeExerciseJSON(
                id: "vital-media-1",
                nameEn: "Barbell Back Squat",
                nameZh: "杠铃深蹲",
                muscleGroup: "legs",
                equipment: "barbell",
                primaryMuscles: ["quads"],
                secondaryMuscles: ["glutes"],
                source: "vitalstride"
            ),
            makeExerciseJSON(
                id: "vital-user-media-1",
                nameEn: "Bench Press Custom Media",
                nameZh: "自定义图片卧推",
                muscleGroup: "chest",
                equipment: "barbell",
                primaryMuscles: ["pectorals"],
                secondaryMuscles: ["triceps"],
                mediaKey: "user-media",
                source: "vitalstride"
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV7)

        let upstreamBefore = try #require(try fetchExercise(presetId: "upstream-media-1", context: context))
        let vitalBefore = try #require(try fetchExercise(presetId: "vital-media-1", context: context))
        _ = try #require(try fetchExercise(presetId: "vital-user-media-1", context: context))
        let upstreamModelID = upstreamBefore.persistentModelID
        let vitalModelID = vitalBefore.persistentModelID

        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [WorkoutExercise(order: 0, exercise: vitalBefore)]
        )
        context.insert(workout)

        let template = WorkoutTemplate(
            name: "Pull Template",
            exercises: [TemplateExercise(exercise: upstreamBefore, targetSets: 4, order: 0)]
        )
        context.insert(template)
        try context.save()

        let catalogV8 = makeCatalogData(version: "8", exercises: [
            makeExerciseJSON(
                id: "upstream-media-1",
                nameEn: "Assisted Pull-Up",
                nameZh: "辅助引体向上",
                muscleGroup: "back",
                equipment: "leverage_machine",
                primaryMuscles: ["lats"],
                secondaryMuscles: ["biceps"],
                mediaKey: "0017-kiJ4Z2K",
                source: "hasaneyldrm/exercises-dataset"
            ),
            makeExerciseJSON(
                id: "vital-media-1",
                nameEn: "Barbell Back Squat",
                nameZh: "杠铃深蹲",
                muscleGroup: "legs",
                equipment: "barbell",
                primaryMuscles: ["quads"],
                secondaryMuscles: ["glutes"],
                mediaKey: "0043-qXTaZnJ",
                source: "vitalstride"
            ),
            makeExerciseJSON(
                id: "vital-user-media-1",
                nameEn: "Bench Press Custom Media",
                nameZh: "自定义图片卧推",
                muscleGroup: "chest",
                equipment: "barbell",
                primaryMuscles: ["pectorals"],
                secondaryMuscles: ["triceps"],
                mediaKey: "0025-EIeI8Vf",
                source: "vitalstride"
            ),
        ])
        try ExerciseSeeder.seed(context: context, userDefaults: defaults, catalogData: catalogV8)

        let upstreamAfter = try #require(try fetchExercise(presetId: "upstream-media-1", context: context))
        let vitalAfter = try #require(try fetchExercise(presetId: "vital-media-1", context: context))
        let userMediaAfter = try #require(try fetchExercise(presetId: "vital-user-media-1", context: context))

        #expect(upstreamAfter.persistentModelID == upstreamModelID)
        #expect(vitalAfter.persistentModelID == vitalModelID)
        #expect(upstreamAfter.mediaKey == "0017-kiJ4Z2K")
        #expect(vitalAfter.mediaKey == "0043-qXTaZnJ")
        #expect(userMediaAfter.mediaKey == "user-media")
        #expect((vitalAfter.workoutExercises ?? []).count == 1)
        #expect((upstreamAfter.templateExercises ?? []).count == 1)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "8")
    }

    @Test("Steady-state cold start short-circuits after v8 seed and recovers when store is wiped")
    func steadyStateColdStartShortCircuitAndEmptyStoreRecovery() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let initialCount = try context.fetchCount(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil }))
        #expect(initialCount == ExerciseSeeder.expectedPresetCount)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == ExerciseSeeder.currentCatalogVersion)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        // Calling seedIfNeeded again with a bundle that lacks exercises-catalog.json must
        // succeed silently via the cold-start short-circuit without attempting JSON decode.
        let emptyBundle = Bundle(for: BundleMarker.self)
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults, bundle: emptyBundle)
        let postShortCircuitCount = try context.fetchCount(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil }))
        #expect(postShortCircuitCount == ExerciseSeeder.expectedPresetCount)

        // Wipe all seeded presets; short-circuit must return false and seedIfNeeded must restore all 340 presets.
        for exercise in try context.fetch(FetchDescriptor<Exercise>()) {
            context.delete(exercise)
        }
        try context.save()
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let recoveredCount = try context.fetchCount(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil }))
        #expect(recoveredCount == ExerciseSeeder.expectedPresetCount)
    }

    @Test("Cold-start short-circuit refuses 339 active + 1 retired row with matching v8 stamp and restores missing preset")
    func coldStartShortCircuitRefusesSameCountMissingPresetWithRetiredRow() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let removedID = "550e8400-e29b-41d4-a716-446655440001"
        let removed = try #require(try fetchExercise(presetId: removedID, context: context))
        context.delete(removed)

        let retired = Exercise(
            nameEn: "Retired Legacy Preset",
            nameZh: "已退役旧动作",
            muscleGroup: .chest,
            equipment: .barbell,
            isCustom: false,
            presetId: "00000000-0000-0000-0000-000000000999"
        )
        context.insert(retired)
        try context.save()

        // Total presetId != nil count is still 340, yet one v8 preset is missing.
        let totalCount = try context.fetchCount(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil }))
        #expect(totalCount == ExerciseSeeder.expectedPresetCount)
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let restored = try fetchExercise(presetId: removedID, context: context)
        #expect(restored != nil)
        #expect(try fetchExercise(presetId: "00000000-0000-0000-0000-000000000999", context: context) == nil)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))
    }

    @Test("Cold-start short-circuit refuses restored v7 store inheriting v8 stamp and backfills nil mediaKey")
    func coldStartShortCircuitRefusesRestoredV7StoreInheritingV8Stamp() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        // Simulate a restored v7 store in the same store location where mediaKeys are still nil.
        let presets = try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil && $0.isCustom == false }))
        let mediaPresetBefore = try #require(presets.first { $0.mediaKey != nil })
        let targetPresetID = try #require(mediaPresetBefore.presetId)
        let expectedMediaKey = try #require(mediaPresetBefore.mediaKey)
        for exercise in presets {
            exercise.mediaKey = nil
        }
        try context.save()

        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let repaired = try #require(try fetchExercise(presetId: targetPresetID, context: context))
        #expect(repaired.mediaKey == expectedMediaKey)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        // A separate container/store inheriting the same UserDefaults stamp must also not short-circuit.
        let otherContainer = try ModelContainerConfiguration.makeTestContainer()
        let otherContext = ModelContext(otherContainer)
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: otherContext, userDefaults: defaults))
    }

    @Test("Duplicate active preset rows are deduplicated with workout/template relationships and custom mediaKey preserved")
    func deduplicatesActivePresetRowsPreservingRelationshipsAndRestoresShortCircuit() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let targetID = "550e8400-e29b-41d4-a716-446655440001"
        let original = try #require(try fetchExercise(presetId: targetID, context: context))
        let originalModelID = original.persistentModelID
        #expect(original.mediaKey != nil)

        let duplicate = Exercise(
            nameEn: original.nameEn,
            nameZh: original.nameZh,
            muscleGroup: original.muscleGroup,
            equipment: original.equipment,
            isCustom: false,
            presetId: targetID,
            mediaKey: "9999-CustomK"
        )
        context.insert(duplicate)

        // Give the catalog-media row strictly more references so it deterministically wins as survivor,
        // forcing deduplication to migrate the catalog-shaped custom mediaKey from the deleted duplicate.
        let originalLink1 = WorkoutExercise(order: 0, exercise: original)
        let originalLink2 = WorkoutExercise(order: 1, exercise: original)
        let duplicateLink = WorkoutExercise(order: 2, exercise: duplicate)
        let workout = Workout(
            type: .strength,
            startDate: .now,
            exercises: [originalLink1, originalLink2, duplicateLink]
        )
        context.insert(workout)

        let originalTemplateLink = TemplateExercise(exercise: original, targetSets: 3, order: 0)
        let duplicateTemplateLink = TemplateExercise(exercise: duplicate, targetSets: 4, order: 1)
        let template = WorkoutTemplate(
            name: "Duplicate Template Check",
            exercises: [originalTemplateLink, duplicateTemplateLink]
        )
        context.insert(template)
        try context.save()

        // Duplicate active row must block short-circuit.
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        // Full seed must deduplicate, migrate custom mediaKey, re-attach workout/template links, and restore short-circuit readiness.
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let matching = try context.fetch(
            FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId == targetID && $0.isCustom == false })
        )
        #expect(matching.count == 1)
        let survivor = try #require(matching.first)
        #expect(survivor.persistentModelID == originalModelID)
        #expect(survivor.mediaKey == "9999-CustomK")
        #expect(originalLink1.exercise?.persistentModelID == originalModelID)
        #expect(originalLink2.exercise?.persistentModelID == originalModelID)
        #expect(duplicateLink.exercise?.persistentModelID == originalModelID)
        #expect((survivor.workoutExercises ?? []).count == 3)
        #expect(originalTemplateLink.exercise?.persistentModelID == originalModelID)
        #expect(duplicateTemplateLink.exercise?.persistentModelID == originalModelID)
        #expect((survivor.templateExercises ?? []).count == 2)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))
    }

    @Test("Stale catalog-managed mediaKeys are updated or cleared to nil while custom mediaKeys are preserved")
    func syncsStaleCatalogManagedMediaKeysAndPreservesCustomMediaKey() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let presets = try context.fetch(
            FetchDescriptor<Exercise>(predicate: #Predicate { $0.presetId != nil && $0.isCustom == false })
        )
        let mediaPresets = presets.filter { $0.mediaKey != nil }
        #expect(mediaPresets.count >= 3)
        let swappedPreset = mediaPresets[0]
        let swappedPresetID = try #require(swappedPreset.presetId)
        let expectedSwappedKey = try #require(swappedPreset.mediaKey)
        let customMediaPreset = mediaPresets[1]
        let customMediaPresetID = try #require(customMediaPreset.presetId)
        let catalogShapedCustomPreset = mediaPresets[2]
        let catalogShapedCustomPresetID = try #require(catalogShapedCustomPreset.presetId)
        let classCPreset = try #require(presets.first { $0.mediaKey == nil })
        let classCPresetID = try #require(classCPreset.presetId)

        // Record prior seeder provenance for this store so stale catalog-applied keys are recognized
        // by provenance rather than string shape, while an unknown catalog-shaped custom key is preserved.
        let storeID = ExerciseSeeder.storeIdentifier(for: context)
        var appliedByStore = (defaults.dictionary(forKey: ExerciseSeeder.seedAppliedMediaKeysByStoreKey) as? [String: [String: String]]) ?? [:]
        var storeApplied = appliedByStore[storeID] ?? [:]
        storeApplied[swappedPresetID] = "9999-OldKey1"
        storeApplied[classCPresetID] = "0776-dG5Smob"
        appliedByStore[storeID] = storeApplied
        defaults.set(appliedByStore, forKey: ExerciseSeeder.seedAppliedMediaKeysByStoreKey)

        swappedPreset.mediaKey = "9999-OldKey1"
        classCPreset.mediaKey = "0776-dG5Smob"
        customMediaPreset.mediaKey = "user-media"
        catalogShapedCustomPreset.mediaKey = "1234-Custom1"
        try context.save()

        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let repairedSwapped = try #require(try fetchExercise(presetId: swappedPresetID, context: context))
        let repairedClassC = try #require(try fetchExercise(presetId: classCPresetID, context: context))
        let preservedCustom = try #require(try fetchExercise(presetId: customMediaPresetID, context: context))
        let preservedShapedCustom = try #require(try fetchExercise(presetId: catalogShapedCustomPresetID, context: context))
        #expect(repairedSwapped.mediaKey == expectedSwappedKey)
        #expect(repairedClassC.mediaKey == nil)
        #expect(preservedCustom.mediaKey == "user-media")
        #expect(preservedShapedCustom.mediaKey == "1234-Custom1")
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))
    }

    @Test("Legacy v8 candidate stamp without provenance clears retired historical mediaKey while preserving unknown catalog-shaped custom key")
    func legacyV8CandidateWithoutProvenanceClearsRetiredMediaKeyAndPreservesCustomKey() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        // Simulate an earlier v8 candidate (commit 653fa89) that wrote only the 5 legacy keys
        // (seedVersionKey, seedPresetCountKey, seedStoreIdentifierKey, seedPresetIDsKey, seedMediaPresetIDsKey)
        // and had neither seedMediaKeysByPresetIDKey nor seedAppliedMediaKeysByStoreKey.
        let demotedFrom653fa89 = [
            "550e8400-e29b-41d4-a716-446655440274", // Hang Snatch
            "550e8400-e29b-41d4-a716-446655440278", // Dumbbell Clean and Press
            "550e8400-e29b-41d4-a716-446655440293"  // Dumbbell Step-Up to Press
        ]
        let currentMediaPresetIDs = try #require(
            defaults.stringArray(forKey: ExerciseSeeder.seedMediaPresetIDsKey)
        )
        let legacy653fa89MediaPresetIDs = Array(Set(currentMediaPresetIDs).union(demotedFrom653fa89)).sorted()
        #expect(legacy653fa89MediaPresetIDs.count == 268)
        defaults.set(legacy653fa89MediaPresetIDs, forKey: ExerciseSeeder.seedMediaPresetIDsKey)
        defaults.removeObject(forKey: ExerciseSeeder.seedMediaKeysByPresetIDKey)
        defaults.removeObject(forKey: ExerciseSeeder.seedAppliedMediaKeysByStoreKey)

        // Hang Snatch (550e8400-e29b-41d4-a716-446655440274) previously held "0776-dG5Smob" before demotion to Class C.
        let hangSnatchID = "550e8400-e29b-41d4-a716-446655440274"
        let hangSnatch = try #require(try fetchExercise(presetId: hangSnatchID, context: context))
        #expect(hangSnatch.mediaKey == nil)
        hangSnatch.mediaKey = "0776-dG5Smob"

        // Another preset with a user-defined key of the exact same 4-digit-alnum shape must be preserved.
        let customTargetID = "550e8400-e29b-41d4-a716-446655440001"
        let customTarget = try #require(try fetchExercise(presetId: customTargetID, context: context))
        customTarget.mediaKey = "8888-UserImg"
        try context.save()

        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let repairedHangSnatch = try #require(try fetchExercise(presetId: hangSnatchID, context: context))
        let preservedCustom = try #require(try fetchExercise(presetId: customTargetID, context: context))
        #expect(repairedHangSnatch.mediaKey == nil)
        #expect(preservedCustom.mediaKey == "8888-UserImg")
        #expect(defaults.stringArray(forKey: ExerciseSeeder.seedMediaPresetIDsKey)?.count == 265)
        #expect(defaults.dictionary(forKey: ExerciseSeeder.seedMediaKeysByPresetIDKey) != nil)
        #expect(defaults.dictionary(forKey: ExerciseSeeder.seedAppliedMediaKeysByStoreKey) != nil)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))
    }

    @Test("Two fully ready v8 disk stores sharing UserDefaults isolate cold-start stamps strictly by store URL")
    func nonEmptyDiskStoresSharingUserDefaultsIsolateShortCircuitStamp() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExerciseSeederStoreIsolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURLA = tempDir.appendingPathComponent("storeA.sqlite")
        let storeURLB = tempDir.appendingPathComponent("storeB.sqlite")
        let schema = Schema([
            Exercise.self,
            Workout.self,
            WorkoutExercise.self,
            ExerciseSet.self,
            WorkoutTemplate.self,
            TemplateExercise.self,
        ])
        let containerA = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(url: storeURLA, cloudKitDatabase: .none)]
        )
        let containerB = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(url: storeURLB, cloudKitDatabase: .none)]
        )
        let contextA = ModelContext(containerA)
        let contextB = ModelContext(containerB)
        let sharedDefaults = makeUserDefaults()
        defer { cleanUp(sharedDefaults) }

        // Seed Store B completely to v8 (100% media-ready, zero missing rows/keys) using its own temporary defaults.
        let tempDefaultsB = makeUserDefaults()
        defer { cleanUp(tempDefaultsB) }
        ExerciseSeeder.seedIfNeeded(context: contextB, userDefaults: tempDefaultsB)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: contextB, userDefaults: tempDefaultsB))

        // Seed Store A using sharedDefaults so sharedDefaults now holds v8 stamp bound to storeURLA.
        ExerciseSeeder.seedIfNeeded(context: contextA, userDefaults: sharedDefaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: contextA, userDefaults: sharedDefaults))

        // Even though Store B is 100% v8-ready with all mediaKeys intact, it must reject Store A's stamp
        // purely because the store URL differs.
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: contextB, userDefaults: sharedDefaults))

        // After seeding Store B against sharedDefaults, the stamp updates to storeURLB and short-circuits for B.
        ExerciseSeeder.seedIfNeeded(context: contextB, userDefaults: sharedDefaults)
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: contextB, userDefaults: sharedDefaults))
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: contextA, userDefaults: sharedDefaults))
    }

    // MARK: - Catalog v9 Apple Localization Migration Tests

    @Test("v10 blank store seed populates 340 bilingual snapshots from Exercises.strings and hits cold-start short-circuit")
    func v9BlankStoreSeedAndShortCircuit() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)

        let seeded = try context.fetch(FetchDescriptor<Exercise>())
        #expect(seeded.count == ExerciseSeeder.expectedPresetCount)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "10")
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let sledLegPress = try #require(
            ExerciseSeeder.findByPresetId("1901b9f9-844f-5302-8917-1bcac6e531f2", context: context)
        )
        #expect(sledLegPress.nameEn == "Sled 45° Leg Press")
        #expect(sledLegPress.nameZh == "45度倒蹬机蹬腿")

        // Short-circuit must skip bundle I/O on subsequent cold start.
        let emptyBundle = Bundle(for: BundleMarker.self)
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults, bundle: emptyBundle)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == ExerciseSeeder.expectedPresetCount)
    }

    @Test("Healthy v8 to v9 upgrade performs zero unnecessary saves while preserving IDs, relationships, custom mediaKey, and custom exercises")
    func healthyV8ToV9UpgradeIsZeroWrite() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // Load the frozen standalone v8 catalog snapshot (checked in from 04d564c with inline
        // nameEn/nameZh + mediaKey and no nameKey) rather than deriving v8 from v9 at runtime.
        let testBundle = Bundle(for: BundleMarker.self)
        let v8FixtureURL = try #require(
            testBundle.url(forResource: "exercises-catalog-v8", withExtension: "json")
        )
        let v8Data = try Data(contentsOf: v8FixtureURL)
        let v8JSON = try #require(JSONSerialization.jsonObject(with: v8Data) as? [String: Any])
        #expect(v8JSON["version"] as? String == "8")

        let catalogURL = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.catalogResourceName, withExtension: "json")
        )
        let currentCatalogJSON = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any]
        )
        let currentExercises = try #require(currentCatalogJSON["exercises"] as? [[String: Any]])
        let nameKeyByID = Dictionary(
            uniqueKeysWithValues: currentExercises.compactMap { row -> (String, String)? in
                guard let id = row["id"] as? String, let nameKey = row["nameKey"] as? String else { return nil }
                return (id, nameKey)
            }
        )
        let v8Exercises = try #require(v8JSON["exercises"] as? [[String: Any]])
        let synthesizedV9Exercises: [[String: Any]] = try v8Exercises.map { row in
            let id = try #require(row["id"] as? String)
            let nameKey = try #require(nameKeyByID[id])
            var out = row
            out.removeValue(forKey: "nameEn")
            out.removeValue(forKey: "nameZh")
            out.removeValue(forKey: "searchKeywords")
            out["nameKey"] = nameKey
            return out
        }
        let v9Data = try JSONSerialization.data(withJSONObject: [
            "version": "9",
            "exercises": synthesizedV9Exercises,
        ])

        try ExerciseSeeder.seed(
            context: context,
            userDefaults: defaults,
            catalogData: v8Data,
            bundle: .main
        )
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "8")

        let preset = try #require(
            ExerciseSeeder.findByPresetId("1901b9f9-844f-5302-8917-1bcac6e531f2", context: context)
        )
        let originalModelID = preset.persistentModelID
        preset.mediaKey = "user-custom-photo-key"

        let workoutExercise = WorkoutExercise(order: 0, exercise: preset)
        let workout = Workout(type: .strength, startDate: .now, exercises: [workoutExercise])
        let templateExercise = TemplateExercise(exercise: preset, targetSets: 4, order: 0)
        let template = WorkoutTemplate(name: "Leg Day", exercises: [templateExercise])
        let customExercise = Exercise(
            nameEn: "My Custom Press",
            nameZh: "我的自定义推举",
            muscleGroup: .chest,
            equipment: .dumbbell,
            isCustom: true
        )
        context.insert(workout)
        context.insert(template)
        context.insert(customExercise)
        try context.save()

        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        var saveCallCount = 0
        try ExerciseSeeder.seed(
            context: context,
            userDefaults: defaults,
            catalogData: v9Data,
            bundle: .main,
            save: { ctx in
                saveCallCount += 1
                try ctx.save()
            }
        )

        #expect(saveCallCount == 0, "Healthy v8 -> v9 upgrade should not perform unnecessary SwiftData writes")
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "9")
        #expect(!ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let upgradedPreset = try #require(
            ExerciseSeeder.findByPresetId("1901b9f9-844f-5302-8917-1bcac6e531f2", context: context)
        )
        #expect(upgradedPreset.persistentModelID == originalModelID)
        #expect(upgradedPreset.mediaKey == "user-custom-photo-key")
        #expect((upgradedPreset.workoutExercises ?? []).count == 1)
        #expect((upgradedPreset.templateExercises ?? []).count == 1)
        #expect(workoutExercise.exercise?.persistentModelID == originalModelID)
        #expect(templateExercise.exercise?.persistentModelID == originalModelID)

        let allExercises = try context.fetch(FetchDescriptor<Exercise>())
        #expect(allExercises.count == ExerciseSeeder.expectedPresetCount + 1)
        #expect(allExercises.contains { $0.isCustom && $0.nameEn == "My Custom Press" })
    }

    @Test("Upgrading v8 store to v10 replaces 17 mediaKeys, clears 28 mismatched mediaKeys, fixes 4 equipment enums, and preserves custom exercises")
    func v8ToV10UpgradeCleansMediaAndEquipmentPreservingCustomExercises() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        let testBundle = Bundle(for: BundleMarker.self)
        let v8FixtureURL = try #require(
            testBundle.url(forResource: "exercises-catalog-v8", withExtension: "json")
        )
        let v8Data = try Data(contentsOf: v8FixtureURL)
        try ExerciseSeeder.seed(
            context: context,
            userDefaults: defaults,
            catalogData: v8Data,
            bundle: .main
        )
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "8")

        // Simulate missing UserDefaults media provenance (e.g., CloudKit-restored store) to prove
        // retiredCatalogMediaKeysByPresetID alone clears all 26 orphan-backed nulled keys too.
        defaults.removeObject(forKey: ExerciseSeeder.seedMediaKeysByPresetIDKey)
        defaults.removeObject(forKey: ExerciseSeeder.seedAppliedMediaKeysByStoreKey)

        let customExercise = Exercise(
            nameEn: "User Custom Gorilla Pull",
            nameZh: "用户自定义划船",
            muscleGroup: .back,
            equipment: .dumbbell,
            isCustom: true,
            mediaKey: "0293-BJ0Hz5L"
        )
        context.insert(customExercise)

        let preservedCustomPreset = try #require(
            ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440001", context: context)
        )
        preservedCustomPreset.mediaKey = "9999-UserCustom"
        try context.save()

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults, bundle: .main)
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == "10")
        #expect(ExerciseSeeder.canShortCircuitColdStart(context: context, userDefaults: defaults))

        let scaption = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440172", context: context))
        #expect(scaption.mediaKey == "0311-AQ0mC4Y")
        let reversePulldown = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440131", context: context))
        #expect(reversePulldown.mediaKey == "0245-xBYcQHj")
        let proneTRaise = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440146", context: context))
        #expect(proneTRaise.mediaKey == "3542-jgbvVJ0")

        let smithHipRaise = try #require(ExerciseSeeder.findByPresetId("1298bc08-d1f2-5836-a923-81f4c2e019fa", context: context))
        #expect(smithHipRaise.mediaKey == nil)
        let nordicCurl = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440196", context: context))
        #expect(nordicCurl.mediaKey == nil)
        let gorillaRow = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440152", context: context))
        #expect(gorillaRow.mediaKey == nil)

        let abWheel = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440057", context: context))
        #expect(abWheel.equipment == .wheelRoller)
        let svendPress = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440119", context: context))
        #expect(svendPress.equipment == .weighted)
        let stabilityCrunch = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440254", context: context))
        #expect(stabilityCrunch.equipment == .stabilityBall)
        let medBallSlam = try #require(ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440290", context: context))
        #expect(medBallSlam.equipment == .medicineBall)

        let customAfter = try #require(
            try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.isCustom == true })).first
        )
        #expect(customAfter.mediaKey == "0293-BJ0Hz5L")
        let preservedPresetAfter = try #require(
            ExerciseSeeder.findByPresetId("550e8400-e29b-41d4-a716-446655440001", context: context)
        )
        #expect(preservedPresetAfter.mediaKey == "9999-UserCustom")
    }

    @Test("Corrupted v9 payloads fail fast with SeedError and leave store and version stamp untouched")
    func corruptedV9PayloadsFailFastAndRollback() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }

        // 1. Missing nameKey
        let missingKeyCatalog = makeCatalogData(version: "9", exercises: [
            [
                "id": "v9-missing-key",
                "muscleGroup": "back",
                "equipment": "cable",
                "primaryMuscles": ["lats"],
                "secondaryMuscles": ["biceps"],
                "source": "vitalstride",
            ],
        ])
        expectSeedError(
            .missingNameKey("v9-missing-key"),
            catalogData: missingKeyCatalog,
            context: context,
            userDefaults: defaults
        )
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)

        // 2. Unexpected inline nameEn/nameZh in v9
        let inlineNamesCatalog = makeCatalogData(version: "9", exercises: [
            [
                "id": "v9-inline-names",
                "nameKey": "exercise.assisted_pull_up",
                "nameEn": "Assisted Pull-Up",
                "nameZh": "助力引体向上",
                "muscleGroup": "back",
                "equipment": "cable",
                "primaryMuscles": ["lats"],
                "secondaryMuscles": ["biceps"],
                "source": "vitalstride",
            ],
        ])
        expectSeedError(
            .unexpectedInlineNames("v9-inline-names"),
            catalogData: inlineNamesCatalog,
            context: context,
            userDefaults: defaults
        )
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)

        // 3. Unknown nameKey missing from compiled Exercises.strings
        let unknownKeyCatalog = makeCatalogData(version: "9", exercises: [
            [
                "id": "v9-unknown-key",
                "nameKey": "exercise.definitely_missing_key_xyz",
                "muscleGroup": "back",
                "equipment": "cable",
                "primaryMuscles": ["lats"],
                "secondaryMuscles": ["biceps"],
                "source": "vitalstride",
            ],
        ])
        expectSeedError(
            .missingLocalizedName(
                id: "v9-unknown-key",
                nameKey: "exercise.definitely_missing_key_xyz",
                language: "en"
            ),
            catalogData: unknownKeyCatalog,
            context: context,
            userDefaults: defaults
        )
        #expect(defaults.string(forKey: ExerciseSeeder.seedVersionKey) == nil)
        #expect(try context.fetchCount(FetchDescriptor<Exercise>()) == 0)
    }

    @Test("v9 search aliases degrade safely when missing and preserve full 66 preset + synonym bilingual parity")
    func v9SearchAliasesDegradeAndParity() throws {
        // Missing aliases bundle degrades to empty without crashing.
        let emptyBundle = Bundle(for: BundleMarker.self)
        let degraded = ExerciseSearchAliasIndex.loadFromBundle(emptyBundle)
        #expect(!degraded.matches(query: "龙门架", nameEn: "Cable Crossover", nameZh: "龙门夹胸", equipment: .cable, presetId: nil))
        #expect(degraded.matches(query: "Crossover", nameEn: "Cable Crossover", nameZh: "龙门夹胸", equipment: .cable, presetId: nil))

        // Full bundled v9 aliases + bilingual parity check.
        let index = ExerciseSearchAliasIndex.loadFromBundle(.main)
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let defaults = makeUserDefaults()
        defer { cleanUp(defaults) }
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let allPresets = try context.fetch(FetchDescriptor<Exercise>())
        #expect(allPresets.count == 340)

        // Verify synonyms and equipment aliases work across seeded v9 exercises.
        let cableMatches = allPresets.filter {
            index.matches(query: "龙门架", nameEn: $0.nameEn, nameZh: $0.nameZh, equipment: $0.equipment, presetId: $0.presetId)
        }
        #expect(cableMatches.count >= 50)

        let neutralGripMatches = allPresets.filter {
            index.matches(query: "对握", nameEn: $0.nameEn, nameZh: $0.nameZh, equipment: $0.equipment, presetId: $0.presetId)
        }
        #expect(!neutralGripMatches.isEmpty)

        // Verify all 66 preset keywords from exercises-search-aliases.json match their seeded preset.
        let aliasesURL = try #require(
            Bundle.main.url(forResource: ExerciseSeeder.searchAliasesResourceName, withExtension: "json")
        )
        struct AliasesPayload: Decodable {
            let keywordsByPresetID: [String: [String]]
        }
        let aliasesPayload = try JSONDecoder().decode(AliasesPayload.self, from: Data(contentsOf: aliasesURL))
        #expect(aliasesPayload.keywordsByPresetID.count == 66)
        let presetByID: [String: Exercise] = Dictionary(uniqueKeysWithValues: allPresets.compactMap { ex in
            ex.presetId.map { ($0, ex) }
        })
        for (presetID, keywords) in aliasesPayload.keywordsByPresetID {
            let preset = try #require(presetByID[presetID], "Seeded preset missing for alias ID \(presetID)")
            for keyword in keywords {
                #expect(
                    index.matches(
                        query: keyword,
                        nameEn: preset.nameEn,
                        nameZh: preset.nameZh,
                        equipment: preset.equipment,
                        presetId: preset.presetId
                    ),
                    "Keyword \(keyword) failed to match preset \(presetID)"
                )
            }
        }
    }
}

private final class BundleMarker {}
