import Foundation
import SwiftData
import Testing
import VitalModels
@testable import VitalStride

@Suite("ExerciseLocalization")
struct ExerciseLocalizationTests {
    @Test("Compiled Exercises.strings exposes all 340 entries in both en and zh-Hans .lproj tables")
    func compiledBilingualTablesComplete() {
        let tables = ExerciseLocalization.loadBilingualTables(bundle: .main)
        #expect(tables.en.count == 340)
        #expect(tables.zhHans.count == 340)
        #expect(Set(tables.en.keys) == Set(tables.zhHans.keys))

        for key in tables.en.keys {
            let resolved = ExerciseLocalization.resolveBilingualNames(forNameKey: key, bundle: .main)
            #expect(resolved != nil, "Failed to resolve bilingual names for \(key)")
            #expect(resolved?.en.isEmpty == false)
            #expect(resolved?.zhHans.isEmpty == false)
        }

        let sled = ExerciseLocalization.resolveBilingualNames(
            forNameKey: "exercise.sled_45_deg_leg_press",
            bundle: .main
        )
        #expect(sled?.en == "Sled 45° Leg Press")
        #expect(sled?.zhHans == "45度倒蹬机蹬腿")
    }

    @Test("displayName resolves catalog presets via Exercises table and falls back safely for custom and unknown entries")
    func displayNameResolutionAndFallbacks() {
        let preset = Exercise(
            nameEn: "Sled 45° Leg Press",
            nameZh: "45度倒蹬机蹬腿",
            muscleGroup: .legs,
            equipment: .sledMachine,
            isCustom: false,
            presetId: "1901b9f9-844f-5302-8917-1bcac6e531f2"
        )
        let resolvedPresetName = ExerciseLocalization.displayName(for: preset, bundle: .main)
        #expect(resolvedPresetName == "Sled 45° Leg Press" || resolvedPresetName == "45度倒蹬机蹬腿")

        let custom = Exercise(
            nameEn: "Custom Cable Fly",
            nameZh: "自定义绳索夹胸",
            muscleGroup: .chest,
            equipment: .cable,
            isCustom: true,
            presetId: "1901b9f9-844f-5302-8917-1bcac6e531f2"
        )
        #expect(ExerciseLocalization.displayName(for: custom, bundle: .main) == custom.localizedName)

        let retiredPreset = Exercise(
            nameEn: "Retired Legacy Movement",
            nameZh: "已退役历史动作",
            muscleGroup: .back,
            equipment: .barbell,
            isCustom: false,
            presetId: "retired-preset-id-does-not-exist"
        )
        #expect(ExerciseLocalization.displayName(for: retiredPreset, bundle: .main) == retiredPreset.localizedName)

        #expect(
            ExerciseLocalization.displayName(
                forNameKey: "exercise.unknown_missing_key",
                fallback: "Fallback Name",
                bundle: .main
            ) == "Fallback Name"
        )
    }

    @Test("Bilingual search over v9 seeded presets matches both English and Simplified Chinese queries")
    func bilingualSearchZeroRegression() throws {
        let schema = Schema([
            Exercise.self,
            Workout.self,
            WorkoutExercise.self,
            ExerciseSet.self,
            WorkoutTemplate.self,
            TemplateExercise.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let suiteName = "com.vitalstride.test.ExerciseLocalization.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: defaults)
        let presets = try context.fetch(FetchDescriptor<Exercise>())
        let index = ExerciseSearchAliasIndex.loadFromBundle(.main)

        let enMatches = presets.filter {
            index.matches(query: "Bench Press", nameEn: $0.nameEn, nameZh: $0.nameZh, equipment: $0.equipment, presetId: $0.presetId)
        }
        let zhMatches = presets.filter {
            index.matches(query: "卧推", nameEn: $0.nameEn, nameZh: $0.nameZh, equipment: $0.equipment, presetId: $0.presetId)
        }
        #expect(!enMatches.isEmpty)
        #expect(!zhMatches.isEmpty)
        #expect(enMatches.contains { $0.nameEn.localizedCaseInsensitiveContains("Bench Press") })
        #expect(zhMatches.contains { $0.nameZh.contains("卧推") })
    }
}
