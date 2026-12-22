import Foundation
import SwiftData
import SwiftUI
import DesignKit
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

@testable import VitalStride

/// Regression coverage for MY-1251 / MY-1258 — the card-grid horizontal
/// padding must be stable across multi-section ↔ single-section muscle-group
/// switches (i.e. across index-bar-visible vs index-bar-hidden states). In
/// the prior implementation the trailing padding toggled 48pt / 0pt with
/// index-bar visibility, reflowing the LazyVGrid columns and shifting the
/// visible leading margin. These tests behaviorally evaluate the inset
/// functions in both states and assert that the values — and the width
/// available to `LazyVGrid` — do not change between them.
@Suite("ExercisePicker card grid layout invariants (MY-1251 / MY-1258)")
struct ExercisePickerCardGridLayoutTests {

    // MARK: Behavioral checkpoint — invariant across index-bar visibility

    @Test("Leading inset is invariant across index-bar-visible and index-bar-hidden states")
    func leadingInsetInvariantAcrossVisibilityStates() {
        let visible = ExercisePickerView.cardGridLeadingInset(showsIndexBar: true)
        let hidden = ExercisePickerView.cardGridLeadingInset(showsIndexBar: false)

        // The core behavioral invariant: switching muscle groups between
        // multi-section (bar visible) and single-section (bar hidden) MUST
        // NOT change the leading inset. If a future change conditionally
        // varies leading on `showsIndexBar`, this fails.
        #expect(visible == hidden)

        // The reserved leading value must be positive (grid should not touch
        // the container edge).
        #expect(visible > 0)
    }

    @Test("Trailing inset is invariant and clears EquipmentIndexBar 44pt hit zone (46pt total) across visibility states")
    func trailingInsetInvariantAcrossVisibilityStates() {
        let visible = ExercisePickerView.cardGridTrailingInset(showsIndexBar: true)
        let hidden = ExercisePickerView.cardGridTrailingInset(showsIndexBar: false)

        // Core behavioral invariant: trailing padding never toggles with
        // index-bar visibility, and clears the full 44pt EquipmentIndexBar
        // interactive hit frame + 2pt trailing padding (46pt total).
        #expect(visible == hidden)
        #expect(visible == ExercisePickerView.cardGridLeadingInset(showsIndexBar: true) + ExercisePickerView.cardGridIndexBarReserve)
        #expect(visible == 46)
    }

    @Test("Available card-grid width is invariant across index-bar visibility")
    func availableGridWidthInvariantAcrossVisibilityStates() {
        // Exercise the invariant at multiple realistic container widths
        // (iPhone SE, iPhone 16, iPad column).
        for containerWidth in [320.0, 393.0, 430.0, 744.0, 1024.0] as [CGFloat] {
            let widthWhenVisible = ExercisePickerView.cardGridAvailableWidth(
                containerWidth: containerWidth,
                showsIndexBar: true
            )
            let widthWhenHidden = ExercisePickerView.cardGridAvailableWidth(
                containerWidth: containerWidth,
                showsIndexBar: false
            )

            // The regression MY-1251 fixed manifested as the LazyVGrid
            // available width changing when the index bar hid; this
            // asserts that behavior does not return.
            #expect(widthWhenVisible == widthWhenHidden,
                    "available grid width differed at container=\(containerWidth): visible=\(widthWhenVisible), hidden=\(widthWhenHidden)")

            // And the available width must consume both leading and
            // trailing insets from the container.
            let expected = containerWidth
                - ExercisePickerView.cardGridLeadingInset(showsIndexBar: true)
                - ExercisePickerView.cardGridTrailingInset(showsIndexBar: true)
            #expect(widthWhenVisible == max(0, expected))
        }
    }

    // MARK: Index-bar clearance constants

    @Test("Card grid trailing edge never overlaps EquipmentIndexBar interactive hit frame")
    func cardGridInsetsAreSymmetricForTrailingOverlay() {
        let leading = ExercisePickerView.cardGridLeadingInset(showsIndexBar: true)
        let trailing = ExercisePickerView.cardGridTrailingInset(showsIndexBar: true)
        #expect(leading == 12)
        #expect(trailing == 46)
        #expect(ExercisePickerView.cardGridIndexBarReserve == 34)
        #expect(ExercisePickerView.floatingPanelCornerRadius == 22)

        for containerWidth in [320.0, 390.0, 393.0, 430.0] as [CGFloat] {
            let gridMaxX = ExercisePickerView.cardGridContentMaxX(
                containerWidth: containerWidth,
                showsIndexBar: true
            )
            let indexBarMinX = ExercisePickerView.equipmentIndexBarHitMinX(
                containerWidth: containerWidth
            )
            #expect(
                gridMaxX <= indexBarMinX,
                "Column-2 card maxX (\(gridMaxX)) overlapped EquipmentIndexBar hit minX (\(indexBarMinX)) at width \(containerWidth)"
            )
        }

        // Standard 390pt phone width must leave >= 88pt for the card text column
        // after 12pt leading, 46pt trailing, 8pt column spacing, 66pt media, and padding.
        let textWidth390 = ExercisePickerView.cardTextColumnWidth(containerWidth: 390, showsIndexBar: true)
        #expect(textWidth390 >= 88, "Expected >= 88pt text column at 390pt width, got \(textWidth390)")
    }

    @Test("Single-select hides card selection circles while multi-select enables selection indicators")
    func selectionIndicatorFollowsSelectionMode() {
        #expect(!ExercisePickerView.showsSelectionIndicator(isMultiSelect: false))
        #expect(ExercisePickerView.showsSelectionIndicator(isMultiSelect: true))

        // Verify corner badge visibility across mode x selection matrix:
        // only multi-select + selected displays the corner checkmark badge.
        let matrix: [(isMultiSelect: Bool, isSelected: Bool, expectedBadge: Bool)] = [
            (false, false, false),
            (false, true, false),
            (true, false, false),
            (true, true, true)
        ]
        for row in matrix {
            let showsBadge = ExercisePickerView.showsSelectionIndicator(isMultiSelect: row.isMultiSelect) && row.isSelected
            #expect(showsBadge == row.expectedBadge)
        }
    }

    #if canImport(UIKit)
    @Test("Rendered ExercisePickerView hides selection badge in .single mode and shows it only on selected cards in .multiple mode")
    @MainActor
    func renderedCardSelectionBadgeMatchesModeAndSelectionState() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let bench = Exercise(
            nameEn: "Barbell Bench Press",
            nameZh: "杠铃卧推",
            muscleGroup: .chest,
            equipment: .barbell,
            presetId: "preset-bench"
        )
        let squat = Exercise(
            nameEn: "Barbell Squat",
            nameZh: "杠铃深蹲",
            muscleGroup: .legs,
            equipment: .barbell,
            presetId: "preset-squat"
        )
        container.mainContext.insert(bench)
        container.mainContext.insert(squat)
        try container.mainContext.save()

        // 1. Real .single mode: never renders selection badges.
        var singleFrames: [String: CGRect] = [:]
        let singlePicker = ExercisePickerView(onSelect: { _ in })
            .modelContainer(container)
            .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                singleFrames[key] = rect
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        _ = try await TK1SnapshotRenderer.render(
            singlePicker,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        ) { _ in
            try await Task.sleep(for: .milliseconds(150))
            let cardFrames = singleFrames.filter { $0.key.hasPrefix("card:") }.map(\.value)
            _ = try #require(cardFrames.first, "Expected rendered cards in .single ExercisePickerView")
            let badgeFrames = singleFrames.filter { $0.key.hasPrefix("selected_badge:") }
            #expect(badgeFrames.isEmpty, "Unexpected selection badge rendered in .single mode")
        }

        // 2. Real .multiple mode with no initial selection: 0 badges.
        var multiUnselectedFrames: [String: CGRect] = [:]
        let multiUnselectedPicker = ExercisePickerView(initialSelectedPresetIDs: [], onConfirm: { _ in })
            .modelContainer(container)
            .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                multiUnselectedFrames[key] = rect
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        _ = try await TK1SnapshotRenderer.render(
            multiUnselectedPicker,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        ) { _ in
            try await Task.sleep(for: .milliseconds(150))
            let cardFrames = multiUnselectedFrames.filter { $0.key.hasPrefix("card:") }.map(\.value)
            _ = try #require(cardFrames.first, "Expected rendered cards in .multiple unselected ExercisePickerView")
            let badgeFrames = multiUnselectedFrames.filter { $0.key.hasPrefix("selected_badge:") }
            #expect(badgeFrames.isEmpty, "Unexpected selection badge on unselected cards in .multiple mode")
        }

        // 3. Real .multiple mode with 1 preselected exercise: exactly 1 badge on the selected card.
        var multiSelectedFrames: [String: CGRect] = [:]
        let multiSelectedPicker = ExercisePickerView(initialSelectedPresetIDs: ["preset-bench"], onConfirm: { _ in })
            .modelContainer(container)
            .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                multiSelectedFrames[key] = rect
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        _ = try await TK1SnapshotRenderer.render(
            multiSelectedPicker,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        ) { _ in
            try await Task.sleep(for: .milliseconds(150))
            let cardFrames = multiSelectedFrames.filter { $0.key.hasPrefix("card:") }.map(\.value)
            #expect(cardFrames.count == 2, "Expected 2 rendered cards in .multiple preselected ExercisePickerView")
            let badgeFrames = multiSelectedFrames.filter { $0.key.hasPrefix("selected_badge:") }
            #expect(badgeFrames.count == 1, "Expected exactly 1 selection badge for 1 preselected exercise in .multiple mode")
        }
    }

    @Test("Rendered ExercisePickerView lays out 2 columns at .large and 1 full-width column at .accessibility3")
    @MainActor
    func renderedGridReflowsFromTwoColumnsToSingleColumnAtAccessibility3() async throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        for (nameEn, nameZh) in [
            ("Barbell Bench Press", "杠铃卧推"),
            ("Incline Barbell Press", "上斜杠铃卧推"),
            ("Barbell Squat", "杠铃深蹲"),
            ("Barbell Row", "杠铃划船")
        ] {
            container.mainContext.insert(
                Exercise(nameEn: nameEn, nameZh: nameZh, muscleGroup: .chest, equipment: .barbell)
            )
        }
        try container.mainContext.save()

        // Standard .large: must render 2 distinct horizontal columns.
        var standardFrames: [String: CGRect] = [:]
        let standardView = ExercisePickerView(onSelect: { _ in })
            .modelContainer(container)
            .dynamicTypeSize(.large)
            .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                standardFrames[key] = rect
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        _ = try await TK1SnapshotRenderer.render(
            standardView,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        ) { _ in
            try await Task.sleep(for: .milliseconds(150))
            let frames = standardFrames.filter { $0.key.hasPrefix("card:") }.map(\.value)
            #expect(frames.count >= 2, "Expected >= 2 rendered cards in standard .large layout")
            let distinctMinXs = Set(frames.map { Int($0.minX.rounded()) })
            #expect(
                distinctMinXs.count == 2,
                "Expected exactly 2 distinct column minX positions in .large layout, got \(distinctMinXs)"
            )
        }

        // Accessibility .accessibility3: must reflow to 1 column stacked at identical minX.
        var accessibilityFrames: [String: CGRect] = [:]
        let accessibilityView = ExercisePickerView(onSelect: { _ in })
            .modelContainer(container)
            .dynamicTypeSize(.accessibility3)
            .environment(\.exercisePickerLayoutFrameReporter) { key, rect in
                accessibilityFrames[key] = rect
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        _ = try await TK1SnapshotRenderer.render(
            accessibilityView,
            size: CGSize(width: 390, height: 844),
            appearance: .light
        ) { _ in
            try await Task.sleep(for: .milliseconds(150))
            let frames = accessibilityFrames.filter { $0.key.hasPrefix("card:") }.map(\.value)
            #expect(frames.count >= 2, "Expected >= 2 rendered cards in .accessibility3 layout")
            let distinctMinXs = Set(frames.map { Int($0.minX.rounded()) })
            #expect(
                distinctMinXs.count == 1,
                "Expected single column in .accessibility3 layout, got minXs \(distinctMinXs)"
            )
            let expectedAvailableWidth = ExercisePickerView.cardGridAvailableWidth(
                containerWidth: 390,
                showsIndexBar: true
            )
            for frame in frames {
                #expect(
                    frame.width >= expectedAvailableWidth - 2,
                    "Expected 1-column card width (~\(expectedAvailableWidth)pt), got \(frame.width)"
                )
            }
        }
    }
    #endif

    @Test("Vertical inset stays constant across section-count changes")
    func verticalInsetIsConstant() {
        #expect(ExercisePickerView.cardGridVerticalInset == Space.md)
    }

    @Test("Standard Dynamic Type layout strictly preserves 2-column exercise card grid")
    func gridColumnCountIsTwo() {
        #expect(ExercisePickerView.gridColumnCount == 2)
        for dynamicType in [
            DynamicTypeSize.xSmall,
            .small,
            .medium,
            .large,
            .xLarge,
            .xxLarge,
            .xxxLarge
        ] {
            for category in [
                ContentSizeCategory.extraSmall,
                .small,
                .medium,
                .large,
                .extraLarge,
                .extraExtraLarge,
                .extraExtraExtraLarge
            ] {
                #expect(
                    ExercisePickerView.columnCount(
                        dynamicTypeSize: dynamicType,
                        sizeCategory: category
                    ) == 2,
                    "Expected 2 columns for dynamicType=\(dynamicType), sizeCategory=\(category)"
                )
            }
        }
    }

    @Test("Accessibility Dynamic Type sizes switch to 1-column exercise card grid")
    func accessibilitySizesUseSingleColumn() {
        for dynamicType in [
            DynamicTypeSize.accessibility1,
            .accessibility2,
            .accessibility3,
            .accessibility4,
            .accessibility5
        ] {
            #expect(
                ExercisePickerView.columnCount(
                    dynamicTypeSize: dynamicType,
                    sizeCategory: .large
                ) == 1
            )
        }
        for category in [
            ContentSizeCategory.accessibilityMedium,
            .accessibilityLarge,
            .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge
        ] {
            #expect(
                ExercisePickerView.columnCount(
                    dynamicTypeSize: .large,
                    sizeCategory: category
                ) == 1
            )
        }
    }
}
