// swiftlint:disable no_hardcoded_chinese
import Foundation
import HealthKitService
import SwiftData
import VitalModels
@MainActor
enum ContentViewPreviewFixtures {
    static let referenceDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01T00:00:00Z
    private static let benchPresetID = "550e8400-e29b-41d4-a716-446655440001"
    private static let latPulldownPresetID = "550e8400-e29b-41d4-a716-446655440015"
    private static let squatPresetID = "550e8400-e29b-41d4-a716-446655440030"
    private static let bandCurlPresetID = "bb6fc1a3-3e20-557f-99ff-60748b8e9e4e"
    private static let bandBenchPresetID = "85b5e236-656e-510d-9eb1-754f32a2e6b8"

    static let sampleHealthKitWorkouts: [HealthWorkoutRecord] = [
        HealthWorkoutRecord(
            id: UUID(),
            activityTypeRawValue: 37, // running
            duration: 45 * 60,
            totalEnergyBurned: 420,
            totalDistance: 8000,
            startDate: referenceDate.addingTimeInterval(-2 * 3600),
            endDate: referenceDate.addingTimeInterval(-2 * 3600 + 45 * 60),
            sourceName: "Apple Watch",
            averageHeartRate: 142,
            sourceDeviceKind: .appleWatch,
            isUserEntered: false
        ),
        HealthWorkoutRecord(
            id: UUID(),
            activityTypeRawValue: 52, // walking
            duration: 25 * 60,
            totalEnergyBurned: 90,
            totalDistance: 2200,
            startDate: referenceDate.addingTimeInterval(-6 * 3600),
            endDate: referenceDate.addingTimeInterval(-6 * 3600 + 25 * 60),
            sourceName: "iPhone",
            averageHeartRate: 108,
            sourceDeviceKind: .iPhone,
            isUserEntered: false
        ),
    ]

    static func seedPreviewCatalog(in context: ModelContext) {
        let suiteName = "com.vitalstride.preview.\(UUID().uuidString)"
        // swiftlint:disable:next force_unwrapping
        let previewDefaults = UserDefaults(suiteName: suiteName)!
        defer { previewDefaults.removePersistentDomain(forName: suiteName) }
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: previewDefaults)
    }

    private static func resolveOrInsertExercise(
        presetID: String,
        nameEn: String,
        nameZh: String,
        muscleGroup: MuscleGroup,
        equipment: Equipment,
        primaryMuscles: [String],
        in context: ModelContext
    ) -> Exercise {
        if let preset = ExerciseSeeder.findByPresetId(presetID, context: context) {
            return preset
        }
        let fallback = Exercise(
            nameEn: nameEn,
            nameZh: nameZh,
            muscleGroup: muscleGroup,
            equipment: equipment,
            primaryMuscles: primaryMuscles,
            presetId: presetID
        )
        context.insert(fallback)
        return fallback
    }

    private static func seedSampleCompletedWorkouts(in context: ModelContext) {
        let bench = resolveOrInsertExercise(
            presetID: benchPresetID,
            nameEn: "Barbell Bench Press",
            nameZh: "杠铃卧推",
            muscleGroup: .chest,
            equipment: .barbell,
            primaryMuscles: ["pectoralis major"],
            in: context
        )
        let latPulldown = resolveOrInsertExercise(
            presetID: latPulldownPresetID,
            nameEn: "Lat Pulldown",
            nameZh: "高位下拉",
            muscleGroup: .back,
            equipment: .cable,
            primaryMuscles: ["latissimus dorsi"],
            in: context
        )
        let squat = resolveOrInsertExercise(
            presetID: squatPresetID,
            nameEn: "Barbell Back Squat",
            nameZh: "杠铃深蹲",
            muscleGroup: .legs,
            equipment: .barbell,
            primaryMuscles: ["quadriceps"],
            in: context
        )
        let bandCurl = resolveOrInsertExercise(
            presetID: bandCurlPresetID,
            nameEn: "Band Alternating Biceps Curl",
            nameZh: "弹力带交替二头肌弯举",
            muscleGroup: .arms,
            equipment: .band,
            primaryMuscles: ["biceps brachii"],
            in: context
        )
        let bandBench = resolveOrInsertExercise(
            presetID: bandBenchPresetID,
            nameEn: "Band Bench Press",
            nameZh: "弹力带卧推",
            muscleGroup: .chest,
            equipment: .band,
            primaryMuscles: ["pectoralis major"],
            in: context
        )

        let sessionSpecs: [(offsetHours: TimeInterval, calories: Double, items: [(Exercise, Double, Int)])] = [
            (-72, 310, [(bench, 60, 10), (squat, 80, 8), (bandBench, 25, 12)]),
            (-36, 295, [(latPulldown, 50, 12), (bandBench, 25, 12)]),
            (-1, 340, [(bench, 65, 8), (latPulldown, 52.5, 10), (bandCurl, 15, 15)]),
        ]

        for spec in sessionSpecs {
            let start = referenceDate.addingTimeInterval(spec.offsetHours * 3600)
            let workout = Workout(
                type: .strength,
                startDate: start,
                endDate: start.addingTimeInterval(52 * 60),
                totalCalories: spec.calories,
                source: .recorded
            )
            context.insert(workout)

            for (order, item) in spec.items.enumerated() {
                let workoutExercise = WorkoutExercise(order: order, exercise: item.0)
                workoutExercise.workout = workout
                context.insert(workoutExercise)

                let workingSet = ExerciseSet(
                    order: 0,
                    weight: item.1,
                    reps: item.2,
                    setType: .working,
                    isCompleted: true
                )
                workingSet.workoutExercise = workoutExercise
                context.insert(workingSet)
            }
        }

        do {
            try context.save()
        } catch {
            assertionFailure("Preview container seed failed: \(error)")
        }
    }

    static func makeSeededAppContainer() -> ModelContainer {
        // swiftlint:disable:next force_try
        let container = try! ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext
        seedPreviewCatalog(in: context)
        seedSampleCompletedWorkouts(in: context)
        return container
    }

    static func makeSeededPickerContainer() -> ModelContainer {
        // swiftlint:disable:next force_try
        let container = try! ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext
        seedPreviewCatalog(in: context)
        seedSampleCompletedWorkouts(in: context)
        return container
    }
}
