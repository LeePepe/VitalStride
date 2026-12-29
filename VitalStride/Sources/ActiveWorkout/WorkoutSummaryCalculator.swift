import Foundation
import VitalModels

/// Immutable post-workout summary value types and pure calculation engine.
///
/// Strictly UI-agnostic (no SwiftUI/UIKit imports, no hardcoded localized copy) so it
/// can be exercised deterministically in unit tests and consumed by any presentation layer.

// MARK: - Output Value Types

struct WorkoutSummarySnapshot: Sendable, Equatable {
    let startDate: Date
    let endDate: Date
    let durationSeconds: TimeInterval
    let totalWorkingVolumeKg: Double
    let workingSetCount: Int
    let exerciseCount: Int
    let dominantMuscleGroups: [MuscleGroup]
    let muscleDistribution: [WorkoutSummaryMuscleShare]
    let newPRs: [WorkoutSummaryPR]
    let volumeDelta: WorkoutSummaryVolumeDelta?
    let exerciseRecaps: [WorkoutSummaryExerciseRecap]
    let heartRateStats: WorkoutHeartRateStats?
}

struct WorkoutSummaryPR: Sendable, Equatable, Identifiable {
    let id: String
    let exerciseID: String
    let exerciseName: String
    let primaryMuscle: MuscleGroup
    let currentBest1RM: Double
    let previousBest1RM: Double
    let deltaKg: Double
    let isFirstRecord: Bool

    init(
        exerciseID: String,
        exerciseName: String,
        primaryMuscle: MuscleGroup,
        currentBest1RM: Double,
        previousBest1RM: Double,
        deltaKg: Double,
        isFirstRecord: Bool = false
    ) {
        self.id = exerciseID
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.primaryMuscle = primaryMuscle
        self.currentBest1RM = currentBest1RM
        self.previousBest1RM = previousBest1RM
        self.deltaKg = deltaKg
        self.isFirstRecord = isFirstRecord
    }
}

struct WorkoutSummaryMuscleShare: Sendable, Equatable, Identifiable {
    let muscleGroup: MuscleGroup
    let workingSetCount: Int
    let volumeKg: Double
    let share: Double

    var id: MuscleGroup { muscleGroup }
}

struct WorkoutSummaryExerciseRecap: Sendable, Equatable, Identifiable {
    let id: String
    let order: Int
    let exerciseID: String
    let exerciseName: String
    let primaryMuscle: MuscleGroup
    let completedWorkingSets: Int
    let bestSetWeightKg: Double?
    let bestSetReps: Int?
    let bestEstimatedOneRepMax: Double?
    let isBodyweightOnly: Bool
    let prDeltaKg: Double?

    init(
        id: String? = nil,
        order: Int,
        exerciseID: String,
        exerciseName: String,
        primaryMuscle: MuscleGroup,
        completedWorkingSets: Int,
        bestSetWeightKg: Double?,
        bestSetReps: Int?,
        bestEstimatedOneRepMax: Double?,
        isBodyweightOnly: Bool,
        prDeltaKg: Double?
    ) {
        self.id = id ?? "\(order):\(exerciseID)"
        self.order = order
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.primaryMuscle = primaryMuscle
        self.completedWorkingSets = completedWorkingSets
        self.bestSetWeightKg = bestSetWeightKg
        self.bestSetReps = bestSetReps
        self.bestEstimatedOneRepMax = bestEstimatedOneRepMax
        self.isBodyweightOnly = isBodyweightOnly
        self.prDeltaKg = prDeltaKg
    }
}

struct WorkoutSummaryVolumeDelta: Sendable, Equatable {
    let comparableMuscleGroup: MuscleGroup
    let previousWorkoutStartDate: Date
    let previousVolumeKg: Double
    let deltaKg: Double
}

// MARK: - Pure Sendable Input Projections

struct WorkoutSummarySetInput: Sendable, Equatable {
    let order: Int
    let weightKg: Double
    let reps: Int
    let setType: SetType
    let isCompleted: Bool
    let isUnilateral: Bool
    let weightRightKg: Double?

    init(
        order: Int = 0,
        weightKg: Double,
        reps: Int,
        setType: SetType = .working,
        isCompleted: Bool = true,
        isUnilateral: Bool = false,
        weightRightKg: Double? = nil
    ) {
        self.order = order
        self.weightKg = weightKg
        self.reps = reps
        self.setType = setType
        self.isCompleted = isCompleted
        self.isUnilateral = isUnilateral
        self.weightRightKg = weightRightKg
    }
}

struct WorkoutSummaryExerciseInput: Sendable, Equatable {
    let order: Int
    let exerciseID: String
    let exerciseName: String
    let primaryMuscle: MuscleGroup
    let equipment: Equipment
    let sets: [WorkoutSummarySetInput]

    init(
        order: Int,
        exerciseID: String,
        exerciseName: String,
        primaryMuscle: MuscleGroup,
        equipment: Equipment = .barbell,
        sets: [WorkoutSummarySetInput]
    ) {
        self.order = order
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.primaryMuscle = primaryMuscle
        self.equipment = equipment
        self.sets = sets
    }
}

struct WorkoutSummaryWorkoutInput: Sendable, Equatable {
    let workoutID: String
    let type: WorkoutType
    let source: WorkoutSource
    let startDate: Date
    let endDate: Date?
    let exercises: [WorkoutSummaryExerciseInput]

    init(
        workoutID: String = UUID().uuidString,
        type: WorkoutType = .strength,
        source: WorkoutSource = .recorded,
        startDate: Date,
        endDate: Date?,
        exercises: [WorkoutSummaryExerciseInput]
    ) {
        self.workoutID = workoutID
        self.type = type
        self.source = source
        self.startDate = startDate
        self.endDate = endDate
        self.exercises = exercises
    }
}

// MARK: - Calculator

enum WorkoutSummaryCalculator {
    static let prComparisonEpsilon: Double = 1e-6
    static let maxDominantMuscleGroups: Int = 2

    private static let muscleGroupOrder: [MuscleGroup: Int] = Dictionary(
        uniqueKeysWithValues: MuscleGroup.allCases.enumerated().map { ($0.element, $0.offset) }
    )

    // MARK: SwiftData Entry Points

    /// Computes a complete `WorkoutSummarySnapshot` from a SwiftData `Workout` and
    /// prior completed workouts.
    static func compute(
        workout: Workout,
        priorCompletedWorkouts: [Workout] = [],
        heartRateStats: WorkoutHeartRateStats? = nil
    ) -> WorkoutSummarySnapshot {
        let currentInput = makeInput(from: workout)
        let currentModelID = workout.persistentModelID
        let priorInputs = priorCompletedWorkouts.compactMap { candidate -> WorkoutSummaryWorkoutInput? in
            guard candidate.persistentModelID != currentModelID else { return nil }
            return makeInput(from: candidate)
        }
        return compute(
            workout: currentInput,
            priorCompletedWorkouts: priorInputs,
            heartRateStats: heartRateStats
        )
    }

    /// Detects estimated-1RM personal records for `workout` against `priorCompletedWorkouts`.
    /// First-time exercises (no prior qualified 1RM history) are excluded so first-ever logs
    /// are not falsely flagged as `+currentBest1RM` gains over zero.
    static func detectPersonalRecords(
        workout: Workout,
        priorCompletedWorkouts: [Workout]
    ) -> [WorkoutSummaryPR] {
        let currentInput = makeInput(from: workout)
        let currentModelID = workout.persistentModelID
        let priorInputs = priorCompletedWorkouts.compactMap { candidate -> WorkoutSummaryWorkoutInput? in
            guard candidate.persistentModelID != currentModelID else { return nil }
            return makeInput(from: candidate)
        }
        return detectPersonalRecords(
            workout: currentInput,
            priorCompletedWorkouts: priorInputs
        )
    }

    /// Projects a SwiftData `Workout` into an immutable, actor-safe `WorkoutSummaryWorkoutInput`.
    static func makeInput(from workout: Workout) -> WorkoutSummaryWorkoutInput {
        let sortedExercises = (workout.exercises ?? []).sorted { $0.order < $1.order }
        let exerciseInputs: [WorkoutSummaryExerciseInput] = sortedExercises.compactMap { workoutExercise in
            guard let exercise = workoutExercise.exercise else { return nil }
            let exerciseID = resolvedExerciseID(for: exercise)
            let displayName = resolvedExerciseName(for: exercise, fallbackID: exerciseID)
            let sortedSets = (workoutExercise.sets ?? []).sorted { $0.order < $1.order }
            let setInputs = sortedSets.map { exerciseSet in
                WorkoutSummarySetInput(
                    order: exerciseSet.order,
                    weightKg: exerciseSet.weight,
                    reps: exerciseSet.reps,
                    setType: exerciseSet.setType,
                    isCompleted: exerciseSet.isCompleted,
                    isUnilateral: exerciseSet.isUnilateral,
                    weightRightKg: exerciseSet.weightRight
                )
            }
            return WorkoutSummaryExerciseInput(
                order: workoutExercise.order,
                exerciseID: exerciseID,
                exerciseName: displayName,
                primaryMuscle: exercise.muscleGroup,
                equipment: exercise.equipment,
                sets: setInputs
            )
        }

        return WorkoutSummaryWorkoutInput(
            workoutID: String(describing: workout.persistentModelID),
            type: workout.type,
            source: workout.source,
            startDate: workout.startDate,
            endDate: workout.endDate,
            exercises: exerciseInputs
        )
    }

    /// Canonical exercise identifier matching `TrainingAnalyticsWorkoutReader.resolvedExerciseID(for:)`.
    static func resolvedExerciseID(for exercise: Exercise) -> String {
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

    // MARK: Pure Value-Type Entry Points

    /// Pure, deterministic summary computation from immutable `Sendable` workout snapshots.
    static func compute(
        workout: WorkoutSummaryWorkoutInput,
        priorCompletedWorkouts: [WorkoutSummaryWorkoutInput] = [],
        heartRateStats: WorkoutHeartRateStats? = nil
    ) -> WorkoutSummarySnapshot {
        let resolvedEndDate = workout.endDate ?? workout.startDate
        let durationSeconds = max(0.0, resolvedEndDate.timeIntervalSince(workout.startDate))
        let isWorkoutFinished = workout.endDate != nil
        let sortedExercises = workout.exercises.sorted { $0.order < $1.order }

        let qualifiedPriorWorkouts = filteredPriorWorkouts(
            priorCompletedWorkouts,
            excluding: workout
        )
        let newPRs = detectPersonalRecords(
            workout: workout,
            qualifiedPriorWorkouts: qualifiedPriorWorkouts
        )
        let prDeltaByExerciseID = Dictionary(
            uniqueKeysWithValues: newPRs.map { ($0.exerciseID, $0.deltaKg) }
        )

        var totalWorkingVolumeKg = 0.0
        var totalWorkingSetCount = 0
        var exercisesWithCompletedSets = 0
        var muscleAccumulators: [MuscleGroup: MuscleAccumulator] = [:]
        var recaps: [WorkoutSummaryExerciseRecap] = []
        recaps.reserveCapacity(sortedExercises.count)

        for exercise in sortedExercises {
            let workingSets = exercise.sets.filter {
                isCompletedWorkingSet($0, isWorkoutFinished: isWorkoutFinished)
            }
            let hasAnyCompletedSet = exercise.sets.contains { isWorkoutFinished || $0.isCompleted }
            if hasAnyCompletedSet {
                exercisesWithCompletedSets += 1
            }

            let exerciseVolume = workingSets.reduce(0.0) { $0 + sanitizedVolume(for: $1) }
            totalWorkingVolumeKg += exerciseVolume
            totalWorkingSetCount += workingSets.count

            if !workingSets.isEmpty {
                var accumulator = muscleAccumulators[exercise.primaryMuscle] ?? MuscleAccumulator()
                accumulator.workingSetCount += workingSets.count
                accumulator.volumeKg += exerciseVolume
                muscleAccumulators[exercise.primaryMuscle] = accumulator
            }

            let bestSet = bestWorkingSet(in: workingSets)
            let bestOneRepMax = bestEstimatedOneRepMax(in: workingSets)
            let isBodyweightOnly = computeIsBodyweightOnly(
                equipment: exercise.equipment,
                workingSets: workingSets
            )

            recaps.append(
                WorkoutSummaryExerciseRecap(
                    order: exercise.order,
                    exerciseID: exercise.exerciseID,
                    exerciseName: exercise.exerciseName,
                    primaryMuscle: exercise.primaryMuscle,
                    completedWorkingSets: workingSets.count,
                    bestSetWeightKg: bestSet?.weightKg,
                    bestSetReps: bestSet?.reps,
                    bestEstimatedOneRepMax: bestOneRepMax,
                    isBodyweightOnly: isBodyweightOnly,
                    prDeltaKg: prDeltaByExerciseID[exercise.exerciseID]
                )
            )
        }

        let exerciseCount = exercisesWithCompletedSets > 0
            ? exercisesWithCompletedSets
            : sortedExercises.count

        let muscleDistribution = buildMuscleDistribution(
            from: muscleAccumulators,
            totalWorkingSets: totalWorkingSetCount
        )
        let dominantMuscleGroups = Array(
            muscleDistribution.prefix(maxDominantMuscleGroups).map(\.muscleGroup)
        )

        let volumeDelta = computeVolumeDelta(
            currentVolumeKg: totalWorkingVolumeKg,
            primaryDominantMuscle: dominantMuscleGroups.first,
            qualifiedPriorWorkouts: qualifiedPriorWorkouts
        )

        return WorkoutSummarySnapshot(
            startDate: workout.startDate,
            endDate: resolvedEndDate,
            durationSeconds: durationSeconds,
            totalWorkingVolumeKg: totalWorkingVolumeKg,
            workingSetCount: totalWorkingSetCount,
            exerciseCount: exerciseCount,
            dominantMuscleGroups: dominantMuscleGroups,
            muscleDistribution: muscleDistribution,
            newPRs: newPRs,
            volumeDelta: volumeDelta,
            exerciseRecaps: recaps,
            heartRateStats: heartRateStats
        )
    }

    /// Pure estimated-1RM PR detection from immutable `Sendable` workout snapshots.
    ///
    /// First-time exercises (no prior qualified 1RM history) are excluded so day-one logs
    /// never emit synthetic PR deltas over zero.
    static func detectPersonalRecords(
        workout: WorkoutSummaryWorkoutInput,
        priorCompletedWorkouts: [WorkoutSummaryWorkoutInput]
    ) -> [WorkoutSummaryPR] {
        let qualifiedPrior = filteredPriorWorkouts(
            priorCompletedWorkouts,
            excluding: workout
        )
        return detectPersonalRecords(
            workout: workout,
            qualifiedPriorWorkouts: qualifiedPrior
        )
    }

    // MARK: - Internal Calculations

    private struct MuscleAccumulator {
        var workingSetCount: Int = 0
        var volumeKg: Double = 0.0
    }

    private struct CurrentExerciseBest {
        let order: Int
        let exerciseID: String
        let exerciseName: String
        let primaryMuscle: MuscleGroup
        let bestOneRepMax: Double
    }

    private static func resolvedExerciseName(for exercise: Exercise, fallbackID: String) -> String {
        let localized = exercise.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !localized.isEmpty {
            return localized
        }
        return fallbackID
    }

    private static func filteredPriorWorkouts(
        _ candidates: [WorkoutSummaryWorkoutInput],
        excluding current: WorkoutSummaryWorkoutInput
    ) -> [WorkoutSummaryWorkoutInput] {
        let currentEnd = current.endDate ?? current.startDate
        return candidates.filter { candidate in
            guard candidate.workoutID != current.workoutID else { return false }
            guard candidate.source != .healthkit else { return false }
            guard let candidateEnd = candidate.endDate else { return false }
            guard candidateEnd >= candidate.startDate else { return false }
            if candidate.startDate > current.startDate {
                return false
            }
            if candidate.startDate == current.startDate && candidateEnd >= currentEnd {
                return false
            }
            return true
        }
    }

    private static func detectPersonalRecords(
        workout: WorkoutSummaryWorkoutInput,
        qualifiedPriorWorkouts: [WorkoutSummaryWorkoutInput]
    ) -> [WorkoutSummaryPR] {
        let isCurrentFinished = workout.endDate != nil
        let sortedExercises = workout.exercises.sorted { $0.order < $1.order }

        // Aggregate current workout's best 1RM per canonical exerciseID (handles duplicate rows).
        var currentBestsByID: [String: CurrentExerciseBest] = [:]
        for exercise in sortedExercises {
            let exerciseID = exercise.exerciseID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !exerciseID.isEmpty else { continue }
            let workingSets = exercise.sets.filter {
                isCompletedWorkingSet($0, isWorkoutFinished: isCurrentFinished)
            }
            guard let best1RM = bestEstimatedOneRepMax(in: workingSets), best1RM > 0 else {
                continue
            }
            if let existing = currentBestsByID[exerciseID] {
                if best1RM > existing.bestOneRepMax {
                    currentBestsByID[exerciseID] = CurrentExerciseBest(
                        order: existing.order,
                        exerciseID: exerciseID,
                        exerciseName: existing.exerciseName,
                        primaryMuscle: existing.primaryMuscle,
                        bestOneRepMax: best1RM
                    )
                }
            } else {
                currentBestsByID[exerciseID] = CurrentExerciseBest(
                    order: exercise.order,
                    exerciseID: exerciseID,
                    exerciseName: exercise.exerciseName,
                    primaryMuscle: exercise.primaryMuscle,
                    bestOneRepMax: best1RM
                )
            }
        }

        guard !currentBestsByID.isEmpty else { return [] }

        // Compute prior best 1RM for each exerciseID present in the current workout.
        var priorBestByID: [String: Double] = [:]
        for priorWorkout in qualifiedPriorWorkouts {
            for priorExercise in priorWorkout.exercises {
                let exerciseID = priorExercise.exerciseID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard currentBestsByID[exerciseID] != nil else { continue }
                let workingSets = priorExercise.sets.filter {
                    isCompletedWorkingSet($0, isWorkoutFinished: true)
                }
                guard let candidateBest = bestEstimatedOneRepMax(in: workingSets), candidateBest > 0 else {
                    continue
                }
                if let existing = priorBestByID[exerciseID] {
                    priorBestByID[exerciseID] = max(existing, candidateBest)
                } else {
                    priorBestByID[exerciseID] = candidateBest
                }
            }
        }

        var records: [(order: Int, pr: WorkoutSummaryPR)] = []
        for (exerciseID, currentBest) in currentBestsByID {
            guard let priorBest = priorBestByID[exerciseID], priorBest > 0 else {
                continue
            }
            let delta = currentBest.bestOneRepMax - priorBest
            guard delta > prComparisonEpsilon else { continue }
            let prRecord = WorkoutSummaryPR(
                exerciseID: exerciseID,
                exerciseName: currentBest.exerciseName,
                primaryMuscle: currentBest.primaryMuscle,
                currentBest1RM: currentBest.bestOneRepMax,
                previousBest1RM: priorBest,
                deltaKg: delta,
                isFirstRecord: false
            )
            records.append((order: currentBest.order, pr: prRecord))
        }

        return records
            .sorted { lhs, rhs in
                if abs(lhs.pr.deltaKg - rhs.pr.deltaKg) > prComparisonEpsilon {
                    return lhs.pr.deltaKg > rhs.pr.deltaKg
                }
                if lhs.order != rhs.order {
                    return lhs.order < rhs.order
                }
                return lhs.pr.exerciseID < rhs.pr.exerciseID
            }
            .map(\.pr)
    }

    private static func isCompletedWorkingSet(
        _ set: WorkoutSummarySetInput,
        isWorkoutFinished: Bool
    ) -> Bool {
        (isWorkoutFinished || set.isCompleted) && set.setType != .warmup
    }

    private static func sanitizedWeight(_ weight: Double) -> Double {
        guard weight.isFinite, weight > 0 else { return 0.0 }
        return weight
    }

    private static func sanitizedReps(_ reps: Int) -> Int {
        max(0, reps)
    }

    /// Matches `WorkoutExercise.workingVolume` semantics while guarding against NaN/Inf/negative values.
    private static func sanitizedVolume(for set: WorkoutSummarySetInput) -> Double {
        let reps = Double(sanitizedReps(set.reps))
        guard reps > 0 else { return 0.0 }
        let leftWeight = sanitizedWeight(set.weightKg)
        if set.isUnilateral {
            let rightWeight = sanitizedWeight(set.weightRightKg ?? set.weightKg)
            return leftWeight * reps + rightWeight * reps
        }
        return leftWeight * reps
    }

    /// Matches `ExerciseSet.isOneRepMaxCandidate` and `ExerciseSet.estimatedOneRepMax`
    /// (`setType == .working && (1...12).contains(reps) && weight > 0`, Epley formula)
    /// while guarding non-finite weights.
    private static func estimatedOneRepMax(for set: WorkoutSummarySetInput) -> Double? {
        guard set.setType == .working,
              (1...12).contains(set.reps),
              set.weightKg.isFinite,
              set.weightKg > 0 else {
            return nil
        }
        let estimate = set.weightKg * (1.0 + Double(set.reps) / 30.0)
        return estimate.isFinite && estimate > 0 ? estimate : nil
    }

    private static func bestEstimatedOneRepMax(in workingSets: [WorkoutSummarySetInput]) -> Double? {
        workingSets
            .compactMap { estimatedOneRepMax(for: $0) }
            .max()
    }

    private static func bestWorkingSet(in workingSets: [WorkoutSummarySetInput]) -> (weightKg: Double, reps: Int)? {
        var bestCandidate: (weightKg: Double, reps: Int, oneRepMax: Double, volume: Double)?

        for set in workingSets {
            let weight = sanitizedWeight(set.weightKg)
            let reps = sanitizedReps(set.reps)
            guard reps > 0 || weight > 0 else { continue }
            let oneRM = estimatedOneRepMax(for: set) ?? 0.0
            let volume = sanitizedVolume(for: set)

            if let current = bestCandidate {
                let isBetter: Bool
                if abs(oneRM - current.oneRepMax) > prComparisonEpsilon {
                    isBetter = oneRM > current.oneRepMax
                } else if abs(weight - current.weightKg) > prComparisonEpsilon {
                    isBetter = weight > current.weightKg
                } else if reps != current.reps {
                    isBetter = reps > current.reps
                } else {
                    isBetter = volume > current.volume
                }
                if isBetter {
                    bestCandidate = (weight, reps, oneRM, volume)
                }
            } else {
                bestCandidate = (weight, reps, oneRM, volume)
            }
        }

        return bestCandidate.map { ($0.weightKg, $0.reps) }
    }

    private static func computeIsBodyweightOnly(
        equipment: Equipment,
        workingSets: [WorkoutSummarySetInput]
    ) -> Bool {
        if equipment == .bodyweight {
            return workingSets.allSatisfy { sanitizedWeight($0.weightKg) == 0.0 }
        }
        guard !workingSets.isEmpty else { return false }
        return workingSets.allSatisfy {
            sanitizedWeight($0.weightKg) == 0.0 && sanitizedReps($0.reps) > 0
        }
    }

    private static func buildMuscleDistribution(
        from accumulators: [MuscleGroup: MuscleAccumulator],
        totalWorkingSets: Int
    ) -> [WorkoutSummaryMuscleShare] {
        guard totalWorkingSets > 0, !accumulators.isEmpty else { return [] }

        let orderedEntries = accumulators.sorted { lhs, rhs in
            if lhs.value.workingSetCount != rhs.value.workingSetCount {
                return lhs.value.workingSetCount > rhs.value.workingSetCount
            }
            if abs(lhs.value.volumeKg - rhs.value.volumeKg) > prComparisonEpsilon {
                return lhs.value.volumeKg > rhs.value.volumeKg
            }
            let lhsRank = muscleGroupOrder[lhs.key] ?? Int.max
            let rhsRank = muscleGroupOrder[rhs.key] ?? Int.max
            return lhsRank < rhsRank
        }

        let denominator = Double(totalWorkingSets)
        return orderedEntries.map { muscleGroup, accumulator in
            WorkoutSummaryMuscleShare(
                muscleGroup: muscleGroup,
                workingSetCount: accumulator.workingSetCount,
                volumeKg: accumulator.volumeKg,
                share: Double(accumulator.workingSetCount) / denominator
            )
        }
    }

    private static func computeVolumeDelta(
        currentVolumeKg: Double,
        primaryDominantMuscle: MuscleGroup?,
        qualifiedPriorWorkouts: [WorkoutSummaryWorkoutInput]
    ) -> WorkoutSummaryVolumeDelta? {
        guard currentVolumeKg > 0, let targetMuscle = primaryDominantMuscle else {
            return nil
        }

        let sortedPrior = qualifiedPriorWorkouts.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate {
                return lhs.startDate > rhs.startDate
            }
            let lhsEnd = lhs.endDate ?? lhs.startDate
            let rhsEnd = rhs.endDate ?? rhs.startDate
            return lhsEnd > rhsEnd
        }

        for prior in sortedPrior {
            let (priorVolume, priorPrimaryMuscle) = summarizeVolumeAndPrimaryMuscle(for: prior)
            guard priorVolume > 0, priorPrimaryMuscle == targetMuscle else { continue }
            return WorkoutSummaryVolumeDelta(
                comparableMuscleGroup: targetMuscle,
                previousWorkoutStartDate: prior.startDate,
                previousVolumeKg: priorVolume,
                deltaKg: currentVolumeKg - priorVolume
            )
        }

        return nil
    }

    private static func summarizeVolumeAndPrimaryMuscle(
        for workout: WorkoutSummaryWorkoutInput
    ) -> (volumeKg: Double, primaryMuscle: MuscleGroup?) {
        var totalVolume = 0.0
        var totalWorkingSets = 0
        var accumulators: [MuscleGroup: MuscleAccumulator] = [:]

        for exercise in workout.exercises {
            let workingSets = exercise.sets.filter {
                isCompletedWorkingSet($0, isWorkoutFinished: true)
            }
            guard !workingSets.isEmpty else { continue }
            let volume = workingSets.reduce(0.0) { $0 + sanitizedVolume(for: $1) }
            totalVolume += volume
            totalWorkingSets += workingSets.count

            var accumulator = accumulators[exercise.primaryMuscle] ?? MuscleAccumulator()
            accumulator.workingSetCount += workingSets.count
            accumulator.volumeKg += volume
            accumulators[exercise.primaryMuscle] = accumulator
        }

        let distribution = buildMuscleDistribution(
            from: accumulators,
            totalWorkingSets: totalWorkingSets
        )
        return (totalVolume, distribution.first?.muscleGroup)
    }
}
