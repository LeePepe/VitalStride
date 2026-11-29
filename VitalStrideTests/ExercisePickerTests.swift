import DesignKit
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

@testable import VitalStride

@Suite("ExercisePicker Liquid Glass & Overlay Index Invariants")
@MainActor
struct ExercisePickerTests {
    @Test("Card grid leading and trailing insets are symmetric 8pt with 0pt reserved right gutter")
    func symmetricCardGridInsets() {
        for showsIndexBar in [true, false] {
            let leading = ExercisePickerView.cardGridLeadingInset(showsIndexBar: showsIndexBar)
            let trailing = ExercisePickerView.cardGridTrailingInset(showsIndexBar: showsIndexBar)
            #expect(leading == 8)
            #expect(trailing == 8)
            #expect(leading == trailing)
        }
        #expect(ExercisePickerView.cardGridIndexBarReserve == 0)
        #expect(ExercisePickerView.floatingPanelCornerRadius == 22)
        #expect(ExercisePickerView.equipmentIndexBarHitWidth >= 44)
    }

    @Test("Card grid available width reclaims full horizontal width minus symmetric 16pt margins")
    func availableWidthReclaimsTrailingGutter() {
        for containerWidth in [330.0, 390.0, 430.0] as [CGFloat] {
            let availableVisible = ExercisePickerView.cardGridAvailableWidth(
                containerWidth: containerWidth,
                showsIndexBar: true
            )
            let availableHidden = ExercisePickerView.cardGridAvailableWidth(
                containerWidth: containerWidth,
                showsIndexBar: false
            )
            #expect(availableVisible == availableHidden)
            #expect(availableVisible == containerWidth - 16)
        }
    }
}

@Suite("ActiveWorkout Decoupled Footer & Layout Demo Variants", .serialized)
@MainActor
struct ActiveWorkoutSnackbarLayoutTests {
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

    @Test("ActiveWorkoutFABContainer preserves constant height across snackbar slots")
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

    #if canImport(UIKit)
    @Test("Export rendered snapshots for ExercisePicker and ActiveWorkout V01..V04 demos")
    func exportWorkoutAndPickerSnapshots() async throws {
        guard let rawDir = ProcessInfo.processInfo.environment["VS_WORKOUT_PICKER_SNAPSHOT_DIR"],
              !rawDir.isEmpty else {
            return
        }
        let outputDir = URL(fileURLWithPath: rawDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let pickerContainer = ContentViewPreviewFixtures.makeSeededPickerContainer()
        let pickerLight = ExercisePickerView(
            initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
            onConfirm: { _ in }
        )
        .modelContainer(pickerContainer)
        .designThemePreview()
        let pickerImg = try await TK1SnapshotRenderer.render(
            pickerLight,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        )
        let pickerData = try #require(pickerImg.pngData())
        try pickerData.write(to: outputDir.appendingPathComponent("picker-liquid-glass-overlay-light-390x844.png"))
        #expect(pickerData.count > 15_000)

        for variant in ActiveWorkoutLayoutDemoVariant.allCases {
            let demoView = ActiveWorkoutPreview(largeMode: false, initialVariant: variant)
            let demoImg = try await TK1SnapshotRenderer.render(
                demoView,
                size: CGSize(width: 390, height: 844),
                appearance: .light
            )
            let demoData = try #require(demoImg.pngData())
            try demoData.write(
                to: outputDir.appendingPathComponent("active-workout-\(variant.shortCode.lowercased())-light-390x844.png")
            )
            #expect(demoData.count > 15_000)
        }
    }
    #endif
}
