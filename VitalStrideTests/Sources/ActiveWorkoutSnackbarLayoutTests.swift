import DesignKit
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

@testable import VitalStride

@Suite("ActiveWorkout Dual Independent Overlay & Rest Snackbar Layout (TIA-1136)", .serialized)
@MainActor
struct ActiveWorkoutDualOverlayLayoutTests {
    @Test("ActiveWorkoutLayoutDemoVariant locks to production V02 glass cockpit default")
    func layoutDemoVariantsContract() {
        let variants = ActiveWorkoutLayoutDemoVariant.allCases
        #expect(variants == [.v02GlassCockpit])
        #expect(variants.map(\.shortCode) == ["V02"])
        #expect(ActiveWorkoutLayoutDemoVariant.v02GlassCockpit.usesBottomFeedbackDock)
        #expect(ActiveWorkoutLayoutDemoVariant.v02GlassCockpit.hidesSystemNavigationBarInTiledMode)
    }

    @Test("ActiveWorkoutFABContainer and AnimationPolicy preserve single animation owner")
    func fabContainerConstantHeightAcrossSlots() {
        for slot in [BottomSnackbarSlot.none, .rest, .undo] {
            let policy = ActiveWorkoutSnackbarLayout.policy(
                isKeyboardVisible: false,
                snackbarSlot: slot
            )
            #expect(policy.hasSingleAnimationOwner)
            #expect(policy.bottomSlot == slot)
        }
    }

    @Test("Independent dual-overlay padding places Layer 1 (+8pt) and Layer 2 (+64pt) above keyboard overlap")
    func dualOverlayOffsetsTrackKeyboardOverlapDeterministically() {
        #expect(ActiveWorkoutSnackbarLayout.floatingAddExerciseHeight == 48)
        #expect(ActiveWorkoutSnackbarLayout.floatingBottomGap == 8)
        #expect(ActiveWorkoutSnackbarLayout.floatingInterLayerSpacing == 8)

        for overlap in [0.0, 276.0, 292.0] as [CGFloat] {
            let addBarBottom = ActiveWorkoutSnackbarLayout.addExerciseBottomPadding(
                effectiveKeyboardBottomOverlap: overlap
            )
            #expect(addBarBottom == overlap + 8)
            for mode in [WorkoutDisplayMode.tiled, .focus] {
                let snackbarBottom = ActiveWorkoutSnackbarLayout.snackbarBottomPadding(
                    displayMode: mode,
                    effectiveKeyboardBottomOverlap: overlap
                )
                #expect(snackbarBottom == overlap + 8 + 48 + 8)
                #expect(snackbarBottom - addBarBottom == 56)
            }
        }

        // Negative noise clamps safely to 0
        #expect(ActiveWorkoutSnackbarLayout.addExerciseBottomPadding(effectiveKeyboardBottomOverlap: -12) == 8)
        #expect(ActiveWorkoutSnackbarLayout.snackbarBottomPadding(effectiveKeyboardBottomOverlap: -12) == 64)
    }

    @Test("Effective keyboard overlap honors simulatedKeyboardVisible preview toggle")
    func effectiveKeyboardBottomOverlapResolution() {
        #expect(
            ActiveWorkoutSnackbarLayout.resolveEffectiveKeyboardBottomOverlap(
                measuredKeyboardOverlap: 0,
                simulatedKeyboardVisible: false,
                simulatedKeyboardHeight: 276
            ) == 0
        )
        #expect(
            ActiveWorkoutSnackbarLayout.resolveEffectiveKeyboardBottomOverlap(
                measuredKeyboardOverlap: 0,
                simulatedKeyboardVisible: true,
                simulatedKeyboardHeight: 276
            ) == 276
        )
        #expect(
            ActiveWorkoutSnackbarLayout.resolveEffectiveKeyboardBottomOverlap(
                measuredKeyboardOverlap: 292,
                simulatedKeyboardVisible: true,
                simulatedKeyboardHeight: 276
            ) == 292
        )
    }

    @Test("formatRestCountdown formats m:ss cleanly without bare unitless integers")
    func formatRestCountdownContract() {
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(60) == "1:00")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(59) == "0:59")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(45) == "0:45")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(5) == "0:05")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(0) == "0:00")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(-3) == "0:00")
        #expect(ActiveWorkoutSnackbarLayout.formatRestCountdown(125) == "2:05")
    }

    @Test("Dock variants keep mode ownership out of More and expose one bottom toggle")
    func dockVariantContract() throws {
        #expect(WorkoutDockToggleVariant.allCases == [.v01SingleIconOrbToggle])
        #expect(WorkoutDockToggleVariant.allCases.map(\.shortCode) == ["V01"])
        #expect(FocusStageLayoutVariant.allCases == [.v01MinimalGiantChrono])
        #expect(EmptyWorkoutStageVariant.allCases == [.v01MinimalCenteredHint])
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("VitalStride/Sources/ActiveWorkout/ActiveWorkoutView.swift"),
            encoding: .utf8
        )
        #expect(!source.contains("Picker(String(localized: \"训练模式\""))
        #expect(source.contains("workout_bottom_mode_toggle"))
        #expect(source.contains("Color.primary.opacity(0.07)"))
    }

    #if canImport(UIKit) && !os(macOS)
    @Test("computeKeyboardBottomOverlap subtracts safe-area bottom inset and returns 0 when off-screen")
    func computeKeyboardBottomOverlapContract() {
        let screenBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let safeBottom: CGFloat = 34

        // Off-screen keyboard at bottom (y = 844) -> 0 overlap
        let hiddenFrame = CGRect(x: 0, y: 844, width: 390, height: 310)
        #expect(
            ActiveWorkoutSnackbarLayout.computeKeyboardBottomOverlap(
                keyboardEndFrameInScreen: hiddenFrame,
                screenBounds: screenBounds,
                safeAreaBottomInset: safeBottom
            ) == 0
        )

        // Custom numeric keyboard occupying bottom 310pt of screen (276pt above 34pt safe area)
        let visibleFrame = CGRect(x: 0, y: 534, width: 390, height: 310)
        #expect(
            ActiveWorkoutSnackbarLayout.computeKeyboardBottomOverlap(
                keyboardEndFrameInScreen: visibleFrame,
                screenBounds: screenBounds,
                safeAreaBottomInset: safeBottom
            ) == 276
        )
    }

    @Test("Rest status ring is 22pt and rest timer buttons maintain >=44pt hit targets")
    func restStatusAndButtonGeometryContract() async throws {
        #expect(ActiveWorkoutRestStatus.ringDiameter == 22)
        #expect(ActiveWorkoutSnackbarLayout.restPillVisualHeight == 34)

        var measuredRingFrame: CGRect = .zero
        var measuredReadoutFrame: CGRect = .zero
        let statusView = ActiveWorkoutRestStatus(
            remaining: 60,
            totalSeconds: 60,
            theme: Theme(),
            onRingFrame: { measuredRingFrame = $0 },
            onReadoutFrame: { measuredReadoutFrame = $0 }
        )
        _ = try await TK1SnapshotRenderer.render(
            statusView,
            size: CGSize(width: 220, height: 60),
            appearance: .light
        )
        #expect(abs(measuredRingFrame.width - 22) <= 0.5)
        #expect(abs(measuredRingFrame.height - 22) <= 0.5)
        #expect(measuredReadoutFrame.width > 24)
        #expect(measuredReadoutFrame.minX > measuredRingFrame.maxX)

        let buttonsHost = UIHostingController(
            rootView: ActiveWorkoutSnackbarLayout.restTimerButtons(
                skipTitle: "跳过",
                theme: Theme()
            )
        )
        let fitting = buttonsHost.sizeThatFits(in: CGSize(width: 320, height: 60))
        #expect(fitting.height >= 44)
        #expect(fitting.width >= 44 * 3 + 12)
    }

    @Test("Focus mode undo snackbar floats above bottom dock without overlapping leading controls")
    func focusModeUndoSnackbarFloatsAboveBottomDock() async throws {
        let priorDisplayMode = UserDefaults.standard.string(forKey: "activeWorkoutDisplayMode")
        defer {
            if let priorDisplayMode {
                UserDefaults.standard.set(priorDisplayMode, forKey: "activeWorkoutDisplayMode")
            } else {
                UserDefaults.standard.removeObject(forKey: "activeWorkoutDisplayMode")
            }
        }
        UserDefaults.standard.set(WorkoutDisplayMode.focus.rawValue, forKey: "activeWorkoutDisplayMode")

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext
        let firstSet = ExerciseSet(order: 0, weight: 80, reps: 8, setType: .working)
        let deletedSet = ExerciseSet(order: 1, weight: 80, reps: 8, setType: .working)
        let workoutExercise = WorkoutExercise(order: 0, sets: [firstSet, deletedSet])
        let workout = Workout(type: .strength, startDate: Date(), exercises: [workoutExercise])
        workoutExercise.workout = workout
        firstSet.workoutExercise = workoutExercise
        deletedSet.workoutExercise = workoutExercise
        context.insert(firstSet)
        context.insert(deletedSet)
        context.insert(workoutExercise)
        context.insert(workout)
        try context.save()

        let undoController = SetDeletionUndoController(window: 60)
        let coordinator = ActiveWorkoutCoordinator(undoController: undoController)
        coordinator.ensureWorkoutResolved(source: .resume(workout), using: context)
        var focusedSetID: PersistentIdentifier? = deletedSet.persistentModelID
        var selectedExerciseID: PersistentIdentifier? = workoutExercise.persistentModelID
        let steps = WorkoutDualModeEngine.focusSteps(in: workout)
        let targetStep = try #require(steps.first { $0.set.persistentModelID == deletedSet.persistentModelID })
        let outcome = FocusStageSetActions.requestDelete(
            step: targetStep,
            in: workout,
            undoController: undoController,
            using: context,
            focusedSetID: &focusedSetID,
            selectedExerciseID: &selectedExerciseID
        )
        #expect(outcome == .deleted)
        let recordedPending = try #require(undoController.pending)
        coordinator.selectedExerciseID = selectedExerciseID
        coordinator.focusedSetID = focusedSetID

        var safeAreaBottom: CGFloat = 0
        let makeFocusView = {
            ActiveWorkoutView(
                coordinator: coordinator,
                source: .resume(workout)
            )
            .modelContainer(container)
            .transaction { $0.disablesAnimations = true }
            .designThemePreview()
        }

        let withSnackbarImage = try await TK1SnapshotRenderer.render(
            makeFocusView(),
            size: CGSize(width: 390, height: 844),
            appearance: .dark
        ) { hostView in
            safeAreaBottom = hostView.safeAreaInsets.bottom
        }

        undoController.clear()
        #expect(recordedPending.message.isEmpty == false)

        let withoutSnackbarImage = try await TK1SnapshotRenderer.render(
            makeFocusView(),
            size: CGSize(width: 390, height: 844),
            appearance: .dark
        )

        let withCG = try #require(withSnackbarImage.cgImage)
        let withoutCG = try #require(withoutSnackbarImage.cgImage)
        #expect(withCG.width == withoutCG.width)
        #expect(withCG.height == withoutCG.height)

        let width = withCG.width
        let height = withCG.height
        let scale = CGFloat(height) / 844.0
        let bytesPerRow = width * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        var withBytes = [UInt8](repeating: 0, count: height * bytesPerRow)
        var withoutBytes = [UInt8](repeating: 0, count: height * bytesPerRow)

        withBytes.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.draw(withCG, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        withoutBytes.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.draw(withoutCG, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        let dockTopY = 844.0 - safeAreaBottom - (
            ActiveWorkoutSnackbarLayout.floatingBottomGap + ActiveWorkoutSnackbarLayout.floatingAddExerciseHeight
        )
        let dockBottomY = 844.0 - safeAreaBottom - ActiveWorkoutSnackbarLayout.floatingBottomGap
        let scanStartY = dockTopY - 64.0
        let scanStartRow = Int((scanStartY * scale).rounded(.down))
        let dockTopRow = Int((dockTopY * scale).rounded(.down))
        let dockBottomRow = Int((dockBottomY * scale).rounded(.up))

        var snackbarChangedPixels = 0
        var dockChangedPixels = 0
        var minDiffRow = height
        var maxDiffRow = 0

        for row in scanStartRow..<height {
            let rowOffset = row * bytesPerRow
            for col in 0..<width {
                let idx = rowOffset + col * 4
                let dr = abs(Int(withBytes[idx]) - Int(withoutBytes[idx]))
                let dg = abs(Int(withBytes[idx + 1]) - Int(withoutBytes[idx + 1]))
                let db = abs(Int(withBytes[idx + 2]) - Int(withoutBytes[idx + 2]))
                if max(dr, max(dg, db)) >= 20 {
                    snackbarChangedPixels += 1
                    minDiffRow = min(minDiffRow, row)
                    maxDiffRow = max(maxDiffRow, row)
                    if row >= dockTopRow && row <= dockBottomRow {
                        dockChangedPixels += 1
                    }
                }
            }
        }

        let snackbarMaxYPt = CGFloat(maxDiffRow) / scale
        let snackbarMinYPt = CGFloat(minDiffRow) / scale
        #expect(snackbarChangedPixels > 1_000)
        #expect(dockChangedPixels == 0)
        #expect(snackbarMaxYPt <= dockTopY - 2.0)
        #expect(snackbarMinYPt >= scanStartY)
    }

    #if DEBUG
    @Test("Add Exercise overlay frame and icon position have 0px jump when Snackbar appears or disappears")
    func addExerciseZeroPixelJumpAcrossSnackbarTransitions() async throws {
        func findView(withAccessibilityIdentifier id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            for sub in root.subviews {
                if let match = findView(withAccessibilityIdentifier: id, in: sub) {
                    return match
                }
            }
            return nil
        }

        for keyboardVisible in [false, true] {
            var idleAddFrame: CGRect = .null
            var restAddFrame: CGRect = .null
            var restSnackbarFrame: CGRect = .null
            var undoAddFrame: CGRect = .null

            let idlePreview = ActiveWorkoutPreview(
                largeMode: false,
                initialVariant: .v02GlassCockpit,
                initialSimulationAction: .none,
                initialKeyboardVisible: keyboardVisible
            )
            _ = try await TK1SnapshotRenderer.render(
                idlePreview,
                size: CGSize(width: 390, height: 844),
                appearance: .light
            ) { hostView in
                if let addBtn = findView(withAccessibilityIdentifier: "workout_add_exercise_overlay_button", in: hostView) {
                    idleAddFrame = addBtn.convert(addBtn.bounds, to: hostView)
                }
            }

            let restPreview = ActiveWorkoutPreview(
                largeMode: false,
                initialVariant: .v02GlassCockpit,
                initialSimulationAction: .rest60s,
                initialKeyboardVisible: keyboardVisible
            )
            _ = try await TK1SnapshotRenderer.render(
                restPreview,
                size: CGSize(width: 390, height: 844),
                appearance: .light
            ) { hostView in
                if let addBtn = findView(withAccessibilityIdentifier: "workout_add_exercise_overlay_button", in: hostView) {
                    restAddFrame = addBtn.convert(addBtn.bounds, to: hostView)
                }
                if let snackbar = findView(withAccessibilityIdentifier: "workout_snackbar_overlay", in: hostView) {
                    restSnackbarFrame = snackbar.convert(snackbar.bounds, to: hostView)
                }
            }

            let undoPreview = ActiveWorkoutPreview(
                largeMode: false,
                initialVariant: .v02GlassCockpit,
                initialSimulationAction: .undoBanner,
                initialKeyboardVisible: keyboardVisible
            )
            _ = try await TK1SnapshotRenderer.render(
                undoPreview,
                size: CGSize(width: 390, height: 844),
                appearance: .light
            ) { hostView in
                if let addBtn = findView(withAccessibilityIdentifier: "workout_add_exercise_overlay_button", in: hostView) {
                    undoAddFrame = addBtn.convert(addBtn.bounds, to: hostView)
                }
            }

            if !idleAddFrame.isNull && !restAddFrame.isNull && !undoAddFrame.isNull {
                #expect(abs(idleAddFrame.minX - restAddFrame.minX) < 0.01)
                #expect(abs(idleAddFrame.minY - restAddFrame.minY) < 0.01)
                #expect(abs(idleAddFrame.width - restAddFrame.width) < 0.01)
                #expect(abs(idleAddFrame.height - restAddFrame.height) < 0.01)
                #expect(abs(idleAddFrame.minX - undoAddFrame.minX) < 0.01)
                #expect(abs(idleAddFrame.minY - undoAddFrame.minY) < 0.01)
                #expect(abs(idleAddFrame.width - undoAddFrame.width) < 0.01)
            }
            if !restSnackbarFrame.isNull && !restAddFrame.isNull {
                // Snackbar floats strictly above Add Exercise bar without overlapping it
                #expect(restSnackbarFrame.maxY <= restAddFrame.minY + 0.5)
            }
        }
    }

    @Test("Dock V01 renders mode toggle cleanly in both tiled and focus modes")
    func dockVariantsExposeModeToggleInBothModes() async throws {
        let v01Tiled = try await TK1SnapshotRenderer.render(
            ActiveWorkoutPreview(largeMode: false, initialVariant: .v02GlassCockpit, dockToggleVariant: .v01SingleIconOrbToggle),
            size: CGSize(width: 390, height: 844),
            appearance: .light
        )
        let v01Focus = try await TK1SnapshotRenderer.render(
            ActiveWorkoutPreview(largeMode: true, initialVariant: .v02GlassCockpit, dockToggleVariant: .v01SingleIconOrbToggle),
            size: CGSize(width: 390, height: 844),
            appearance: .light
        )
        #expect(v01Tiled.pngData() != v01Focus.pngData())
        #expect((v01Tiled.pngData()?.count ?? 0) > 15_000)
        #expect((v01Focus.pngData()?.count ?? 0) > 15_000)
    }

    @Test("Export TK1 390x844 visual evidence for all redesigned surfaces")
    func exportSnackbarKeyboardOverlaySnapshots() async throws {
        guard let rawDir = ProcessInfo.processInfo.environment["VS_SNACKBAR_OVERLAY_SNAPSHOT_DIR"],
              !rawDir.isEmpty else {
            return
        }
        let outputDir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        func export(_ view: AnyView, name: String, appearance: ColorScheme) async throws {
            let image = try await TK1SnapshotRenderer.render(
                view, size: CGSize(width: 390, height: 844), appearance: appearance
            )
            let data = try #require(image.pngData())
            #expect(image.cgImage?.width == 1170)
            #expect(image.cgImage?.height == 2532)
            #expect(data.count > 15_000)
            try data.write(to: outputDir.appendingPathComponent(name), options: .atomic)
        }

        let appContainer = ContentViewPreviewFixtures.makeSeededAppContainer()
        try await export(
            AnyView(ContentView(initialTab: .overview).modelContainer(appContainer).designThemePreview()),
            name: "tab1-overview-light-390x844.png",
            appearance: .light
        )

        let historyContainer = ContentViewPreviewFixtures.makeSeededAppContainer()
        let history = WorkoutListView()
            .modelContainer(historyContainer)
            .environment(AppNavigation(selectedTab: .workout))
            .environment(\.workoutListSnapshotMode, .populated)
            .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
            .designThemePreview()
        try await export(AnyView(history), name: "tab2-unified-history-calendar-light-390x844.png", appearance: .light)
        try await export(AnyView(history.preferredColorScheme(.dark)), name: "tab2-unified-history-filtered-dark-390x844.png", appearance: .dark)

        for (name, keyboard, scheme) in [
            ("workout-v02-bottom-cockpit-idle-light-390x844.png", false, ColorScheme.light),
            ("workout-v02-bottom-cockpit-rest-keyboard-dark-390x844.png", true, ColorScheme.dark)
        ] {
            let view = ActiveWorkoutPreview(
                initialVariant: .v02GlassCockpit,
                initialSimulationAction: keyboard ? .rest60s : .none,
                initialKeyboardVisible: keyboard
            ).preferredColorScheme(scheme).designThemePreview()
            try await export(AnyView(view), name: name, appearance: scheme)
        }

        for (name, focusVariant) in [
            ("focus-v01-giant-chrono-390x844.png", FocusStageLayoutVariant.v01MinimalGiantChrono)
        ] {
            let view = ActiveWorkoutPreview(
                largeMode: true,
                initialFocusVariant: focusVariant
            ).designThemePreview()
            try await export(AnyView(view), name: name, appearance: .light)
        }

        let pickerContainer = ContentViewPreviewFixtures.makeSeededPickerContainer()
        for (name, scheme) in [
            ("picker-dual-glass-light-390x844.png", ColorScheme.light),
            ("picker-dual-glass-dark-390x844.png", ColorScheme.dark)
        ] {
            let picker = ExercisePickerView(
                initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
                onConfirm: { _ in }
            )
            .modelContainer(pickerContainer)
            .preferredColorScheme(scheme)
            .designThemePreview()
            try await export(AnyView(picker), name: name, appearance: scheme)
        }

        let dockVariants: [(String, WorkoutDockToggleVariant)] = [
            ("v01", .v01SingleIconOrbToggle)
        ]
        for (variantName, variant) in dockVariants {
            for (modeName, focusMode) in [("tiled", false), ("focus", true)] {
                let dock = ActiveWorkoutPreview(
                    largeMode: focusMode,
                    initialVariant: .v02GlassCockpit,
                    dockToggleVariant: variant
                )
                .designThemePreview()
                try await export(
                    AnyView(dock),
                    name: "dock-\(variantName)-\(modeName)-390x844.png",
                    appearance: .light
                )
            }
        }
    }
    #endif
    #endif
}
