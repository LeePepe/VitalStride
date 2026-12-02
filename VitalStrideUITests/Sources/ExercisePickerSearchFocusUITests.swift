// swiftlint:disable no_hardcoded_chinese
// spec 020 (MY-1368/MY-1370): XCUITest suite guarding the ExercisePicker
// search-field focus state against debounced content changes and @Query
// refresh. The 5 tests (T1-T5) implement spec §4.1. T6 (MY-1418/MY-1419)
// extends the same contract to zero-result transitions. Test host launches the
// app with `-ExercisePickerTestMode single|multi` (see VitalStrideApp.swift
// `#if DEBUG` block) so the picker is presented as a modal sheet without
// requiring onboarding to complete.
import XCTest

// MARK: - Timeout Constants
// XCUITest predicate waits return immediately once satisfied — a generous
// budget does NOT slow down green runs, it only prevents false-red on loaded
// CI machines where simulator animations / keyboard transitions take longer
// than on a developer's desktop.
private enum UITestTimeout {
    /// Standard wait for UI state to settle (keyboard appear/dismiss,
    /// text field value change, animation completion). 10s is generous
    /// enough for a loaded CI runner while still catching true hangs.
    static let uiSettle: TimeInterval = 10.0

    /// Longer budget for operations that include app/host seeding or
    /// SwiftData writes that must propagate before UI is ready.
    static let appSeed: TimeInterval = 15.0
}

final class ExercisePickerSearchFocusUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: T1 — single-select debounce

    /// T1: Typing "bench" letter-by-letter across the 200ms debounce window
    /// must not lose search focus or dismiss the keyboard between chars.
    @MainActor
    func test_searchFocus_persistsAcrossDebouncedContentChange() throws {
        let app = launchPicker(mode: "single")

        let searchField = openSearchField(in: app)
        typeAndAssertKeyboardStaysUp(app: app, searchField: searchField, text: "bench")
    }

    // MARK: T2 — multi-select debounce

    @MainActor
    func test_searchFocus_persistsInMultiSelect() throws {
        let app = launchPicker(mode: "multi")

        let searchField = openSearchField(in: app)
        typeAndAssertKeyboardStaysUp(app: app, searchField: searchField, text: "bench")
    }

    // MARK: T3 — scrollResetToken bump

    /// T3: The `.onChange(debouncedSearchText)` handler bumps
    /// `scrollResetToken` and calls `gridProxy.scrollTo(...)` after the
    /// 200ms debounce. That programmatic scroll must not dismiss the
    /// keyboard even though `.scrollDismissesKeyboard(.immediately)` is
    /// active — the reset targets a section anchor, not user drag.
    @MainActor
    func test_searchFocus_persistsAfterScrollResetTokenBump() throws {
        let app = launchPicker(mode: "single")

        let searchField = openSearchField(in: app)
        searchField.typeText("b")
        // Wait past the 200ms debounce so `debouncedSearchText` updates and
        // `scrollResetToken` bumps, triggering the programmatic
        // `gridProxy.scrollTo(...)`.
        usleep(400_000)
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard dismissed after scrollResetToken bump")
        XCTAssertTrue(searchField.hasKeyboardFocus,
                      "Search field lost focus after scrollResetToken bump")
    }

    // MARK: T4 — @Query refresh

    /// T4: Inserting a new Exercise into SwiftData while the user is typing
    /// causes `@Query` to re-emit, which drives
    /// `.onChange(of: exercises)` and rebuilds the grid. The search field
    /// must retain focus across this refresh — this is the core bug of
    /// MY-1368. The test uses `-ExercisePickerTestSeedTrigger 1` to mount a
    /// hittable seed button that performs the SwiftData insert.
    @MainActor
    func test_searchFocus_persistsAcrossQueryRefresh() throws {
        let app = launchPicker(mode: "single",
                               extraArgs: ["-ExercisePickerTestSeedTrigger", "1"])

        let searchField = openSearchField(in: app)

        // Type one char + wait past debounce so @Query is stable then mutate.
        searchField.typeText("t")
        usleep(400_000)
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard dismissed after initial type (before mutation)")

        // Trigger SwiftData insert of `TestSeedExercise`. The seed button
        // is visually hidden but hittable.
        let seedTrigger = app.buttons["ExercisePickerTestSeedTrigger"]
        XCTAssertTrue(seedTrigger.waitForExistence(timeout: UITestTimeout.appSeed),
                      "Seed trigger button not found")
        seedTrigger.tap()

        // Give SwiftData insert + @Query re-emit + `.onChange(exercises)`
        // rebuild time to complete. The seeded row may be off-screen in
        // the lazy grid (barbell section can be scrolled away), so we
        // don't require it to be hittable — instead we assert on the
        // OBSERVABLE outcome: after the mutation propagates, the search
        // field must still hold focus and the keyboard must still be up.
        // This is the exact contract MY-1368 violated.
        usleep(1_000_000) // 1s — beyond @Query re-emit + rebuild

        // Now assert focus survived the refresh.
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard dismissed after @Query refresh — CORE BUG")
        XCTAssertTrue(searchField.hasKeyboardFocus,
                      "Search field lost focus after @Query refresh — CORE BUG")
    }

    // MARK: T6 — zero-result transitions (MY-1418 / MY-1419)

    /// T6a: Filtering the picker down to ZERO results must not dismiss the
    /// keyboard or drop search focus. `exerciseCardGrid` used to be an
    /// `if equipmentGroups.isEmpty { emptyState } else { ScrollView { … } }`
    /// pair of mutually exclusive subtrees, so a query that matched nothing
    /// tore the `ScrollView` — and with it the
    /// `.scrollDismissesKeyboard(.immediately)` modifier — out of the
    /// hierarchy. UIKit resigned first responder as part of that teardown
    /// even though the user never made a drag gesture. The user must be able
    /// to keep editing (e.g. backspace a typo) without re-tapping the field.
    @MainActor
    func test_searchFocus_persistsWhenSearchYieldsNoResults() throws {
        let app = launchPicker(mode: "single")

        let searchField = openSearchField(in: app)
        // `zzzzz` matches no seeded exercise in either nameEn or nameZh, so
        // `computeEquipmentGroups` returns [] and the grid flips to its
        // empty state.
        typeAndAssertKeyboardStaysUp(app: app, searchField: searchField, text: "zzzzz")
    }

    /// T6b: Same contract on the multi-select entry point.
    @MainActor
    func test_searchFocus_persistsWhenSearchYieldsNoResultsInMultiSelect() throws {
        let app = launchPicker(mode: "multi")

        let searchField = openSearchField(in: app)
        typeAndAssertKeyboardStaysUp(app: app, searchField: searchField, text: "zzzzz")
    }

    /// T6c: Editing back OUT of the zero-result state must keep focus too —
    /// the round trip non-empty → empty → non-empty crosses the grid's
    /// content/empty boundary twice, and focus must survive both crossings
    /// so the user never has to re-tap the field mid-correction.
    @MainActor
    func test_searchFocus_persistsWhenEditingBackFromNoResults() throws {
        let app = launchPicker(mode: "single")

        let searchField = openSearchField(in: app)
        // "bench" matches; appending "zzz" drops the result set to zero.
        typeAndAssertKeyboardStaysUp(app: app, searchField: searchField, text: "benchzzz")

        // Backspace out of the zero-result state one char at a time. Focus
        // and keyboard must hold across the empty → populated crossing.
        for index in 0..<3 {
            searchField.typeText(XCUIKeyboardKey.delete.rawValue)
            usleep(300_000) // > 200ms debounce
            XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                          "Keyboard dismissed while deleting char index \(index)")
            XCTAssertTrue(searchField.hasKeyboardFocus,
                          "Search field lost focus while deleting char index \(index)")
        }
    }

    /// T6d: The empty state must stay scrollable so a user drag over it
    /// still dismisses the keyboard — the fix keeps the `ScrollView`
    /// mounted, so `.scrollDismissesKeyboard(.immediately)` must remain
    /// live in the zero-result state exactly as it is with results (T5c).
    @MainActor
    func test_scrollDismissesKeyboard_onEmptyState() throws {
        let app = launchPicker(mode: "single",
                               extraArgs: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryM"])
        let searchField = openSearchField(in: app)
        searchField.typeText("zzzzz")
        usleep(400_000) // > 200ms debounce → grid is now in the empty state
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard missing before swipe on empty state")

        // Same coordinate-based drag as T5c — top ~40% of the window, well
        // clear of both the keyboard and the floating panel.
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        start.press(forDuration: 0.05, thenDragTo: end)

        let noKeyboard = expectation(for: NSPredicate(format: "exists == false"),
                                    evaluatedWith: app.keyboards.firstMatch,
                                    handler: nil)
        wait(for: [noKeyboard], timeout: UITestTimeout.uiSettle)
    }

    // MARK: T5 — explicit dismiss paths (regression guard)

    /// T5a: Tapping the navigation-bar cancel button dismisses the sheet.
    @MainActor
    func test_searchFocus_cancelButtonDismissesSheet() throws {
        let app = launchPicker(mode: "single")
        let searchField = openSearchField(in: app)
        searchField.typeText("b")
        usleep(300_000)

        // Cancel button — matches by label ("取消" / "Cancel") via a11y.
        // firstMatch on nav-bar buttons is fragile across iOS versions
        // (iOS 18 may include an implicit back/drag chevron ahead of the
        // real cancel button), so match by label directly.
        let cancelButton = app.navigationBars.buttons.matching(
            NSPredicate(format: "label == %@ OR label == %@", "取消", "Cancel")
        ).firstMatch
        XCTAssertTrue(cancelButton.waitForExistence(timeout: UITestTimeout.uiSettle),
                      "Cancel button not found in nav bar")
        cancelButton.tap()

        // Wait for disappearance. Negating waitForExistence returns immediately
        // while the field still exists; it does not wait for dismissal to finish.
        let dismissedField = app.textFields["exercise_picker_search_field"]
        let sheetDismissed = expectation(for: NSPredicate(format: "exists == false"),
                                        evaluatedWith: dismissedField,
                                        handler: nil)
        wait(for: [sheetDismissed], timeout: UITestTimeout.uiSettle)
        XCTAssertFalse(dismissedField.exists, "Cancel did not dismiss the picker sheet")
    }

    /// T5b: Clear inside expanded search resets the query while keeping
    /// the search-exclusive dock mounted (`+` & `✓` hidden, `✕` visible);
    /// tapping `✕` (`exercise_picker_search_collapse`) exits search mode
    /// and restores `+` & `✓`.
    @MainActor
    func test_searchFocus_clearButtonResetsSearch() throws {
        let app = launchPicker(mode: "single")
        let searchField = openSearchField(in: app)
        searchField.typeText("b")
        usleep(300_000)
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard missing before clear")
        XCTAssertFalse(app.buttons["exercise_picker_create"].exists)
        XCTAssertFalse(app.buttons["exercise_picker_confirm"].exists)
        XCTAssertTrue(app.buttons["exercise_picker_search_collapse"].exists)

        let clearButton = app.buttons["exercise_picker_search_clear"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: UITestTimeout.uiSettle))
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: clearButton))
        clearButton.tap()
        assertExpandedSearchCleared(in: app)

        let collapseButton = app.buttons["exercise_picker_search_collapse"]
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: collapseButton))
        collapseButton.tap()
        assertCollapsedFourOrbDockRestored(in: app, hasQuery: false)
    }

    /// T5c: Non-empty search + user swipe on the grid dismisses keyboard
    /// via `.scrollDismissesKeyboard(.immediately)`.
    @MainActor
    func test_searchFocus_scrollDismissesKeyboard() throws {
        let app = launchPicker(mode: "single",
                               extraArgs: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryM"])
        let searchField = openSearchField(in: app)
        searchField.typeText("b")
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard missing before swipe")

        // Coordinate-based swipe on the top ~40% of the window (well above
        // both the keyboard and the floating panel). This reliably hits
        // the vertical exercise-card grid regardless of accessibility-tree
        // matching. `scrollDismissesKeyboard(.immediately)` fires as soon
        // as any drag gesture starts on the grid ScrollView.
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        start.press(forDuration: 0.05, thenDragTo: end)

        let noKeyboard = expectation(for: NSPredicate(format: "exists == false"),
                                    evaluatedWith: app.keyboards.firstMatch,
                                    handler: nil)
        wait(for: [noKeyboard], timeout: UITestTimeout.uiSettle)
    }

    /// T5d: The search return key explicitly dismisses focus, exits search-expanded
    /// mode (`isSearchExpanded = false`), collapses to the compact query pill,
    /// and restores `+` & `✓`.
    @MainActor
    func test_searchFocus_returnKeyDismissesFocus() throws {
        let app = launchPicker(mode: "single")
        let searchField = openSearchField(in: app)
        searchField.typeText("b")
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard missing before return")

        // Try the platform search key first; fall back to typing newline.
        let searchKey = app.keyboards.buttons["Search"]
        if searchKey.waitForExistence(timeout: 1.0) {
            searchKey.tap()
        } else if app.keyboards.buttons["搜索"].waitForExistence(timeout: 1.0) {
            app.keyboards.buttons["搜索"].tap()
        } else {
            searchField.typeText("\n")
        }

        let noKeyboard = expectation(for: NSPredicate(format: "exists == false"),
                                    evaluatedWith: app.keyboards.firstMatch,
                                    handler: nil)
        wait(for: [noKeyboard], timeout: UITestTimeout.uiSettle)
        assertCollapsedFourOrbDockRestored(in: app, hasQuery: true)
    }

    // MARK: T5e — clear an already-unfocused search field + collapse button restores 4-orb dock

    /// Clearing after a grid drag resets the query inside expanded search without
    /// bringing the keyboard back; tapping `✕` exits search mode and restores `+` & `✓`.
    @MainActor
    func test_searchFocus_clearWhileUnfocusedKeepsSearchVisible() throws {
        let app = launchPicker(mode: "single",
                               extraArgs: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryM"])
        let searchField = openSearchField(in: app)
        searchField.typeText("bench")
        usleep(300_000)

        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        start.press(forDuration: 0.05, thenDragTo: end)
        let noKeyboard = expectation(for: NSPredicate(format: "exists == false"),
                                    evaluatedWith: app.keyboards.firstMatch, handler: nil)
        wait(for: [noKeyboard], timeout: UITestTimeout.uiSettle)
        XCTAssertFalse(searchField.hasKeyboardFocus)
        XCTAssertEqual(searchField.value as? String, "bench")
        XCTAssertTrue(searchField.isHittable)

        let clearButton = app.buttons["exercise_picker_search_clear"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: UITestTimeout.uiSettle))
        clearButton.tap()
        assertExpandedSearchCleared(in: app)

        // Exit search mode via [✕] and verify 4-orb dock restoration (`+` and `✓` return).
        let collapseButton = app.buttons["exercise_picker_search_collapse"]
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: collapseButton))
        collapseButton.tap()
        assertCollapsedFourOrbDockRestored(in: app, hasQuery: false)

        let readyField = openSearchField(in: app)
        readyField.typeText("bench")
        XCTAssertTrue(waitForFocusedSearchFieldReady(in: app, text: "bench"))
    }

    // MARK: T7 — tap readiness red / screenshot evidence

    @MainActor
    func test_searchFieldTapReadiness_rejectsEmptyFrame() throws {
        let windowFrame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let fieldFrame = CGRect.zero
        XCTAssertFalse(
            searchFieldTapReadiness(fieldExists: true,
                                    fieldFrame: fieldFrame,
                                    windowFrame: windowFrame,
                                    isHittable: true),
            "Empty frame should not be treated as ready for tap"
        )
    }

    @MainActor
    func test_searchFieldTapReadiness_rejectsOffWindowFrame() throws {
        let windowFrame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let fieldFrame = CGRect(x: 1_000, y: 1_000, width: 44, height: 44)
        XCTAssertFalse(
            searchFieldTapReadiness(fieldExists: true,
                                    fieldFrame: fieldFrame,
                                    windowFrame: windowFrame,
                                    isHittable: true),
            "Off-window frame should not be treated as ready for tap"
        )
    }

    /// Capture the bottom dock in both default single-row 4-orb mode (`[🔍] [⏚] ... [+] [✓]`)
    /// and search-exclusive expanded mode (`[⏚] [Search Input] [✕]`, with `+` and `✓` hidden),
    /// then verify tapping `✕` restores `+` and `✓`.
    @MainActor
    func test_capturePersistentSearchStateScreenshots() throws {
        let app = launchPicker(mode: "single")
        let searchOrb = app.buttons["exercise_picker_search"]
        XCTAssertTrue(searchOrb.waitForExistence(timeout: UITestTimeout.uiSettle))
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: searchOrb))
        XCTAssertTrue(app.buttons["exercise_picker_side_filter_trigger"].isHittable)
        XCTAssertTrue(app.buttons["exercise_picker_create"].isHittable)
        XCTAssertTrue(app.buttons["exercise_picker_confirm"].isHittable)
        XCTAssertFalse(app.textFields["exercise_picker_search_field"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let idleScreenshot = XCUIScreen.main.screenshot()
        let idleAttachment = XCTAttachment(screenshot: idleScreenshot)
        idleAttachment.name = "picker_4orb_idle_iPhone17"
        idleAttachment.lifetime = .keepAlways
        add(idleAttachment)

        // Expand and focus search before capturing the search-exclusive state.
        let searchField = openSearchField(in: app)
        searchField.typeText("bench")
        XCTAssertTrue(waitForFocusedSearchFieldReady(in: app, text: "bench"),
                      "Focused search field was not ready with 'bench' before capture")
        XCTAssertFalse(app.buttons["exercise_picker_create"].exists)
        XCTAssertFalse(app.buttons["exercise_picker_confirm"].exists)
        XCTAssertTrue(app.buttons["exercise_picker_side_filter_trigger"].exists)
        XCTAssertTrue(app.buttons["exercise_picker_search_collapse"].isHittable)

        let focusedScreenshot = XCUIScreen.main.screenshot()
        let focusedAttachment = XCTAttachment(screenshot: focusedScreenshot)
        focusedAttachment.name = "picker_search_exclusive_focused_iPhone17"
        focusedAttachment.lifetime = .keepAlways
        add(focusedAttachment)

        XCTAssertTrue(searchField.hasKeyboardFocus,
                      "Search field should have focus while typing")
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                      "Keyboard should be visible while typing")

        // Tap [✕] to exit search mode and verify compact query pill + restored `+` and `✓`.
        app.buttons["exercise_picker_search_collapse"].tap()
        assertCollapsedFourOrbDockRestored(in: app, hasQuery: true)
    }

    // MARK: helpers

    @MainActor
    private func launchPicker(mode: String, extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ExercisePickerTestMode", mode] + extraArgs
        // Disable animations to reduce flake around focus transitions.
        app.launchArguments += ["-UIAnimationsEnabled", "NO"]
        app.launch()
        return app
    }

    /// Expand search from the collapsed `[🔍]` orb if needed, then focus `exercise_picker_search_field`.
    @MainActor
    private func openSearchField(in app: XCUIApplication) -> XCUIElement {
        _ = app.navigationBars.firstMatch.waitForExistence(timeout: UITestTimeout.uiSettle)
        if !app.textFields["exercise_picker_search_field"].exists {
            let searchTrigger = app.buttons["exercise_picker_search"]
            if searchTrigger.waitForExistence(timeout: UITestTimeout.uiSettle),
               waitForElementTapReadiness(in: app, element: searchTrigger) {
                searchTrigger.tap()
            }
        }

        let deadline = Date().addingTimeInterval(UITestTimeout.uiSettle)
        var lastFieldExists = false
        var lastFieldFrame: CGRect = .zero
        var lastWindowExists = false
        var lastWindowFrame: CGRect = .zero
        var readyField: XCUIElement?

        while Date() < deadline {
            let currentField = app.textFields["exercise_picker_search_field"]
            let currentWindow = app.windows.firstMatch
            lastFieldExists = currentField.exists
            lastWindowExists = currentWindow.exists
            lastWindowFrame = currentWindow.exists ? currentWindow.frame : .zero

            if lastFieldExists {
                lastFieldFrame = currentField.frame
                if searchFieldTapReadiness(fieldExists: lastFieldExists,
                                           fieldFrame: lastFieldFrame,
                                           windowFrame: lastWindowFrame,
                                           isHittable: currentField.isHittable) {
                    readyField = currentField
                    break
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        guard let targetField = readyField else {
            XCTFail("Search field not ready within \(UITestTimeout.uiSettle)s: fieldExists=\(lastFieldExists), fieldFrame=\(lastFieldFrame), windowExists=\(lastWindowExists), windowFrame=\(lastWindowFrame)")
            return app.textFields["exercise_picker_search_field"]
        }

        if !targetField.hasKeyboardFocus {
            targetField.tap()
        }
        if !waitForKeyboardOrFocusedField(in: app, field: targetField, timeout: 2.5) {
            targetField.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()
        }
        XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: targetField),
                      "Keyboard did not appear after focusing search field")
        return targetField
    }

    @MainActor
    private func assertExpandedSearchCleared(in app: XCUIApplication) {
        let searchField = app.textFields["exercise_picker_search_field"]
        let fieldReady = expectation(
            for: NSPredicate(format: "exists == true"),
            evaluatedWith: searchField, handler: nil)
        let noKeyboard = expectation(for: NSPredicate(format: "exists == false"),
                                     evaluatedWith: app.keyboards.firstMatch, handler: nil)
        wait(for: [fieldReady, noKeyboard], timeout: UITestTimeout.uiSettle)
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: searchField))
        XCTAssertFalse(app.buttons["exercise_picker_search_clear"].exists)
        XCTAssertTrue(app.buttons["exercise_picker_search_collapse"].isHittable)
        XCTAssertFalse(app.buttons["exercise_picker_create"].exists)
        XCTAssertFalse(app.buttons["exercise_picker_confirm"].exists)
    }

    @MainActor
    private func assertCollapsedFourOrbDockRestored(in app: XCUIApplication, hasQuery: Bool) {
        let searchTrigger = app.buttons["exercise_picker_search"]
        let triggerReady = expectation(
            for: NSPredicate(format: "exists == true"),
            evaluatedWith: searchTrigger, handler: nil)
        let noField = expectation(
            for: NSPredicate(format: "exists == false"),
            evaluatedWith: app.textFields["exercise_picker_search_field"], handler: nil)
        wait(for: [triggerReady, noField], timeout: UITestTimeout.uiSettle)
        XCTAssertTrue(waitForElementTapReadiness(in: app, element: searchTrigger))
        XCTAssertTrue(app.buttons["exercise_picker_side_filter_trigger"].isHittable)
        XCTAssertTrue(app.buttons["exercise_picker_create"].isHittable)
        XCTAssertTrue(app.buttons["exercise_picker_confirm"].isHittable)
        XCTAssertFalse(app.buttons["exercise_picker_search_collapse"].exists)
        XCTAssertEqual(app.buttons["exercise_picker_search_clear"].exists, hasQuery)
    }

    @MainActor
    private func waitForElementTapReadiness(in app: XCUIApplication, element: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(UITestTimeout.uiSettle)
        while Date() < deadline {
            if element.exists {
                let window = app.windows.firstMatch
                let windowFrame = window.exists ? window.frame : .zero
                let frame = element.frame
                if isFiniteAndNonEmpty(frame), isFiniteAndNonEmpty(windowFrame),
                   !frame.intersection(windowFrame).isEmpty, element.isHittable {
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return false
    }

    @MainActor
    private func waitForFocusedSearchFieldReady(in app: XCUIApplication, text: String) -> Bool {
        let deadline = Date().addingTimeInterval(UITestTimeout.uiSettle)
        while Date() < deadline {
            let currentField = app.textFields["exercise_picker_search_field"]
            if currentField.exists {
                let currentWindow = app.windows.firstMatch
                let windowFrame = currentWindow.exists ? currentWindow.frame : .zero
                if searchFieldTapReadiness(fieldExists: true,
                                           fieldFrame: currentField.frame,
                                           windowFrame: windowFrame,
                                           isHittable: currentField.isHittable),
                   currentField.hasKeyboardFocus,
                   ((currentField.value as? String)?.contains(text) ?? false) {
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return false
    }

    @MainActor
    private func waitForKeyboardOrFocusedField(
        in app: XCUIApplication,
        field: XCUIElement,
        timeout: TimeInterval = UITestTimeout.uiSettle
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if field.hasKeyboardFocus || app.keyboards.firstMatch.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return field.hasKeyboardFocus || app.keyboards.firstMatch.exists
    }

    private func searchFieldTapReadiness(fieldExists: Bool,
                                        fieldFrame: CGRect,
                                        windowFrame: CGRect,
                                        isHittable: @autoclosure () -> Bool = true) -> Bool {
        guard fieldExists else { return false }
        guard isFiniteAndNonEmpty(fieldFrame), isFiniteAndNonEmpty(windowFrame) else { return false }
        let intersection = fieldFrame.intersection(windowFrame)
        guard isFiniteAndNonEmpty(intersection) else { return false }
        return isHittable()
    }

    private func isFiniteAndNonEmpty(_ rect: CGRect) -> Bool {
        let finiteValues = [rect.minX, rect.minY, rect.width, rect.height]
        return finiteValues.allSatisfy { $0.isFinite } && rect.width > 0 && rect.height > 0
    }

    /// Type text char-by-char, waiting past the 200ms debounce after each
    /// keystroke, and assert the keyboard + focus survive each debounce
    /// tick.
    @MainActor
    private func typeAndAssertKeyboardStaysUp(app: XCUIApplication,
                                              searchField: XCUIElement,
                                              text: String) {
        for (index, char) in text.enumerated() {
            searchField.typeText(String(char))
            // sleep(0.3) > 200ms debounce → forces the
            // `.onChange(debouncedSearchText)` chain to run.
            usleep(300_000)
            XCTAssertTrue(waitForKeyboardOrFocusedField(in: app, field: searchField),
                          "Keyboard dismissed after char index \(index) ('\(char)')")
            XCTAssertTrue(searchField.hasKeyboardFocus,
                          "Search field lost focus after char index \(index) ('\(char)')")
        }
    }
}

private extension XCUIElement {
    /// Convenience wrapper matching Apple's WWDC UI-test pattern for
    /// checking `@FocusState`-driven focus on a TextField.
    var hasKeyboardFocus: Bool {
        (value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }
}
