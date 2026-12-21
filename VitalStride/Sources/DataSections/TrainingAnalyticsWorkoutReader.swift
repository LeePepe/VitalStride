import Foundation
import HealthKitService
import SwiftData
import VitalModels

/// Background SwiftData reader that fetches local strength workouts for the requested
/// analytics window (including the 126-day CTL warmup buffer) on a dedicated model
/// actor and converts them into pure `Sendable` value inputs.
///
/// Isolation contract:
/// - Never leaks `@Model` objects across actor boundaries.
/// - Preserves local user/imported strength workouts even when they carry a mirrored
///   `healthKitUUID` (used solely for deduplication against HealthKit workout records).
/// - Excludes pure HealthKit mirror entries (`source == .healthkit`) so external
///   HealthKit records are never misclassified as local strength sessions.
@ModelActor
actor TrainingAnalyticsWorkoutReader {
    func fetchStrengthWorkouts(
        from startDate: Date,
        through endDate: Date
    ) throws -> [StrengthWorkoutAnalyticsInput] {
        let descriptor = FetchDescriptor<Workout>(
            predicate: #Predicate<Workout> { workout in
                workout.startDate >= startDate && workout.startDate <= endDate && workout.endDate != nil
            },
            sortBy: [SortDescriptor(\Workout.startDate, order: .forward)]
        )
        let workouts = try modelContext.fetch(descriptor)
        return workouts.compactMap { workout in
            Self.convert(workout: workout)
        }
    }

    nonisolated static func convert(workout: Workout) -> StrengthWorkoutAnalyticsInput? {
        guard workout.type == .strength else { return nil }
        guard workout.source != .healthkit else { return nil }
        guard let endDate = workout.endDate, endDate > workout.startDate else { return nil }

        let sortedExercises = (workout.exercises ?? []).sorted { $0.order < $1.order }
        var exerciseInputs: [StrengthExerciseAnalyticsInput] = []
        exerciseInputs.reserveCapacity(sortedExercises.count)

        for workoutExercise in sortedExercises {
            guard let exercise = workoutExercise.exercise else { continue }
            let exerciseID = resolvedExerciseID(for: exercise)
            let displayName = exercise.localizedName.isEmpty ? exerciseID : exercise.localizedName
            let isAssisted = exercise.equipment == .assisted

            let sortedSets = (workoutExercise.sets ?? []).sorted { $0.order < $1.order }
            let setInputs = sortedSets.map { exerciseSet in
                let primaryWeightKg = exerciseSet.weight.isFinite ? exerciseSet.weight : nil
                let explicitRightWeightKg = exerciseSet.weightRight.flatMap { $0.isFinite ? $0 : nil }
                let secondaryWeightKg: Double? = if exerciseSet.isUnilateral {
                    explicitRightWeightKg ?? (exerciseSet.reps > 0 ? primaryWeightKg : nil)
                } else {
                    nil
                }
                return StrengthSetAnalyticsInput(
                    setKind: mapSetKind(exerciseSet.setType),
                    isCompleted: exerciseSet.isCompleted,
                    isAssisted: isAssisted,
                    isUnilateral: exerciseSet.isUnilateral,
                    weightKg: primaryWeightKg,
                    reps: exerciseSet.reps,
                    secondaryWeightKg: secondaryWeightKg,
                    secondaryReps: exerciseSet.isUnilateral ? exerciseSet.reps : nil,
                    rpe: exerciseSet.rpe.map { Double($0) }
                )
            }

            exerciseInputs.append(
                StrengthExerciseAnalyticsInput(
                    exerciseID: exerciseID,
                    displayName: displayName,
                    muscleGroupRawValue: exercise.muscleGroup.rawValue,
                    sets: setInputs
                )
            )
        }

        let parsedHKUUID = workout.healthKitUUID
            .flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let stableWorkoutID = Self.stableUUID(for: workout)

        return StrengthWorkoutAnalyticsInput(
            id: stableWorkoutID,
            startDate: workout.startDate,
            endDate: endDate,
            healthKitUUID: parsedHKUUID,
            exercises: exerciseInputs
        )
    }

    nonisolated static func resolvedExerciseID(for exercise: Exercise) -> String {
        if let presetId = exercise.presetId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !presetId.isEmpty {
            return presetId
        }
        let normalizedEn = exercise.nameEn.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedEn.isEmpty {
            return "custom:\(normalizedEn)"
        }
        let normalizedZh = exercise.nameZh.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedZh.isEmpty {
            return "custom:\(normalizedZh)"
        }
        return String(describing: exercise.persistentModelID)
    }

    nonisolated static func mapSetKind(_ setType: SetType) -> StrengthSetKind {
        switch setType {
        case .warmup: .warmup
        case .working: .working
        case .dropSet: .dropSet
        case .pyramid: .pyramid
        }
    }

    /// Deterministic UUID derived from persistent identifier + timestamps so repeated
    /// background fetches map the same SwiftData `Workout` to a stable identity.
    nonisolated static func stableUUID(for workout: Workout) -> UUID {
        if let hkString = workout.healthKitUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
           let hkUUID = UUID(uuidString: hkString) {
            return hkUUID
        }
        let seed = "\(workout.persistentModelID)|\(workout.startDate.timeIntervalSince1970)|\(workout.endDate?.timeIntervalSince1970 ?? 0)"
        var hashA: UInt64 = 14_695_981_039_346_656_037
        var hashB: UInt64 = 10_995_116_282_111
        for byte in seed.utf8 {
            hashA ^= UInt64(byte)
            hashA &*= 1_099_511_628_211
            hashB &*= 6_364_136_223_846_793_005
            hashB &+= UInt64(byte) &+ 1
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<8 {
            bytes[index] = UInt8(truncatingIfNeeded: hashA >> (index * 8))
            bytes[index + 8] = UInt8(truncatingIfNeeded: hashB >> (index * 8))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
