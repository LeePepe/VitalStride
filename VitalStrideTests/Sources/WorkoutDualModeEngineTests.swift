import Foundation
import SwiftData
import Testing
import VitalModels
@testable import VitalStride

@Suite("WorkoutDualModeEngine sub-set weight rounding & unilateral keyboard focus")
@MainActor
struct WorkoutDualModeEngineTests {
    @Test("recommendedSubSetWeight rounds to 2.5kg steps above 2.5kg and preserves smaller weights")
    func recommendedSubSetWeightRounding() {
        #expect(WorkoutDualModeEngine.recommendedSubSetWeight(from: 20, factor: 0.8) == 15.0)
        #expect(WorkoutDualModeEngine.recommendedSubSetWeight(from: 20, factor: 1.1) == 22.5)
        #expect(WorkoutDualModeEngine.recommendedSubSetWeight(from: 25, factor: 0.8) == 20.0)
        #expect(WorkoutDualModeEngine.recommendedSubSetWeight(from: 2.0, factor: 0.8) == 1.6)
        #expect(WorkoutDualModeEngine.recommendedSubSetWeight(from: -10, factor: 0.8) == 0.0)
    }

    @Test("Unilateral drop-set and pyramid insertion produce identical left and right weights when parent weights match")
    func unilateralEqualWeightsProduceIdenticalSubSetWeights() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let mainExplicit = ExerciseSet(
            order: 0,
            weight: 20,
            reps: 10,
            setType: .working,
            isUnilateral: true,
            weightRight: 20
        )
        let mainNilRight = ExerciseSet(
            order: 1,
            weight: 20,
            reps: 10,
            setType: .working,
            isUnilateral: true,
            weightRight: nil
        )
        let mainZeroRight = ExerciseSet(
            order: 2,
            weight: 20,
            reps: 10,
            setType: .working,
            isUnilateral: true,
            weightRight: 0
        )
        let exercise = WorkoutExercise(order: 0, sets: [mainExplicit, mainNilRight, mainZeroRight])
        [mainExplicit, mainNilRight, mainZeroRight].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)

        let drop1 = WorkoutDualModeEngine.insertSubSet(
            after: mainExplicit,
            type: .dropSet,
            in: exercise,
            using: context
        )
        #expect(drop1.isUnilateral)
        #expect(drop1.weight == 15.0)
        #expect(drop1.weightRight == 15.0)

        let pyramid1 = WorkoutDualModeEngine.insertSubSet(
            after: mainExplicit,
            type: .pyramid,
            in: exercise,
            using: context
        )
        #expect(pyramid1.isUnilateral)
        #expect(pyramid1.weight == 22.5)
        #expect(pyramid1.weightRight == 22.5)

        let dropNilRight = WorkoutDualModeEngine.insertSubSet(
            after: mainNilRight,
            type: .dropSet,
            in: exercise,
            using: context
        )
        #expect(dropNilRight.weight == 15.0)
        #expect(dropNilRight.weightRight == 15.0)

        let dropZeroRight = WorkoutDualModeEngine.insertSubSet(
            after: mainZeroRight,
            type: .dropSet,
            in: exercise,
            using: context
        )
        #expect(dropZeroRight.weight == 15.0)
        #expect(dropZeroRight.weightRight == 15.0)
    }

    @Test("Unilateral asymmetric weights round each side independently using the same 2.5kg rule")
    func unilateralAsymmetricWeightsRoundIndependently() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let main = ExerciseSet(
            order: 0,
            weight: 20,
            reps: 8,
            setType: .working,
            isUnilateral: true,
            weightRight: 25
        )
        let exercise = WorkoutExercise(order: 0, sets: [main])
        main.workoutExercise = exercise
        context.insert(main)
        context.insert(exercise)

        let drop = WorkoutDualModeEngine.insertSubSet(
            after: main,
            type: .dropSet,
            in: exercise,
            using: context
        )
        #expect(drop.weight == 15.0)
        #expect(drop.weightRight == 20.0)

        let pyramid = WorkoutDualModeEngine.insertSubSet(
            after: main,
            type: .pyramid,
            in: exercise,
            using: context
        )
        #expect(pyramid.weight == 22.5)
        #expect(pyramid.weightRight == 27.5)
    }

    @Test("Bilateral sub-set insertion leaves weightRight nil")
    func bilateralSubSetLeavesWeightRightNil() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)

        let main = ExerciseSet(
            order: 0,
            weight: 20,
            reps: 10,
            setType: .working,
            isUnilateral: false,
            weightRight: nil
        )
        let exercise = WorkoutExercise(order: 0, sets: [main])
        main.workoutExercise = exercise
        context.insert(main)
        context.insert(exercise)

        let drop = WorkoutDualModeEngine.insertSubSet(
            after: main,
            type: .dropSet,
            in: exercise,
            using: context
        )
        #expect(!drop.isUnilateral)
        #expect(drop.weight == 15.0)
        #expect(drop.weightRight == nil)
    }

    @Test("Unilateral-to-bilateral focus transfer moves .weightRight focus to .weight without dismissing keyboard")
    func unilateralToggleFocusTransfer() {
        let fromRight = SetRow.resolveFocusTransferOnUnilateralToggle(
            currentlyUnilateral: true,
            focusedField: .weightRight
        )
        #expect(fromRight.nextFocusedField == .weight)
        #expect(fromRight.shouldRequestLeftWeightFocus == true)

        let fromLeft = SetRow.resolveFocusTransferOnUnilateralToggle(
            currentlyUnilateral: true,
            focusedField: .weight
        )
        #expect(fromLeft.nextFocusedField == .weight)
        #expect(fromLeft.shouldRequestLeftWeightFocus == false)

        let fromReps = SetRow.resolveFocusTransferOnUnilateralToggle(
            currentlyUnilateral: true,
            focusedField: .reps
        )
        #expect(fromReps.nextFocusedField == .reps)
        #expect(fromReps.shouldRequestLeftWeightFocus == false)

        let fromBilateral = SetRow.resolveFocusTransferOnUnilateralToggle(
            currentlyUnilateral: false,
            focusedField: .weight
        )
        #expect(fromBilateral.nextFocusedField == .weight)
        #expect(fromBilateral.shouldRequestLeftWeightFocus == false)

        let fromNil = SetRow.resolveFocusTransferOnUnilateralToggle(
            currentlyUnilateral: true,
            focusedField: nil
        )
        #expect(fromNil.nextFocusedField == nil)
        #expect(fromNil.shouldRequestLeftWeightFocus == false)
    }
}
