import Foundation
import SwiftUI
import DesignKit
import Testing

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

    @Test("Trailing inset is invariant and symmetric (8pt) across index-bar visibility states")
    func trailingInsetInvariantAcrossVisibilityStates() {
        let visible = ExercisePickerView.cardGridTrailingInset(showsIndexBar: true)
        let hidden = ExercisePickerView.cardGridTrailingInset(showsIndexBar: false)

        // Core behavioral invariant: trailing padding never toggles with
        // index-bar visibility, and matches leading padding symmetrically (8pt)
        // because EquipmentIndexBar overlays directly over the trailing edge.
        #expect(visible == hidden)
        #expect(visible == ExercisePickerView.cardGridLeadingInset(showsIndexBar: true))
        #expect(visible == 8)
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

    // MARK: Symmetric overlay constants

    @Test("Card grid horizontal insets are symmetric 8pt with zero reserved trailing gutter")
    func cardGridInsetsAreSymmetricForTrailingOverlay() {
        let leading = ExercisePickerView.cardGridLeadingInset(showsIndexBar: true)
        let trailing = ExercisePickerView.cardGridTrailingInset(showsIndexBar: true)
        #expect(leading == 8)
        #expect(trailing == 8)
        #expect(leading == trailing)
        #expect(ExercisePickerView.cardGridIndexBarReserve == 0)
        #expect(ExercisePickerView.floatingPanelCornerRadius == 22)
    }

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
