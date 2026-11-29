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
    @Test("ActiveWorkoutLayoutDemoVariant covers V01..V04 with orthogonal feedback placement")
    func layoutDemoVariantsContract() {
        let variants = ActiveWorkoutLayoutDemoVariant.allCases
        #expect(variants.count == 4)
        #expect(variants.map(\.shortCode) == ["V01", "V02", "V03", "V04"])

        #expect(ActiveWorkoutLayoutDemoVariant.v01CleanStream.usesBottomFeedbackDock)
        #expect(!ActiveWorkoutLayoutDemoVariant.v02GlassCockpit.usesBottomFeedbackDock)
        #expect(ActiveWorkoutLayoutDemoVariant.v03HeroChronoTopToast.usesTopToastFeedback)
        #expect(ActiveWorkoutLayoutDemoVariant.v04InlineSetRest.usesInlineRestFeedback)

        #expect(!ActiveWorkoutLayoutDemoVariant.v01CleanStream.hidesSystemNavigationBarInTiledMode)
        #expect(ActiveWorkoutLayoutDemoVariant.v02GlassCockpit.hidesSystemNavigationBarInTiledMode)
        #expect(!ActiveWorkoutLayoutDemoVariant.v03HeroChronoTopToast.hidesSystemNavigationBarInTiledMode)
        #expect(ActiveWorkoutLayoutDemoVariant.v04InlineSetRest.hidesSystemNavigationBarInTiledMode)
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
            let snackbarBottom = ActiveWorkoutSnackbarLayout.snackbarBottomPadding(
                effectiveKeyboardBottomOverlap: overlap
            )
            #expect(addBarBottom == overlap + 8)
            #expect(snackbarBottom == overlap + 8 + 48 + 8)
            #expect(snackbarBottom - addBarBottom == 56)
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
                initialVariant: .v01CleanStream,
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
                initialVariant: .v01CleanStream,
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
                initialVariant: .v01CleanStream,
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

    @Test("Export rendered snapshots for ActiveWorkout dual-overlay states (idle, rest, keyboard + rest, dark)")
    func exportSnackbarKeyboardOverlaySnapshots() async throws {
        guard let rawDir = ProcessInfo.processInfo.environment["VS_SNACKBAR_OVERLAY_SNAPSHOT_DIR"],
              !rawDir.isEmpty else {
            return
        }
        let outputDir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let scenarios: [(name: String, action: ActiveWorkoutPreviewSimulationAction, keyboard: Bool, scheme: ColorScheme)] = [
            ("v01-idle-no-keyboard-light-390x844.png", .none, false, .light),
            ("v01-rest60s-no-keyboard-light-390x844.png", .rest60s, false, .light),
            ("v01-rest60s-keyboard-visible-light-390x844.png", .rest60s, true, .light),
            ("v01-rest60s-keyboard-visible-dark-390x844.png", .rest60s, true, .dark),
            ("v01-undo-keyboard-visible-light-390x844.png", .undoBanner, true, .light),
        ]

        for scenario in scenarios {
            let preview = ActiveWorkoutPreview(
                largeMode: false,
                initialVariant: .v01CleanStream,
                initialSimulationAction: scenario.action,
                initialKeyboardVisible: scenario.keyboard
            )
            let image = try await TK1SnapshotRenderer.render(
                preview,
                size: CGSize(width: 390, height: 844),
                appearance: scenario.scheme
            )
            let data = try #require(image.pngData())
            try data.write(to: outputDir.appendingPathComponent(scenario.name))
            #expect(data.count > 15_000)
        }
    }
    #endif
}
