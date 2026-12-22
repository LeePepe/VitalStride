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
    @Test("Round-2 picker variants preserve four single-viewport layouts")
    func roundTwoPickerVariantsContract() {
        #expect(ExercisePickerLayoutVariant.allCases.count == 4)
        #expect(ExercisePickerLayoutVariant.allCases.map(\.shortCode) == ["V01", "V02", "V03", "V04"])
        #expect(ExercisePickerLayoutVariant.v01TopStickyFilterFullWidth.id == "v01TopStickyFilterFullWidth")
        #expect(ExercisePickerLayoutVariant.v02TopUnifiedMenuContextualDock.id == "v02TopUnifiedMenuContextualDock")
        #expect(ExercisePickerLayoutVariant.v03PureTranslucentDualGlass.id == "v03PureTranslucentDualGlass")
        #expect(ExercisePickerLayoutVariant.v04SlimRailSplitBottomOrb.id == "v04SlimRailSplitBottomOrb")
    }

    @Test("Card grid leading and trailing insets clear EquipmentIndexBar 44pt hit zone with zero overlap")
    func symmetricCardGridInsets() {
        for showsIndexBar in [true, false] {
            let leading = ExercisePickerView.cardGridLeadingInset(showsIndexBar: showsIndexBar)
            let trailing = ExercisePickerView.cardGridTrailingInset(showsIndexBar: showsIndexBar)
            #expect(leading == 12)
            #expect(trailing == 46)
            #expect(trailing >= ExercisePickerView.equipmentIndexBarHitWidth + ExercisePickerView.indexBarTrailingPadding)
        }
        #expect(ExercisePickerView.cardGridIndexBarReserve == 34)
        #expect(ExercisePickerView.floatingPanelCornerRadius == 22)
        #expect(ExercisePickerView.equipmentIndexBarHitWidth >= 44)
    }

    @Test("Card grid available width deducts invariant 12pt leading and 46pt trailing margins")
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
            #expect(availableVisible == containerWidth - 58)
        }
    }

    @Test("computeTrainingHistoryStats returns nil for untrained exercises and ignores in-progress workouts")
    func trainingHistoryStatsUntrainedAndInProgress() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext

        let bench = Exercise(nameEn: "Bench Press", nameZh: "卧推", muscleGroup: .chest, equipment: .barbell)
        let squat = Exercise(nameEn: "Back Squat", nameZh: "深蹲", muscleGroup: .legs, equipment: .barbell)
        context.insert(bench)
        context.insert(squat)

        // In-progress workout (`endDate == nil`) must not count toward completed history
        let inProgressWorkout = Workout(
            type: .strength,
            startDate: Date(timeIntervalSince1970: 1_735_689_600),
            endDate: nil,
            source: .recorded
        )
        context.insert(inProgressWorkout)
        let inProgressEntry = WorkoutExercise(order: 0, exercise: bench)
        inProgressEntry.workout = inProgressWorkout
        context.insert(inProgressEntry)
        try context.save()

        let stats = ExercisePickerSectionGrouping.computeTrainingHistoryStats(from: [inProgressWorkout])
        #expect(stats.isEmpty)
        #expect(stats[bench.persistentModelID] == nil)
        #expect(stats[squat.persistentModelID] == nil)

        let snapshots = ExercisePickerSectionGrouping.makeSnapshots(
            from: [bench, squat],
            trainingStatsByExerciseID: stats
        )
        #expect(snapshots.allSatisfy { $0.trainingStats == nil })
        #expect(ExercisePickerView.trainingHistoryBadgeText(for: nil) == nil)
        #expect(
            ExercisePickerView.trainingHistoryBadgeText(
                for: ExerciseTrainingHistoryStats(trainedSessionCount: 0, sessionsSinceLastTrained: 0)
            ) == nil
        )
        #expect(
            ExercisePickerView.footerSubtitleText(muscleName: "胸", stats: nil) == "胸"
        )
        #expect(
            ExercisePickerView.footerSubtitleText(
                muscleName: "胸",
                stats: ExerciseTrainingHistoryStats(trainedSessionCount: 0, sessionsSinceLastTrained: 3)
            ) == "胸"
        )
    }

    @Test("computeTrainingHistoryStats computes session counts, intervals since last trained, and per-workout deduplication")
    func trainingHistoryStatsCountsAndSessionIntervals() throws {
        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext

        let bench = Exercise(nameEn: "Bench Press", nameZh: "卧推", muscleGroup: .chest, equipment: .barbell)
        let squat = Exercise(nameEn: "Back Squat", nameZh: "深蹲", muscleGroup: .legs, equipment: .barbell)
        let pulldown = Exercise(nameEn: "Lat Pulldown", nameZh: "高位下拉", muscleGroup: .back, equipment: .cable)
        let curl = Exercise(nameEn: "Biceps Curl", nameZh: "弯举", muscleGroup: .arms, equipment: .dumbbell)
        context.insert(bench)
        context.insert(squat)
        context.insert(pulldown)
        context.insert(curl)

        let base = Date(timeIntervalSince1970: 1_735_689_600)

        // Oldest completed workout (index 2 in descending order): bench (twice in same workout), squat
        let w1 = Workout(type: .strength, startDate: base.addingTimeInterval(-72 * 3600), endDate: base.addingTimeInterval(-71 * 3600))
        context.insert(w1)
        let w1BenchA = WorkoutExercise(order: 0, exercise: bench)
        w1BenchA.workout = w1
        let w1BenchB = WorkoutExercise(order: 1, exercise: bench)
        w1BenchB.workout = w1
        let w1Squat = WorkoutExercise(order: 2, exercise: squat)
        w1Squat.workout = w1
        context.insert(w1BenchA)
        context.insert(w1BenchB)
        context.insert(w1Squat)

        // Middle completed workout (index 1 in descending order): pulldown
        let w2 = Workout(type: .strength, startDate: base.addingTimeInterval(-36 * 3600), endDate: base.addingTimeInterval(-35 * 3600))
        context.insert(w2)
        let w2Pulldown = WorkoutExercise(order: 0, exercise: pulldown)
        w2Pulldown.workout = w2
        context.insert(w2Pulldown)

        // Latest completed workout (index 0 in descending order): bench
        let w3 = Workout(type: .strength, startDate: base.addingTimeInterval(-2 * 3600), endDate: base.addingTimeInterval(-1 * 3600))
        context.insert(w3)
        let w3Bench = WorkoutExercise(order: 0, exercise: bench)
        w3Bench.workout = w3
        context.insert(w3Bench)

        // Active / unfinished workout after w3 (must be ignored)
        let wActive = Workout(type: .strength, startDate: base, endDate: nil)
        context.insert(wActive)
        let wActiveCurl = WorkoutExercise(order: 0, exercise: curl)
        wActiveCurl.workout = wActive
        context.insert(wActiveCurl)

        try context.save()

        // Pass workouts in unsorted order to verify internal descending startDate sorting
        let statsMap = ExercisePickerSectionGrouping.computeTrainingHistoryStats(
            from: [w2, wActive, w1, w3]
        )

        #expect(statsMap[bench.persistentModelID] == ExerciseTrainingHistoryStats(
            trainedSessionCount: 2,
            sessionsSinceLastTrained: 0
        ))
        #expect(statsMap[pulldown.persistentModelID] == ExerciseTrainingHistoryStats(
            trainedSessionCount: 1,
            sessionsSinceLastTrained: 1
        ))
        #expect(statsMap[squat.persistentModelID] == ExerciseTrainingHistoryStats(
            trainedSessionCount: 1,
            sessionsSinceLastTrained: 2
        ))
        #expect(statsMap[curl.persistentModelID] == nil)

        let snapshots = ExercisePickerSectionGrouping.makeSnapshots(
            from: [bench, pulldown, squat, curl],
            trainingStatsByExerciseID: statsMap
        )
        let byName = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.nameEn, $0) })

        let expectedFormat = String(
            localized: "picker.training_history_badge",
            defaultValue: "间隔 %lld 次 · 已练 %lld 次",
            comment: "Exercise picker badge showing workouts since last trained and total trained session count"
        )
        let expectedBench = String(format: expectedFormat, Int64(0), Int64(2))
        let expectedPulldown = String(format: expectedFormat, Int64(1), Int64(1))
        let expectedSquat = String(format: expectedFormat, Int64(2), Int64(1))

        #expect(
            ExercisePickerView.trainingHistoryBadgeText(for: byName["Bench Press"]?.trainingStats)
                == expectedBench
        )
        #expect(
            ExercisePickerView.footerSubtitleText(
                muscleName: "胸",
                stats: byName["Bench Press"]?.trainingStats
            ) == "胸 · \(expectedBench)"
        )
        #expect(
            ExercisePickerView.trainingHistoryBadgeText(for: byName["Lat Pulldown"]?.trainingStats)
                == expectedPulldown
        )
        #expect(
            ExercisePickerView.trainingHistoryBadgeText(for: byName["Back Squat"]?.trainingStats)
                == expectedSquat
        )
        #expect(
            ExercisePickerView.trainingHistoryBadgeText(for: byName["Biceps Curl"]?.trainingStats)
                == nil
        )
        #expect(
            ExercisePickerView.footerSubtitleText(
                muscleName: "臂",
                stats: byName["Biceps Curl"]?.trainingStats
            ) == "臂"
        )
    }

    @Test("Seeded picker preview container includes completed workouts for trained vs untrained contrast")
    func seededPickerContainerHasSampleTrainingHistory() throws {
        let container = ContentViewPreviewFixtures.makeSeededPickerContainer()
        let context = container.mainContext
        let workouts = try context.fetch(FetchDescriptor<Workout>())
        let completedWorkouts = workouts.filter { $0.endDate != nil }
        #expect(completedWorkouts.count == 3)

        let statsMap = ExercisePickerSectionGrouping.computeTrainingHistoryStats(from: workouts)
        #expect(!statsMap.isEmpty)
        let exercises = try context.fetch(FetchDescriptor<Exercise>())
        let trainedCount = exercises.filter { statsMap[$0.persistentModelID] != nil }.count
        let untrainedCount = exercises.filter { statsMap[$0.persistentModelID] == nil }.count
        #expect(trainedCount >= 3)
        #expect(untrainedCount > 0)
    }

    @Test("Persistent filter single-button toggle stays expanded across scroll, card tap, and chip tap until toggled again")
    func persistentSideFilterToggleStaysExpandedAcrossScrollAndTaps() throws {
        var isExpanded = true
        ExercisePickerDockStateMachine.handleScrollInteraction(isSideFilterExpanded: &isExpanded)
        #expect(isExpanded)
        ExercisePickerDockStateMachine.handleCardTap(isSideFilterExpanded: &isExpanded)
        #expect(isExpanded)
        ExercisePickerDockStateMachine.handleChipTap(isSideFilterExpanded: &isExpanded)
        #expect(isExpanded)

        ExercisePickerDockStateMachine.toggleSideFilter(&isExpanded)
        #expect(!isExpanded)
        ExercisePickerDockStateMachine.toggleSideFilter(&isExpanded)
        #expect(isExpanded)

        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile.deletingLastPathComponent().deletingLastPathComponent()
        let pickerURL = repoRoot.appendingPathComponent("VitalStride/Sources/ExercisePicker/ExercisePickerView.swift")
        let source = try String(contentsOf: pickerURL, encoding: .utf8)
        #expect(!source.contains("collapseSideFilter()"))
    }

    @Test("Single-row 4-orb default dock vs search-exclusive expanded dock transitions")
    func dockModeTransitionAndControlVisibility() {
        let defaultEmpty = ExercisePickerDockStateMachine.resolveDockState(
            isSearchExpanded: false,
            searchText: "",
            isSideFilterExpanded: false,
            hasActiveSideFilter: true
        )
        #expect(defaultEmpty.showsCollapsedSearchOrb)
        #expect(!defaultEmpty.showsCompactSearchQueryPill)
        #expect(defaultEmpty.showsFilterToggleOrb)
        #expect(defaultEmpty.showsFilterActiveDot)
        #expect(!defaultEmpty.isFilterToggleHighlighted)
        #expect(defaultEmpty.showsCreateOrb)
        #expect(defaultEmpty.showsConfirmOrb)
        #expect(!defaultEmpty.showsExpandedSearchInput)
        #expect(!defaultEmpty.showsExitSearchOrb)

        let defaultWithQuery = ExercisePickerDockStateMachine.resolveDockState(
            isSearchExpanded: false,
            searchText: "卧推",
            isSideFilterExpanded: true,
            hasActiveSideFilter: true
        )
        #expect(!defaultWithQuery.showsCollapsedSearchOrb)
        #expect(defaultWithQuery.showsCompactSearchQueryPill)
        #expect(defaultWithQuery.showsFilterToggleOrb)
        #expect(!defaultWithQuery.showsFilterActiveDot)
        #expect(defaultWithQuery.isFilterToggleHighlighted)
        #expect(defaultWithQuery.showsCreateOrb)
        #expect(defaultWithQuery.showsConfirmOrb)
        #expect(!defaultWithQuery.showsExpandedSearchInput)
        #expect(!defaultWithQuery.showsExitSearchOrb)

        var searchExpanded = false
        var query = "卧推"
        var debounced = "卧推"

        ExercisePickerDockStateMachine.enterSearch(&searchExpanded)
        #expect(searchExpanded)

        let expandedState = ExercisePickerDockStateMachine.resolveDockState(
            isSearchExpanded: searchExpanded,
            searchText: query,
            isSideFilterExpanded: true,
            hasActiveSideFilter: false
        )
        #expect(!expandedState.showsCreateOrb)
        #expect(!expandedState.showsConfirmOrb)
        #expect(expandedState.showsFilterToggleOrb)
        #expect(expandedState.showsExpandedSearchInput)
        #expect(expandedState.showsExitSearchOrb)

        ExercisePickerDockStateMachine.submitOrExitSearch(&searchExpanded)
        #expect(!searchExpanded)

        let restoredAfterExit = ExercisePickerDockStateMachine.resolveDockState(
            isSearchExpanded: searchExpanded,
            searchText: query,
            isSideFilterExpanded: false,
            hasActiveSideFilter: false
        )
        #expect(restoredAfterExit.showsCompactSearchQueryPill)
        #expect(restoredAfterExit.showsCreateOrb)
        #expect(restoredAfterExit.showsConfirmOrb)

        ExercisePickerDockStateMachine.clearCompactSearchQuery(
            searchText: &query,
            debouncedSearchText: &debounced
        )
        #expect(query.isEmpty)
        #expect(debounced.isEmpty)
    }
    #if canImport(UIKit)
    @Test("Render 4a..4d single-row 4-orb and search-exclusive picker 390x844 snapshots")
    func renderPickerFourVariantSnapshots() async throws {
        let pickerContainer = ContentViewPreviewFixtures.makeSeededPickerContainer()
        for (name, sideExpanded, searchExpanded, query, appearance) in [
            ("picker-4a-default-filter-on-light-390x844.png", true, false, "", ColorScheme.light),
            ("picker-4b-search-expanded-dark-390x844.png", false, true, "卧推", ColorScheme.dark),
            ("picker-4c-default-filter-off-light-390x844.png", false, false, "", ColorScheme.light),
            ("picker-4d-query-pill-restored-dark-390x844.png", false, false, "卧推", ColorScheme.dark)
        ] {
            let picker = ExercisePickerView(
                initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
                initialSideFilterExpanded: sideExpanded,
                initialSearchExpanded: searchExpanded,
                initialSearchText: query,
                onConfirm: { _ in }
            )
            .modelContainer(pickerContainer)
            .preferredColorScheme(appearance)
            .designThemePreview()
            let image = try await TK1SnapshotRenderer.render(
                AnyView(picker),
                size: CGSize(width: 390, height: 844),
                appearance: appearance
            )
            let data = try #require(image.pngData())
            #expect(image.cgImage?.width == 1170)
            #expect(image.cgImage?.height == 2532)
            #expect(data.count > 15_000)
            let output = TK1SnapshotRenderer.outputDirectory
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try data.write(to: output.appendingPathComponent(name), options: .atomic)
            Attachment.record(Array(data), named: name)
        }
    }
    #endif
}

@Suite("ActiveWorkout Decoupled Footer & Layout Demo Variants", .serialized)
@MainActor
struct ActiveWorkoutSnackbarLayoutTests {
    @Test("Round-2 empty workout variants preserve four single-viewport demos")
    func emptyWorkoutVariantsContract() {
        #expect(EmptyWorkoutStageVariant.allCases.count == 4)
        #expect(EmptyWorkoutStageVariant.allCases.map(\.shortCode) == ["V01", "V02", "V03", "V04"])
    }

    @Test("ActiveWorkoutLayoutDemoVariant covers V01..V04 with orthogonal feedback placement")
    func layoutDemoVariantsContract() {
        let variants = ActiveWorkoutLayoutDemoVariant.allCases
        #expect(variants.count == 4)
        #expect(variants.map(\.shortCode) == ["V01", "V02", "V03", "V04"])

        #expect(ActiveWorkoutLayoutDemoVariant.v01CleanStream.usesBottomFeedbackDock)
        #expect(ActiveWorkoutLayoutDemoVariant.v02GlassCockpit.usesBottomFeedbackDock)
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
    @Test("Export TK1 390x844 visual evidence for all redesigned surfaces")
    func exportWorkoutAndPickerSnapshots() async throws {
        let environment = ProcessInfo.processInfo.environment
        let arguments = ProcessInfo.processInfo.arguments
        let argumentDir: String? = if let index = arguments.firstIndex(of: "-VS_WORKOUT_PICKER_SNAPSHOT_DIR"),
                                      arguments.indices.contains(arguments.index(after: index)) {
            arguments[arguments.index(after: index)]
        } else {
            nil
        }
        guard let rawDir = environment["VS_WORKOUT_PICKER_SNAPSHOT_DIR"] ?? argumentDir,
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
        let history = ContentView(initialTab: .workout)
            .modelContainer(historyContainer)
            .environment(\.workoutListSnapshotMode, .populated)
            .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
            .designThemePreview()
        try await export(AnyView(history), name: "tab2-unified-history-calendar-light-390x844.png", appearance: .light)

        let filteredHistoryContainer = ContentViewPreviewFixtures.makeSeededAppContainer()
        let filteredHistory = ContentView(initialTab: .workout)
            .modelContainer(filteredHistoryContainer)
            .environment(\.workoutListSnapshotMode, .populated)
            .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
            .environment(\.workoutListSnapshotSelectedDay, ContentViewPreviewFixtures.referenceDate)
            .preferredColorScheme(.dark)
            .designThemePreview()
        try await export(AnyView(filteredHistory), name: "tab2-unified-history-filtered-dark-390x844.png", appearance: .dark)

        for (name, variant, keyboard, appearance) in [
            ("workout-v02-bottom-cockpit-idle-light-390x844.png", ActiveWorkoutLayoutDemoVariant.v02GlassCockpit, false, ColorScheme.light),
            ("workout-v02-bottom-cockpit-rest-keyboard-dark-390x844.png", ActiveWorkoutLayoutDemoVariant.v02GlassCockpit, true, ColorScheme.dark)
        ] {
            let view = ActiveWorkoutPreview(
                initialVariant: variant,
                initialSimulationAction: keyboard ? .rest60s : .none,
                initialKeyboardVisible: keyboard
            ).preferredColorScheme(appearance).designThemePreview()
            try await export(AnyView(view), name: name, appearance: appearance)
        }

        let focusVariants: [(String, FocusStageLayoutVariant)] = [
            ("focus-v01-giant-chrono-390x844.png", .v01MinimalGiantChrono),
            ("focus-v02-dual-glass-390x844.png", .v02DualGlassCockpit),
            ("focus-v03-kinetic-ring-390x844.png", .v03KineticRingSplit),
            ("focus-v04-swiss-dial-390x844.png", .v04SwissEditorialDial)
        ]
        for (name, focusVariant) in focusVariants {
            let view = ActiveWorkoutPreview(
                largeMode: true,
                initialFocusVariant: focusVariant
            ).designThemePreview()
            try await export(AnyView(view), name: name, appearance: .light)
        }

        let pickerContainer = ContentViewPreviewFixtures.makeSeededPickerContainer()
        for (name, sideExpanded, searchExpanded, query, appearance) in [
            ("picker-4a-default-filter-on-light-390x844.png", true, false, "", ColorScheme.light),
            ("picker-4b-search-expanded-dark-390x844.png", true, true, "卧推", ColorScheme.dark),
            ("picker-4c-default-filter-off-light-390x844.png", false, false, "", ColorScheme.light),
            ("picker-4d-query-pill-restored-dark-390x844.png", false, false, "卧推", ColorScheme.dark)
        ] {
            let picker = ExercisePickerView(
                initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
                initialSideFilterExpanded: sideExpanded,
                initialSearchExpanded: searchExpanded,
                initialSearchText: query,
                onConfirm: { _ in }
            )
            .modelContainer(pickerContainer)
            .preferredColorScheme(appearance)
            .designThemePreview()
            try await export(AnyView(picker), name: name, appearance: appearance)
        }

        UserDefaults.standard.set(WorkoutDisplayMode.tiled.rawValue, forKey: "activeWorkoutDisplayMode")
        let emptyVariants: [(String, EmptyWorkoutStageVariant)] = [
            ("empty-workout-v01-390x844.png", .v01MinimalCenteredHint),
            ("empty-workout-v02-390x844.png", .v02SingleDashedSlot),
            ("empty-workout-v03-390x844.png", .v03CompactMusclePills),
            ("empty-workout-v04-390x844.png", .v04RepeatLastSessionHint)
        ]
        for (name, variant) in emptyVariants {
            let empty = ActiveWorkoutView(source: .blank, emptyStageVariant: variant)
                .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
                .designThemePreview()
            try await export(AnyView(empty), name: name, appearance: .light)
        }
    }
    #endif
}
