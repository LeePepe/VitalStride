import Foundation
import SwiftData
import VitalModels

struct ExerciseTrainingHistoryStats: Equatable, Sendable {
    let trainedSessionCount: Int
    let sessionsSinceLastTrained: Int
}

struct ExercisePickerCardSnapshot: Identifiable, Equatable, Sendable {
    let id: PersistentIdentifier
    let presetId: String?
    let nameEn: String
    let nameZh: String
    let localizedName: String
    let muscleGroup: MuscleGroup
    let muscleLocalizedName: String
    let equipment: Equipment
    let equipmentLocalizedName: String
    let section: ExerciseSection
    let isCustom: Bool
    let mediaKey: String?
    let trainingStats: ExerciseTrainingHistoryStats?

    init(
        exercise: Exercise,
        trainingStats: ExerciseTrainingHistoryStats? = nil,
        nameKeyByPresetID: [String: String]? = nil,
        bundle: Bundle = .main
    ) {
        self.id = exercise.persistentModelID
        self.presetId = exercise.presetId
        self.nameEn = exercise.nameEn
        self.nameZh = exercise.nameZh
        self.localizedName = ExerciseLocalization.displayName(
            for: exercise,
            nameKeyByPresetID: nameKeyByPresetID,
            bundle: bundle
        )
        self.muscleGroup = exercise.muscleGroup
        self.muscleLocalizedName = exercise.muscleGroup.localizedName
        self.equipment = exercise.equipment
        self.equipmentLocalizedName = exercise.equipment.localizedName
        self.section = exercise.section
        self.isCustom = exercise.isCustom
        self.mediaKey = exercise.mediaKey
        self.trainingStats = trainingStats
    }
}

enum ExercisePickerSectionGrouping {
    static func computeTrainingHistoryStats(
        from workouts: [Workout]
    ) -> [PersistentIdentifier: ExerciseTrainingHistoryStats] {
        let completedWorkouts = workouts
            .filter { $0.endDate != nil }
            .sorted { lhs, rhs in
                if lhs.startDate != rhs.startDate {
                    return lhs.startDate > rhs.startDate
                }
                return (lhs.endDate ?? .distantPast) > (rhs.endDate ?? .distantPast)
            }

        guard !completedWorkouts.isEmpty else { return [:] }

        var countsByExerciseID: [PersistentIdentifier: Int] = [:]
        var latestSessionIndexByExerciseID: [PersistentIdentifier: Int] = [:]

        for (sessionIndex, workout) in completedWorkouts.enumerated() {
            var seenInWorkout: Set<PersistentIdentifier> = []
            for workoutExercise in workout.exercises ?? [] {
                guard let exerciseID = workoutExercise.exercise?.persistentModelID else { continue }
                guard seenInWorkout.insert(exerciseID).inserted else { continue }
                countsByExerciseID[exerciseID, default: 0] += 1
                if latestSessionIndexByExerciseID[exerciseID] == nil {
                    latestSessionIndexByExerciseID[exerciseID] = sessionIndex
                }
            }
        }

        var result: [PersistentIdentifier: ExerciseTrainingHistoryStats] = [:]
        result.reserveCapacity(countsByExerciseID.count)
        for (exerciseID, count) in countsByExerciseID where count > 0 {
            let sessionsSinceLast = latestSessionIndexByExerciseID[exerciseID] ?? 0
            result[exerciseID] = ExerciseTrainingHistoryStats(
                trainedSessionCount: count,
                sessionsSinceLastTrained: sessionsSinceLast
            )
        }
        return result
    }

    static func makeSnapshots(
        from exercises: [Exercise],
        trainingStatsByExerciseID: [PersistentIdentifier: ExerciseTrainingHistoryStats] = [:],
        bundle: Bundle = .main
    ) -> [ExercisePickerCardSnapshot] {
        let nameKeyByPresetID = ExerciseLocalization.presetNameKeyMap(bundle: bundle)
        return exercises.map { exercise in
            ExercisePickerCardSnapshot(
                exercise: exercise,
                trainingStats: trainingStatsByExerciseID[exercise.persistentModelID],
                nameKeyByPresetID: nameKeyByPresetID,
                bundle: bundle
            )
        }
    }

    static func groupedSnapshotSections(
        from snapshots: [ExercisePickerCardSnapshot],
        muscleGroup: MuscleGroup? = nil,
        searchText: String = "",
        aliasIndex: ExerciseSearchAliasIndex = .shared
    ) -> [(ExerciseSection, [ExercisePickerCardSnapshot])] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSearch = !trimmed.isEmpty

        var buckets: [ExerciseSection: [ExercisePickerCardSnapshot]] = [:]
        buckets.reserveCapacity(ExerciseSection.allCases.count)

        for snapshot in snapshots {
            if let selectedMuscleGroup = muscleGroup, snapshot.muscleGroup != selectedMuscleGroup {
                continue
            }

            if hasSearch {
                let matchesSearch = aliasIndex.matches(
                    query: trimmed,
                    nameEn: snapshot.nameEn,
                    nameZh: snapshot.nameZh,
                    equipment: snapshot.equipment,
                    presetId: snapshot.presetId
                )
                if !matchesSearch {
                    continue
                }
            }

            buckets[snapshot.section, default: []].append(snapshot)
        }

        return ExerciseSection.allCases.compactMap { section in
            guard let items = buckets[section], !items.isEmpty else { return nil }
            return (section, items)
        }
    }

    static func groupedSections(
        from exercises: [Exercise],
        muscleGroup: MuscleGroup? = nil,
        searchText: String = "",
        aliasIndex: ExerciseSearchAliasIndex = .shared
    ) -> [(ExerciseSection, [Exercise])] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSearch = !trimmed.isEmpty

        var buckets: [ExerciseSection: [Exercise]] = [:]
        buckets.reserveCapacity(ExerciseSection.allCases.count)

        for exercise in exercises {
            if let selectedMuscleGroup = muscleGroup, exercise.muscleGroup != selectedMuscleGroup {
                continue
            }

            if hasSearch {
                let matchesSearch = aliasIndex.matches(
                    query: trimmed,
                    nameEn: exercise.nameEn,
                    nameZh: exercise.nameZh,
                    equipment: exercise.equipment,
                    presetId: exercise.presetId
                )
                if !matchesSearch {
                    continue
                }
            }

            buckets[exercise.section, default: []].append(exercise)
        }

        return ExerciseSection.allCases.compactMap { section in
            guard let items = buckets[section], !items.isEmpty else { return nil }
            return (section, items)
        }
    }

    /// Scrubbing clamps beyond either end, including drags outside the rail.
    static func indexSection(at y: CGFloat, height: CGFloat, sections: [ExerciseSection]) -> ExerciseSection? {
        guard !sections.isEmpty, height > 0, y.isFinite, height.isFinite else { return nil }
        let fraction = min(max(y / height, 0), 1)
        let index = min(Int(fraction * CGFloat(sections.count)), sections.count - 1)
        return sections[index]
    }

    /// Explicit, localized one-character markers avoid ambiguous English initials.
    static func indexCharacter(for section: ExerciseSection) -> String {
        switch section {
        case .assisted: String(localized: "picker.index.assisted", comment: "One-character assisted index marker")
        case .band: String(localized: "picker.index.band", comment: "One-character band index marker")
        case .barbell: String(localized: "picker.index.barbell", comment: "One-character barbell index marker")
        case .bodyweight: String(localized: "picker.index.bodyweight", comment: "One-character bodyweight index marker")
        case .cable: String(localized: "picker.index.cable", comment: "One-character cable index marker")
        case .dumbbell: String(localized: "picker.index.dumbbell", comment: "One-character dumbbell index marker")
        case .ezBarbell: String(localized: "picker.index.ezBarbell", comment: "One-character ezBarbell index marker")
        case .kettlebell: String(localized: "picker.index.kettlebell", comment: "One-character kettlebell index marker")
        case .leverageMachine: String(localized: "picker.index.leverageMachine", comment: "One-character leverageMachine index marker")
        case .machine: String(localized: "picker.index.machine", comment: "One-character machine index marker")
        case .medicineBall: String(localized: "picker.index.medicineBall", comment: "One-character medicineBall index marker")
        case .rope: String(localized: "picker.index.rope", comment: "One-character rope index marker")
        case .sledMachine: String(localized: "picker.index.sledMachine", comment: "One-character sledMachine index marker")
        case .smithMachine: String(localized: "picker.index.smithMachine", comment: "One-character smithMachine index marker")
        case .stabilityBall: String(localized: "picker.index.stabilityBall", comment: "One-character stabilityBall index marker")
        case .weighted: String(localized: "picker.index.weighted", comment: "One-character weighted index marker")
        case .other: String(localized: "picker.index.other", comment: "One-character other index marker")
        }
    }
}
