import DesignKit
import Foundation
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

@testable import VitalStride

@Suite("ActiveWorkoutCoordinator & MiniWorkoutBar")
@MainActor
struct ActiveWorkoutCoordinatorTests {

    private func makeTestContext() throws -> (ModelContainer, ModelContext) {
        let container = try ModelContainerConfiguration.makeTestContainer()
        return (container, ModelContext(container))
    }

    private func seedExercise(
        nameEn: String = "Barbell Bench Press",
        nameZh: String = "杠铃卧推",
        in context: ModelContext
    ) -> Exercise {
        let exercise = Exercise(
            nameEn: nameEn,
            nameZh: nameZh,
            muscleGroup: .chest,
            equipment: .barbell
        )
        context.insert(exercise)
        return exercise
    }

    @Test("Minimizing preserves workout, active rest timer, and original selectedTab")
    func minimizePreservesWorkoutRestTimerAndSelectedTab() throws {
        let (_, context) = try makeTestContext()
        let navigation = AppNavigation(selectedTab: .overview)
        let coordinator = ActiveWorkoutCoordinator()
        let fixedStart = Date(timeIntervalSince1970: 1_750_000_000)

        coordinator.start(source: .blank, using: context, now: fixedStart)
        let activeWorkout = try #require(coordinator.workout)
        #expect(coordinator.hasActiveWorkout == true)
        #expect(coordinator.isPresentedFullScreen == true)
        #expect(coordinator.hasMinimizedWorkout == false)

        // Start a 75s rest timer before minimizing
        coordinator.restTimer.startRest(duration: 75)
        let restEndDateBeforeMinimize = try #require(coordinator.restTimer.restEndDate)
        #expect(coordinator.restTimer.phase == .resting)

        // Minimize back to the original tab
        coordinator.minimize()

        #expect(coordinator.isPresentedFullScreen == false)
        #expect(coordinator.hasMinimizedWorkout == true)
        #expect(coordinator.workout?.persistentModelID == activeWorkout.persistentModelID)
        #expect(coordinator.startTime == fixedStart)
        #expect(coordinator.restTimer.phase == .resting)
        #expect(coordinator.restTimer.restEndDate == restEndDateBeforeMinimize)
        #expect(navigation.selectedTab == .overview)

        // User can freely browse History tab while minimized without losing workout state
        navigation.selectedTab = .workout
        #expect(coordinator.hasMinimizedWorkout == true)
        #expect(coordinator.workout?.persistentModelID == activeWorkout.persistentModelID)
        #expect(coordinator.restTimer.phase == .resting)
    }

    @Test("Expanding restores full-screen presentation with identical workout and rest timer state")
    func expandRestoresIdenticalSessionState() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        let fixedStart = Date(timeIntervalSince1970: 1_750_001_000)

        coordinator.start(source: .blank, using: context, now: fixedStart)
        let originalWorkoutID = try #require(coordinator.workout?.persistentModelID)
        coordinator.restTimer.startRest(duration: 90)
        let originalRestEnd = try #require(coordinator.restTimer.restEndDate)

        coordinator.minimize()
        #expect(coordinator.hasMinimizedWorkout == true)

        coordinator.expand()
        #expect(coordinator.isPresentedFullScreen == true)
        #expect(coordinator.hasMinimizedWorkout == false)
        #expect(coordinator.workout?.persistentModelID == originalWorkoutID)
        #expect(coordinator.startTime == fixedStart)
        #expect(coordinator.restTimer.phase == .resting)
        #expect(coordinator.restTimer.restEndDate == originalRestEnd)
    }

    @Test("Duplicate start attempt while minimized triggers guard and never silently creates a second workout")
    func duplicateStartGuardPreventsOrphanWorkout() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()

        // Idle trigger opens StartWorkoutView sheet
        coordinator.requestStartWorkoutTrigger()
        #expect(coordinator.showingStartOptions == true)
        #expect(coordinator.showingDuplicateSessionAlert == false)
        coordinator.showingStartOptions = false

        // Start initial workout and minimize
        coordinator.start(source: .blank, using: context)
        let firstWorkout = try #require(coordinator.workout)
        try context.save()
        let firstWorkoutID = firstWorkout.persistentModelID
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)

        coordinator.minimize()

        // Tapping "+" FAB while minimized triggers duplicate guard instead of StartWorkoutView
        coordinator.requestStartWorkoutTrigger()
        #expect(coordinator.showingDuplicateSessionAlert == true)
        #expect(coordinator.showingStartOptions == false)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)

        // Resuming current workout expands original session without adding a second row
        coordinator.confirmResumeExistingWorkout()
        #expect(coordinator.showingDuplicateSessionAlert == false)
        #expect(coordinator.isPresentedFullScreen == true)
        #expect(coordinator.workout === firstWorkout)
        #expect(coordinator.workout?.persistentModelID == firstWorkoutID)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)

        // Direct start(source: .blank) while active also triggers guard & queues source
        coordinator.minimize()
        coordinator.start(source: .blank, using: context)
        #expect(coordinator.showingDuplicateSessionAlert == true)
        #expect(coordinator.pendingStartConfirmationSource != nil)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)

        // Choosing "Discard & Start New" removes old workout and starts the new one
        coordinator.discardCurrentAndStartNew(using: context)
        try context.save()
        #expect(coordinator.showingDuplicateSessionAlert == false)
        #expect(coordinator.isPresentedFullScreen == true)
        #expect(coordinator.workout != nil)
        #expect(coordinator.workout?.persistentModelID != firstWorkoutID)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)
    }

    @Test("Resuming the same already-active workout expands without showing duplicate guard")
    func resumingSameActiveWorkoutExpandsDirectly() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()

        coordinator.start(source: .blank, using: context)
        let activeWorkout = try #require(coordinator.workout)
        coordinator.minimize()

        coordinator.resume(activeWorkout, using: context)

        #expect(coordinator.showingDuplicateSessionAlert == false)
        #expect(coordinator.isPresentedFullScreen == true)
        #expect(coordinator.workout?.persistentModelID == activeWorkout.persistentModelID)
    }

    @Test("Finishing or discarding clears coordinator state and hides MiniWorkoutBar")
    func finishAndDiscardClearCoordinatorState() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()

        // Discard path
        coordinator.start(source: .blank, using: context)
        coordinator.restTimer.startRest(duration: 60)
        coordinator.minimize()
        #expect(coordinator.hasMinimizedWorkout == true)

        coordinator.discardActiveWorkout(using: context)
        #expect(coordinator.workout == nil)
        #expect(coordinator.hasActiveWorkout == false)
        #expect(coordinator.hasMinimizedWorkout == false)
        #expect(coordinator.isPresentedFullScreen == false)
        #expect(coordinator.restTimer.phase == .idle)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 0)

        // Finish / clear path
        coordinator.start(source: .blank, using: context)
        coordinator.restTimer.startRest(duration: 45)
        coordinator.workout?.finish()
        try context.save()
        coordinator.clearCompletedOrDiscardedSession()

        #expect(coordinator.workout == nil)
        #expect(coordinator.hasMinimizedWorkout == false)
        #expect(coordinator.isPresentedFullScreen == false)
        #expect(coordinator.restTimer.phase == .idle)
        #expect(try context.fetchCount(FetchDescriptor<Workout>()) == 1)
    }

    @Test("MiniWorkoutBar title and duration formatters handle exercise selection and clock boundaries")
    func miniWorkoutBarFormattingAndTitle() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        coordinator.start(source: .blank, using: context)
        let workout = try #require(coordinator.workout)

        // Empty workout uses localized default title
        #expect(!coordinator.miniBarDisplayTitle.isEmpty)

        // Adding an exercise surfaces its localized name on MiniWorkoutBar
        let exercise = seedExercise(in: context)
        let workoutExercise = WorkoutExercise(order: 0, exercise: exercise)
        workoutExercise.workout = workout
        context.insert(workoutExercise)
        coordinator.selectedExerciseID = workoutExercise.persistentModelID
        #expect(coordinator.miniBarDisplayTitle == exercise.localizedName)

        // Duration formatting
        #expect(MiniWorkoutBar.formatElapsed(seconds: -5) == "00:00")
        #expect(MiniWorkoutBar.formatElapsed(seconds: 75) == "01:15")
        #expect(MiniWorkoutBar.formatElapsed(seconds: 3665) == "1:01:05")
        #expect(MiniWorkoutBar.formatRestCountdown(remainingSeconds: -2) == "00:00")
        #expect(MiniWorkoutBar.formatRestCountdown(remainingSeconds: 48) == "00:48")
        #expect(MiniWorkoutBar.formatRestCountdown(remainingSeconds: 125) == "02:05")
    }

    @Test("Rest timer completion while minimized buffers completion state and advances focus cursor")
    func minimizedRestTimerExpiryCapturesCompletion() throws {
        let (_, context) = try makeTestContext()
        let coordinator = ActiveWorkoutCoordinator()
        coordinator.start(source: .blank, using: context)
        let workout = try #require(coordinator.workout)

        let exercise = seedExercise(in: context)
        let we = WorkoutExercise(order: 0, exercise: exercise)
        we.workout = workout
        let set1 = ExerciseSet(order: 0, weight: 60, reps: 10, setType: .working, isCompleted: true)
        let set2 = ExerciseSet(order: 1, weight: 65, reps: 8, setType: .working, isCompleted: false)
        set1.workoutExercise = we
        set2.workoutExercise = we
        context.insert(we)
        context.insert(set1)
        context.insert(set2)
        try context.save()

        coordinator.selectedExerciseID = we.persistentModelID
        coordinator.focusedSetID = set1.persistentModelID
        coordinator.restTimer.startRest(duration: 60)
        coordinator.minimize()

        // Simulate rest timer reaching .completed while ActiveWorkoutView is dismissed
        coordinator.handleRestPhaseChange(.completed, isFocusMode: true)
        #expect(coordinator.hasMinimizedWorkout == true)
        #expect(coordinator.restCompletedPresenter.isBuffered == true)
        #expect(coordinator.focusedSetID == set2.persistentModelID)

        // Starting a fresh rest timer dismisses buffered completion state
        coordinator.handleRestPhaseChange(.resting, isFocusMode: true)
        #expect(coordinator.restCompletedPresenter.isBuffered == false)
    }

    @Test("Single root presentation pipeline and privacy logging compliance")
    func singleRootPresentationAndPrivacyCompliance() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let workoutListSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/WorkoutHistory/WorkoutListView.swift"),
            encoding: .utf8
        )
        #expect(!workoutListSource.contains(".fullScreenCover(isPresented: $showingActiveWorkout"))

        let coordinatorSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/ActiveWorkout/ActiveWorkoutCoordinator.swift"),
            encoding: .utf8
        )
        for site in HeartRatePrivacyLoggingTests.logCallSites(in: coordinatorSource) {
            let leaks = HeartRatePrivacyLoggingTests.forbiddenTokens(inArgument: site.argument)
            #expect(leaks.isEmpty, "Coordinator log site leaked HR token(s): \(leaks)")
        }
    }

    #if canImport(UIKit)
    @Test("Render light/dark MiniWorkoutBar, expanded Minimize header, and duplicate-session guard snapshots")
    func renderMiniWorkoutBarSnapshots() async throws {
        let outputDir: URL = {
            if let custom = ProcessInfo.processInfo.environment["VS_MINIBAR_SNAPSHOT_DIR"], !custom.isEmpty {
                return URL(fileURLWithPath: custom, isDirectory: true)
            }
            return FileManager.default.temporaryDirectory.appendingPathComponent(
                "vs-minibar-snapshots-\(UUID().uuidString)",
                isDirectory: true
            )
        }()
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let size = CGSize(width: 402, height: 874)

        func makeSeededCoordinator(
            in container: ModelContainer,
            minimized: Bool,
            withRestTimer: Bool,
            withDuplicateAlert: Bool
        ) throws -> ActiveWorkoutCoordinator {
            let context = container.mainContext
            let bench = Exercise(
                nameEn: "Barbell Bench Press",
                nameZh: "杠铃卧推",
                muscleGroup: .chest,
                equipment: .barbell
            )
            let row = Exercise(
                nameEn: "Seated Cable Row",
                nameZh: "坐姿绳索划船",
                muscleGroup: .back,
                equipment: .cable
            )
            let shoulder = Exercise(
                nameEn: "Dumbbell Shoulder Press",
                nameZh: "哑铃推举",
                muscleGroup: .shoulders,
                equipment: .dumbbell
            )
            context.insert(bench)
            context.insert(row)
            context.insert(shoulder)

            let workout = Workout(
                type: .strength,
                startDate: Date().addingTimeInterval(-18 * 60 - 24)
            )
            context.insert(workout)

            let we1 = WorkoutExercise(order: 0, exercise: bench)
            we1.workout = workout
            context.insert(we1)
            for (idx, spec) in [(40.0, 12, SetType.warmup, true), (60.0, 10, .working, true), (65.0, 8, .working, false)].enumerated() {
                let set = ExerciseSet(order: idx, weight: spec.0, reps: spec.1, setType: spec.2, isCompleted: spec.3)
                set.workoutExercise = we1
                context.insert(set)
            }

            let we2 = WorkoutExercise(order: 1, exercise: row)
            we2.workout = workout
            context.insert(we2)
            for (idx, spec) in [(50.0, 10, true), (55.0, 10, false), (55.0, 8, false)].enumerated() {
                let set = ExerciseSet(order: idx, weight: spec.0, reps: spec.1, setType: .working, isCompleted: spec.2)
                set.workoutExercise = we2
                context.insert(set)
            }

            let we3 = WorkoutExercise(order: 2, exercise: shoulder)
            we3.workout = workout
            context.insert(we3)
            for (idx, weight) in [18.0, 20.0].enumerated() {
                let set = ExerciseSet(order: idx, weight: weight, reps: 10, setType: .working, isCompleted: false)
                set.workoutExercise = we3
                context.insert(set)
            }
            try context.save()

            let coordinator = ActiveWorkoutCoordinator()
            coordinator.start(source: .resume(workout), using: context)
            coordinator.selectedExerciseID = we1.persistentModelID
            if withRestTimer {
                coordinator.restTimer.startRest(duration: 75)
            }
            if minimized {
                coordinator.minimize()
            }
            if withDuplicateAlert {
                coordinator.requestStartWorkoutTrigger()
            }
            return coordinator
        }

        // 1. Minimized on History tab (Light)
        do {
            let container = ContentViewPreviewFixtures.makeSeededAppContainer()
            let coordinator = try makeSeededCoordinator(
                in: container,
                minimized: true,
                withRestTimer: false,
                withDuplicateAlert: false
            )
            let view = ContentView(initialTab: .workout, workoutCoordinator: coordinator)
                .environment(\.workoutListSnapshotMode, .populated)
                .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
                .modelContainer(container)
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .preferredColorScheme(.light)
            let image = try await renderWindow(view, size: size, appearance: .light)
            let data = try #require(image.pngData())
            #expect(data.count > 20_000)
            try data.write(to: outputDir.appendingPathComponent("minimized-on-history-light.png"))
        }

        // 2. Minimized with active rest countdown (Dark)
        do {
            let container = ContentViewPreviewFixtures.makeSeededAppContainer()
            let coordinator = try makeSeededCoordinator(
                in: container,
                minimized: true,
                withRestTimer: true,
                withDuplicateAlert: false
            )
            let view = ContentView(initialTab: .workout, workoutCoordinator: coordinator)
                .environment(\.workoutListSnapshotMode, .populated)
                .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
                .modelContainer(container)
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .preferredColorScheme(.dark)
            let image = try await renderWindow(view, size: size, appearance: .dark)
            let data = try #require(image.pngData())
            #expect(data.count > 20_000)
            try data.write(to: outputDir.appendingPathComponent("minimized-rest-timer-dark.png"))
        }

        // 3. Duplicate-session guard alert (Light)
        do {
            let container = ContentViewPreviewFixtures.makeSeededAppContainer()
            let coordinator = try makeSeededCoordinator(
                in: container,
                minimized: true,
                withRestTimer: true,
                withDuplicateAlert: true
            )
            let view = ContentView(initialTab: .workout, workoutCoordinator: coordinator)
                .environment(\.workoutListSnapshotMode, .populated)
                .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
                .modelContainer(container)
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .preferredColorScheme(.light)
            let image = try await renderWindow(view, size: size, appearance: .light)
            let data = try #require(image.pngData())
            #expect(data.count > 20_000)
            try data.write(to: outputDir.appendingPathComponent("duplicate-guard-light.png"))
        }

        // 4. Expanded ActiveWorkoutView showing top-left chevron.down Minimize button (Light & Dark)
        for (scheme, name) in [(ColorScheme.light, "expanded-active-workout-light.png"), (.dark, "expanded-active-workout-dark.png")] {
            let container = ContentViewPreviewFixtures.makeSeededAppContainer()
            let coordinator = try makeSeededCoordinator(
                in: container,
                minimized: false,
                withRestTimer: true,
                withDuplicateAlert: false
            )
            let view = ActiveWorkoutView(coordinator: coordinator)
                .modelContainer(container)
                .environment(AppNavigation(selectedTab: .workout))
                .environment(coordinator)
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .preferredColorScheme(scheme)
            let image = try await renderWindow(view, size: size, appearance: scheme)
            let data = try #require(image.pngData())
            #expect(data.count > 20_000)
            try data.write(to: outputDir.appendingPathComponent(name))
        }
    }

    private func renderWindow<Content: View>(
        _ content: Content,
        size: CGSize,
        appearance: ColorScheme
    ) async throws -> UIImage {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try #require(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: content)
        let style: UIUserInterfaceStyle = appearance == .dark ? .dark : .light
        window.overrideUserInterfaceStyle = style
        controller.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.frame = CGRect(origin: .zero, size: size)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        controller.view.frame = window.bounds
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(60))
            Self.pumpRunLoop()
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            #expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
    }

    private static func pumpRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    #endif
}
