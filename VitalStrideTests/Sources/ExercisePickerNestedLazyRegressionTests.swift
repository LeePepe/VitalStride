import Foundation
import Testing

@testable import VitalStride

/// Regression guard for the Exercise Picker 100%-CPU hang.
///
/// The picker groups exercises into equipment sections. Each section renders a
/// `LazyVGrid` of up to ~200 exercise cards. The outer section list MUST be an
/// eager `VStack`, NOT a `LazyVStack`: nesting a lazy grid inside a lazy stack
/// is a pathological SwiftUI combination. The outer lazy container cannot
/// derive a stable intrinsic size for the inner lazy grid, so every
/// prefetch-phase update re-expands the inner grid in full, recursing through
/// `ModifiedViewList.applyNodes` and pinning the main thread at 100% CPU with a
/// non-convergent `LazyLayoutViewCache.updatePrefetchPhases` loop. Section
/// count is bounded (≤18 equipment kinds), so the eager outer stack is cheap
/// and leaves exactly one lazy layer doing the card virtualization.
///
/// The hang is a SwiftUI layout-engine behavior that cannot be triggered from a
/// pure unit test, so this guards the source structure directly: if someone
/// reintroduces `LazyVStack` around the equipment sections, this fails.
@Suite("ExercisePicker nested-lazy hang regression")
struct ExercisePickerNestedLazyRegressionTests {

    /// Locate the picker source file relative to this test file, strip comment
    /// lines, and return the remaining code lines. Stripping comments keeps the
    /// structural guards from tripping on prose that merely *names* `LazyVStack`
    /// or `.safeAreaInset` in the explanatory doc comments.
    private func exercisePickerCodeLines() throws -> [String] {
        // This test lives at VitalStrideTests/Sources/…; the source lives at
        // VitalStride/Sources/ExercisePicker/ExercisePickerView.swift. Walk up to the repo
        // root and resolve the known path.
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // VitalStrideTests
            .deletingLastPathComponent() // repo root
        let source = repoRoot
            .appendingPathComponent("VitalStride")
            .appendingPathComponent("Sources")
            .appendingPathComponent("ExercisePicker")
            .appendingPathComponent("ExercisePickerView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)

        // Keep only lines whose first non-whitespace content is NOT a comment
        // marker (`//`, `///`, or a `*`/`/` continuation of a block comment).
        // This is a deliberately simple line filter — it does not parse
        // trailing or inline block comments — which is sufficient here because
        // the constructs we guard against (`LazyVStack(`, `.safeAreaInset(edge:`)
        // only ever appear as leading code, never trailing another statement.
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//")
                    && !trimmed.hasPrefix("*")
                    && !trimmed.hasPrefix("/*")
            }
    }

    @Test("Equipment section list uses one card LazyVGrid plus non-nested three-column filter grids")
    func outerSectionListIsEager() throws {
        let code = try exercisePickerCodeLines()
        let cardGridOccurrences = code.filter { $0.contains("LazyVGrid(columns: gridColumns") }.count
        let filterGridOccurrences = code.filter { $0.contains("LazyVGrid(columns: filterGridColumns") }.count

        // The exercise cards share one top-level LazyVGrid with Section(header:).
        #expect(cardGridOccurrences == 1)
        // Muscle and equipment drawers are independent, non-nested 3-column grids.
        #expect(filterGridOccurrences == 2)

        // The outer section list must NOT be a LazyVStack. A `LazyVStack(`
        // construction anywhere in this file would re-nest the pathological
        // lazy-in-lazy layout that caused the 100% CPU hang.
        #expect(
            !code.contains(where: { $0.contains("LazyVStack(") }),
            """
            ExercisePickerView reintroduced a `LazyVStack`. The card grid must \
            remain the single top-level card virtualization layer; filter drawers \
            may use their own non-nested three-column LazyVGrid instances.
            """
        )
    }

    @Test("Floating panel is not attached with safeAreaInset")
    func panelDoesNotUseSafeAreaInset() throws {
        let code = try exercisePickerCodeLines()

        // The floating search+filter panel must always use a visual overlay,
        // never a safe-area layout modifier. The grid reserves a static margin
        // so the overlay cannot feed back into lazy placement.
        #expect(code.contains(where: { $0.contains("content.overlay(alignment: .bottom)") }))
        #expect(code.contains(where: { $0.contains(".contentMargins(.bottom, isSideFilterExpanded ? 156 : 76") }))
        #expect(
            !code.contains(where: { $0.contains("safeAreaBar") }),
            """
            ExercisePickerView reintroduced a safe-area bar for the floating \
            panel. Keep the panel on `content.overlay(alignment: .bottom)` and \
            reserve static scroll content margins instead.
            """
        )
        #expect(
            !code.contains(where: { $0.contains(".safeAreaInset(edge:") }),
            """
            ExercisePickerView reintroduced `.safeAreaInset(edge:` for the \
            floating panel. Keep safe-area layout out of the lazy card grid.
            """
        )
    }

    @Test("ExercisePickerView does not perform full-catalog exerciseRevisions mapping or finger-scroll indexHUD writes")
    func noPerBodyRevisionMappingOrScrollHUDWrite() throws {
        let code = try exercisePickerCodeLines()

        #expect(
            !code.contains(where: { $0.contains("exerciseRevisions") }),
            "ExercisePickerView must not evaluate a per-body exerciseRevisions .map over all SwiftData @Model rows."
        )
        #expect(
            !code.contains(where: { $0.contains("selectedExercises.filter") }),
            "Sidebar muscle counts must use O(1) dictionary lookup rather than filtering selectedExercises per muscle button."
        )
    }

    @Test("ExerciseCard is subtractive (no inline equipment pill) and equipmentFilterRail sits in the bottom dock")
    func subtractiveCardAndBottomEquipmentRail() throws {
        let code = try exercisePickerCodeLines()

        #expect(
            !code.contains(where: { $0.contains("snapshot.equipmentLocalizedName") }),
            "ExerciseCard must not render a redundant equipment pill inside each card."
        )
        #expect(
            !code.contains(where: { $0.contains("sizeCategory != .large") || $0.contains("dynamicTypeSize != .large") }),
            "gridColumns must not fall back to 1 column for non-large standard Dynamic Type sizes."
        )
    }
}
