import DesignKit
import Foundation
import HealthKitService
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif
@testable import VitalStride

@Suite("Workout Logging V2")
@MainActor
struct WorkoutLoggingV2Tests {
    @Test("Heart-rate resolver is honest across connection and freshness states")
    func heartRateStates() {
        let now = Date()
        #expect(HeartRateStateResolver.resolve(connection: .notPaired, lastValue: nil, lastTimestamp: nil, now: now) == .disconnected)
        #expect(HeartRateStateResolver.resolve(connection: .notPaired, lastValue: 142, lastTimestamp: now.addingTimeInterval(-95), now: now) == .disconnected)
        #expect(HeartRateStateResolver.resolve(connection: .unreachable, lastValue: nil, lastTimestamp: nil, now: now) == .awaiting)
        #expect(HeartRateStateResolver.resolve(connection: .unreachable, lastValue: 142, lastTimestamp: now.addingTimeInterval(-45), now: now) == .value(142))
        #expect(HeartRateStateResolver.resolve(connection: .reachable, lastValue: nil, lastTimestamp: nil, now: now) == .awaiting)
        #expect(HeartRateStateResolver.resolve(connection: .reachable, lastValue: 142, lastTimestamp: now.addingTimeInterval(-2), now: now) == .value(142))
        #expect(HeartRateStateResolver.resolve(connection: .reachable, lastValue: 142, lastTimestamp: now.addingTimeInterval(-95), now: now) == .awaiting)
    }

    @Test("Numeric input replaces selection and rejects decimals for reps")
    func numericInputRules() {
        let replaced = NumericKeypadInputHandler.handleKeyPress(.digit(8), currentText: "65", selection: 0..<2, mode: .decimal)
        #expect(replaced.text == "8")
        #expect(replaced.cursor == 1)
        let integer = NumericKeypadInputHandler.handleKeyPress(.decimal, currentText: "8", selection: 1..<1, mode: .integer)
        #expect(integer.text == "8")
    }

    @Test("Set tree numbers ignore drop and pyramid children")
    func setTreeNumbering() {
        let sets = [
            ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working),
            ExerciseSet(order: 1, weight: 48, reps: 8, setType: .dropSet),
            ExerciseSet(order: 2, weight: 65, reps: 8, setType: .working),
            ExerciseSet(order: 3, weight: 55, reps: 8, setType: .pyramid)
        ]
        let contexts = ActiveExerciseSection.rowContexts(from: sets)
        #expect(contexts.map(\.mainSetNumber) == [0, 0, 1, 1])
        #expect(contexts.map { $0.exerciseSet.setType.isSubSet } == [false, true, false, true])
    }

    @Test("Delete arbitration gives the single undo slot priority over rest")
    func deletionArbitration() {
        #expect(BottomSnackbarSlot.resolve(hasPendingUndo: true, restPhase: .resting) == .undo)
        #expect(BottomSnackbarSlot.resolve(hasPendingUndo: false, restPhase: .resting) == .rest)
        #expect(BottomSnackbarSlot.resolve(hasPendingUndo: false, restPhase: .idle) == .none)
    }

    @Test("History prefill creates a blank working set without history")
    func prefillHistoryCreatesBlankSet() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let exercise = Exercise(nameEn: "Bench", nameZh: "卧推", muscleGroup: .chest, equipment: .barbell)
        let workout = Workout(type: .strength, startDate: Date(), endDate: nil, exercises: [])
        let target = WorkoutExercise(order: 0, exercise: exercise, sets: [])
        target.workout = workout
        context.insert(exercise); context.insert(workout); context.insert(target)
        let sets = ActiveWorkoutView.prefillHistory(in: target, workout: workout, using: context)
        #expect(sets.count == 1)
        #expect(sets[0].weight == 0)
        #expect(sets[0].reps == 0)
        #expect(sets[0].setType == .working)
    }

    @Test("Append and copy preserve set values but not completion")
    func appendAndCopySetValues() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let source = ExerciseSet(order: 0, weight: 65, reps: 8, setType: .working, isCompleted: true, isUnilateral: true, weightRight: 60)
        let exercise = WorkoutExercise(order: 0, exercise: nil, sets: [source])
        context.insert(exercise); context.insert(source)
        let appended = ActiveExerciseSection.insertAppendedMainSet(in: exercise, using: context)
        #expect(appended.weight == 65)
        #expect(appended.reps == 8)
        ActiveExerciseSection.copyToNext(from: source, in: exercise, using: context)
        guard let copied = (exercise.sets ?? []).max(by: { $0.order < $1.order }) else {
            #expect(Bool(false))
            return
        }
        #expect(copied.weight == 65)
        #expect(copied.weightRight == 60)
        #expect(copied.isCompleted == false)
    }

    @Test("Unilateral mode initializes and mirrors the right weight")
    func unilateralModeCopiesLeftWeight() {
        let first = ExerciseSet(weight: 25, reps: 10)
        let second = ExerciseSet(weight: 30, reps: 8, isUnilateral: true, weightRight: 30)
        let exercise = WorkoutExercise(order: 0, exercise: nil, sets: [first, second])
        first.workoutExercise = exercise; second.workoutExercise = exercise
        SetRow.toggleExerciseWeightMode(from: first)
        #expect(first.isUnilateral)
        #expect(first.weightRight == 25)
        SetRow.toggleExerciseWeightMode(from: first)
        #expect(!first.isUnilateral)
    }

    @Test("Cascade snapshots restore through the single undo controller")
    @MainActor
    func cascadeUndoRestoresTree() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let main = ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working)
        let drop = ExerciseSet(order: 1, weight: 48, reps: 8, setType: .dropSet)
        let survivor = ExerciseSet(order: 2, weight: 65, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, exercise: nil, sets: [main, drop, survivor])
        [main, drop, survivor].forEach { $0.workoutExercise = exercise; context.insert($0) }
        context.insert(exercise)
        let snapshots = SetDeletionUndo.snapshots(for: [main, drop], in: exercise)
        #expect(WorkoutSetManager.deleteSet(main, from: exercise, using: context))
        try context.save()
        let controller = SetDeletionUndoController()
        controller.record(snapshots: snapshots, workoutExercise: exercise, message: "deleted", announcement: "deleted")
        #expect(controller.undo(using: context))
        #expect((exercise.sets ?? []).count == 3)
    }

    @Test("Rest completion presenter buffers and dismisses")
    @MainActor
    func restPresenterLifecycle() {
        let presenter = RestCompletedPresenter()
        presenter.captureCompleted()
        #expect(presenter.isBuffered)
        presenter.markVisible()
        presenter.dismiss()
        #expect(!presenter.isBuffered)
    }

    @Test("Dual mode resolution prefers a valid stored value and flight fallback")
    func dualModeResolution() {
        #expect(WorkoutDisplayMode.resolveInitialMode(storedRawValue: "focus", flightFocusDefault: false) == .focus)
        #expect(WorkoutDisplayMode.resolveInitialMode(storedRawValue: "invalid", flightFocusDefault: true) == .focus)
        #expect(WorkoutDisplayMode.resolveInitialMode(storedRawValue: nil, flightFocusDefault: false) == .tiled)
    }

    @Test("Focus steppers use unit-aware weight increments and clamp values")
    func focusStepperRules() {
        let set = ExerciseSet(weight: 0, reps: 0, isUnilateral: true, weightRight: 0)
        FocusSetStepper.step(.weight, direction: 1, unit: .kg, set: set)
        FocusSetStepper.step(.weightRight, direction: 1, unit: .lb, set: set)
        FocusSetStepper.step(.reps, direction: 1, unit: .kg, set: set)
        #expect(set.weight == 2.5)
        #expect(set.weightRight == 5 / 2.20462)
        #expect(set.reps == 1)
        FocusSetStepper.step(.weight, direction: -1, unit: .kg, set: set)
        #expect(set.weight == 0)
    }

    @Test("Focus atmosphere reserves mint and teal for recovery")
    func focusAtmosphereThemes() {
        #expect(FocusAtmosphereTheme.resolve(muscleGroup: .chest, stageMode: .activeSet).badgeIdentifier == "chest_push")
        #expect(FocusAtmosphereTheme.resolve(muscleGroup: .chest, stageMode: .restRecovery).badgeIdentifier == "rest_recovery")
        #expect(FocusAtmosphereTheme.resolve(muscleGroup: .legs, stageMode: .activeSet).badgeIdentifier == "legs_compound")
    }

    @Test("Focus sequence orders main and child sets")
    func focusSequenceOrdersSubsets() {
        let main = ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working)
        let drop = ExerciseSet(order: 1, weight: 48, reps: 8, setType: .dropSet)
        let next = ExerciseSet(order: 2, weight: 65, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [main, drop, next])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        let steps = WorkoutDualModeEngine.focusSteps(in: workout)
        #expect(steps.map(\.set.persistentModelID) == [main, drop, next].map(\.persistentModelID))
        #expect(steps[0].mainSetNumber == 0)
        #expect(steps[1].subSetOrdinal == 1)
        #expect(steps[2].mainSetNumber == 1)
    }

    @Test("Previous and progression actions fill incomplete sets without completing them")
    func previousAndProgressionBackfill() {
        let previous = ExerciseSet(weight: 60, reps: 10, isUnilateral: true, weightRight: 55)
        let target = ExerciseSet(weight: 0, reps: 0, isUnilateral: true)
        WorkoutDualModeEngine.applyPreviousSet(previous, to: target)
        #expect(target.weight == 60)
        #expect(target.weightRight == 55)
        #expect(target.reps == 10)
        #expect(!target.isCompleted)
        WorkoutDualModeEngine.applyProgressionAdvice(.increaseWeight(weight: 65, reps: 8, reason: "test"), to: target)
        #expect(target.weight == 65)
        #expect(target.weightRight == 65)
        #expect(target.reps == 8)
        #expect(!target.isCompleted)
    }

    @Test("Inserted drop set is rounded and becomes the next incomplete step")
    func insertDropSetAndNextIncomplete() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let main = ExerciseSet(order: 0, weight: 62.5, reps: 8, setType: .working, isCompleted: true)
        let next = ExerciseSet(order: 1, weight: 70, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [main, next])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [main, next].forEach { $0.workoutExercise = exercise; context.insert($0) }
        context.insert(exercise)
        context.insert(workout)
        let drop = WorkoutDualModeEngine.insertSubSet(after: main, type: .dropSet, in: exercise, using: context)
        #expect(drop.weight == 50)
        #expect(drop.order == 1)
        let nextStep = WorkoutDualModeEngine.nextIncompleteStep(after: main.persistentModelID, in: workout)
        #expect(nextStep?.set.persistentModelID == drop.persistentModelID)
    }

    @Test("Cursor synchronization preserves the selected step across mode switches")
    func syncCursorAcrossModes() {
        let first = ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working, isCompleted: true)
        let second = ExerciseSet(order: 1, weight: 65, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [first, second])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        let cursor = WorkoutDualModeEngine.syncCursor(selectedExerciseID: exercise.persistentModelID, selectedSetID: second.persistentModelID, in: workout)
        #expect(cursor?.set.persistentModelID == second.persistentModelID)
        #expect(WorkoutDisplayMode.resolveInitialMode(storedRawValue: "focus", flightFocusDefault: false) == .focus)
        #expect(WorkoutDisplayMode.resolveInitialMode(storedRawValue: "tiled", flightFocusDefault: true) == .tiled)
    }

    @Test("Completing a focus set advances to the next incomplete set")
    func focusCompletionAdvancesToNextSet() {
        let first = ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working, isCompleted: true)
        let second = ExerciseSet(order: 1, weight: 62.5, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [first, second])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        #expect(WorkoutDualModeEngine.nextIncompleteStep(after: first.persistentModelID, in: workout)?.set.persistentModelID == second.persistentModelID)
    }

    @Test("Heart-rate stream adapter uses payload timestamps and clears on hard disconnect")
    @MainActor
    func heartRateStreamAdapter() {
        let timestamp = Date(timeIntervalSince1970: 123)
        let payload = LiveHeartRatePayload(bpm: 142, timestamp: timestamp, sourceName: "Watch")
        var value: Double?
        var receivedAt: Date?
        HeartRateStreamAdapter.applyLivePayload(payload, setValue: { value = $0 }, setTimestamp: { receivedAt = $0 })
        #expect(value == 142)
        #expect(receivedAt == timestamp)
        var connection = WatchConnectionState.reachable
        HeartRateStreamAdapter.applyConnectionState(.unreachable, setConnection: { connection = $0 }, setValue: { value = $0 }, setTimestamp: { receivedAt = $0 })
        #expect(connection == .unreachable)
        #expect(value == 142)
        #expect(receivedAt == timestamp)
        HeartRateStreamAdapter.applyConnectionState(.notPaired, setConnection: { connection = $0 }, setValue: { value = $0 }, setTimestamp: { receivedAt = $0 })
        #expect(connection == .notPaired)
        #expect(value == nil)
        #expect(receivedAt == nil)
    }

    @Test("Focus progress rail scopes steps strictly to the current exercise")
    func focusProgressRailScopesToCurrentExercise() {
        let exercises = (0..<4).map { exerciseIndex in
            let sets = (0..<4).map { setIndex in
                ExerciseSet(order: setIndex, weight: Double(40 + exerciseIndex * 10), reps: 10, setType: .working)
            }
            return WorkoutExercise(order: exerciseIndex, sets: sets)
        }
        let workout = Workout(type: .strength, startDate: Date(), exercises: exercises)
        for exercise in exercises {
            exercise.workout = workout
        }

        #expect(WorkoutDualModeEngine.focusSteps(in: workout).count == 16)

        let secondExercise = exercises[1]
        let railSteps = WorkoutDualModeEngine.focusSteps(for: secondExercise, in: workout)
        #expect(railSteps.count == 4)
        #expect(railSteps.allSatisfy { $0.exercise.persistentModelID == secondExercise.persistentModelID })
        #expect(railSteps.map(\.exerciseIndex) == [1, 1, 1, 1])
        #expect(railSteps.map(\.mainSetNumber) == [0, 1, 2, 3])
    }

    @Test("Completing a partial set keeps current exercise expanded until all sets finish")
    func completingPartialSetKeepsCurrentExerciseExpanded() {
        let firstSet1 = ExerciseSet(order: 0, weight: 60, reps: 10, setType: .working)
        let firstSet2 = ExerciseSet(order: 1, weight: 60, reps: 10, setType: .working)
        let firstSet3 = ExerciseSet(order: 2, weight: 60, reps: 10, setType: .working)
        let firstExercise = WorkoutExercise(order: 0, sets: [firstSet1, firstSet2, firstSet3])

        let secondSet1 = ExerciseSet(order: 0, weight: 40, reps: 12, setType: .working)
        let secondExercise = WorkoutExercise(order: 1, sets: [secondSet1])

        let workout = Workout(type: .strength, startDate: Date(), exercises: [firstExercise, secondExercise])
        firstExercise.workout = workout
        secondExercise.workout = workout

        firstSet1.isCompleted = true
        #expect(
            WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(in: firstExercise, workout: workout)
                == firstExercise.persistentModelID
        )

        firstSet2.isCompleted = true
        #expect(
            WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(in: firstExercise, workout: workout)
                == firstExercise.persistentModelID
        )

        firstSet3.isCompleted = true
        #expect(
            WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(in: firstExercise, workout: workout)
                == secondExercise.persistentModelID
        )
    }

    @Test("Outline exercise summary tracks completion, active state, subtitle, and muscle badge")
    func outlineExerciseSummaryReflectsState() {
        let bench = Exercise(nameEn: "Bench Press", nameZh: "杠铃卧推", muscleGroup: .chest, equipment: .barbell)
        let row = Exercise(nameEn: "Barbell Row", nameZh: "杠铃划船", muscleGroup: .back, equipment: .barbell)

        let benchSet1 = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working, isCompleted: true)
        let benchSet2 = ExerciseSet(order: 1, weight: 80, reps: 8, setType: .working, isCompleted: true)
        let firstExercise = WorkoutExercise(order: 0, exercise: bench, sets: [benchSet1, benchSet2])

        let rowSet1 = ExerciseSet(order: 0, weight: 70, reps: 10, setType: .working, isCompleted: true)
        let rowSet2 = ExerciseSet(order: 1, weight: 70, reps: 10, setType: .working, isCompleted: false)
        let secondExercise = WorkoutExercise(order: 1, exercise: row, sets: [rowSet1, rowSet2])

        let firstSummary = ActiveWorkoutView.outlineExerciseSummary(
            for: firstExercise,
            selectedExerciseID: secondExercise.persistentModelID
        )
        #expect(firstSummary.badgeNumber == 1)
        #expect(firstSummary.completedSets == 2)
        #expect(firstSummary.totalSets == 2)
        #expect(firstSummary.isAllCompleted)
        #expect(!firstSummary.isActive)
        #expect(firstSummary.badgeIdentifier == "chest_push")
        #expect(firstSummary.subtitle?.contains(bench.muscleGroup.localizedName) == true)
        #expect(firstSummary.subtitle?.contains(bench.equipment.localizedName) == true)

        let secondSummary = ActiveWorkoutView.outlineExerciseSummary(
            for: secondExercise,
            selectedExerciseID: secondExercise.persistentModelID
        )
        #expect(secondSummary.badgeNumber == 2)
        #expect(secondSummary.completedSets == 1)
        #expect(secondSummary.totalSets == 2)
        #expect(!secondSummary.isAllCompleted)
        #expect(secondSummary.isActive)
        #expect(secondSummary.badgeIdentifier == "back_pull")
    }

    @Test("ActiveWorkoutWatchBridgeState builds valid WorkoutStateSnapshot and reconciles SetCompletedEvent")
    @MainActor
    func watchBridgeSnapshotAndSetCompletedReconciliation() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let bench = Exercise(nameEn: "Bench Press", nameZh: "杠铃卧推", muscleGroup: .chest, equipment: .barbell)
        let set1 = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working, isCompleted: true)
        let set2 = ExerciseSet(order: 1, weight: 85, reps: 6, setType: .working, isCompleted: false)
        let exercise = WorkoutExercise(order: 0, exercise: bench, sets: [set1, set2])
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = Workout(type: .strength, startDate: start, exercises: [exercise])
        exercise.workout = workout
        set1.workoutExercise = exercise
        set2.workoutExercise = exercise
        context.insert(bench)
        context.insert(workout)
        context.insert(exercise)
        context.insert(set1)
        context.insert(set2)

        let bridge = ActiveWorkoutWatchBridgeState()
        let now = start.addingTimeInterval(90)
        let snapshot = bridge.makeSnapshot(
            for: workout,
            selectedExerciseID: exercise.persistentModelID,
            startTime: start,
            now: now
        )

        #expect(snapshot.sets.count == 2)
        #expect(snapshot.sets[0].isCompleted == true)
        #expect(snapshot.sets[1].isCompleted == false)
        #expect(snapshot.sets[1].targetWeightKg == 85)
        #expect(snapshot.sets[1].targetReps == 6)
        #expect(snapshot.progress.completedSetCount == 1)
        #expect(snapshot.progress.totalSetCount == 2)
        #expect(snapshot.elapsedSeconds == 90)

        let event = SetCompletedEvent(
            workoutID: snapshot.workoutID,
            setID: snapshot.sets[1].id,
            actualReps: 7,
            completedAt: now
        )
        let applied = bridge.applyWatchSetCompleted(
            event,
            in: workout,
            selectedExerciseID: exercise.persistentModelID
        )

        #expect(applied != nil)
        #expect(set2.isCompleted == true)
        #expect(set2.reps == 7)

        let postSnapshot = bridge.makeSnapshot(
            for: workout,
            selectedExerciseID: exercise.persistentModelID,
            startTime: start,
            now: now.addingTimeInterval(5)
        )
        #expect(postSnapshot.progress.completedSetCount == 2)

        // All sets completed -> further SetCompletedEvent returns nil
        let duplicate = bridge.applyWatchSetCompleted(
            event,
            in: workout,
            selectedExerciseID: exercise.persistentModelID
        )
        #expect(duplicate == nil)
    }

    @Test("ActiveWorkoutWatchBridgeState populates nextExercise and restEndsAt in WorkoutStateSnapshot")
    @MainActor
    func watchBridgeSnapshotPopulatesNextExerciseAndRestEndsAt() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let bench = Exercise(nameEn: "Bench Press", nameZh: "杠铃卧推", muscleGroup: .chest, equipment: .barbell)
        let row = Exercise(nameEn: "Barbell Row", nameZh: "杠铃划船", muscleGroup: .back, equipment: .barbell)
        let s1 = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working, isCompleted: false)
        let r1 = ExerciseSet(order: 0, weight: 60, reps: 10, setType: .working, isCompleted: false)
        let r2 = ExerciseSet(order: 1, weight: 60, reps: 10, setType: .working, isCompleted: false)
        let ex1 = WorkoutExercise(order: 0, exercise: bench, sets: [s1])
        let ex2 = WorkoutExercise(order: 1, exercise: row, sets: [r1, r2])
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = Workout(type: .strength, startDate: start, exercises: [ex1, ex2])
        ex1.workout = workout
        ex2.workout = workout
        s1.workoutExercise = ex1
        r1.workoutExercise = ex2
        r2.workoutExercise = ex2
        context.insert(bench)
        context.insert(row)
        context.insert(workout)
        context.insert(ex1)
        context.insert(ex2)
        context.insert(s1)
        context.insert(r1)
        context.insert(r2)

        let bridge = ActiveWorkoutWatchBridgeState()
        let now = start.addingTimeInterval(120)
        let restEnd = now.addingTimeInterval(75)

        let firstSnapshot = bridge.makeSnapshot(
            for: workout,
            selectedExerciseID: ex1.persistentModelID,
            startTime: start,
            now: now,
            restEndsAt: restEnd
        )
        #expect(firstSnapshot.nextExerciseName == row.localizedName)
        #expect(firstSnapshot.nextExerciseSummary?.contains("2") == true)
        #expect(firstSnapshot.nextExerciseSummary?.contains("60") == true)
        #expect(firstSnapshot.nextExerciseSummary?.contains("10") == true)
        #expect(firstSnapshot.restEndsAt == restEnd)

        // When on the final exercise with no active rest timer, both fields are nil.
        let finalSnapshot = bridge.makeSnapshot(
            for: workout,
            selectedExerciseID: ex2.persistentModelID,
            startTime: start,
            now: now,
            restEndsAt: nil
        )
        #expect(finalSnapshot.nextExerciseName == nil)
        #expect(finalSnapshot.nextExerciseSummary == nil)
        #expect(finalSnapshot.restEndsAt == nil)
    }

    @Test("TelemetryHelpers maps WatchConnectionState to canonical ASCII identifiers")
    func watchConnectionStateTelemetryIdentifiers() {
        #expect(TelemetryHelpers.watchConnectionStateIdentifier(.reachable).rawValue == "reachable")
        #expect(TelemetryHelpers.watchConnectionStateIdentifier(.unreachable).rawValue == "unreachable")
        #expect(TelemetryHelpers.watchConnectionStateIdentifier(.notPaired).rawValue == "not_paired")
        #expect(TelemetryHelpers.watchConnectionStateIdentifier(.notInstalled).rawValue == "not_installed")
        #expect(TelemetryHelpers.watchConnectionStateIdentifier(.unsupported).rawValue == "unsupported")
    }

    @Test("Set type menu availability enforces mutual exclusion and sub-set drop-set guard")
    func setTypeMenuMutualExclusion() {
        let working = SetRow.setTypeMenuAvailability(for: .working)
        #expect(working.canSetWarmup)
        #expect(!working.canSetWorking)
        #expect(working.canAddDropSet)
        #expect(working.canAddPyramidSet)

        let warmup = SetRow.setTypeMenuAvailability(for: .warmup)
        #expect(!warmup.canSetWarmup)
        #expect(warmup.canSetWorking)
        #expect(warmup.canAddDropSet)
        #expect(warmup.canAddPyramidSet)

        let dropSet = SetRow.setTypeMenuAvailability(for: .dropSet)
        #expect(dropSet.canSetWarmup)
        #expect(dropSet.canSetWorking)
        #expect(!dropSet.canAddDropSet)
        #expect(dropSet.canAddPyramidSet)

        let pyramid = SetRow.setTypeMenuAvailability(for: .pyramid)
        #expect(pyramid.canSetWarmup)
        #expect(pyramid.canSetWorking)
        #expect(!pyramid.canAddDropSet)
        #expect(!pyramid.canAddPyramidSet)
    }

    @Test("KeyboardBottomCornerStrategy uses intrinsic 242pt content height plus dynamic system bottom safe area")
    func keyboardBottomCornerStrategies() {
        #expect(KeyboardBottomCornerStrategy.allCases == [.safeAreaYielded])
        #expect(KeyboardBottomCornerStrategy.horizontalPadding == 14)
        #expect(KeyboardBottomCornerStrategy.topPadding == 8)
        #expect(KeyboardBottomCornerStrategy.safeAreaYielded.bottomPadding == 8)
        #expect(KeyboardBottomCornerStrategy.intrinsicContentHeight == 242)
        #expect(KeyboardBottomCornerStrategy.safeAreaYielded.preferredHeight(bottomSafeAreaInset: 0) == 242)
        #expect(KeyboardBottomCornerStrategy.safeAreaYielded.preferredHeight(bottomSafeAreaInset: 20) == 262)
        #expect(KeyboardBottomCornerStrategy.safeAreaYielded.preferredHeight(bottomSafeAreaInset: 34) == 276)
        #if canImport(UIKit) && !os(macOS)
        #expect(WorkoutNumericKeyboard.intrinsicContentHeight == 242)
        #expect(WorkoutNumericKeyboard.preferredHeight(.safeAreaYielded, bottomSafeAreaInset: 0) == 242)
        #expect(WorkoutNumericKeyboard.preferredHeight(.safeAreaYielded, bottomSafeAreaInset: 20) == 262)
        #expect(WorkoutNumericKeyboard.preferredHeight(.safeAreaYielded, bottomSafeAreaInset: 34) == 276)
        #endif
    }

    @Test("ActiveWorkoutView finishWorkout enforces reentrancy lock and healthKitUUID idempotency")
    func finishWorkoutReentrancyAndIdempotencyContract() throws {
        let sourcePath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("VitalStride/Sources/ActiveWorkout/ActiveWorkoutView.swift")
        let source = try String(contentsOf: sourcePath, encoding: .utf8)
        #expect(source.contains("@State private var isFinishingWorkout = false"))
        #expect(source.contains("guard !isFinishingWorkout, let workout else { return }"))
        #expect(source.contains("isFinishingWorkout = true"))
        #expect(source.contains("if workout.healthKitUUID != nil"))
        #expect(source.contains(".disabled(isFinishingWorkout)"))
    }

    @Test("SetField enables decimal input for weight fields and disables it for reps")
    func setFieldDecimalSupport() {
        #expect(SetField.weight.isDecimalEnabled)
        #expect(SetField.weightRight.isDecimalEnabled)
        #expect(!SetField.reps.isDecimalEnabled)
    }

    @Test("Focus stage top menu add-subset actions insert persistent drop and pyramid sets")
    func focusStageMenuAddSubSetsMutatesState() throws {
        struct SimulatedSaveError: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let main = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let trailing = ExerciseSet(order: 1, weight: 85, reps: 6, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [main, trailing])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [main, trailing].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        var stateChangedCount = 0
        let initialSteps = WorkoutDualModeEngine.focusSteps(in: workout)
        let firstStep = try #require(initialSteps.first)
        let insertedDrop = try #require(
            FocusStageSetActions.addSubSet(
                for: firstStep,
                type: .dropSet,
                using: context,
                onStateChanged: { stateChangedCount += 1 }
            )
        )
        #expect(insertedDrop.setType == .dropSet)
        #expect(insertedDrop.weight == 65)
        #expect(insertedDrop.order == 1)
        #expect(stateChangedCount == 1)

        let refreshedSteps = WorkoutDualModeEngine.focusSteps(in: workout)
        let dropStep = try #require(refreshedSteps.first { $0.set.persistentModelID == insertedDrop.persistentModelID })
        let insertedPyramid = try #require(
            FocusStageSetActions.addSubSet(
                for: dropStep,
                type: .pyramid,
                using: context,
                onStateChanged: { stateChangedCount += 1 }
            )
        )
        #expect(insertedPyramid.setType == .pyramid)
        #expect(insertedPyramid.order == 2)
        #expect(stateChangedCount == 2)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.setType) == [.working, .dropSet, .pyramid, .working])

        let verifyAfterCommits = ModelContext(container)
        let persistedSets = try verifyAfterCommits.fetch(
            FetchDescriptor<ExerciseSet>(sortBy: [SortDescriptor(\.order)])
        )
        #expect(persistedSets.map(\.setType) == [.working, .dropSet, .pyramid, .working])

        // Save failure rolls back the inserted sub-set and suppresses Watch/state callbacks.
        let stepBeforeFailedAdd = try #require(WorkoutDualModeEngine.focusSteps(in: workout).first)
        let failedInsert = FocusStageSetActions.addSubSet(
            for: stepBeforeFailedAdd,
            type: .dropSet,
            using: context,
            save: { _ in throw SimulatedSaveError() },
            onStateChanged: { stateChangedCount += 1 }
        )
        #expect(failedInsert == nil)
        #expect(stateChangedCount == 2)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.setType) == [.working, .dropSet, .pyramid, .working])
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.order) == [0, 1, 2, 3])

        let verifyAfterRollback = ModelContext(container)
        let persistedAfterRollback = try verifyAfterRollback.fetch(
            FetchDescriptor<ExerciseSet>(sortBy: [SortDescriptor(\.order)])
        )
        #expect(persistedAfterRollback.map(\.setType) == [.working, .dropSet, .pyramid, .working])
    }

    @Test("Focus stage top menu delete mutates leaf sets immediately, gates cascade deletes, and supports undo")
    func focusStageMenuDeleteAndUndoLeafAndCascade() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let main = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let drop = ExerciseSet(order: 1, weight: 65, reps: 10, setType: .dropSet)
        let secondMain = ExerciseSet(order: 2, weight: 85, reps: 6, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [main, drop, secondMain])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [main, drop, secondMain].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        let undoController = SetDeletionUndoController()
        var focusedSetID: PersistentIdentifier? = secondMain.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = exercise.persistentModelID
        var setDeletedNotifyCount = 0

        // 1. Leaf working set deletes immediately and records undo snapshot.
        let stepsBeforeLeafDelete = WorkoutDualModeEngine.focusSteps(in: workout)
        let leafStep = try #require(stepsBeforeLeafDelete.first { $0.set.persistentModelID == secondMain.persistentModelID })
        let leafOutcome = FocusStageSetActions.requestDelete(
            step: leafStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            onSetDeleted: { setDeletedNotifyCount += 1 }
        )
        #expect(leafOutcome == .deleted)
        #expect(setDeletedNotifyCount == 1)
        #expect((exercise.sets ?? []).count == 2)
        #expect(undoController.pending != nil)
        #expect(focusedSetID != secondMain.persistentModelID)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ExerciseSet>()).count == 2)

        #expect(undoController.undo(using: context))
        #expect((exercise.sets ?? []).count == 3)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ExerciseSet>()).count == 3)

        // 2. Main set owning sub-set returns CascadeDeletionRequest; confirming deletes parent + child and supports undo.
        let stepsBeforeCascade = WorkoutDualModeEngine.focusSteps(in: workout)
        let parentStep = try #require(stepsBeforeCascade.first { $0.set.persistentModelID == main.persistentModelID })
        let cascadeOutcome = FocusStageSetActions.requestDelete(
            step: parentStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            onSetDeleted: { setDeletedNotifyCount += 1 }
        )
        guard case .requiresConfirmation(let cascadeRequest) = cascadeOutcome else {
            Issue.record("Expected cascade confirmation for parent set owning drop-set child")
            return
        }
        #expect(cascadeRequest.childCount == 1)
        #expect(setDeletedNotifyCount == 1)
        #expect((exercise.sets ?? []).count == 3)

        let deleted = FocusStageSetActions.performDelete(
            exerciseSet: cascadeRequest.exerciseSet,
            in: exercise,
            workout: workout,
            setNumber: cascadeRequest.setNumber,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            onSetDeleted: { setDeletedNotifyCount += 1 }
        )
        #expect(deleted)
        #expect(setDeletedNotifyCount == 2)
        #expect((exercise.sets ?? []).count == 1)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ExerciseSet>()).count == 1)

        #expect(undoController.undo(using: context))
        #expect((exercise.sets ?? []).count == 3)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ExerciseSet>()).count == 3)
        undoController.clear()
    }

    @Test("Focus stage set deletion save failure rolls back mutation without recording undo or syncing")
    func focusStageDeleteSaveFailureRollsBackWithoutRecordingUndoOrSync() throws {
        struct SimulatedSaveFailure: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let main = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let drop = ExerciseSet(order: 1, weight: 65, reps: 10, setType: .dropSet)
        let leaf = ExerciseSet(order: 2, weight: 85, reps: 6, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [main, drop, leaf])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [main, drop, leaf].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        let undoController = SetDeletionUndoController()
        var focusedSetID: PersistentIdentifier? = leaf.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = exercise.persistentModelID
        var setDeletedNotifyCount = 0

        let leafStep = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == leaf.persistentModelID }
        )
        let failedOutcome = FocusStageSetActions.requestDelete(
            step: leafStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() },
            onSetDeleted: { setDeletedNotifyCount += 1 }
        )
        #expect(failedOutcome == .persistFailed)
        #expect(undoController.pending == nil)
        #expect(setDeletedNotifyCount == 0)
        #expect(focusedSetID == leaf.persistentModelID)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.order) == [0, 1, 2])
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).count == 3)

        let freshContext = ModelContext(container)
        let persistedSets = try freshContext.fetch(
            FetchDescriptor<ExerciseSet>(sortBy: [SortDescriptor(\.order)])
        )
        #expect(persistedSets.count == 3)
        #expect(persistedSets.map(\.order) == [0, 1, 2])
    }

    @Test("Focus stage top menu refuses deleting the last remaining set in an exercise")
    func focusStageMenuRefusesDeletingLastRemainingSet() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let onlySet = ExerciseSet(order: 0, weight: 60, reps: 10, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [onlySet])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        onlySet.workoutExercise = exercise
        context.insert(onlySet)
        context.insert(exercise)
        context.insert(workout)

        let step = try #require(WorkoutDualModeEngine.focusSteps(in: workout).first)
        #expect(!FocusStageSetActions.canDelete(step: step))

        let undoController = SetDeletionUndoController()
        var focusedSetID: PersistentIdentifier? = onlySet.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = exercise.persistentModelID
        var setDeletedNotifyCount = 0
        let outcome = FocusStageSetActions.requestDelete(
            step: step,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            onSetDeleted: { setDeletedNotifyCount += 1 }
        )
        #expect(outcome == .blocked)
        #expect(setDeletedNotifyCount == 0)
        #expect((exercise.sets ?? []).count == 1)
        #expect(undoController.pending == nil)
    }

    @Test("Focus stage catalog keys resolve from Localizable.xcstrings and production cadence slot preserves 32pt height")
    func focusStageCatalogKeysAndProductionCadenceSlotGeometry() {
        let missing = "__key_absent__"
        for key in [
            "active_workout.focus_cadence.a11y",
            "active_workout.focus_menu.delete_current_set",
            "active_workout.focus_phase.set_summary",
            "active_workout.persistence_error.title",
            "active_workout.persistence_error.message"
        ] {
            let resolved = Bundle.main.localizedString(forKey: key, value: missing, table: nil)
            #expect(resolved != missing, "Missing catalog entry for \(key)")
            #expect(resolved != key, "\(key) resolved to raw key")
        }

        #if canImport(UIKit) && !os(macOS)
        #if DEBUG
        let palette = FocusAtmosphereTheme.resolve(muscleGroup: .chest, stageMode: .activeSet)
        let disconnectedHost = UIHostingController(
            rootView: HeartRateCadenceSelector(
                simulatedBPM: .constant(136),
                liveBPM: nil,
                liveZone: nil,
                effectiveBPM: 136,
                palette: palette,
                showsDebugPresets: false
            )
            .designThemePreview()
        )
        let connectedHost = UIHostingController(
            rootView: HeartRateCadenceSelector(
                simulatedBPM: .constant(136),
                liveBPM: 148,
                liveZone: .z3,
                effectiveBPM: 148,
                palette: palette,
                showsDebugPresets: false
            )
            .designThemePreview()
        )
        #else
        let disconnectedHost = UIHostingController(
            rootView: HeartRateCadenceSelector(
                liveBPM: nil,
                liveZone: nil,
                effectiveBPM: 136
            )
            .designThemePreview()
        )
        let connectedHost = UIHostingController(
            rootView: HeartRateCadenceSelector(
                liveBPM: 148,
                liveZone: .z3,
                effectiveBPM: 148
            )
            .designThemePreview()
        )
        #endif
        let disconnectedSize = disconnectedHost.sizeThatFits(in: CGSize(width: 340, height: 100))
        let connectedSize = connectedHost.sizeThatFits(in: CGSize(width: 340, height: 100))
        #expect(abs(disconnectedSize.height - HeartRateCadenceSelector.slotMinHeight) <= 0.5)
        #expect(connectedSize.height >= HeartRateCadenceSelector.slotMinHeight)
        #endif
    }

    @Test("StartWorkoutRetryState retains error state on failed fetch and reloads real SwiftData history and templates on retry")
    func startWorkoutRetryRetainsErrorOnFailureAndReloadsFromSwiftData() throws {
        struct SimulatedFetchFailure: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        var state = StartWorkoutRetryState()
        #expect(state.retryCount == 0)
        #expect(state.effectiveMode(environmentMode: .error) == .error)

        // 1. Throwing reload keeps the error state instead of masking it.
        let failed = state.performReload(using: context) { _ in
            throw SimulatedFetchFailure()
        }
        #expect(!failed)
        #expect(state.retryCount == 1)
        #expect(state.reloadFailed)
        #expect(!state.hasRecoveredFromError)
        #expect(state.reloadedResult == nil)
        #expect(state.effectiveMode(environmentMode: .error) == .error)
        #expect(state.effectiveMode(environmentMode: .live) == .error)

        // 2. Seed real finished workouts (>5 to verify fetchLimit = 5), an unfinished workout (must be excluded),
        //    and workout templates (sorted by name), then run real StartWorkoutReloadResult.fetchFromContext.
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        for offset in 0..<6 {
            let start = baseDate.addingTimeInterval(TimeInterval(offset * 3_600))
            let finished = Workout(type: .strength, startDate: start, endDate: start.addingTimeInterval(1_800))
            context.insert(finished)
        }
        let inProgress = Workout(type: .strength, startDate: baseDate.addingTimeInterval(50_000), endDate: nil)
        context.insert(inProgress)
        context.insert(WorkoutTemplate(name: "Push Day"))
        context.insert(WorkoutTemplate(name: "Leg Day"))
        try context.save()

        let succeeded = state.performReload(using: context)
        #expect(succeeded)
        #expect(state.retryCount == 2)
        #expect(!state.reloadFailed)
        #expect(state.hasRecoveredFromError)
        #expect(state.effectiveMode(environmentMode: .error) == .live)

        let reloaded = try #require(state.reloadedResult)
        #expect(reloaded.recentWorkouts.count == StartWorkoutReloadResult.recentWorkoutFetchLimit)
        #expect(reloaded.recentWorkouts.allSatisfy { $0.endDate != nil })
        #expect(reloaded.recentWorkouts.first?.startDate == baseDate.addingTimeInterval(5 * 3_600))
        #expect(reloaded.templates.map(\.name) == ["Leg Day", "Push Day"])

        state.syncEnvironmentMode(.populated)
        #expect(state.effectiveMode(environmentMode: .populated) == .populated)
        #expect(state.effectiveMode(environmentMode: .error) == .error)
    }
}
