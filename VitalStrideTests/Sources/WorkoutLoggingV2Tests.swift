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
        #expect(controller.undo(using: context) == .restored)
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

        #expect(undoController.undo(using: context) == .restored)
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

        #expect(undoController.undo(using: context) == .restored)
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
        let originalMainID = main.persistentModelID
        let originalDropID = drop.persistentModelID
        let originalLeafID = leaf.persistentModelID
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
        let compensatedSets = WorkoutDualModeEngine.orderedSets(in: exercise)
        #expect(compensatedSets.count == 3)
        #expect(compensatedSets.map(\.persistentModelID) == [originalMainID, originalDropID, originalLeafID])
        #expect(compensatedSets.map(\.order) == [0, 1, 2])
        #expect(compensatedSets.last?.weight == 85)
        #expect(compensatedSets.last?.reps == 6)
        #expect(!leaf.isDeleted)
        #expect(context.deletedModelsArray.isEmpty)
        #expect(focusedSetID == originalLeafID)

        try context.save()

        let freshContext = ModelContext(container)
        let persistedSets = try freshContext.fetch(
            FetchDescriptor<ExerciseSet>(sortBy: [SortDescriptor(\.order)])
        )
        #expect(persistedSets.count == 3)
        #expect(persistedSets.map(\.persistentModelID) == [originalMainID, originalDropID, originalLeafID])
        #expect(persistedSets.map(\.order) == [0, 1, 2])
    }

    @Test("Failed Focus delete keeps original persistentModelIDs, leaves zero staged deletes, and preserves predecessor anchor for pending Undo")
    func failedFocusDeletePreservesOriginalModelIDAndPredecessorAnchorForPendingUndo() throws {
        struct SimulatedSaveFailure: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let setA = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let setB = ExerciseSet(order: 1, weight: 85, reps: 6, setType: .working)
        let setC = ExerciseSet(order: 2, weight: 90, reps: 5, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [setA, setB, setC])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [setA, setB, setC].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        let originalAID = setA.persistentModelID
        let originalCID = setC.persistentModelID

        // 1. Delete B cleanly -> leaves [A, C] with pending Undo for B anchored after A.
        let undoController = SetDeletionUndoController(window: 60)
        var focusedSetID: PersistentIdentifier? = setB.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = exercise.persistentModelID
        let stepB = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == setB.persistentModelID }
        )
        let deleteBOutcome = FocusStageSetActions.requestDelete(
            step: stepB,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID
        )
        #expect(deleteBOutcome == .deleted)
        #expect(undoController.pending != nil)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.persistentModelID) == [originalAID, originalCID])

        // 2. Stage an unrelated unsaved edit on C.
        setC.isCompleted = true
        setC.weight = 92.5

        // 3. Attempt Focus delete of A with an injected save failure -> must fail cleanly.
        focusedSetID = originalAID
        let stepA = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == originalAID }
        )
        let deleteAOutcome = FocusStageSetActions.requestDelete(
            step: stepA,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(deleteAOutcome == .persistFailed)

        // 4. Verify A's exact original persistentModelID is preserved, order is [A, C], C's unsaved edit is intact,
        //    and A is NOT staged for deletion in modelContext.
        let setsAfterFailedDeleteA = WorkoutDualModeEngine.orderedSets(in: exercise)
        #expect(setsAfterFailedDeleteA.map(\.persistentModelID) == [originalAID, originalCID])
        #expect(setsAfterFailedDeleteA.map(\.order) == [0, 1])
        #expect(setsAfterFailedDeleteA.first === setA)
        #expect(!setA.isDeleted)
        #expect(context.deletedModelsArray.isEmpty)
        #expect(focusedSetID == originalAID)
        #expect(setC.isCompleted)
        #expect(setC.weight == 92.5)

        // 5. A subsequent normal modelContext.save() must succeed WITHOUT deleting A!
        try context.save()
        let freshContextAfterSave = ModelContext(container)
        let persistedAfterSave = try freshContextAfterSave.fetch(
            FetchDescriptor<ExerciseSet>(sortBy: [SortDescriptor(\.order)])
        )
        #expect(persistedAfterSave.map(\.persistentModelID) == [originalAID, originalCID])
        #expect(persistedAfterSave.last?.isCompleted == true)
        #expect(persistedAfterSave.last?.weight == 92.5)

        // 6. Execute Undo for B -> resulting order must be strictly [A, B, C] (NOT [B, A, C]) and C's edit stays intact.
        #expect(undoController.undo(using: context) == .restored)
        let setsAfterUndoB = WorkoutDualModeEngine.orderedSets(in: exercise)
        #expect(setsAfterUndoB.count == 3)
        #expect(setsAfterUndoB[0].persistentModelID == originalAID)
        #expect(setsAfterUndoB[1].weight == 85)
        #expect(setsAfterUndoB[1].reps == 6)
        #expect(setsAfterUndoB[2].persistentModelID == originalCID)
        #expect(setsAfterUndoB.map(\.weight) == [80, 85, 92.5])
        #expect(setsAfterUndoB[2].isCompleted)
    }

    @Test("Failed Focus delete keeps bounded UndoManager (levelsOfUndo = 1), redo stack, and open parent group completely untouched")
    func failedFocusDeletePreservesPreExistingContextUndoManagerStack() throws {
        struct SimulatedSaveFailure: Error {}
        final class PriorUndoMarker: NSObject {
            var didUndoPriorAction = false
        }

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let setA = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let setB = ExerciseSet(order: 1, weight: 85, reps: 6, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [setA, setB])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        [setA, setB].forEach {
            $0.workoutExercise = exercise
            context.insert($0)
        }
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        // 1. Bounded UndoManager (levelsOfUndo = 1) already full with 1 prior undo action:
        let existingUndoManager = UndoManager()
        existingUndoManager.groupsByEvent = false
        existingUndoManager.levelsOfUndo = 1
        context.undoManager = existingUndoManager
        let marker = PriorUndoMarker()

        // Push a pre-existing user undo group (both a SwiftData model edit and a custom target action) onto existingUndoManager.
        existingUndoManager.beginUndoGrouping()
        existingUndoManager.registerUndo(withTarget: marker) { target in
            target.didUndoPriorAction = true
            existingUndoManager.registerUndo(withTarget: target) { $0.didUndoPriorAction = false }
        }
        setB.weight = 95.0
        setB.reps = 10
        context.processPendingChanges()
        while existingUndoManager.groupingLevel > 0 {
            existingUndoManager.endUndoGrouping()
        }
        #expect(existingUndoManager.canUndo)

        let originalAID = setA.persistentModelID
        let undoController = SetDeletionUndoController(window: 60)
        var focusedSetID: PersistentIdentifier? = originalAID
        var selectedExerciseID: PersistentIdentifier? = exercise.persistentModelID
        let stepA = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == originalAID }
        )
        let outcome = FocusStageSetActions.requestDelete(
            step: stepA,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(outcome == .persistFailed)
        #expect(context.undoManager === existingUndoManager)
        #expect(!existingUndoManager.groupsByEvent)
        #expect(existingUndoManager.canUndo)
        #expect(!marker.didUndoPriorAction)
        #expect(!setA.isDeleted)
        #expect(setA.persistentModelID == originalAID)
        #expect(context.deletedModelsArray.isEmpty)
        #expect(setB.weight == 95.0)
        #expect(setB.reps == 10)

        // Undoing once on bounded (levelsOfUndo = 1) existingUndoManager must pop the un-evicted prior edit cleanly
        // and populate the redo stack!
        existingUndoManager.undo()
        context.processPendingChanges()
        #expect(marker.didUndoPriorAction)
        #expect(setB.weight == 85.0)
        #expect(setB.reps == 6)
        #expect(existingUndoManager.canRedo)
        #expect(!setA.isDeleted)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).map(\.order) == [0, 1])

        // 2. Existing redo stack must stay 100% intact across a failed Focus delete!
        let stepAForRedoCheck = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == originalAID }
        )
        let redoPreservedOutcome = FocusStageSetActions.requestDelete(
            step: stepAForRedoCheck,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(redoPreservedOutcome == .persistFailed)
        #expect(existingUndoManager.canRedo)
        #expect(!setA.isDeleted)
        #expect(context.deletedModelsArray.isEmpty)
        existingUndoManager.redo()
        context.processPendingChanges()
        #expect(!marker.didUndoPriorAction)
        #expect(setB.weight == 95.0)
        #expect(setB.reps == 10)

        // 3. Pre-existing UndoManager with an already-open parent group (groupingLevel == 1) must stay at groupingLevel == 1!
        let openGroupUndoManager = UndoManager()
        context.undoManager = openGroupUndoManager
        setB.weight = 102.5
        context.processPendingChanges()
        #expect(openGroupUndoManager.groupingLevel == 1)

        let stepAForOpenGroupCheck = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == originalAID }
        )
        let openGroupOutcome = FocusStageSetActions.requestDelete(
            step: stepAForOpenGroupCheck,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(openGroupOutcome == .persistFailed)
        #expect(context.undoManager === openGroupUndoManager)
        #expect(openGroupUndoManager.groupingLevel == 1)
        #expect(!setA.isDeleted)
        #expect(setA.persistentModelID == originalAID)
        #expect(context.deletedModelsArray.isEmpty)
        #expect(setB.weight == 102.5)

        // Drain the runloop so NSUndoManager's automatic event-grouping observer closes its group naturally.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        #expect(openGroupUndoManager.groupingLevel == 0)
        openGroupUndoManager.undo()
        context.processPendingChanges()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        #expect(setB.weight == 95.0)
        #expect(!setA.isDeleted)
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
        let liveInitialTemplate = WorkoutTemplate(name: "Full Body")
        #expect(state.retryCount == 0)
        #expect(state.reloadedResult == nil)
        #expect(state.effectiveMode(environmentMode: .live) == .live)
        #expect(state.effectiveMode(environmentMode: .error) == .error)
        #expect(state.effectiveMode(environmentMode: .live, hasLiveQueryError: true) == .error)
        #expect(
            state.resolvedTemplates(
                liveTemplates: [liveInitialTemplate],
                environmentMode: .live,
                hasLiveQueryError: false
            ).map(\.name) == ["Full Body"]
        )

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
        #expect(state.effectiveMode(environmentMode: .live, hasLiveQueryError: true) == .error)

        // 1b. If live @Query subsequently recovers to healthy (no snapshot/query error), live workouts & templates
        //     are authoritative and render immediately instead of staying stuck on a stale failed Retry!
        let healthyLiveWorkout = Workout(
            type: .strength,
            startDate: Date(timeIntervalSince1970: 1_700_099_000),
            endDate: Date(timeIntervalSince1970: 1_700_100_800)
        )
        #expect(state.effectiveMode(environmentMode: .live, hasLiveQueryError: false) == .live)
        #expect(
            state.resolvedWorkouts(
                liveWorkouts: [healthyLiveWorkout],
                environmentMode: .live,
                hasLiveQueryError: false
            ).map(\.startDate) == [healthyLiveWorkout.startDate]
        )
        #expect(
            state.resolvedTemplates(
                liveTemplates: [liveInitialTemplate],
                environmentMode: .live,
                hasLiveQueryError: false
            ).map(\.name) == ["Full Body"]
        )
        var clearedAfterFailedRetry = state
        clearedAfterFailedRetry.syncEnvironmentMode(.live, hasLiveQueryError: false)
        #expect(!clearedAfterFailedRetry.reloadFailed)
        #expect(!clearedAfterFailedRetry.hasRecoveredFromError)
        #expect(clearedAfterFailedRetry.reloadedResult == nil)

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
        #expect(state.effectiveMode(environmentMode: .live, hasLiveQueryError: true) == .live)

        let reloaded = try #require(state.reloadedResult)
        #expect(reloaded.recentWorkouts.count == StartWorkoutReloadResult.recentWorkoutFetchLimit)
        #expect(reloaded.recentWorkouts.allSatisfy { $0.endDate != nil })
        #expect(reloaded.recentWorkouts.first?.startDate == baseDate.addingTimeInterval(5 * 3_600))
        #expect(reloaded.templates.map(\.name) == ["Leg Day", "Push Day"])
        #expect(
            state.resolvedTemplates(
                liveTemplates: [],
                environmentMode: .live,
                hasLiveQueryError: true
            ).map(\.name) == ["Leg Day", "Push Day"]
        )

        // 3. Once live @Query is healthy (no error), live @Query updates immediately take precedence over reloadedResult!
        let syncedLiveTemplate = WorkoutTemplate(name: "Upper Body")
        #expect(
            state.resolvedTemplates(
                liveTemplates: [syncedLiveTemplate],
                environmentMode: .live,
                hasLiveQueryError: false
            ).map(\.name) == ["Upper Body"]
        )

        state.syncEnvironmentMode(.populated, hasLiveQueryError: false)
        #expect(state.reloadedResult == nil)
        #expect(state.effectiveMode(environmentMode: .populated) == .populated)
        #expect(state.effectiveMode(environmentMode: .error) == .error)
        #expect(state.effectiveMode(environmentMode: .live, hasLiveQueryError: true) == .error)
    }

    @Test("Scoped save-failure compensation preserves unrelated unsaved edits across insert, delete, and undo")
    func saveFailureCompensationPreservesUnrelatedUnsavedEditsAcrossInsertDeleteAndUndo() throws {
        struct SimulatedSaveFailure: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let unrelatedSet = ExerciseSet(order: 0, weight: 60, reps: 8, setType: .working)
        let unrelatedExercise = WorkoutExercise(order: 0, sets: [unrelatedSet])
        let targetFirst = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let targetSecond = ExerciseSet(order: 1, weight: 85, reps: 6, setType: .working)
        let targetExercise = WorkoutExercise(order: 1, sets: [targetFirst, targetSecond])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [unrelatedExercise, targetExercise])
        unrelatedExercise.workout = workout
        targetExercise.workout = workout
        unrelatedSet.workoutExercise = unrelatedExercise
        targetFirst.workoutExercise = targetExercise
        targetSecond.workoutExercise = targetExercise
        [unrelatedSet, targetFirst, targetSecond].forEach { context.insert($0) }
        [unrelatedExercise, targetExercise].forEach { context.insert($0) }
        context.insert(workout)
        try context.save()

        // 1. Sub-set + main-set insert save failure preserves unrelated unsaved edits.
        unrelatedSet.weight = 92.5
        unrelatedSet.reps = 11
        targetFirst.weight = 82.5

        let firstTargetStep = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == targetFirst.persistentModelID }
        )
        let failedSubSet = FocusStageSetActions.addSubSet(
            for: firstTargetStep,
            type: .dropSet,
            using: context,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(failedSubSet == nil)
        #expect(unrelatedSet.weight == 92.5)
        #expect(unrelatedSet.reps == 11)
        #expect(targetFirst.weight == 82.5)
        #expect(WorkoutDualModeEngine.orderedSets(in: targetExercise).count == 2)
        #expect(WorkoutDualModeEngine.orderedSets(in: targetExercise).map(\.order) == [0, 1])

        let failedMainSet = FocusStageSetActions.addMainSet(
            in: targetExercise,
            using: context,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(failedMainSet == nil)
        #expect(unrelatedSet.weight == 92.5)
        #expect(unrelatedSet.reps == 11)
        #expect(targetFirst.weight == 82.5)
        #expect(WorkoutDualModeEngine.orderedSets(in: targetExercise).count == 2)

        // 2. Delete save failure preserves unrelated unsaved edits and keeps all sets live.
        unrelatedSet.weight = 95.0
        unrelatedSet.reps = 12
        let undoController = SetDeletionUndoController(window: 60)
        var focusedSetID: PersistentIdentifier? = targetSecond.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = targetExercise.persistentModelID
        let secondTargetStep = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).first { $0.set.persistentModelID == targetSecond.persistentModelID }
        )
        let deleteFailureOutcome = FocusStageSetActions.requestDelete(
            step: secondTargetStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(deleteFailureOutcome == .persistFailed)
        #expect(undoController.pending == nil)
        #expect(unrelatedSet.weight == 95.0)
        #expect(unrelatedSet.reps == 12)
        #expect(targetFirst.weight == 82.5)
        let setsAfterFailedDelete = WorkoutDualModeEngine.orderedSets(in: targetExercise)
        #expect(setsAfterFailedDelete.count == 2)
        #expect(setsAfterFailedDelete.map(\.order) == [0, 1])
        #expect(setsAfterFailedDelete.map(\.weight) == [82.5, 85.0])

        // Flush so we have a clean delete snapshot for testing undo save failure.
        try context.save()
        let verifyAfterDeleteCompensationSave = ModelContext(container)
        let persistedBeforeRealDelete = try verifyAfterDeleteCompensationSave.fetch(FetchDescriptor<ExerciseSet>())
        #expect(persistedBeforeRealDelete.count == 3)
        #expect(persistedBeforeRealDelete.contains { $0.weight == 95.0 && $0.reps == 12 })

        // Perform a real delete so undoController holds a pending deletion.
        let liveSecondStep = try #require(
            WorkoutDualModeEngine.focusSteps(in: workout).last
        )
        let realDeleteOutcome = FocusStageSetActions.requestDelete(
            step: liveSecondStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID
        )
        #expect(realDeleteOutcome == .deleted)
        #expect(undoController.pending != nil)

        // 3. Stage an unrelated dirty edit, fail undo save, and verify dirty edit + pending undo survive!
        unrelatedSet.weight = 102.5
        unrelatedSet.reps = 14
        let undoOutcome = undoController.undo(
            using: context,
            save: { _ in throw SimulatedSaveFailure() }
        )
        #expect(undoOutcome == .saveFailed)
        #expect(undoController.pending != nil)
        #expect(unrelatedSet.weight == 102.5)
        #expect(unrelatedSet.reps == 14)
        #expect(WorkoutDualModeEngine.orderedSets(in: targetExercise).count == 1)

        // Retrying undo when save succeeds commits BOTH the restored set and the unrelated edit.
        #expect(undoController.undo(using: context) == .restored)
        #expect(undoController.pending == nil)
        let finalVerifyContext = ModelContext(container)
        let finalPersistedSets = try finalVerifyContext.fetch(FetchDescriptor<ExerciseSet>())
        #expect(finalPersistedSets.count == 3)
        #expect(finalPersistedSets.contains { $0.weight == 102.5 && $0.reps == 14 })
        #expect(finalPersistedSets.contains { $0.weight == 85.0 && $0.reps == 6 })
    }

    @Test("Undo save failure surfaces persistence error callback, suppresses Watch sync, and stays retryable")
    func undoSaveFailureSurfacesErrorAndKeepsPendingUndoRetryable() throws {
        struct SimulatedUndoSaveError: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let first = ExerciseSet(order: 0, weight: 70, reps: 8, setType: .working)
        let deleted = ExerciseSet(order: 1, weight: 75, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, sets: [first, deleted])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        first.workoutExercise = exercise
        deleted.workoutExercise = exercise
        context.insert(first)
        context.insert(deleted)
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        let snapshots = SetDeletionUndo.snapshots(for: [deleted], in: exercise)
        #expect(WorkoutSetManager.deleteSet(deleted, from: exercise, using: context))
        try context.save()

        let undoController = SetDeletionUndoController(window: 60)
        undoController.record(
            snapshots: snapshots,
            workoutExercise: exercise,
            message: "Deleted set 2",
            announcement: "Deleted set 2"
        )

        var restoredCallbackCount = 0
        var saveFailedAlertCount = 0
        var clearedCallbackCount = 0

        let failedOutcome = ActiveWorkoutView.handleUndoDeletion(
            undoController: undoController,
            using: context,
            save: { _ in throw SimulatedUndoSaveError() },
            onRestored: { restoredCallbackCount += 1 },
            onSaveFailed: { saveFailedAlertCount += 1 },
            onClearedWithoutRestore: { clearedCallbackCount += 1 }
        )
        #expect(failedOutcome == .saveFailed)
        #expect(saveFailedAlertCount == 1)
        #expect(restoredCallbackCount == 0)
        #expect(clearedCallbackCount == 0)
        #expect(undoController.pending != nil)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).count == 1)

        let retriedOutcome = ActiveWorkoutView.handleUndoDeletion(
            undoController: undoController,
            using: context,
            onRestored: { restoredCallbackCount += 1 },
            onSaveFailed: { saveFailedAlertCount += 1 },
            onClearedWithoutRestore: { clearedCallbackCount += 1 }
        )
        #expect(retriedOutcome == .restored)
        #expect(restoredCallbackCount == 1)
        #expect(saveFailedAlertCount == 1)
        #expect(undoController.pending == nil)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).count == 2)
    }

    #if !os(macOS)
    @Test("Focus main-set add saves before Watch sync and suppresses Watch send on save failure")
    func focusMainSetAddCommitsBeforeWatchSyncAndSuppressesSendOnFailure() async throws {
        struct SimulatedMainSetSaveError: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let bench = Exercise(nameEn: "Bench Press", nameZh: "卧推", muscleGroup: .chest, equipment: .barbell)
        let existingSet = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let exercise = WorkoutExercise(order: 0, exercise: bench, sets: [existingSet])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exercise])
        exercise.workout = workout
        existingSet.workoutExercise = exercise
        context.insert(bench)
        context.insert(existingSet)
        context.insert(exercise)
        context.insert(workout)
        try context.save()

        let watchSpy = RecordingWatchSessionManager()
        let coordinator = ActiveWorkoutCoordinator()
        coordinator.ensureWorkoutResolved(source: .resume(workout), using: context)
        coordinator.attachWatchSessionManagerForTesting(watchSpy)

        // Stage an unrelated unsaved edit to confirm failed addMainSet does not roll it back.
        existingSet.weight = 82.5
        var persistenceErrorCount = 0
        let selectedBinding = Binding<PersistentIdentifier?>(
            get: { coordinator.selectedExerciseID },
            set: { coordinator.selectedExerciseID = $0 }
        )

        let failedSet = ActiveWorkoutView.performFocusAddMainSet(
            in: workout,
            fallbackExercise: exercise,
            focusedSetID: coordinator.focusedSetID,
            selectedExerciseID: selectedBinding,
            using: context,
            save: { _ in throw SimulatedMainSetSaveError() },
            onStateChanged: { coordinator.pushWatchWorkoutStateIfNeeded() },
            onPersistenceError: { persistenceErrorCount += 1 }
        )
        try await Task.sleep(for: .milliseconds(30))
        #expect(failedSet == nil)
        #expect(persistenceErrorCount == 1)
        #expect(existingSet.weight == 82.5)
        #expect(WorkoutDualModeEngine.orderedSets(in: exercise).count == 1)
        #expect(await watchSpy.recordedSnapshots().isEmpty)

        let committedSet = ActiveWorkoutView.performFocusAddMainSet(
            in: workout,
            fallbackExercise: exercise,
            focusedSetID: coordinator.focusedSetID,
            selectedExerciseID: selectedBinding,
            using: context,
            onStateChanged: { coordinator.pushWatchWorkoutStateIfNeeded() },
            onPersistenceError: { persistenceErrorCount += 1 }
        )
        #expect(committedSet != nil)
        #expect(persistenceErrorCount == 1)
        for _ in 0..<20 where await watchSpy.recordedSnapshots().isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshots = await watchSpy.recordedSnapshots()
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.sets.count == 2)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ExerciseSet>()).count == 2)
    }

    @Test("Focus delete updates selectedExerciseID binding before firing single Watch state send")
    func focusDeleteUpdatesSelectedExerciseBindingBeforeSingleWatchSend() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        let bench = Exercise(nameEn: "Bench Press", nameZh: "Bench Press", muscleGroup: .chest, equipment: .barbell)
        let row = Exercise(nameEn: "Barbell Row", nameZh: "Barbell Row", muscleGroup: .back, equipment: .barbell)
        let completedASet = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working, isCompleted: true)
        let exerciseA = WorkoutExercise(order: 0, exercise: bench, sets: [completedASet])
        let firstBSet = ExerciseSet(order: 0, weight: 70, reps: 10, setType: .working, isCompleted: false)
        let secondBSet = ExerciseSet(order: 1, weight: 70, reps: 10, setType: .working, isCompleted: false)
        let exerciseB = WorkoutExercise(order: 1, exercise: row, sets: [firstBSet, secondBSet])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [exerciseA, exerciseB])
        exerciseA.workout = workout
        exerciseB.workout = workout
        completedASet.workoutExercise = exerciseA
        firstBSet.workoutExercise = exerciseB
        secondBSet.workoutExercise = exerciseB
        [bench, row].forEach { context.insert($0) }
        [completedASet, firstBSet, secondBSet].forEach { context.insert($0) }
        [exerciseA, exerciseB].forEach { context.insert($0) }
        context.insert(workout)
        try context.save()

        let watchSpy = RecordingWatchSessionManager()
        let undoController = SetDeletionUndoController(window: 60)
        let coordinator = ActiveWorkoutCoordinator(undoController: undoController)
        coordinator.ensureWorkoutResolved(source: .resume(workout), using: context)
        coordinator.attachWatchSessionManagerForTesting(watchSpy)
        // Simulate coordinator still holding Exercise A while Focus fell back to Exercise B.
        coordinator.selectedExerciseID = exerciseA.persistentModelID
        coordinator.focusedSetID = nil

        let focusCursor = try #require(
            WorkoutDualModeEngine.syncCursor(
                selectedExerciseID: coordinator.selectedExerciseID,
                selectedSetID: coordinator.focusedSetID,
                in: workout
            )
        )
        #expect(focusCursor.exercise.persistentModelID == exerciseB.persistentModelID)

        var observedExerciseIDDuringCallback: PersistentIdentifier?
        let outcome = FocusStageSetActions.requestDelete(
            step: focusCursor,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: Binding(
                get: { coordinator.focusedSetID },
                set: { coordinator.focusedSetID = $0 }
            ),
            selectedExerciseID: Binding(
                get: { coordinator.selectedExerciseID },
                set: { coordinator.selectedExerciseID = $0 }
            ),
            onSetDeleted: {
                observedExerciseIDDuringCallback = coordinator.selectedExerciseID
                coordinator.pushWatchWorkoutStateIfNeeded()
            }
        )
        #expect(outcome == .deleted)
        #expect(observedExerciseIDDuringCallback == exerciseB.persistentModelID)
        #expect(coordinator.selectedExerciseID == exerciseB.persistentModelID)

        for _ in 0..<20 where await watchSpy.recordedSnapshots().isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshots = await watchSpy.recordedSnapshots()
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.currentExerciseName == "Barbell Row")
        #expect(snapshots.first?.sets.count == 1)
        undoController.clear()
    }
    #endif

    #if canImport(UIKit) && !os(macOS)
    @Test("Live StartWorkoutView keeps @Query reactive while open and surfaces live query errors cleanly")
    func startWorkoutLiveQueryStaysReactiveWhenHealthyAndSurfacesQueryError() async throws {
        struct SimulatedLiveLoadFailure: Error {}

        let container = try ModelContainerConfiguration.makeTestContainer()
        container.mainContext.insert(WorkoutTemplate(name: "Push Day"))
        try container.mainContext.save()

        var manualReloadCallCount = 0
        let liveView = StartWorkoutView(
            onReload: { _ in
                manualReloadCallCount += 1
                throw SimulatedLiveLoadFailure()
            },
            onStart: { _ in }
        )
        .modelContainer(container)
        .designThemePreview()

        let viewport = CGSize(width: 390, height: 844)
        var beforeInsertData: Data?
        let afterInsertImage = try await TK1SnapshotRenderer.render(
            liveView,
            size: viewport,
            appearance: .light
        ) { hostView in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3.0
            let initialImage = UIGraphicsImageRenderer(size: viewport, format: format).image { _ in
                _ = hostView.drawHierarchy(in: CGRect(origin: .zero, size: viewport), afterScreenUpdates: true)
            }
            beforeInsertData = initialImage.pngData()

            // Insert new template and finished workout while the sheet remains mounted; live @Query must update UI!
            container.mainContext.insert(WorkoutTemplate(name: "Pull Day"))
            let finished = Workout(
                type: .strength,
                startDate: Date(timeIntervalSince1970: 1_700_010_000),
                endDate: Date(timeIntervalSince1970: 1_700_011_800)
            )
            container.mainContext.insert(finished)
            try container.mainContext.save()

            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(50))
                TK1SnapshotRenderer.pumpRunLoop()
                hostView.layoutIfNeeded()
            }
        }
        #expect(manualReloadCallCount == 0)
        let initialPNG = try #require(beforeInsertData)
        let updatedPNG = try #require(afterInsertImage.pngData())
        #expect(updatedPNG != initialPNG)

        let errorImage = try await TK1SnapshotRenderer.render(
            StartWorkoutView(
                injectedQueryError: SimulatedLiveLoadFailure(),
                onStart: { _ in }
            )
            .modelContainer(container)
            .designThemePreview(),
            size: viewport,
            appearance: .light
        )

        let expectedErrorImage = try await TK1SnapshotRenderer.render(
            StartWorkoutView(onStart: { _ in })
                .modelContainer(container)
                .environment(\.workoutListSnapshotMode, .error)
                .designThemePreview(),
            size: viewport,
            appearance: .light
        )
        #expect(errorImage.pngData() == expectedErrorImage.pngData())
    }
    #endif
}

#if !os(macOS)
private actor RecordingWatchSessionManager: WorkoutSessionManaging {
    private var snapshots: [WorkoutStateSnapshot] = []

    func startSession() async throws {}
    func endSession(save: Bool) async -> String? { nil }

    func updateWorkoutState(_ snapshot: WorkoutStateSnapshot) async {
        snapshots.append(snapshot)
    }

    func recordedSnapshots() -> [WorkoutStateSnapshot] {
        snapshots
    }
}
#endif
