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
    let muscleShares: [WorkoutSummaryMuscleShare]
    var muscleDistribution: [WorkoutSummaryMuscleShare] {
        muscleShares
    }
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
    let weightKg: Double?
    let reps: Int
    let setType: SetType
    let isCompleted: Bool
    let isAssisted: Bool
    let isUnilateral: Bool
    let weightRightKg: Double?

    init(
        order: Int = 0,
        weightKg: Double?,
        reps: Int,
        setType: SetType = .working,
        isCompleted: Bool = true,
        isAssisted: Bool = false,
        isUnilateral: Bool = false,
        weightRightKg: Double? = nil
    ) {
        self.order = order
        self.weightKg = Self.normalizedOptionalWeight(weightKg)
        self.reps = reps
        self.setType = setType
        self.isCompleted = isCompleted
        self.isAssisted = isAssisted
        self.isUnilateral = isUnilateral
        self.weightRightKg = Self.normalizedOptionalWeight(weightRightKg)
    }

    private static func normalizedOptionalWeight(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}

struct WorkoutSummaryExerciseInput: Sendable, Equatable {
    let rowID: String
    let order: Int
    let exerciseID: String?
    let exerciseName: String
    let primaryMuscle: MuscleGroup?
    let equipment: Equipment
    let sets: [WorkoutSummarySetInput]

    init(
        rowID: String? = nil,
        order: Int,
        exerciseID: String?,
        exerciseName: String,
        primaryMuscle: MuscleGroup?,
        equipment: Equipment = .barbell,
        sets: [WorkoutSummarySetInput]
    ) {
        let normalizedID = exerciseID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalID = (normalizedID?.isEmpty == false) ? normalizedID : nil
        self.rowID = rowID ?? "\(order):\(canonicalID ?? "unresolved")"
        self.order = order
        self.exerciseID = canonicalID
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

    /// Quantization scale (1e-4 kg) used for deterministic strict-weak-ordering tie-breaks.
    private static let canonicalWeightQuantum: Double = 10_000.0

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
        let exerciseInputs: [WorkoutSummaryExerciseInput] = sortedExercises.map { workoutExercise in
            let exercise = workoutExercise.exercise
            let exerciseID = exercise.map { resolvedExerciseID(for: $0) }
            let displayName: String = if let exercise, let exerciseID {
                resolvedExerciseName(for: exercise, fallbackID: exerciseID)
            } else {
                ""
            }
            let equipment = exercise?.equipment ?? .barbell
            let isAssisted = equipment == .assisted
            let sortedSets = (workoutExercise.sets ?? []).sorted { $0.order < $1.order }
            let setInputs = sortedSets.map { exerciseSet in
                WorkoutSummarySetInput(
                    order: exerciseSet.order,
                    weightKg: exerciseSet.weight,
                    reps: exerciseSet.reps,
                    setType: exerciseSet.setType,
                    isCompleted: exerciseSet.isCompleted,
                    isAssisted: isAssisted,
                    isUnilateral: exerciseSet.isUnilateral,
                    weightRightKg: exerciseSet.weightRight
                )
            }
            return WorkoutSummaryExerciseInput(
                rowID: String(describing: workoutExercise.persistentModelID),
                order: workoutExercise.order,
                exerciseID: exerciseID,
                exerciseName: displayName,
                primaryMuscle: exercise?.muscleGroup,
                equipment: equipment,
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
    /// Canonical exercise identifier for PR comparison:
    /// - Built-in catalog exercises (`!isCustom` with non-empty `presetId`) use their canonical `presetId`.
    /// - Custom exercises (and exercises without a `presetId`) use their stable SwiftData
    ///   `persistentModelID` (matching `PreviousSetLookup`'s identity semantics) so two distinct
    ///   same-named custom exercises never merge and renaming a custom exercise preserves its PR history.
    static func resolvedExerciseID(for exercise: Exercise) -> String {
        if !exercise.isCustom,
           let presetId = exercise.presetId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !presetId.isEmpty {
            return "preset:\(presetId)"
        }
        return "model:\(String(describing: exercise.persistentModelID))"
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
        let sortedExercises = sortedExerciseRows(workout.exercises)

        let qualifiedPriorWorkouts = filteredPriorWorkouts(
            priorCompletedWorkouts,
            excluding: workout
        )
        let prResolution = resolvePersonalRecords(
            sortedExercises: sortedExercises,
            isCurrentFinished: isWorkoutFinished,
            qualifiedPriorWorkouts: qualifiedPriorWorkouts
        )
        let newPRs = prResolution.records
        let prDeltaByWinningRowIndex = prResolution.deltaByWinningRowIndex

        var totalWorkingVolumeKg = 0.0
        var totalWorkingSetCount = 0
        var exercisesWithCompletedSets = 0
        var muscleAccumulators: [MuscleGroup: MuscleAccumulator] = [:]
        var recaps: [WorkoutSummaryExerciseRecap] = []
        recaps.reserveCapacity(sortedExercises.count)

        for (rowIndex, exercise) in sortedExercises.enumerated() {
            let workingSets = exercise.sets.filter {
                isCompletedWorkingSet($0, isWorkoutFinished: isWorkoutFinished)
            }
            let hasAnyCompletedSet = exercise.sets.contains { isWorkoutFinished || $0.isCompleted }
            if hasAnyCompletedSet && exercise.exerciseID != nil {
                exercisesWithCompletedSets += 1
            }

            let exerciseVolume = sumFiniteVolumes(workingSets.map { sanitizedVolume(for: $0) })
            totalWorkingVolumeKg = safeAddFinite(totalWorkingVolumeKg, exerciseVolume)
            totalWorkingSetCount += workingSets.count

            if !workingSets.isEmpty, let primaryMuscle = exercise.primaryMuscle {
                var accumulator = muscleAccumulators[primaryMuscle] ?? MuscleAccumulator()
                accumulator.workingSetCount += workingSets.count
                accumulator.volumeKg = safeAddFinite(accumulator.volumeKg, exerciseVolume)
                muscleAccumulators[primaryMuscle] = accumulator
            }

            guard let exerciseID = exercise.exerciseID,
                  let primaryMuscle = exercise.primaryMuscle else {
                continue
            }

            let bestSet = bestWorkingSet(in: workingSets)
            let bestOneRepMax = bestEstimatedOneRepMax(
                in: workingSets,
                exerciseEquipment: exercise.equipment
            )
            let isBodyweightOnly = computeIsBodyweightOnly(
                equipment: exercise.equipment,
                workingSets: workingSets
            )

            recaps.append(
                WorkoutSummaryExerciseRecap(
                    id: exercise.rowID,
                    order: exercise.order,
                    exerciseID: exerciseID,
                    exerciseName: exercise.exerciseName,
                    primaryMuscle: primaryMuscle,
                    completedWorkingSets: workingSets.count,
                    bestSetWeightKg: bestSet?.weightKg,
                    bestSetReps: bestSet?.reps,
                    bestEstimatedOneRepMax: bestOneRepMax,
                    isBodyweightOnly: isBodyweightOnly,
                    prDeltaKg: prDeltaByWinningRowIndex[rowIndex]
                )
            )
        }

        let resolvedExerciseRowsCount = recaps.count
        let exerciseCount = exercisesWithCompletedSets > 0
            ? exercisesWithCompletedSets
            : resolvedExerciseRowsCount

        let muscleShares = buildMuscleDistribution(
            from: muscleAccumulators,
            totalWorkingSets: totalWorkingSetCount
        )
        let dominantMuscleGroups = Array(
            muscleShares.prefix(maxDominantMuscleGroups).map(\.muscleGroup)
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
            muscleShares: muscleShares,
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
        let sortedExercises = sortedExerciseRows(workout.exercises)
        return resolvePersonalRecords(
            sortedExercises: sortedExercises,
            isCurrentFinished: workout.endDate != nil,
            qualifiedPriorWorkouts: qualifiedPrior
        ).records
    }

    // MARK: - Internal Calculations

    private struct MuscleAccumulator {
        var workingSetCount: Int = 0
        var volumeKg: Double = 0.0
    }

    private struct CurrentExerciseBest {
        let rowIndex: Int
        let order: Int
        let exerciseID: String
        let exerciseName: String
        let primaryMuscle: MuscleGroup
        let bestOneRepMax: Double
    }

    private struct PRResolution {
        let records: [WorkoutSummaryPR]
        let deltaByWinningRowIndex: [Int: Double]
    }

    private static func sortedExerciseRows(
        _ exercises: [WorkoutSummaryExerciseInput]
    ) -> [WorkoutSummaryExerciseInput] {
        exercises.sorted { lhs, rhs in
            if lhs.order != rhs.order {
                return lhs.order < rhs.order
            }
            return lhs.rowID < rhs.rowID
        }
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
        return candidates.filter { candidate in
            guard candidate.workoutID != current.workoutID else { return false }
            guard candidate.source != .healthkit else { return false }
            guard let candidateEnd = candidate.endDate else { return false }
            guard candidateEnd >= candidate.startDate else { return false }
            return candidate.startDate < current.startDate && candidateEnd <= current.startDate
        }
    }

    private static func resolvePersonalRecords(
        sortedExercises: [WorkoutSummaryExerciseInput],
        isCurrentFinished: Bool,
        qualifiedPriorWorkouts: [WorkoutSummaryWorkoutInput]
    ) -> PRResolution {
        // Aggregate current workout's best 1RM per canonical exerciseID, tracking the winning row index.
        var currentBestsByID: [String: CurrentExerciseBest] = [:]
        for (rowIndex, exercise) in sortedExercises.enumerated() {
            guard let exerciseID = exercise.exerciseID,
                  let primaryMuscle = exercise.primaryMuscle else {
                continue
            }
            let workingSets = exercise.sets.filter {
                isCompletedWorkingSet($0, isWorkoutFinished: isCurrentFinished)
            }
            guard let best1RM = bestEstimatedOneRepMax(
                in: workingSets,
                exerciseEquipment: exercise.equipment
            ), best1RM > 0 else {
                continue
            }
            if let existing = currentBestsByID[exerciseID] {
                if best1RM > existing.bestOneRepMax {
                    currentBestsByID[exerciseID] = CurrentExerciseBest(
                        rowIndex: rowIndex,
                        order: exercise.order,
                        exerciseID: exerciseID,
                        exerciseName: exercise.exerciseName,
                        primaryMuscle: primaryMuscle,
                        bestOneRepMax: best1RM
                    )
                }
            } else {
                currentBestsByID[exerciseID] = CurrentExerciseBest(
                    rowIndex: rowIndex,
                    order: exercise.order,
                    exerciseID: exerciseID,
                    exerciseName: exercise.exerciseName,
                    primaryMuscle: primaryMuscle,
                    bestOneRepMax: best1RM
                )
            }
        }

        guard !currentBestsByID.isEmpty else {
            return PRResolution(records: [], deltaByWinningRowIndex: [:])
        }

        // Compute prior best 1RM for each exerciseID present in the current workout.
        var priorBestByID: [String: Double] = [:]
        for priorWorkout in qualifiedPriorWorkouts {
            for priorExercise in priorWorkout.exercises {
                guard let exerciseID = priorExercise.exerciseID,
                      currentBestsByID[exerciseID] != nil else {
                    continue
                }
                let workingSets = priorExercise.sets.filter {
                    isCompletedWorkingSet($0, isWorkoutFinished: true)
                }
                guard let candidateBest = bestEstimatedOneRepMax(
                    in: workingSets,
                    exerciseEquipment: priorExercise.equipment
                ), candidateBest > 0 else {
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
        var entries: [(order: Int, pr: WorkoutSummaryPR)] = []
        var deltaByWinningRowIndex: [Int: Double] = [:]
        for (exerciseID, currentBest) in currentBestsByID {
            guard let priorBest = priorBestByID[exerciseID], priorBest.isFinite, priorBest > 0 else {
                continue
            }
            let delta = currentBest.bestOneRepMax - priorBest
            guard delta.isFinite, delta > prComparisonEpsilon else { continue }
            let prRecord = WorkoutSummaryPR(
                exerciseID: exerciseID,
                exerciseName: currentBest.exerciseName,
                primaryMuscle: currentBest.primaryMuscle,
                currentBest1RM: currentBest.bestOneRepMax,
                previousBest1RM: priorBest,
                deltaKg: delta,
                isFirstRecord: false
            )
            entries.append((order: currentBest.order, pr: prRecord))
            deltaByWinningRowIndex[currentBest.rowIndex] = delta
        }

        let sortedRecords = entries
            .sorted { lhs, rhs in
                let lhsDelta = quantizedKey(lhs.pr.deltaKg)
                let rhsDelta = quantizedKey(rhs.pr.deltaKg)
                if lhsDelta != rhsDelta {
                    return lhsDelta > rhsDelta
                }
                if lhs.order != rhs.order {
                    return lhs.order < rhs.order
                }
                return lhs.pr.exerciseID < rhs.pr.exerciseID
            }
            .map(\.pr)

        return PRResolution(
            records: sortedRecords,
            deltaByWinningRowIndex: deltaByWinningRowIndex
        )
    }

    private static func isCompletedWorkingSet(
        _ set: WorkoutSummarySetInput,
        isWorkoutFinished: Bool
    ) -> Bool {
        (isWorkoutFinished || set.isCompleted) && set.setType != .warmup
    }

    private static func quantizedKey(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return (value * canonicalWeightQuantum).rounded()
    }

    private static func sanitizedWeight(_ weight: Double?) -> Double {
        guard let weight, weight.isFinite, weight > 0 else { return 0.0 }
        return weight
    }

    private static func sanitizedReps(_ reps: Int) -> Int {
        max(0, reps)
    }

    private static func safeProduct(_ lhs: Double, _ rhs: Double) -> Double {
        let product = lhs * rhs
        return product.isFinite && product > 0 ? product : 0.0
    }

    private static func safeAddFinite(_ lhs: Double, _ rhs: Double) -> Double {
        guard lhs.isFinite, rhs.isFinite else {
            return lhs.isFinite ? lhs : (rhs.isFinite ? rhs : 0.0)
        }
        let sum = lhs + rhs
        return sum.isFinite ? sum : lhs
    }

    private static func sumFiniteVolumes(_ volumes: [Double]) -> Double {
        volumes.reduce(0.0) { safeAddFinite($0, $1) }
    }

    /// Matches `WorkoutExercise.workingVolume` semantics while guarding against NaN/Inf/negative
    /// and overflowed products.
    private static func sanitizedVolume(for set: WorkoutSummarySetInput) -> Double {
        let reps = Double(sanitizedReps(set.reps))
        guard reps > 0 else { return 0.0 }
        let leftWeight = sanitizedWeight(set.weightKg)
        let leftVolume = safeProduct(leftWeight, reps)
        if set.isUnilateral {
            let rightWeight = sanitizedWeight(set.weightRightKg ?? set.weightKg)
            let rightVolume = safeProduct(rightWeight, reps)
            return safeAddFinite(leftVolume, rightVolume)
        }
        return leftVolume
    }

    /// Authoritative post-workout summary 1RM policy:
    /// - Restricts to completed `.working` sets in `1...12` reps (matching `ExerciseSet.isOneRepMaxCandidate`).
    /// - Excludes assisted sets (`set.isAssisted || exerciseEquipment == .assisted`) so assistance
    ///   weights never produce bogus strength PRs.
    /// - Uses `ExerciseSet.estimatedOneRepMax` (Epley formula: `weight * (1 + reps / 30)`).
    /// - Evaluates BOTH left and right sides on unilateral sets and takes the maximum single-side
    ///   estimate so right-side-only progression is never missed.
    private static func estimatedOneRepMax(
        for set: WorkoutSummarySetInput,
        exerciseEquipment: Equipment
    ) -> Double? {
        guard set.setType == .working,
              !set.isAssisted,
              exerciseEquipment != .assisted,
              (1...12).contains(set.reps) else {
            return nil
        }
        let leftEstimate = singleSideEstimatedOneRepMax(weightKg: set.weightKg, reps: set.reps)
        if set.isUnilateral {
            let rightWeight = set.weightRightKg ?? set.weightKg
            let rightEstimate = singleSideEstimatedOneRepMax(weightKg: rightWeight, reps: set.reps)
            switch (leftEstimate, rightEstimate) {
            case let (left?, right?):
                return max(left, right)
            case let (left?, nil):
                return left
            case let (nil, right?):
                return right
            case (nil, nil):
                return nil
            }
        }
        return leftEstimate
    }

    private static func singleSideEstimatedOneRepMax(weightKg: Double?, reps: Int) -> Double? {
        guard let weightKg, weightKg.isFinite, weightKg > 0 else { return nil }
        let candidate = ExerciseSet(weight: weightKg, reps: reps, setType: .working)
        guard candidate.isOneRepMaxCandidate else { return nil }
        let estimate = candidate.estimatedOneRepMax
        return estimate.isFinite && estimate > 0 ? estimate : nil
    }

    private static func bestEstimatedOneRepMax(
        in workingSets: [WorkoutSummarySetInput],
        exerciseEquipment: Equipment
    ) -> Double? {
        workingSets
            .compactMap { estimatedOneRepMax(for: $0, exerciseEquipment: exerciseEquipment) }
            .max()
    }

    private static func bestWorkingSet(in workingSets: [WorkoutSummarySetInput]) -> (weightKg: Double, reps: Int)? {
        var bestCandidate: (weightKg: Double, reps: Int, oneRepMax: Double, volume: Double)?

        for set in workingSets {
            let leftWeight = sanitizedWeight(set.weightKg)
            let effectiveWeight: Double = if set.isUnilateral {
                max(leftWeight, sanitizedWeight(set.weightRightKg ?? set.weightKg))
            } else {
                leftWeight
            }
            let reps = sanitizedReps(set.reps)
            guard reps > 0 || effectiveWeight > 0 else { continue }
            let oneRM = estimatedOneRepMax(for: set, exerciseEquipment: .barbell) ?? 0.0
            let volume = sanitizedVolume(for: set)

            if let current = bestCandidate {
                let isBetter: Bool
                let candidateOneRMKey = quantizedKey(oneRM)
                let currentOneRMKey = quantizedKey(current.oneRepMax)
                let candidateWeightKey = quantizedKey(effectiveWeight)
                let currentWeightKey = quantizedKey(current.weightKg)
                if candidateOneRMKey != currentOneRMKey {
                    isBetter = candidateOneRMKey > currentOneRMKey
                } else if candidateWeightKey != currentWeightKey {
                    isBetter = candidateWeightKey > currentWeightKey
                } else if reps != current.reps {
                    isBetter = reps > current.reps
                } else {
                    isBetter = quantizedKey(volume) > quantizedKey(current.volume)
                }
                if isBetter {
                    bestCandidate = (effectiveWeight, reps, oneRM, volume)
                }
            } else {
                bestCandidate = (effectiveWeight, reps, oneRM, volume)
            }
        }

        return bestCandidate.map { ($0.weightKg, $0.reps) }
    }

    private static func hasExternalLoad(_ set: WorkoutSummarySetInput) -> Bool {
        if sanitizedWeight(set.weightKg) > 0.0 {
            return true
        }
        if set.isUnilateral {
            return sanitizedWeight(set.weightRightKg ?? set.weightKg) > 0.0
        }
        return false
    }

    private static func computeIsBodyweightOnly(
        equipment: Equipment,
        workingSets: [WorkoutSummarySetInput]
    ) -> Bool {
        if equipment == .bodyweight {
            return workingSets.allSatisfy { !hasExternalLoad($0) }
        }
        guard !workingSets.isEmpty else { return false }
        return workingSets.allSatisfy {
            !hasExternalLoad($0) && sanitizedReps($0.reps) > 0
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
            let lhsVol = quantizedKey(lhs.value.volumeKg)
            let rhsVol = quantizedKey(rhs.value.volumeKg)
            if lhsVol != rhsVol {
                return lhsVol > rhsVol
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
        guard currentVolumeKg.isFinite,
              currentVolumeKg > 0,
              let targetMuscle = primaryDominantMuscle else {
            return nil
        }

        let sortedPrior = qualifiedPriorWorkouts.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate {
                return lhs.startDate > rhs.startDate
            }
            let lhsEnd = lhs.endDate ?? lhs.startDate
            let rhsEnd = rhs.endDate ?? rhs.startDate
            if lhsEnd != rhsEnd {
                return lhsEnd > rhsEnd
            }
            return lhs.workoutID < rhs.workoutID
        }

        for prior in sortedPrior {
            let (priorVolume, priorPrimaryMuscle) = summarizeVolumeAndPrimaryMuscle(for: prior)
            guard priorVolume.isFinite,
                  priorVolume > 0,
                  priorPrimaryMuscle == targetMuscle else {
                continue
            }
            let delta = currentVolumeKg - priorVolume
            guard delta.isFinite else { continue }
            return WorkoutSummaryVolumeDelta(
                comparableMuscleGroup: targetMuscle,
                previousWorkoutStartDate: prior.startDate,
                previousVolumeKg: priorVolume,
                deltaKg: delta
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
            let volume = sumFiniteVolumes(workingSets.map { sanitizedVolume(for: $0) })
            totalVolume = safeAddFinite(totalVolume, volume)
            totalWorkingSets += workingSets.count

            if let primaryMuscle = exercise.primaryMuscle {
                var accumulator = accumulators[primaryMuscle] ?? MuscleAccumulator()
                accumulator.workingSetCount += workingSets.count
                accumulator.volumeKg = safeAddFinite(accumulator.volumeKg, volume)
                accumulators[primaryMuscle] = accumulator
            }
        }

        let distribution = buildMuscleDistribution(
            from: accumulators,
            totalWorkingSets: totalWorkingSets
        )
        return (totalVolume, distribution.first?.muscleGroup)
    }
}
