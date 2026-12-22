// swiftlint:disable no_hardcoded_chinese
import DesignKit
import os
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

struct ExercisePickerLayoutFrameReporterKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String, CGRect) -> Void)? = nil
}

extension EnvironmentValues {
    var exercisePickerLayoutFrameReporter: (@MainActor (String, CGRect) -> Void)? {
        get { self[ExercisePickerLayoutFrameReporterKey.self] }
        set { self[ExercisePickerLayoutFrameReporterKey.self] = newValue }
    }
}

private let signposter = OSSignposter(subsystem: "com.vitalstride", category: "ExercisePicker")

enum ExercisePickerLayoutVariant: String, CaseIterable, Identifiable, Sendable {
    case v01TopStickyFilterFullWidth
    case v02TopUnifiedMenuContextualDock
    case v03PureTranslucentDualGlass
    case v04SlimRailSplitBottomOrb

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01TopStickyFilterFullWidth: "V01"
        case .v02TopUnifiedMenuContextualDock: "V02"
        case .v03PureTranslucentDualGlass: "V03"
        case .v04SlimRailSplitBottomOrb: "V04"
        }
    }
}

enum ExercisePickerSelectionSource: Equatable, Sendable {
    case muscle
    case filter
    case indexTap
    case indexScrub
}

enum ExercisePickerScrollPhase: Equatable, Sendable {
    case idle
    case userDragging
    case decelerating
    case animating
    case programmatic
}

struct ExercisePickerScrollArbitrator {
    private(set) var selectionGeneration: UInt = 0
    private(set) var scrollPhase: ExercisePickerScrollPhase = .idle
    private(set) var programmaticTarget: ExerciseSection?
    private(set) var programmaticSource: ExercisePickerSelectionSource?
    private(set) var lastSelectedTarget: ExerciseSection?
    private(set) var wasScrollingWhenRequested = false
    private var hasObservedPostRequestPhase = false

    mutating func requestSelection(
        target: ExerciseSection,
        source: ExercisePickerSelectionSource
    ) -> UInt {
        if programmaticTarget == target, programmaticSource == source, scrollPhase == .programmatic {
            return selectionGeneration
        }

        wasScrollingWhenRequested = scrollPhase == .userDragging
            || scrollPhase == .decelerating
            || scrollPhase == .animating
        selectionGeneration &+= 1
        programmaticTarget = target
        programmaticSource = source
        lastSelectedTarget = target
        hasObservedPostRequestPhase = false
        scrollPhase = .programmatic
        return selectionGeneration
    }

    mutating func rearmSelection(
        target: ExerciseSection,
        source: ExercisePickerSelectionSource
    ) -> UInt {
        wasScrollingWhenRequested = scrollPhase == .userDragging
            || scrollPhase == .decelerating
            || scrollPhase == .animating
        selectionGeneration &+= 1
        programmaticTarget = target
        programmaticSource = source
        lastSelectedTarget = target
        hasObservedPostRequestPhase = false
        scrollPhase = .programmatic
        return selectionGeneration
    }

    mutating func updateScrollPhase(_ phase: ScrollPhase, isScrubbing: Bool) {
        let mappedPhase: ExercisePickerScrollPhase
        switch phase {
        case .idle:
            mappedPhase = .idle
        case .tracking, .interacting:
            mappedPhase = .userDragging
        case .decelerating:
            mappedPhase = .decelerating
        case .animating:
            mappedPhase = .animating
        @unknown default:
            mappedPhase = .idle
        }

        if programmaticTarget != nil {
            if mappedPhase == .userDragging, !isScrubbing {
                if hasObservedPostRequestPhase {
                    programmaticTarget = nil
                    programmaticSource = nil
                    lastSelectedTarget = nil
                    scrollPhase = .userDragging
                    return
                }
                hasObservedPostRequestPhase = true
                scrollPhase = .programmatic
                return
            }
            if mappedPhase == .decelerating || mappedPhase == .idle || mappedPhase == .animating {
                hasObservedPostRequestPhase = true
                scrollPhase = .programmatic
                return
            }
        }
        if mappedPhase == .userDragging, !isScrubbing {
            lastSelectedTarget = nil
        }
        scrollPhase = mappedPhase
    }

    func acceptsVisibility(_ section: ExerciseSection) -> Bool {
        guard let programmaticTarget else { return true }
        return programmaticTarget == section
    }

    mutating func settle(generation: UInt) {
        guard generation == selectionGeneration else { return }
        programmaticTarget = nil
        programmaticSource = nil
        scrollPhase = .idle
    }
}

/// MainActor-isolated reference box holding `ExercisePickerScrollArbitrator`
/// so high-frequency `onScrollPhaseChange` callbacks can update scroll phase
/// without invalidating `ExercisePickerView.body` on every scroll frame.
@MainActor
private final class ScrollArbitratorBox {
    var value = ExercisePickerScrollArbitrator()
}

enum FilterAxis: String, CaseIterable, Sendable {
    case muscle
    case equipment
}

struct ExercisePickerDockState: Equatable, Sendable {
    let showsCollapsedSearchOrb: Bool
    let showsCompactSearchQueryPill: Bool
    let showsFilterToggleOrb: Bool
    let isFilterToggleHighlighted: Bool
    let showsFilterActiveDot: Bool
    let showsCreateOrb: Bool
    let showsConfirmOrb: Bool
    let showsExpandedSearchInput: Bool
    let showsExitSearchOrb: Bool
}

enum ExercisePickerDockStateMachine {
    static func resolveDockState(
        isSearchExpanded: Bool,
        searchText: String,
        isSideFilterExpanded: Bool,
        hasActiveSideFilter: Bool
    ) -> ExercisePickerDockState {
        if isSearchExpanded {
            return ExercisePickerDockState(
                showsCollapsedSearchOrb: false,
                showsCompactSearchQueryPill: false,
                showsFilterToggleOrb: true,
                isFilterToggleHighlighted: isSideFilterExpanded,
                showsFilterActiveDot: !isSideFilterExpanded && hasActiveSideFilter,
                showsCreateOrb: false,
                showsConfirmOrb: false,
                showsExpandedSearchInput: true,
                showsExitSearchOrb: true
            )
        }
        let hasQuery = !searchText.isEmpty
        return ExercisePickerDockState(
            showsCollapsedSearchOrb: !hasQuery,
            showsCompactSearchQueryPill: hasQuery,
            showsFilterToggleOrb: true,
            isFilterToggleHighlighted: isSideFilterExpanded,
            showsFilterActiveDot: !isSideFilterExpanded && hasActiveSideFilter,
            showsCreateOrb: true,
            showsConfirmOrb: true,
            showsExpandedSearchInput: false,
            showsExitSearchOrb: false
        )
    }

    static func toggleSideFilter(_ isSideFilterExpanded: inout Bool) {
        isSideFilterExpanded.toggle()
    }

    static func handleScrollInteraction(isSideFilterExpanded: inout Bool) {
        _ = isSideFilterExpanded
    }

    static func handleCardTap(isSideFilterExpanded: inout Bool) {
        _ = isSideFilterExpanded
    }

    static func handleChipTap(isSideFilterExpanded: inout Bool) {
        _ = isSideFilterExpanded
    }

    static func enterSearch(_ isSearchExpanded: inout Bool) {
        isSearchExpanded = true
    }

    static func submitOrExitSearch(_ isSearchExpanded: inout Bool) {
        isSearchExpanded = false
    }

    static func clearCompactSearchQuery(searchText: inout String, debouncedSearchText: inout String) {
        searchText = ""
        debouncedSearchText = ""
    }
}

struct ExercisePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Exercise.nameEn) private var exercises: [Exercise]
    @State private var searchText: String
    @State private var debouncedSearchText: String
    @State private var isSearchExpanded: Bool
    @State private var searchFocusRequestID: Int = 0
    @State private var selectedMuscleGroup: MuscleGroup?
    @State private var selectedEquipmentFilter: Equipment?
    @State private var selectedIDs: Set<PersistentIdentifier> = []
    @State private var selectedExercises: [Exercise] = []
    @State private var selectedCountsByMuscle: [MuscleGroup: Int] = [:]
    @State private var expandedFilterAxis: FilterAxis?
    @State private var isSideFilterExpanded: Bool
    @State private var visibleEquipment: ExerciseSection?
    @State private var presentedSheet: PickerSheet?
    @State private var pendingDeletion: Exercise?
    @State private var saveFailed = false
    @State private var indexHUD: ExerciseSection?
    @State private var draggedEquipment: ExerciseSection?
    /// MY-1338: number of distinct equipment sections the current drag
    /// gesture has visited. Reset on drag start, reported via
    /// `exercisePickerIndexScrubbed(count:)` on drag end, so we can watch
    /// for high-count bursts that indicate the highlight is racing through
    /// neighbours instead of settling on the finger's target.
    @State private var dragScrubCount: Int = 0
    @State private var cachedSnapshots: [ExercisePickerCardSnapshot] = []
    @State private var cachedExercisesByID: [PersistentIdentifier: Exercise] = [:]
    @State private var cachedEquipmentGroups: [(ExerciseSection, [ExercisePickerCardSnapshot])]?
    @State private var cachedAvailableEquipments: [Equipment] = []
    // MY-1249 + MY-1250 reconciliation: MY-1250 previously reset the card-grid
    // scroll to the top on filter/search change by writing `visibleEquipment`
    // and letting `.scrollPosition(id:)` push the offset. MY-1249 removed
    // that binding (its update lag caused the index-bar sync bug), so a
    // dedicated trigger is needed to keep the scroll-reset intent. Bumping
    // this token drives an `.onChange` inside the ScrollViewReader that calls
    // `gridProxy.scrollTo(...)` — decoupling scroll-reset from the (now
    // observation-only) `visibleEquipment` highlight state.
    @State private var scrollResetToken: Int = 0
    // MY-1272: scroll target for the next `scrollResetToken` bump. Search
    // resets always anchor to the first section; muscle-group changes
    // prefer the current `visibleEquipment` when it survives (see
    // `resolveMuscleGroupScrollAnchor`). Captured at the moment the token
    // bumps so the `.onChange(scrollResetToken)` handler picks the correct
    // section without re-deriving intent.
    @State private var pendingScrollAnchor: ExerciseSection?
    @State private var pendingScrollWasMoving = false
    @State private var scrollArbitratorBox = ScrollArbitratorBox()
    @State private var selectionSettleGeneration: UInt = 0
    @State private var didApplyInitialSelections = false

    let selectionMode: SelectionMode
    let layoutVariant: ExercisePickerLayoutVariant
    private let initialSelectedPresetIDs: Set<String>

    private static let searchDebounceNanoseconds: UInt64 = 200_000_000

    enum SelectionMode {
        case single(onSelect: (Exercise) -> Void)
        case multiple(onConfirm: ([Exercise]) -> Void)
    }

    init(
        initialMuscleGroup: MuscleGroup? = nil,
        layoutVariant: ExercisePickerLayoutVariant = .v01TopStickyFilterFullWidth,
        initialExpandedFilterAxis: FilterAxis? = nil,
        initialSideFilterExpanded: Bool = false,
        initialSearchExpanded: Bool = false,
        initialSearchText: String = "",
        onSelect: @escaping (Exercise) -> Void
    ) {
        self.selectionMode = .single(onSelect: onSelect)
        self.layoutVariant = layoutVariant
        self.initialSelectedPresetIDs = []
        self._searchText = State(initialValue: initialSearchText)
        self._debouncedSearchText = State(initialValue: initialSearchText)
        self._isSearchExpanded = State(initialValue: initialSearchExpanded)
        self._selectedMuscleGroup = State(initialValue: initialMuscleGroup)
        self._expandedFilterAxis = State(initialValue: initialExpandedFilterAxis)
        self._isSideFilterExpanded = State(initialValue: initialSideFilterExpanded || initialExpandedFilterAxis != nil)
    }

    init(
        initialSelectedPresetIDs: Set<String> = [],
        layoutVariant: ExercisePickerLayoutVariant = .v01TopStickyFilterFullWidth,
        initialExpandedFilterAxis: FilterAxis? = nil,
        initialSideFilterExpanded: Bool = false,
        initialSearchExpanded: Bool = false,
        initialSearchText: String = "",
        onConfirm: @escaping ([Exercise]) -> Void
    ) {
        self.selectionMode = .multiple(onConfirm: onConfirm)
        self.layoutVariant = layoutVariant
        self.initialSelectedPresetIDs = initialSelectedPresetIDs
        self._searchText = State(initialValue: initialSearchText)
        self._debouncedSearchText = State(initialValue: initialSearchText)
        self._isSearchExpanded = State(initialValue: initialSearchExpanded)
        self._expandedFilterAxis = State(initialValue: initialExpandedFilterAxis)
        self._isSideFilterExpanded = State(initialValue: initialSideFilterExpanded || initialExpandedFilterAxis != nil)
    }

    private var isMultiSelect: Bool {
        if case .multiple = selectionMode { return true }
        return false
    }

    private var equipmentGroups: [(ExerciseSection, [ExercisePickerCardSnapshot])] {
        cachedEquipmentGroups ?? Self.computeSnapshotGroups(
            from: cachedSnapshots.isEmpty
                ? ExercisePickerSectionGrouping.makeSnapshots(
                    from: exercises,
                    trainingStatsByExerciseID: fetchTrainingStatsByExerciseID()
                )
                : cachedSnapshots,
            muscleGroup: selectedMuscleGroup,
            searchText: debouncedSearchText
        )
    }

    private var filteredEquipmentGroups: [(ExerciseSection, [ExercisePickerCardSnapshot])] {
        filteredEquipmentGroups(for: selectedEquipmentFilter)
    }

    private func filteredEquipmentGroups(
        for equipmentFilter: Equipment?
    ) -> [(ExerciseSection, [ExercisePickerCardSnapshot])] {
        guard let equipmentFilter else { return equipmentGroups }
        return equipmentGroups.compactMap { section, snapshots in
            let filtered = snapshots.filter { $0.equipment == equipmentFilter }
            return filtered.isEmpty ? nil : (section, filtered)
        }
    }

    private var availableEquipmentFilters: [Equipment] {
        if cachedEquipmentGroups != nil {
            return cachedAvailableEquipments
        }
        return Self.computeAvailableEquipmentFilters(from: equipmentGroups)
    }

    private static func computeAvailableEquipmentFilters(
        from groups: [(ExerciseSection, [ExercisePickerCardSnapshot])]
    ) -> [Equipment] {
        var seen = Set<Equipment>()
        for (_, items) in groups {
            for item in items {
                seen.insert(item.equipment)
            }
        }
        return Equipment.allCases.filter { seen.contains($0) }
    }

    static nonisolated func computeSnapshotGroups(
        from snapshots: [ExercisePickerCardSnapshot],
        muscleGroup: MuscleGroup?,
        searchText: String
    ) -> [(ExerciseSection, [ExercisePickerCardSnapshot])] {
        ExercisePickerSectionGrouping.groupedSnapshotSections(
            from: snapshots,
            muscleGroup: muscleGroup,
            searchText: searchText
        )
    }

    static nonisolated func computeEquipmentGroups(
        from exercises: [Exercise],
        muscleGroup: MuscleGroup?,
        searchText: String
    ) -> [(ExerciseSection, [Exercise])] {
        ExercisePickerSectionGrouping.groupedSections(
            from: exercises,
            muscleGroup: muscleGroup,
            searchText: searchText
        )
    }

    // Keep existing unlabeled trailing-closure calls resolving to onConfirm.
    @_disfavoredOverload
    init(onSelectMultiple: @escaping ([Exercise]) -> Void) {
        self.selectionMode = .multiple(onConfirm: onSelectMultiple)
        self.layoutVariant = .v01TopStickyFilterFullWidth
        self.initialSelectedPresetIDs = []
        self._searchText = State(initialValue: "")
        self._debouncedSearchText = State(initialValue: "")
        self._isSearchExpanded = State(initialValue: false)
        self._isSideFilterExpanded = State(initialValue: false)
    }

    static nonisolated let gridColumnCount = 2
    static nonisolated let muscleSidebarWidth: CGFloat = 60

    static nonisolated func columnCount(
        dynamicTypeSize: DynamicTypeSize,
        sizeCategory: ContentSizeCategory
    ) -> Int {
        let isAccessibilityLayout = dynamicTypeSize.isAccessibilitySize
            || sizeCategory.isAccessibilityCategory
        return isAccessibilityLayout ? 1 : Self.gridColumnCount
    }

    private var gridColumns: [GridItem] {
        let count = Self.columnCount(
            dynamicTypeSize: dynamicTypeSize,
            sizeCategory: sizeCategory
        )
        return Array(
            repeating: GridItem(.flexible(), spacing: 8),
            count: count
        )
    }

    private var filterGridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
    }

    private var pickerAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.84)
    }

    @ViewBuilder
    private var pickerLayout: some View {
        switch layoutVariant {
        case .v01TopStickyFilterFullWidth:
            exerciseCardGrid
        case .v02TopUnifiedMenuContextualDock:
            exerciseCardGrid
        case .v03PureTranslucentDualGlass:
            VStack(spacing: 0) {
                pickerV03Header
                exerciseCardGridWithDismissMask
            }
        case .v04SlimRailSplitBottomOrb:
            VStack(spacing: 0) {
                pickerV04Header
                exerciseCardGridWithDismissMask
            }
        }
    }

    private var pickerV01Header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                filterTrigger(.muscle)
                filterTrigger(.equipment)
            }
            if let axis = expandedFilterAxis {
                filterDrawer(axis: axis)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(pickerAnimation, value: expandedFilterAxis)
        .accessibilityIdentifier("exercise_picker_v01_top_filters")
    }

    private var pickerV03Header: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                filterTrigger(.equipment, compact: true)
                muscleQuickFilterRow
            }
            if expandedFilterAxis == .equipment {
                filterDrawer(axis: .equipment)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(pickerAnimation, value: expandedFilterAxis)
        .accessibilityIdentifier("exercise_picker_v03_dual_glass_filters")
    }

    private var pickerV04Header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                unifiedSearchField
                compactFilterButton(.muscle)
                compactFilterButton(.equipment)
            }
            .padding(8)
            .background { filterDrawerBackground(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
            if expandedFilterAxis != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "已选筛选", comment: "Selected filter summary"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    selectedFilterSummary
                    filterDrawer(axis: .muscle, includeEquipment: true)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(pickerAnimation, value: expandedFilterAxis)
        .accessibilityIdentifier("exercise_picker_v04_unified_filter_pod")
    }

    @ViewBuilder
    private var sideFilterOverlay: some View {
        if isSideFilterExpanded {
            horizontalExpandedGlassFilterPod
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
        }
    }

    private var pickerFilterToggleOrb: some View {
        Button {
            withAnimation(pickerAnimation) {
                ExercisePickerDockStateMachine.toggleSideFilter(&isSideFilterExpanded)
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(isSideFilterExpanded ? theme.onInteractiveFill : theme.foreground)
                    .background {
                        if isSideFilterExpanded {
                            theme.interactiveFill.clipShape(Circle())
                        } else if reduceTransparency || Self.isRunningUnderXCTest {
                            theme.surface
                                .clipShape(Circle())
                        } else {
                            Color.clear.glassEffect(.regular, in: Circle())
                        }
                    }
                    .overlay {
                        if !isSideFilterExpanded {
                            Circle().strokeBorder(theme.border, lineWidth: 0.75)
                        }
                    }
                if !isSideFilterExpanded && hasActiveSideFilter {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 8, height: 8)
                        .offset(x: -2, y: 2)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 48, height: 48)
        .accessibilityLabel(String(localized: "筛选", comment: "Toggle filters"))
        .accessibilityValue(v02FilterSummary)
        .accessibilityAddTraits(isSideFilterExpanded ? .isSelected : [])
        .accessibilityIdentifier("exercise_picker_side_filter_trigger")
    }

    private var pickerCollapsedSearchTrigger: some View {
        Group {
            if searchText.isEmpty {
                Button {
                    withAnimation(pickerAnimation) {
                        ExercisePickerDockStateMachine.enterSearch(&isSearchExpanded)
                    }
                    searchFocusRequestID &+= 1
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .foregroundStyle(theme.foreground)
                        .background {
                            if reduceTransparency || Self.isRunningUnderXCTest {
                                theme.surface
                                    .clipShape(Circle())
                            } else {
                                Color.clear.glassEffect(.regular, in: Circle())
                            }
                        }
                        .overlay {
                            Circle().strokeBorder(theme.border, lineWidth: 0.75)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(width: 48, height: 48)
                .accessibilityLabel(String(localized: "搜索动作", comment: "Exercise search prompt"))
                .accessibilityIdentifier("exercise_picker_search")
            } else {
                HStack(spacing: 6) {
                    Button {
                        withAnimation(pickerAnimation) {
                            ExercisePickerDockStateMachine.enterSearch(&isSearchExpanded)
                        }
                        searchFocusRequestID &+= 1
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.accent)
                            Text(searchText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.foreground)
                                .lineLimit(1)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 4)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "搜索动作", comment: "Exercise search prompt"))
                    .accessibilityValue(searchText)
                    .accessibilityIdentifier("exercise_picker_search")

                    Button {
                        ExercisePickerDockStateMachine.clearCompactSearchQuery(
                            searchText: &searchText,
                            debouncedSearchText: &debouncedSearchText
                        )
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                            .frame(width: 44, height: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "清除搜索", comment: "Clear search a11y label"))
                    .accessibilityIdentifier("exercise_picker_search_clear")
                }
                .frame(height: 48)
                .background {
                    if reduceTransparency || Self.isRunningUnderXCTest {
                        theme.surface
                            .clipShape(Capsule())
                    } else {
                        Color.clear.glassEffect(.regular, in: Capsule())
                    }
                }
                .overlay {
                    Capsule().strokeBorder(theme.border, lineWidth: 0.75)
                }
                .clipShape(Capsule())
            }
        }
    }

    private var pickerSearchCollapseOrb: some View {
        Button {
            #if canImport(UIKit)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #endif
            withAnimation(pickerAnimation) {
                ExercisePickerDockStateMachine.submitOrExitSearch(&isSearchExpanded)
            }
        } label: {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.bold))
                .frame(width: 48, height: 48)
                .foregroundStyle(theme.foreground)
                .background {
                    if reduceTransparency || Self.isRunningUnderXCTest {
                        theme.surface
                            .clipShape(Circle())
                    } else {
                        Color.clear.glassEffect(.regular, in: Circle())
                    }
                }
                .overlay {
                    Circle().strokeBorder(theme.border, lineWidth: 0.75)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 48, height: 48)
        .accessibilityLabel(String(localized: "取消", comment: "Collapse search button"))
        .accessibilityIdentifier("exercise_picker_search_collapse")
    }

    private var horizontalExpandedGlassFilterPod: some View {
        VStack(spacing: 6) {
            sideFilterRow {
                sideMuscleChip(nil)
                ForEach(MuscleGroup.allCases, id: \.self) { sideMuscleChip($0) }
            }
            sideFilterRow {
                sideEquipmentChip(nil)
                ForEach(sideEquipmentFilters, id: \.self) { sideEquipmentChip($0) }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("exercise_picker_horizontal_filter_pod")
    }

    private func sideFilterRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                content()
            }
            .padding(.vertical, 6)
        }
        .contentMargins(.horizontal, 6, for: .scrollContent)
        .frame(height: 44)
        .background { filterDrawerBackground(shape: Capsule()) }
        .clipShape(Capsule())
    }

    private var sideEquipmentFilters: [Equipment] {
        availableEquipmentFilters.isEmpty ? Equipment.allCases : availableEquipmentFilters
    }

    private var hasActiveSideFilter: Bool {
        selectedMuscleGroup != nil || selectedEquipmentFilter != nil
    }

    private func sideMuscleChip(_ group: MuscleGroup?) -> some View {
        let isSelected = selectedMuscleGroup == group
        let count = matchingMuscleCount(for: group)
        return Button {
            handleMuscleTap(group)
        } label: {
            HStack(spacing: 4) {
                if let group {
                    Image(systemName: group.sfSymbol)
                        .font(.caption2.weight(.semibold))
                }
                Text(group?.localizedName ?? String(localized: "全部", comment: "All muscle groups"))
                    .lineLimit(1)
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                }
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.foreground)
            .background(isSelected ? theme.interactiveFill : theme.inner, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sideEquipmentChip(_ equipment: Equipment?) -> some View {
        let isSelected = selectedEquipmentFilter == equipment
        return Button {
            handleEquipmentFilterTap(equipment)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: equipment?.sfSymbol ?? "square.grid.2x2")
                    .font(.caption2.weight(.semibold))
                Text(equipment?.localizedName ?? String(localized: "全部器械", comment: "All equipment filters"))
                    .lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.foreground)
            .background(isSelected ? theme.interactiveFill : theme.inner, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var muscleQuickFilterRow: some View {
        HStack(spacing: 3) {
            quickMuscleButton(nil)
            ForEach(MuscleGroup.allCases, id: \.self) { quickMuscleButton($0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func quickMuscleButton(_ group: MuscleGroup?) -> some View {
        Button {
            handleMuscleTap(group)
            expandedFilterAxis = nil
        } label: {
            Text(group?.localizedName ?? String(localized: "全部", comment: "All muscle groups"))
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 5)
                .frame(minHeight: 40)
                .foregroundStyle(selectedMuscleGroup == group ? theme.onInteractiveFill : theme.foreground)
                .background(selectedMuscleGroup == group ? theme.interactiveFill : theme.inner, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedMuscleGroup == group ? .isSelected : [])
    }

    private func pickerCreateCircle(size: CGFloat) -> some View {
        Button { presentedSheet = .create } label: {
            Image(systemName: "plus")
                .font(.subheadline.weight(.bold))
                .frame(width: size, height: size)
                .foregroundStyle(theme.foreground)
                .background {
                    if reduceTransparency || Self.isRunningUnderXCTest {
                        theme.surface
                            .clipShape(Circle())
                    } else {
                        Color.clear.glassEffect(.regular, in: Circle())
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: size, height: size)
        .accessibilityLabel(String(localized: "picker.create", comment: "Create custom exercise"))
        .accessibilityIdentifier("exercise_picker_create")
    }

    private func filterTrigger(_ axis: FilterAxis, compact: Bool = false) -> some View {
        let title: String
        let selectedName: String?
        switch axis {
        case .muscle:
            title = String(localized: "部位", comment: "Muscle filter label")
            selectedName = selectedMuscleGroup?.localizedName
        case .equipment:
            title = String(localized: "器械", comment: "Equipment filter label")
            selectedName = selectedEquipmentFilter?.localizedName
        }
        return HStack(spacing: 0) {
            Button {
                toggleFilterAxis(axis)
            } label: {
                HStack(spacing: 5) {
                    if compact, axis == .equipment { Image(systemName: "gearshape.fill") }
                    Text(selectedName.map { compact ? $0 : "\($0)" } ?? "\(title): \(String(localized: "全部", comment: "All filter value"))")
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if selectedName == nil { Image(systemName: "chevron.down").font(.caption2.weight(.bold)) }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, compact ? 9 : 11)
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(selectedName == nil ? theme.foreground : theme.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if selectedName != nil {
                Button {
                    resetFilter(axis)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除筛选", comment: "Clear filter"))
            }
        }
        .background(
            selectedName == nil ? theme.inner : theme.accent.opacity(0.14),
            in: Capsule()
        )
        .overlay { Capsule().strokeBorder(theme.border, lineWidth: 0.75) }
        .accessibilityIdentifier("exercise_picker_filter_\(axis.rawValue)")
    }

    private func compactFilterButton(_ axis: FilterAxis) -> some View {
        let label: String
        switch axis {
        case .muscle: label = selectedMuscleGroup?.localizedName ?? String(localized: "部位", comment: "Muscle filter label")
        case .equipment: label = selectedEquipmentFilter?.localizedName ?? String(localized: "器械", comment: "Equipment filter label")
        }
        return Button {
            toggleFilterAxis(axis)
        } label: {
            HStack(spacing: 3) {
                Text(label).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .frame(minHeight: 40)
            .foregroundStyle(expandedFilterAxis == axis ? theme.accent : theme.foreground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(theme.inner, in: Capsule())
        .accessibilityIdentifier("exercise_picker_v04_\(axis.rawValue)")
    }

    private var unifiedSearchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(String(localized: "搜索动作", comment: "Exercise search prompt"), text: $searchText)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .accessibilityIdentifier("exercise_picker_search_field")
        }
        .frame(maxWidth: .infinity, minHeight: 40)
    }

    private var selectedFilterSummary: some View {
        HStack(spacing: 6) {
            if let group = selectedMuscleGroup { filterSummaryTag(group.localizedName) }
            if let equipment = selectedEquipmentFilter { filterSummaryTag(equipment.localizedName) }
            if selectedMuscleGroup == nil && selectedEquipmentFilter == nil {
                Text(String(localized: "未选择筛选", comment: "No filters selected"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filterSummaryTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme.accent.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func filterDrawer(axis: FilterAxis, includeEquipment: Bool = false) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                filterDrawerTitle(axis == .muscle ? String(localized: "目标部位", comment: "Muscle filter section") : String(localized: "器械类型", comment: "Equipment filter section"))
                if axis == .muscle {
                    muscleFilterGrid
                } else {
                    equipmentFilterGrid
                }
                if includeEquipment {
                    filterDrawerTitle(String(localized: "器械类型", comment: "Equipment filter section"))
                    equipmentFilterGrid
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 360)
        .background { filterDrawerBackground(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
        .clipped()
        .accessibilityIdentifier("exercise_picker_\(axis.rawValue)_drawer")
    }

    private func filterDrawerTitle(_ title: String) -> some View {
        Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
    }

    private var muscleFilterGrid: some View {
        LazyVGrid(columns: filterGridColumns, spacing: 8) {
            filterMuscleCell(nil)
            ForEach(MuscleGroup.allCases, id: \.self) { filterMuscleCell($0) }
        }
    }

    private var equipmentFilterGrid: some View {
        LazyVGrid(columns: filterGridColumns, spacing: 8) {
            filterEquipmentCell(nil)
            ForEach(Equipment.allCases, id: \.self) { filterEquipmentCell($0) }
        }
    }

    private func filterMuscleCell(_ group: MuscleGroup?) -> some View {
        let isSelected = selectedMuscleGroup == group
        let count = group.map { matchingMuscleCount(for: $0) } ?? matchingMuscleCount(for: nil)
        return Button {
            handleMuscleTap(group)
            expandedFilterAxis = nil
        } label: {
            VStack(spacing: 2) {
                Text(group?.localizedName ?? String(localized: "全部部位", comment: "All muscle groups"))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("\(count)").font(.caption2.monospacedDigit().weight(.bold))
            }
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 40)
            .padding(.vertical, 2)
            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.foreground)
            .background(isSelected ? theme.interactiveFill : theme.inner, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(String(localized: "picker.selected.count \(count)", comment: "Matching exercise count"))
    }

    private func filterEquipmentCell(_ equipment: Equipment?) -> some View {
        let isSelected = selectedEquipmentFilter == equipment
        let count = matchingEquipmentCount(for: equipment)
        return Button {
            handleEquipmentFilterTap(equipment)
            expandedFilterAxis = nil
        } label: {
            VStack(spacing: 2) {
                Image(systemName: equipment?.sfSymbol ?? "square.grid.2x2")
                    .font(.caption.weight(.semibold))
                Text(equipment?.localizedName ?? String(localized: "全部器械", comment: "All equipment filters"))
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            .font(.caption2.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 40)
            .padding(.vertical, 2)
            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.foreground)
            .background(isSelected ? theme.interactiveFill : theme.inner, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(String(localized: "picker.selected.count \(count)", comment: "Matching exercise count"))
    }

    private func filterDrawerBackground<S: Shape>(shape: S) -> some View {
        Group {
            if reduceTransparency {
                theme.surface
            } else if Self.isRunningUnderXCTest {
                theme.surface
            } else {
                Color.clear.glassEffect(.regular, in: shape)
            }
        }
        .overlay { shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.75) }
    }

    private func matchingMuscleCount(for group: MuscleGroup?) -> Int {
        cachedSnapshots.filter { snapshot in
            (group == nil || snapshot.muscleGroup == group)
                && (selectedEquipmentFilter == nil || snapshot.equipment == selectedEquipmentFilter)
        }.count
    }

    private func matchingEquipmentCount(for equipment: Equipment?) -> Int {
        cachedSnapshots.filter { snapshot in
            (equipment == nil || snapshot.equipment == equipment)
                && (selectedMuscleGroup == nil || snapshot.muscleGroup == selectedMuscleGroup)
        }.count
    }

    private func toggleFilterAxis(_ axis: FilterAxis) {
        withAnimation(pickerAnimation) {
            expandedFilterAxis = expandedFilterAxis == axis ? nil : axis
        }
    }

    private func resetFilter(_ axis: FilterAxis) {
        switch axis {
        case .muscle: handleMuscleTap(nil)
        case .equipment: handleEquipmentFilterTap(nil)
        }
    }

    private func resetAllFilters() {
        selectedMuscleGroup = nil
        selectedEquipmentFilter = nil
        expandedFilterAxis = nil
        scrollResetToken &+= 1
    }

    private var exerciseCardGridWithDismissMask: some View {
        exerciseCardGrid.overlay {
            if expandedFilterAxis != nil {
                Color.black.opacity(0.06)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(pickerAnimation) { expandedFilterAxis = nil }
                    }
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        NavigationStack {
            pickerLayout
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvas.ignoresSafeArea())
                .modifier(FloatingPanelAttachment(panel: floatingSearchAndFilterPanel))
            .navigationTitle(String(localized: "选择动作", comment: "Exercise picker navigation title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消", comment: "Cancel button")) { dismiss() }
                        .foregroundStyle(theme.foreground)
                }
            }
            .sheet(item: $presentedSheet) { sheet in
                switch sheet {
                case .create:
                    PickerExerciseEditor(exercise: nil, initialGroup: selectedMuscleGroup) { refreshGroups() }
                case .edit(let exercise):
                    PickerExerciseEditor(exercise: exercise, initialGroup: nil) { refreshGroups() }
                case .detail(let exercise):
                    exerciseDetail(exercise)
                }
            }
            .confirmationDialog(String(localized: "picker.delete.title", comment: "Delete custom exercise confirmation"),
                                isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
                Button(String(localized: "picker.delete", comment: "Delete custom exercise"), role: .destructive) {
                    if let exercise = pendingDeletion { deleteCustomExercise(exercise) }
                    pendingDeletion = nil
                }
            } message: {
                Text(String(localized: "picker.delete.message", comment: "Delete custom exercise explanation"))
            }
            .alert(String(localized: "picker.save.failed", comment: "Exercise save failure"), isPresented: $saveFailed) {
                Button(String(localized: "picker.ok", comment: "Dismiss exercise error"), role: .cancel) {}
            }
            .onAppear { rebuildSnapshotCatalog() }
            .task(id: indexHUD) {
                guard indexHUD != nil else { return }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                indexHUD = nil
            }
            .task(id: selectionSettleGeneration) {
                guard scrollArbitratorBox.value.programmaticTarget != nil else { return }
                guard draggedEquipment == nil else { return }
                let generation = selectionSettleGeneration
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                guard draggedEquipment == nil else { return }
                scrollArbitratorBox.value.settle(generation: generation)
            }
            .onChange(of: exercises.count) { _, _ in
                rebuildSnapshotCatalog()
            }
            .onChange(of: selectedMuscleGroup) { _, newGroup in
                let snapshots = cachedSnapshots.isEmpty
                    ? ExercisePickerSectionGrouping.makeSnapshots(
                        from: exercises,
                        trainingStatsByExerciseID: fetchTrainingStatsByExerciseID()
                    )
                    : cachedSnapshots
                let newGroups = Self.computeSnapshotGroups(
                    from: snapshots,
                    muscleGroup: newGroup,
                    searchText: debouncedSearchText
                )
                cachedEquipmentGroups = newGroups
                cachedAvailableEquipments = Self.computeAvailableEquipmentFilters(from: newGroups)
                // MY-1272: on muscle-group change, prefer scrolling to the
                // user's currently-visible equipment section when it
                // survives the filter. Falls back to the first section of
                // the new list (preserving the MY-1250 fallback) when the
                // equipment is gone. See `resolveMuscleGroupScrollAnchor`.
                let anchor = Self.resolveMuscleGroupScrollAnchor(
                    previouslyVisible: visibleEquipment,
                    in: newGroups.map(\.0)
                )
                visibleEquipment = anchor
                if let anchor {
                    selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: anchor, source: .muscle)
                    pendingScrollWasMoving = true
                }
                pendingScrollAnchor = anchor
                scrollResetToken &+= 1
            }
            .onChange(of: selectedEquipmentFilter) { _, newFilter in
                let newGroups = filteredEquipmentGroups(for: newFilter)
                let anchor = newGroups.first?.0
                visibleEquipment = anchor
                if let anchor {
                    selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: anchor, source: .filter)
                    pendingScrollWasMoving = true
                }
                pendingScrollAnchor = anchor
                scrollResetToken &+= 1
            }
            .onChange(of: debouncedSearchText) { _, newText in
                let snapshots = cachedSnapshots.isEmpty
                    ? ExercisePickerSectionGrouping.makeSnapshots(
                        from: exercises,
                        trainingStatsByExerciseID: fetchTrainingStatsByExerciseID()
                    )
                    : cachedSnapshots
                let newGroups = Self.computeSnapshotGroups(
                    from: snapshots,
                    muscleGroup: selectedMuscleGroup,
                    searchText: newText
                )
                cachedEquipmentGroups = newGroups
                cachedAvailableEquipments = Self.computeAvailableEquipmentFilters(from: newGroups)
                // MY-1272: search-driven content changes keep the historical
                // "reset to first section" behavior — the user changed
                // intent, so returning to the top is correct (search bar +
                // parent MY-1271 acceptance criteria explicitly preserve
                // this path). MY-1259: routed through
                // `resolveSearchScrollAnchor` so the policy (including
                // empty-result `nil`) is directly testable, mirroring the
                // muscle-group path.
                let anchor = Self.resolveSearchScrollAnchor(
                    in: newGroups.map(\.0)
                )
                visibleEquipment = anchor
                if let anchor {
                    selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: anchor, source: .filter)
                    pendingScrollWasMoving = true
                }
                pendingScrollAnchor = anchor
                scrollResetToken &+= 1
            }
            .task(id: searchText) {
                let pending = searchText
                if pending == debouncedSearchText { return }
                try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
                if Task.isCancelled { return }
                debouncedSearchText = pending
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvas.ignoresSafeArea())
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    }

    private func fetchTrainingStatsByExerciseID() -> [PersistentIdentifier: ExerciseTrainingHistoryStats] {
        do {
            let workouts = try modelContext.fetch(FetchDescriptor<Workout>())
            return ExercisePickerSectionGrouping.computeTrainingHistoryStats(from: workouts)
        } catch {
            return [:]
        }
    }

    private func rebuildSnapshotCatalog() {
        let statsMap = fetchTrainingStatsByExerciseID()
        let snapshots = ExercisePickerSectionGrouping.makeSnapshots(
            from: exercises,
            trainingStatsByExerciseID: statsMap
        )
        var byID: [PersistentIdentifier: Exercise] = [:]
        byID.reserveCapacity(exercises.count)
        for exercise in exercises {
            byID[exercise.persistentModelID] = exercise
        }
        cachedSnapshots = snapshots
        cachedExercisesByID = byID
        if !didApplyInitialSelections, !initialSelectedPresetIDs.isEmpty, !exercises.isEmpty {
            didApplyInitialSelections = true
            for exercise in exercises {
                if let presetId = exercise.presetId, initialSelectedPresetIDs.contains(presetId) {
                    let id = exercise.persistentModelID
                    if selectedIDs.insert(id).inserted {
                        selectedExercises.append(exercise)
                        selectedCountsByMuscle[exercise.muscleGroup, default: 0] += 1
                    }
                }
            }
        }
        let groups = Self.computeSnapshotGroups(
            from: snapshots,
            muscleGroup: selectedMuscleGroup,
            searchText: debouncedSearchText
        )
        cachedEquipmentGroups = groups
        cachedAvailableEquipments = Self.computeAvailableEquipmentFilters(from: groups)
    }

    private func refreshGroups() {
        rebuildSnapshotCatalog()
    }

    private func handleMuscleTap(_ group: MuscleGroup?) {
        guard selectedMuscleGroup == group else {
            selectedMuscleGroup = group
            return
        }

        let groups = equipmentGroups
        let anchor = Self.resolveMuscleGroupScrollAnchor(
            previouslyVisible: visibleEquipment,
            in: groups.map(\.0)
        )
        visibleEquipment = anchor
        pendingScrollAnchor = anchor
        if let anchor {
            selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: anchor, source: .muscle)
            pendingScrollWasMoving = scrollArbitratorBox.value.wasScrollingWhenRequested
        }
        scrollResetToken &+= 1
    }

    private func handleEquipmentFilterTap(_ value: Equipment?) {
        guard selectedEquipmentFilter == value else {
            selectedEquipmentFilter = value
            return
        }

        let groups = filteredEquipmentGroups(for: value)
        let anchor = groups.first?.0
        visibleEquipment = anchor
        pendingScrollAnchor = anchor
        if let anchor {
            selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: anchor, source: .filter)
            pendingScrollWasMoving = scrollArbitratorBox.value.wasScrollingWhenRequested
        }
        scrollResetToken &+= 1
    }

    static nonisolated let panelHorizontalInset: CGFloat = 12
    static nonisolated let floatingPanelCornerRadius: CGFloat = 22
    // Retained for clients checking the historical search hit-target contract.
    static nonisolated let collapsedSearchDiameter: CGFloat = 44

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private var floatingSearchAndFilterPanel: some View {
        Group {
            switch layoutVariant {
            case .v01TopStickyFilterFullWidth, .v03PureTranslucentDualGlass:
                pickerSplitBottomDock
            case .v02TopUnifiedMenuContextualDock:
                pickerV02BottomDock
            case .v04SlimRailSplitBottomOrb:
                pickerOrbDock
            }
        }
        .padding(.horizontal, Self.panelHorizontalInset)
        .padding(.bottom, 8)
    }

    private var pickerSplitBottomDock: some View {
        VStack(alignment: .leading, spacing: 8) {
            sideFilterOverlay
            HStack(spacing: 10) {
                if isSearchExpanded {
                    pickerFilterToggleOrb
                    ExercisePickerSearchField(
                        text: $searchText,
                        isSearchExpanded: $isSearchExpanded,
                        focusRequestID: searchFocusRequestID
                    )
                    .frame(maxWidth: .infinity)
                    pickerSearchCollapseOrb
                } else {
                    pickerCollapsedSearchTrigger
                    pickerFilterToggleOrb
                    Spacer(minLength: 0)
                    pickerCreateCircle(size: 48)
                    pickerConfirmOrb
                }
            }
            .frame(height: 48)
        }
        .animation(pickerAnimation, value: isSideFilterExpanded)
        .animation(pickerAnimation, value: isSearchExpanded)
    }

    private var pickerOrbDock: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            pickerCreateCircle(size: 48)
            pickerConfirmOrb
        }
        .frame(height: 48)
    }

    private var pickerConfirmOrb: some View {
        Button(action: confirmSelection) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(selectedIDs.isEmpty ? theme.tertiaryForeground : theme.foreground)
                    .background {
                        if reduceTransparency || Self.isRunningUnderXCTest {
                            theme.surface
                                .clipShape(Circle())
                        } else {
                            Color.clear.glassEffect(.regular, in: Circle())
                        }
                    }
                if !selectedIDs.isEmpty {
                    Text("\(selectedIDs.count)")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(theme.onInteractiveFill)
                        .padding(4)
                        .background(theme.interactiveFill, in: Circle())
                        .offset(x: 2, y: -2)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 48, height: 48)
        .disabled(isMultiSelect && selectedIDs.isEmpty)
        .accessibilityLabel(String(localized: "picker.done", comment: "Confirm exercise selection"))
        .accessibilityValue(String(localized: "picker.selected.count \(selectedIDs.count)", comment: "Selected exercise count"))
        .accessibilityIdentifier("exercise_picker_confirm")
    }

    private var pickerV02BottomDock: some View {
        VStack(spacing: 8) {
            if expandedFilterAxis != nil {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(localized: "筛选动作", comment: "Filter exercises"))
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Button(String(localized: "重置筛选", comment: "Reset filters")) { resetAllFilters() }
                            .font(.caption.weight(.semibold))
                    }
                    filterDrawer(axis: .muscle, includeEquipment: true)
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(pickerAnimation) { expandedFilterAxis = nil }
                        } label: {
                            Text(
                                String(
                                    format: String(localized: "查看 %lld 个动作", comment: "Show filtered exercise count"),
                                    Int64(filteredExerciseCount)
                                )
                            )
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 40)
                                .foregroundStyle(theme.onInteractiveFill)
                                .background(theme.interactiveFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background { filterDrawerBackground(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
                .clipped()
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                ExercisePickerSearchField(
                    text: $searchText,
                    isSearchExpanded: $isSearchExpanded,
                    focusRequestID: searchFocusRequestID
                )
                    .frame(maxWidth: .infinity)
                Button {
                    toggleFilterAxis(.muscle)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text(v02FilterSummary)
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .foregroundStyle(expandedFilterAxis == nil ? theme.foreground : theme.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(theme.inner, in: Capsule())
                .accessibilityLabel(String(localized: "筛选", comment: "Open filters"))
                pickerCreateCircle(size: 44)
                pickerConfirmOrb
            }
        }
        .animation(pickerAnimation, value: expandedFilterAxis)
    }

    private var v02FilterSummary: String {
        switch (selectedMuscleGroup, selectedEquipmentFilter) {
        case let (muscle?, equipment?): return "\(muscle.localizedName) · \(equipment.localizedName)"
        case let (muscle?, nil): return muscle.localizedName
        case let (nil, equipment?): return equipment.localizedName
        case (nil, nil): return String(localized: "筛选", comment: "Filter button")
        }
    }

    private var filteredExerciseCount: Int {
        filteredEquipmentGroups.reduce(0) { $0 + $1.1.count }
    }

    private var pickerConfirmCapsule: some View {
        Button(action: confirmSelection) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                Text(String(localized: "picker.done", comment: "Confirm exercise selection"))
                Text("\(selectedIDs.count)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.accent.opacity(0.16), in: Capsule())
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.foreground)
        .background { glassPanelBackground }
        .accessibilityIdentifier("exercise_picker_confirm")
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.84), value: selectedIDs.count)
    }

    private func confirmSelection() {
        if case .multiple(let onConfirm) = selectionMode {
            signposter.emitEvent("exercise_picker_confirm", "count=\(selectedIDs.count)")
            onConfirm(selectedExercises)
        }
        dismiss()
    }

    private var glassPanelBackground: some View {
        Color.primary.opacity(0.07)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }

    private var equipmentFilterRail: some View {
        equipmentFilterGrid
            .padding(10)
            .background { filterDrawerBackground(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("exercise_picker_equipment_filter_grid")
    }

    private var muscleSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                muscleButton(nil)
                ForEach(MuscleGroup.allCases, id: \.self) { muscleButton($0) }
            }.padding(.vertical, 10)
        }
        .frame(width: Self.muscleSidebarWidth)
        .contentMargins(.bottom, 76, for: .scrollContent)
        .background(theme.canvas)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(theme.border)
                .frame(width: 0.5)
        }
        .accessibilityIdentifier("exercise_picker_muscle_sidebar")
    }

    private func muscleButton(_ group: MuscleGroup?) -> some View {
        let selected = selectedMuscleGroup == group
        let count = group.map { selectedCountsByMuscle[$0, default: 0] } ?? selectedIDs.count
        let label = group?.localizedName ?? String(localized: "全部", comment: "All muscle groups")
        return Button {
            handleMuscleTap(group)
        } label: {
            muscleButtonLabel(label: label, selected: selected, count: count)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel(label)
        .accessibilityValue(String(localized: "picker.selected.count \(count)", comment: "Selected exercise count in muscle group"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func muscleButtonLabel(label: String, selected: Bool, count: Int) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.caption.weight(selected ? .bold : .medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: false)
            if count > 0 {
                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(theme.onInteractiveFill)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 16)
                    .background(theme.interactiveFill, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .foregroundStyle(selected ? theme.accent : theme.secondaryForeground)
        .background(
            selected ? theme.accent.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(alignment: .leading) {
            Capsule()
                .fill(selected ? theme.accent : Color.clear)
                .frame(width: 3, height: 18)
                .padding(.leading, 2)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func exerciseContextMenu(_ exercise: Exercise) -> some View {
        Button(String(localized: "picker.details", comment: "Exercise details"), systemImage: "info.circle") {
            presentedSheet = .detail(exercise)
        }
        Button(String(localized: "picker.select", comment: "Choose or toggle exercise"), systemImage: "checkmark.circle") {
            handleCardTap(exercise)
        }
        if exercise.isCustom {
            Button(String(localized: "picker.edit", comment: "Edit custom exercise"), systemImage: "pencil") {
                presentedSheet = .edit(exercise)
            }
            Button(String(localized: "picker.delete", comment: "Delete custom exercise"), systemImage: "trash", role: .destructive) {
                pendingDeletion = exercise
            }
            .disabled(!PickerExerciseEditor.canDelete(exercise))
        }
    }

    private func exerciseDetail(_ exercise: Exercise) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section {
                        HStack {
                            Spacer(minLength: 0)
                            ExerciseAnimatedThumbnailView(
                                mediaKey: exercise.mediaKey,
                                size: 180,
                                cornerRadius: 20,
                                fallbackSystemImage: exercise.muscleGroup.sfSymbol
                            )
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(Color.clear)
                    }
                    Section {
                        LabeledContent(String(localized: "picker.name.en", comment: "English exercise name"), value: exercise.nameEn)
                        LabeledContent(String(localized: "picker.name.zh", comment: "Chinese exercise name"), value: exercise.nameZh)
                        LabeledContent(String(localized: "picker.muscle", comment: "Exercise muscle group"), value: exercise.muscleGroup.localizedName)
                        LabeledContent(String(localized: "picker.equipment", comment: "Exercise equipment"), value: exercise.equipment.localizedName)
                    }
                    if !exercise.primaryMuscles.isEmpty {
                        Section {
                            ForEach(exercise.primaryMuscles, id: \.self) {
                                Text(MuscleTranslation.chineseName(for: $0))
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(theme.canvas)
                Button {
                    presentedSheet = nil
                    handleCardTap(exercise)
                } label: {
                    Text(String(localized: "picker.select", comment: "Select exercise"))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(theme.onInteractiveFill)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(theme.interactiveFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(theme.canvas)
            }
            .navigationTitle(ExerciseLocalization.displayName(for: exercise))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "picker.done", comment: "Close exercise details")) { presentedSheet = nil }
                }
            }
        }
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    }

    private func deleteCustomExercise(_ exercise: Exercise) {
        guard PickerExerciseEditor.canDelete(exercise) else { return }
        let id = exercise.persistentModelID
        let muscle = exercise.muscleGroup
        modelContext.delete(exercise)
        do {
            try modelContext.save()
            if selectedIDs.remove(id) != nil {
                selectedExercises.removeAll { $0.persistentModelID == id }
                let nextCount = (selectedCountsByMuscle[muscle] ?? 1) - 1
                selectedCountsByMuscle[muscle] = nextCount > 0 ? nextCount : nil
            }
            refreshGroups()
        } catch {
            modelContext.insert(exercise)
            saveFailed = true
        }
    }

    // MARK: - Card Grid
    //
    // Horizontal insets are invariant across index-bar visibility so switching
    // muscle groups between multi-section and single-section states never
    // reflows `LazyVGrid` column widths, while reserving a fixed trailing lane
    // (`cardGridTrailingInset = 46pt`, matching `EquipmentIndexBar.hitWidth + 2pt`)
    // so `EquipmentIndexBar`'s 44pt hit zone never overlaps column-2 exercise cards.
    static nonisolated let cardGridHorizontalInset: CGFloat = 12
    static nonisolated let cardGridVerticalInset: CGFloat = 16
    static nonisolated let cardGridColumnSpacing: CGFloat = 8
    static nonisolated let indexBarTrailingPadding: CGFloat = 2
    static nonisolated let cardGridIndexBarReserve: CGFloat = EquipmentIndexBar.hitWidth + indexBarTrailingPadding - cardGridHorizontalInset
    static nonisolated let sectionPreviewTrailingOffset: CGFloat = EquipmentIndexBar.hitWidth + 4

    /// Leading inset used by the card grid (`12pt`), independent of index-bar visibility.
    static nonisolated func cardGridLeadingInset(showsIndexBar _: Bool) -> CGFloat {
        cardGridHorizontalInset
    }

    /// Trailing inset used by the card grid (`34pt`), invariant across
    /// `showsIndexBar` transitions so column-2 cards clear `EquipmentIndexBar`
    /// (`44pt` hit zone + `2pt` trailing padding = `46pt`) without overlap or
    /// horizontal reflow.
    static nonisolated func cardGridTrailingInset(showsIndexBar _: Bool) -> CGFloat {
        cardGridHorizontalInset + cardGridIndexBarReserve
    }

    /// Leftmost X coordinate of `EquipmentIndexBar`'s interactive 44pt hit frame
    /// inside a container of width `containerWidth`.
    static nonisolated func equipmentIndexBarHitMinX(containerWidth: CGFloat) -> CGFloat {
        containerWidth - EquipmentIndexBar.hitWidth - indexBarTrailingPadding
    }

    /// Rightmost X coordinate of the card grid inside a container of width `containerWidth`.
    static nonisolated func cardGridContentMaxX(containerWidth: CGFloat, showsIndexBar: Bool) -> CGFloat {
        containerWidth - cardGridTrailingInset(showsIndexBar: showsIndexBar)
    }

    /// Single-select hides selection indicators completely; multi-select displays
    /// the corner checkmark badge only on selected cards.
    static nonisolated func showsSelectionIndicator(isMultiSelect: Bool) -> Bool {
        isMultiSelect
    }

    /// Width available to the `LazyVGrid` columns after the fixed horizontal
    /// insets are removed from `containerWidth`. Must be invariant across
    /// `showsIndexBar` transitions.
    static nonisolated func cardGridAvailableWidth(containerWidth: CGFloat, showsIndexBar: Bool) -> CGFloat {
        let used = cardGridLeadingInset(showsIndexBar: showsIndexBar)
            + cardGridTrailingInset(showsIndexBar: showsIndexBar)
        return max(0, containerWidth - used)
    }

    /// Width of the text column inside a standard 2-column `ExerciseCard`
    /// for a given `containerWidth`, accounting for insets, column spacing,
    /// full-bleed media width, divider, and horizontal text padding.
    static nonisolated func cardTextColumnWidth(containerWidth: CGFloat, showsIndexBar: Bool) -> CGFloat {
        let available = cardGridAvailableWidth(containerWidth: containerWidth, showsIndexBar: showsIndexBar)
        let cardWidth = (available - cardGridColumnSpacing) / CGFloat(gridColumnCount)
        return max(0, cardWidth - ExerciseCard.mediaBleedWidth - (ExerciseCard.textHorizontalPadding * 2))
    }

    /// MY-1418/MY-1419: the grid keeps a SINGLE `ScrollView` mounted for both
    /// the populated and the zero-result state; only the *content* inside it
    /// swaps. Previously this was an
    /// `if equipmentGroups.isEmpty { emptyState } else { ScrollView { … } }`
    /// pair of mutually exclusive subtrees, so filtering the search down to
    /// zero matches tore the whole `ScrollView` — and with it the
    /// `.scrollDismissesKeyboard(.immediately)` modifier below — out of the
    /// hierarchy. UIKit resigned the search field's first responder as part
    /// of that teardown, dismissing the keyboard without the user ever
    /// making a drag gesture. Keeping the container stable means
    /// `.scrollDismissesKeyboard` only ever fires for its documented reason
    /// (a user drag), so a query that matches nothing now leaves the search
    /// field focused and the keyboard up while the user keeps editing.
    private var exerciseCardGrid: some View {
        let groups = filteredEquipmentGroups
        let equipments = groups.map { $0.0 }
        let showsIndexBar = equipments.count >= 2
        return ScrollViewReader { gridProxy in
            ScrollView {
                if groups.isEmpty {
                    // Sized to the scroll container so the placeholder
                    // stays vertically centred exactly as it did when
                    // it was the grid's direct child, while remaining
                    // a scrollable target — a user drag over the empty
                    // state remains scrollable without a gesture recognizer.
                    emptyState
                        .frame(maxWidth: .infinity)
                        .containerRelativeFrame(.vertical)
                } else {
                    // Single-layer virtualization: render all equipment
                    // sections inside ONE top-level `LazyVGrid` using
                    // `Section(header:)` rather than an outer `VStack`
                    // wrapping 17 nested `LazyVGrid` containers or a
                    // nested `LazyVStack` + `LazyVGrid`.
                    LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 8) {
                        ForEach(Array(groups.enumerated()), id: \.element.0) { sectionIndex, group in
                            let equipment = group.0
                            let items = group.1
                            Section {
                                ForEach(items) { snapshot in
                                    ExerciseCard(
                                        snapshot: snapshot,
                                        isSelected: selectedIDs.contains(snapshot.id),
                                        showsSelectionIndicator: Self.showsSelectionIndicator(isMultiSelect: isMultiSelect)
                                    ) {
                                        handleCardTap(snapshot)
                                    }
                                    .equatable()
                                    .contextMenu {
                                        if let exercise = cachedExercisesByID[snapshot.id] {
                                            exerciseContextMenu(exercise)
                                        }
                                    }
                                }
                            } header: {
                                equipmentSectionHeader(
                                    equipment: equipment,
                                    count: items.count,
                                    isFirst: sectionIndex == 0
                                )
                                .id(equipment)
                            }
                        }
                    }
                    .padding(.vertical, Self.cardGridVerticalInset)
                    .padding(.leading, Self.cardGridLeadingInset(showsIndexBar: showsIndexBar))
                    .padding(.trailing, Self.cardGridTrailingInset(showsIndexBar: showsIndexBar))
                    .scrollTargetLayout()
                }
            }
            // Short search results and the empty state must still
            // accept drags when their content fits in the viewport.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas.ignoresSafeArea())
            .scrollBounceBehavior(.always)
            // Keep the last row clear of the bottom dock without letting the
            // overlay participate in scroll layout or safe-area resolution.
            .contentMargins(.bottom, isSideFilterExpanded ? 156 : 76, for: .scrollContent)
            // MY-1272: keep the search field mounted while the
            // scroll phase callback dismisses keyboard focus.
            .scrollDismissesKeyboard(.immediately)
            // MY-1249: use onScrollTargetVisibilityChange (iOS 18) instead
            // of .scrollPosition(id:anchor:.top) — the latter's binding
            // updates lagged during finger scroll with lazy sections, so
            // the right-side index bar highlight fell out of sync.
            //
            // Threshold MUST stay low (see `visibilityThreshold`). Each
            // scroll target is a whole equipment section, and sections
            // can be viewport-taller (dumbbell alone has ≥200 exercises);
            // the default 0.5 threshold would omit any section that never
            // reaches 50% visibility, hiding the actual top-visible
            // section from `visibleIds`. Locked by
            // `ExercisePickerIndexSyncTests.visibilityThresholdIsLowEnoughForTallSections`.
            .onScrollTargetVisibilityChange(
                idType: ExerciseSection.self,
                threshold: Self.visibilityThreshold
            ) { visibleIds in
                let arbitrator = scrollArbitratorBox.value
                Self.applyVisibleIds(
                    visibleIds,
                    in: equipments,
                    current: visibleEquipment,
                    preferred: arbitrator.programmaticTarget ?? arbitrator.lastSelectedTarget,
                    isDragging: draggedEquipment != nil,
                    using: { equipment in
                        guard let equipment else { return }
                        guard scrollArbitratorBox.value.acceptsVisibility(equipment) else { return }
                        applyVisibleEquipment(equipment)
                    }
                )
            }
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .tracking || newPhase == .interacting {
                    #if canImport(UIKit)
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                    #endif
                }
                scrollArbitratorBox.value.updateScrollPhase(
                    newPhase,
                    isScrubbing: draggedEquipment != nil
                )
            }
            .overlay(alignment: .trailing) {
                if showsIndexBar {
                    indexBarSlot(equipments: equipments, gridProxy: gridProxy)
                }
            }
            .overlay(alignment: .trailing) {
                if let equipment = draggedEquipment ?? indexHUD {
                    sectionPreviewPopup(equipment: equipment)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                        .allowsHitTesting(false)
                        .padding(.trailing, Self.sectionPreviewTrailingOffset)
                }
            }
            .animation(
                reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.18),
                value: draggedEquipment
            )
            .onChange(of: equipments) { _, newEquipments in
                if let current = visibleEquipment, !newEquipments.contains(current) {
                    let replacement = newEquipments.first
                    visibleEquipment = replacement
                    if let replacement {
                        selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: replacement, source: .filter)
                    }
                } else if visibleEquipment == nil {
                    let replacement = newEquipments.first
                    visibleEquipment = replacement
                    if let replacement {
                        selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: replacement, source: .filter)
                    }
                }
            }
            // MY-1250 reconciliation: filter/search change bumps
            // `scrollResetToken`; here we imperatively scroll the grid to
            // the top of the resolved anchor section. MY-1272 refined
            // "anchor" to `pendingScrollAnchor` so muscle-group changes
            // can target the current `visibleEquipment` when it
            // survives (see `resolveMuscleGroupScrollAnchor`), while
            // search resets still fall back to the first section.
            .onChange(of: scrollResetToken) { _, _ in
                let target = pendingScrollAnchor ?? groups.first?.0
                guard let anchor = target else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    gridProxy.scrollTo(anchor, anchor: .top)
                }
            }
        }
    }

    // Reserve a stable lane; the compact character rail centers within it.
    @ViewBuilder
    private func indexBarSlot(equipments: [ExerciseSection], gridProxy: ScrollViewProxy) -> some View {
        EquipmentIndexBar(
            equipments: equipments,
            activeEquipment: draggedEquipment ?? visibleEquipment,
            onSelect: { equipment, animated in
                let source: ExercisePickerSelectionSource = animated ? .indexTap : .indexScrub
                selectionSettleGeneration = scrollArbitratorBox.value.requestSelection(target: equipment, source: source)
                let wasMoving = scrollArbitratorBox.value.wasScrollingWhenRequested
                if wasMoving || reduceMotion || !animated {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        gridProxy.scrollTo(equipment, anchor: .top)
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        gridProxy.scrollTo(equipment, anchor: .top)
                    }
                }
                // MY-1338: drag owns the highlight while
                // `draggedEquipment != nil` — the scroll-derived
                // callback path is suppressed via `isDragging: true`
                // in the reducer, and writing `visibleEquipment` here
                // (in addition to the drag overlay's own
                // `draggedEquipment` state) keeps the index-bar's
                // fallback source coherent for reconciliation on
                // drag-end.
                if visibleEquipment != equipment {
                    emitSectionJumpTelemetry(
                        from: visibleEquipment,
                        to: equipment,
                        source: Self.sectionJumpSourceDrag
                    )
                    visibleEquipment = equipment
                }
            },
            onDragChanged: { equipment in
                // MY-1338: count distinct sections visited within one
                // scrub gesture — reported on drag-end via
                // `exercisePickerIndexScrubbed(count:)`.
                if draggedEquipment != equipment {
                    dragScrubCount &+= 1
                }
                draggedEquipment = equipment
            },
            onDragEnded: {
                let count = dragScrubCount
                dragScrubCount = 0
                let finalTarget = draggedEquipment
                indexHUD = draggedEquipment
                if let finalTarget {
                    selectionSettleGeneration = scrollArbitratorBox.value.rearmSelection(
                        target: finalTarget,
                        source: .indexScrub
                    )
                }
                draggedEquipment = nil
                // MY-1338: emit the scrub-count telemetry regardless of
                // whether the scrub visited any sections; a zero-count
                // scrub (drag started but never crossed a row boundary)
                // is itself a signal worth aggregating.
                TelemetryService.shared.trackNonisolated(
                    .exercisePickerIndexScrubbed(count: count)
                )
            }
        )
        .padding(.trailing, Self.indexBarTrailingPadding)
    }

    /// MY-1249: `onScrollTargetVisibilityChange` threshold, expressed as the
    /// fraction of the target that must be on-screen for it to enter
    /// `visibleIds`. Kept intentionally near-zero because each scroll target
    /// here is a whole `equipmentSection`, and a single section (e.g. dumbbell,
    /// ≥200 exercises) can be far taller than the viewport. With the default
    /// `0.5`, such a section can never cross 50% visibility and would be
    /// silently omitted from the callback — leaving the highlight stale on
    /// the previous section. `0.01` = "any pixel visible → include".
    static let visibilityThreshold: Double = 0.01

    /// Test-facing helper for verifying conditional training-history rendering on `ExerciseCard`.
    static nonisolated func trainingHistoryBadgeText(
        for stats: ExerciseTrainingHistoryStats?
    ) -> String? {
        ExerciseCard.trainingHistoryBadgeText(for: stats)
    }

    static nonisolated func footerSubtitleText(
        muscleName: String,
        stats: ExerciseTrainingHistoryStats?
    ) -> String {
        ExerciseCard.footerSubtitleText(muscleName: muscleName, stats: stats)
    }

    /// Test-facing accessor for the index-bar hit-target lane width so
    /// `ExercisePickerIndexSyncTests` can lock Constitution §H without
    /// piercing the `private` scope of `EquipmentIndexBar`.
    static var equipmentIndexBarHitWidth: CGFloat { EquipmentIndexBar.hitWidth }

    /// Callback bridge used by the SwiftUI `onScrollTargetVisibilityChange`
    /// closure. `MainActor`-isolated because it writes `@State`.
    ///
    /// Dedup guard: `onScrollTargetVisibilityChange` fires at a very high
    /// rate during a finger scroll (the low `visibilityThreshold` makes it
    /// fire for any pixel change across ≥1000 exercises). Writing
    /// `visibleEquipment` unconditionally re-published `@State` on nearly
    /// every frame even when the top-visible section had not changed,
    /// forcing redundant SwiftUI re-evaluation of the whole grid and
    /// starving the main thread mid-scroll. Only writing on a genuine
    /// section change removes that per-frame churn.
    ///
    /// MY-1338: also emits `exercisePickerSectionJump` telemetry tagged
    /// with the `"scroll"` source identifier so we can observe how often
    /// the scroll-derived highlight jumps sections vs the drag-derived one.
    @MainActor
    private func applyVisibleEquipment(_ equipment: ExerciseSection?) {
        guard visibleEquipment != equipment else { return }
        emitSectionJumpTelemetry(
            from: visibleEquipment,
            to: equipment,
            source: Self.sectionJumpSourceScroll
        )
        visibleEquipment = equipment
    }

    /// MY-1338: canonical `TelemetryIdentifier` values for the
    /// `exercisePickerSectionJump.source` field. `TelemetryIdentifier`
    /// literals are validated at construction time (canonical ASCII), so
    /// they cannot silently leak free-form strings into telemetry.
    static let sectionJumpSourceScroll: TelemetryIdentifier = "scroll"
    static let sectionJumpSourceDrag: TelemetryIdentifier = "drag"
    /// Sentinel used when the pre-transition section is unknown (initial
    /// mount, or after the grid cleared). Kept canonical for the same
    /// aggregation-cleanliness reason as the two source identifiers.
    static let sectionJumpNone: TelemetryIdentifier = "none"

    /// MY-1338: send the strongly typed jump event through TelemetryKit.
    /// Both endpoints are mapped to canonical `TelemetryIdentifier`
    /// values — `ExerciseSection.rawValue` is already ASCII lowercase
    /// so it satisfies the identifier character set by construction.
    /// Falls back to `sectionJumpNone` when either endpoint is `nil`.
    @MainActor
    private func emitSectionJumpTelemetry(
        from: ExerciseSection?,
        to: ExerciseSection?,
        source: TelemetryIdentifier
    ) {
        let fromID = Self.telemetryIdentifier(for: from)
        let toID = Self.telemetryIdentifier(for: to)
        TelemetryService.shared.trackNonisolated(
            .exercisePickerSectionJump(from: fromID, to: toID, source: source)
        )
    }

    /// Maps an optional `ExerciseSection` to a canonical `TelemetryIdentifier`.
    /// Non-nil sections serialize via their raw case name; nil serializes to
    /// `sectionJumpNone`.
    static func telemetryIdentifier(for section: ExerciseSection?) -> TelemetryIdentifier {
        guard let raw = section?.rawValue,
              let identifier = TelemetryIdentifier(validating: raw)
        else {
            return sectionJumpNone
        }
        return identifier
    }

    /// MY-1249: pure entry-point mirroring what
    /// `onScrollTargetVisibilityChange` does in production — takes the raw
    /// visible-ids callback payload plus the current section order, picks
    /// the highlight, and applies it via the supplied setter.
    static func applyVisibleIds(
        _ visibleIds: [ExerciseSection],
        in order: [ExerciseSection],
        using setter: (ExerciseSection?) -> Void
    ) {
        setter(firstVisibleEquipment(from: visibleIds, in: order))
    }

    /// Dedup-aware variant of `applyVisibleIds`.
    @discardableResult
    static func applyVisibleIds(
        _ visibleIds: [ExerciseSection],
        in order: [ExerciseSection],
        current: ExerciseSection?,
        using setter: (ExerciseSection?) -> Void
    ) -> ExerciseSection? {
        applyVisibleIds(
            visibleIds,
            in: order,
            current: current,
            isDragging: false,
            using: setter
        )
    }

    /// MY-1338: drag-aware variant of the scroll-callback bridge.
    @discardableResult
    static func applyVisibleIds(
        _ visibleIds: [ExerciseSection],
        in order: [ExerciseSection],
        current: ExerciseSection?,
        preferred: ExerciseSection? = nil,
        isDragging: Bool,
        using setter: (ExerciseSection?) -> Void
    ) -> ExerciseSection? {
        if isDragging {
            return current
        }
        let resolved: ExerciseSection?
        if let preferred, visibleIds.contains(preferred) {
            resolved = preferred
        } else {
            resolved = firstVisibleEquipment(from: visibleIds, in: order)
        }
        if resolved != current {
            setter(resolved)
        }
        return resolved
    }

    /// MY-1249: pick the section that should own the index-bar highlight.
    static func firstVisibleEquipment(
        from visibleIds: [ExerciseSection],
        in order: [ExerciseSection]
    ) -> ExerciseSection? {
        guard !visibleIds.isEmpty else { return nil }
        let visibleSet = Set(visibleIds)
        return order.first(where: visibleSet.contains) ?? visibleIds.first
    }

    /// MY-1272: pick the equipment section to scroll to when the muscle
    /// group filter changes.
    static func resolveMuscleGroupScrollAnchor(
        previouslyVisible: ExerciseSection?,
        in newOrder: [ExerciseSection]
    ) -> ExerciseSection? {
        if let previous = previouslyVisible, newOrder.contains(previous) {
            return previous
        }
        return newOrder.first
    }

    /// MY-1259: pick the equipment section to scroll to when the search
    /// text changes.
    static func resolveSearchScrollAnchor(
        in newOrder: [ExerciseSection]
    ) -> ExerciseSection? {
        newOrder.first
    }

    /// MY-1338: fixed section-preview popup dimensions.
    static let sectionPreviewPopupWidth: CGFloat = 160
    static let sectionPreviewPopupHeight: CGFloat = 56

    private func sectionPreviewPopup(equipment: ExerciseSection) -> some View {
        Label(equipment.localizedName, systemImage: equipment.sfSymbol)
            .lineLimit(2)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.foreground)
            .padding(16)
            .frame(width: Self.sectionPreviewPopupWidth, height: Self.sectionPreviewPopupHeight)
            .background(
                theme.surface,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emptyState: some View {
        if !debouncedSearchText.isEmpty {
            DesignStateView(
                .empty,
                title: String(localized: "没有动作", comment: "No exercises found title"),
                message: String(localized: "没有找到匹配的动作。", comment: "No exercises search description"),
                actionTitle: String(localized: "清除搜索", comment: "Clear exercise search CTA"),
                action: { searchText = ""; debouncedSearchText = "" }
            )
        } else if let group = selectedMuscleGroup {
            DesignStateView(
                .empty,
                title: String(localized: "没有动作", comment: "No exercises found title"),
                message: String(localized: "\(group.localizedName)分类下暂无动作", comment: "No exercises in muscle group description"),
                actionTitle: String(localized: "清除筛选", comment: "Clear exercise filter CTA"),
                action: { selectedMuscleGroup = nil; selectedEquipmentFilter = nil }
            )
        } else {
            DesignStateView(
                .empty,
                title: String(localized: "没有动作", comment: "No exercises found title"),
                message: String(localized: "暂无可用动作", comment: "No exercises available description"),
                actionTitle: String(localized: "创建动作", comment: "Create custom exercise CTA"),
                action: { presentedSheet = .create }
            )
        }
    }

    private func sectionPaletteIndex(for section: ExerciseSection) -> Int {
        (ExerciseSection.allCases.firstIndex(of: section) ?? 0) % 5
    }

    private func equipmentSectionHeader(
        equipment: ExerciseSection,
        count: Int,
        isFirst: Bool
    ) -> some View {
        let color = categoryColor(sectionPaletteIndex(for: equipment), theme: theme)
        return HStack(alignment: .center, spacing: 6) {
            Image(systemName: equipment.sfSymbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .frame(width: 20, height: 20)
                .background(
                    color.opacity(0.15),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            Text(equipment.localizedName)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
            Text("\(count)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(theme.tertiaryForeground)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(theme.inner, in: Capsule())
            Spacer(minLength: 0)
        }
        .padding(.top, isFirst ? 0 : 12)
        .padding(.bottom, 4)
    }

    private func handleCardTap(_ snapshot: ExercisePickerCardSnapshot) {
        guard let exercise = cachedExercisesByID[snapshot.id]
            ?? exercises.first(where: { $0.persistentModelID == snapshot.id })
        else { return }
        handleCardTap(exercise)
    }

    private func handleCardTap(_ exercise: Exercise) {
        switch selectionMode {
        case .single(let onSelect):
            onSelect(exercise)
            dismiss()
        case .multiple:
            toggleSelection(exercise)
        }
    }

    private func toggleSelection(_ exercise: Exercise) {
        let id = exercise.persistentModelID
        let muscle = exercise.muscleGroup
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
            selectedExercises.removeAll { $0.persistentModelID == id }
            let nextCount = (selectedCountsByMuscle[muscle] ?? 1) - 1
            selectedCountsByMuscle[muscle] = nextCount > 0 ? nextCount : nil
        } else {
            selectedIDs.insert(id)
            selectedExercises.append(exercise)
            selectedCountsByMuscle[muscle, default: 0] += 1
        }
    }
}

// MARK: - Floating Panel Attachment

/// Keeps the floating search + filter panel visually overlaid on every OS.
/// The grid owns a static bottom scroll margin so the overlay never feeds back
/// into safe-area resolution or lazy placement.
private struct FloatingPanelAttachment<Panel: View>: ViewModifier {
    let panel: Panel

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            panel
                .zIndex(10)
        }
    }
}

// MARK: - Exercise Card

private struct ExerciseCard: View, Equatable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.displayScale) private var displayScale
    @Environment(\.theme) private var theme
    @Environment(\.exercisePickerLayoutFrameReporter) private var frameReporter
    @ScaledMetric(relativeTo: .subheadline) private var titleFontSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .caption2) private var subtitleFontSize: CGFloat = 10.5
    @ScaledMetric(relativeTo: .subheadline) private var standardScaledHeight: CGFloat = 76
    @ScaledMetric(relativeTo: .body) private var accessibilityScaledHeight: CGFloat = 104
    let snapshot: ExercisePickerCardSnapshot
    let isSelected: Bool
    let showsSelectionIndicator: Bool
    let onTap: () -> Void

    nonisolated static func == (lhs: ExerciseCard, rhs: ExerciseCard) -> Bool {
        lhs.snapshot == rhs.snapshot
            && lhs.isSelected == rhs.isSelected
            && lhs.showsSelectionIndicator == rhs.showsSelectionIndicator
    }

    private struct ExerciseCardButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
        }
    }

    var body: some View {
        Button(action: onTap) {
            cardContent
        }
        .buttonStyle(ExerciseCardButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("exercise_picker_card")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            frameReporter?("card:\(snapshot.id.hashValue)", rect)
        }
    }

    static nonisolated let mediaBleedWidth: CGFloat = 66
    static nonisolated let textHorizontalPadding: CGFloat = 4
    private static let standardCardHeight: CGFloat = 76
    private static let accessibilityCardHeight: CGFloat = 104
    private static let cardCornerRadius: CGFloat = 16

    private var cardContent: some View {
        let isAccessibilityLayout = dynamicTypeSize.isAccessibilitySize || sizeCategory.isAccessibilityCategory
        let minCardHeight = max(
            isAccessibilityLayout ? Self.accessibilityCardHeight : Self.standardCardHeight,
            isAccessibilityLayout ? accessibilityScaledHeight : standardScaledHeight
        )
        let hairlineWidth = 1 / max(displayScale, 1)
        let shape = RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
        let cardSurface: Color = if isSelected {
            theme.accent.opacity(theme.isDark ? 0.14 : 0.08)
        } else {
            theme.isDark ? theme.inner : theme.surface
        }
        let showsSelectedCornerBadge = showsSelectionIndicator && isSelected

        return HStack(spacing: 0) {
            ExerciseThumbnailView(
                mediaKey: snapshot.mediaKey,
                width: Self.mediaBleedWidth,
                height: minCardHeight,
                presentationStyle: .fullBleed,
                fallbackSystemImage: snapshot.muscleGroup.sfSymbol
            )
            .frame(maxHeight: .infinity)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(theme.border)
                    .frame(width: hairlineWidth)
                    .frame(maxHeight: .infinity)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.localizedName)
                    .font(.system(size: titleFontSize, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(isAccessibilityLayout ? nil : 2)
                    .minimumScaleFactor(0.88)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .padding(.trailing, showsSelectedCornerBadge ? 16 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)

                let subtitleText = Self.footerSubtitleText(
                    muscleName: snapshot.muscleLocalizedName,
                    stats: snapshot.trainingStats
                )
                Text(subtitleText)
                .font(.system(size: subtitleFontSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(theme.secondaryForeground)
                .lineLimit(isAccessibilityLayout ? nil : 2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    frameReporter?("subtitle:\(subtitleText)", rect)
                }
            }
            .padding(.horizontal, Self.textHorizontalPadding)
            .padding(.vertical, 6)
            .frame(
                maxWidth: .infinity,
                minHeight: minCardHeight,
                maxHeight: isAccessibilityLayout ? nil : minCardHeight,
                alignment: .leading
            )
        }
        .frame(
            maxWidth: .infinity,
            minHeight: minCardHeight,
            maxHeight: isAccessibilityLayout ? nil : minCardHeight,
            alignment: .leading
        )
        .background(cardSurface, in: shape)
        .clipShape(shape)
        .overlay {
            shape
                .strokeBorder(
                    isSelected ? theme.accent : theme.border,
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .overlay(alignment: .topTrailing) {
            if showsSelectedCornerBadge {
                ZStack {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 16, height: 16)
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(theme.onAccent)
                }
                .padding(6)
                .accessibilityHidden(true)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                    frameReporter?("selected_badge:\(snapshot.id.hashValue)", rect)
                }
            }
        }
        .contentShape(shape)
    }

    static nonisolated func trainingHistoryBadgeText(
        for stats: ExerciseTrainingHistoryStats?
    ) -> String? {
        guard let stats, stats.trainedSessionCount > 0 else { return nil }
        return String(
            format: String(
                localized: "picker.training_history_badge",
                defaultValue: "间隔 %lld 次 · 已练 %lld 次",
                comment: "Exercise picker badge showing workouts since last trained and total trained session count"
            ),
            Int64(stats.sessionsSinceLastTrained),
            Int64(stats.trainedSessionCount)
        )
    }

    static nonisolated func footerSubtitleText(
        muscleName: String,
        stats: ExerciseTrainingHistoryStats?
    ) -> String {
        guard let badge = trainingHistoryBadgeText(for: stats) else {
            return muscleName
        }
        return "\(muscleName) · \(badge)"
    }
}

// MARK: - Equipment Index Bar

private struct EquipmentIndexBar: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.theme) private var theme
    @Environment(\.exercisePickerLayoutFrameReporter) private var frameReporter
    @State private var isInteracting = false
    let equipments: [ExerciseSection]
    let activeEquipment: ExerciseSection?
    /// `animated == false` during a finger drag: the drag scrubs across many
    /// equipments and each triggers a `scrollTo`, so stacking a 0.2s animated
    /// scroll per frame to a tall section (e.g. 201-item machine) makes the
    /// animations fight and spikes the main thread. A tap sets `animated ==
    /// true` for a single smooth jump.
    let onSelect: (_ equipment: ExerciseSection, _ animated: Bool) -> Void
    let onDragChanged: (ExerciseSection) -> Void
    let onDragEnded: () -> Void

    static nonisolated let hitWidth: CGFloat = 44
    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    @ViewBuilder
    private var indexCapsulePill: some View {
        let glyphs = VStack(spacing: 0) {
            ForEach(equipments, id: \.self) { equipment in
                Text(ExercisePickerSectionGrouping.indexCharacter(for: equipment))
                    .font(.caption2.weight(activeEquipment == equipment ? .heavy : .semibold))
                    .foregroundStyle(activeEquipment == equipment ? theme.accent : theme.tertiaryForeground)
                    .frame(width: 16)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 20)

        glyphs
            .background(theme.surface.opacity(reduceTransparency ? 0.98 : (theme.isDark ? 0.92 : 0.96)), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(theme.border, lineWidth: 0.75)
            }
    }

    var body: some View {
        GeometryReader { geometry in
            let height = min(geometry.size.height, CGFloat(equipments.count) * 26)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                indexCapsulePill
                    .frame(height: height)
            }
            .frame(width: Self.hitWidth, height: height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                frameReporter?("index_bar", rect)
            }
            .opacity(isInteracting ? 0.82 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isInteracting = true
                    guard let equipment = ExercisePickerSectionGrouping.indexSection(
                        at: value.location.y, height: height, sections: equipments
                    ) else { return }
                    if equipment != activeEquipment {
                        onSelect(equipment, false)
                        triggerSelectionHaptic()
                    }
                    onDragChanged(equipment)
                }
                .onEnded { _ in
                    isInteracting = false
                    onDragEnded()
                })
            // One adjustable 44pt-wide control: the tiny glyphs are visual
            // markers, not overlapping sub-44pt buttons. VoiceOver also gets
            // a named action for every equipment section.
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("exercise_picker_index_bar")
            .accessibilityLabel(String(localized: "器械分区索引", comment: "Equipment section index"))
            .accessibilityValue(activeEquipment?.localizedName ?? "")
            .accessibilityAdjustableAction { direction in
                let current = equipments.firstIndex { $0 == activeEquipment } ?? 0
                let step = direction == .increment ? 1 : -1
                guard !equipments.isEmpty else { return }
                selectAccessible(equipments[min(max(current + step, 0), equipments.count - 1)])
            }
            .accessibilityActions {
                ForEach(equipments, id: \.self) { equipment in
                    Button(equipment.localizedName) { selectAccessible(equipment) }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: Self.hitWidth)
    }

    private func selectAccessible(_ equipment: ExerciseSection) {
        onSelect(equipment, true)
        onDragChanged(equipment)
        onDragEnded()
        triggerSelectionHaptic()
    }

    private func triggerSelectionHaptic() {
        #if canImport(UIKit) && !os(watchOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

private enum PickerSheet: Identifiable {
    case create
    case edit(Exercise)
    case detail(Exercise)

    var id: String {
        switch self {
        case .create: "create"
        case .edit: "edit"
        case .detail: "detail"
        }
    }
}

private struct ExercisePickerSearchField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.theme) private var theme
    @Binding var text: String
    @Binding var isSearchExpanded: Bool
    let focusRequestID: Int
    @FocusState private var isFocused: Bool

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private var collapseAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.84)
    }

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "搜索动作", comment: "Exercise search prompt"), text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .submitLabel(.search)
                .onSubmit {
                    isFocused = false
                    #if canImport(UIKit)
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    #endif
                    withAnimation(collapseAnimation) {
                        ExercisePickerDockStateMachine.submitOrExitSearch(&isSearchExpanded)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Space.minTapTarget)
                .contentShape(Rectangle())
                .accessibilityIdentifier("exercise_picker_search_field")
            if !text.isEmpty {
                Button {
                    isFocused = false
                    #if canImport(UIKit)
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    #endif
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.secondary)
                        .frame(width: 20, height: 20)
                        .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除搜索", comment: "Clear search a11y label"))
                .accessibilityIdentifier("exercise_picker_search_clear")
            }
        }
        .padding(.leading, Space.sm)
        .padding(.trailing, text.isEmpty ? Space.sm : 0)
        .frame(minHeight: 48)
        .background {
            if reduceTransparency || Self.isRunningUnderXCTest {
                theme.surface
                    .clipShape(Capsule())
            } else {
                Color.clear.glassEffect(.regular, in: Capsule())
            }
        }
        .overlay {
            Capsule().strokeBorder(
                isFocused ? theme.accent.opacity(0.65) : theme.border,
                lineWidth: 0.5
            )
        }
        .contentShape(Capsule())
        .onTapGesture {
            if !isFocused {
                isFocused = true
            }
        }
        .onAppear {
            if focusRequestID > 0 {
                isFocused = true
            }
        }
        .onChange(of: focusRequestID) { _, newValue in
            if newValue > 0 {
                isFocused = true
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The production dock keeps search expanded so filtering is always one tap away;
/// the create action remains a compact visual circle with a 44pt hit target.
struct PickerBottomBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @Binding var searchText: String
    @State private var isSearchExpanded: Bool
    @FocusState private var isSearchFocused: Bool
    let selectedCount: Int
    let isMultiSelect: Bool
    let embedsInOuterDock: Bool
    let onCreate: () -> Void
    let onConfirm: () -> Void

    init(
        searchText: Binding<String>,
        selectedCount: Int,
        isMultiSelect: Bool,
        isSearchExpanded: Bool = true,
        embedsInOuterDock: Bool = false,
        onCreate: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) {
        self._searchText = searchText
        self.selectedCount = selectedCount
        self.isMultiSelect = isMultiSelect
        self._isSearchExpanded = State(initialValue: true)
        self.embedsInOuterDock = embedsInOuterDock
        self.onCreate = onCreate
        self.onConfirm = onConfirm
    }

    var isShowingExpandedSearch: Bool {
        true
    }

    private var expandAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.15)
            : .spring(response: 0.28, dampingFraction: 0.86)
    }

    var body: some View {
        let isConfirmDisabled = isMultiSelect && selectedCount == 0
        HStack(spacing: Space.xs) {
            searchField
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
            Button(action: onCreate) {
                createButtonLabel
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
            .frame(width: Space.minTapTarget, height: Space.minTapTarget)
            .accessibilityLabel(String(localized: "picker.create", comment: "Create custom exercise"))
                .accessibilityIdentifier("exercise_picker_create_legacy_preview")
            Button(action: onConfirm) {
                confirmButtonLabel(isConfirmDisabled: isConfirmDisabled)
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
            .foregroundStyle(isConfirmDisabled ? Color.secondary : Color.white)
            .disabled(isConfirmDisabled)
            .accessibilityLabel(String(localized: "picker.done", comment: "Confirm exercise selection"))
            .accessibilityValue(String(localized: "picker.selected.count \(selectedCount)", comment: "Selected exercise count"))
            .accessibilityIdentifier("exercise_picker_confirm")
        }
        .padding(embedsInOuterDock ? 0 : Space.xs)
        .background {
            if !embedsInOuterDock {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(theme.surface)
            }
        }
        .overlay {
            if !embedsInOuterDock {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            }
        }
        .shadow(
            color: embedsInOuterDock ? .clear : Color.black.opacity(0.08),
            radius: embedsInOuterDock ? 0 : 8,
            y: embedsInOuterDock ? 0 : 2
        )
        .onChange(of: searchText) { _, newValue in
            if !newValue.isEmpty, !isSearchExpanded {
                isSearchExpanded = true
            }
        }
    }

    private var collapsedSearchIconButton: some View {
        Button {
            withAnimation(expandAnimation) {
                isSearchExpanded = true
            }
            isSearchFocused = true
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(
                    width: ExercisePickerView.collapsedSearchDiameter,
                    height: ExercisePickerView.collapsedSearchDiameter
                )
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "搜索动作", comment: "Exercise search prompt"))
        .accessibilityIdentifier("exercise_picker_search")
    }

    private var collapseSearchButton: some View {
        Button {
            isSearchFocused = false
            #if canImport(UIKit)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #endif
            searchText = ""
            withAnimation(expandAnimation) {
                isSearchExpanded = false
            }
        } label: {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .frame(
                    width: ExercisePickerView.collapsedSearchDiameter,
                    height: ExercisePickerView.collapsedSearchDiameter
                )
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "取消", comment: "Collapse search button"))
        .accessibilityIdentifier("exercise_picker_search_collapse")
    }

    private var createButtonLabel: some View {
        Image(systemName: "plus")
            .font(.subheadline.weight(.bold))
            .frame(width: 36, height: 36)
            .background(Color.clear, in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .contentShape(Circle())
    }

    private func confirmButtonLabel(isConfirmDisabled: Bool) -> some View {
        HStack(spacing: Space.xxs) {
            Text(String(localized: "picker.done", comment: "Confirm exercise selection"))
            if isMultiSelect && selectedCount > 0 {
                Text("\(selectedCount)")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.24), in: Capsule())
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(isConfirmDisabled ? theme.tertiaryForeground : theme.onInteractiveFill)
        .fixedSize()
        .padding(.horizontal, Space.md)
        .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
        .background(
            isConfirmDisabled ? theme.inner : theme.interactiveFill,
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    isConfirmDisabled ? theme.border : Color.clear,
                    lineWidth: 1
                )
        }
    }

    // Own the native field here so its identifier belongs only to the input,
    // and clearing/submitting can dismiss focus without replacing the dock.
    private var searchField: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "搜索动作", comment: "Exercise search prompt"), text: $searchText)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .submitLabel(.search)
                .onSubmit {
                    isSearchFocused = false
                    #if canImport(UIKit)
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    #endif
                }
                .accessibilityIdentifier("exercise_picker_search_field")
            if !searchText.isEmpty {
                Button {
                    isSearchFocused = false
                    #if canImport(UIKit)
                    // Resign before clearing removes this button from the view tree.
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    #endif
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.secondary)
                        .frame(width: 20, height: 20)
                        .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除搜索", comment: "Clear search a11y label"))
                .accessibilityIdentifier("exercise_picker_search_clear")
            }
        }
        .padding(.leading, Space.sm)
        .padding(.trailing, searchText.isEmpty ? Space.sm : 0)
        .frame(minHeight: Space.minTapTarget)
        .background(Color.clear, in: Capsule())
        .overlay {
            Capsule()
                .stroke(isSearchFocused ? theme.accent.opacity(0.65) : theme.border, lineWidth: 0.5)
        }
    }
}

struct PickerExerciseEditor: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let exercise: Exercise?
    let onSaved: () -> Void
    @State private var nameEn: String
    @State private var nameZh: String
    @State private var muscleGroup: MuscleGroup
    @State private var equipment: Equipment
    @State private var saveFailed = false

    init(exercise: Exercise?, initialGroup: MuscleGroup?, onSaved: @escaping () -> Void) {
        self.exercise = exercise
        self.onSaved = onSaved
        _nameEn = State(initialValue: exercise?.nameEn ?? "")
        _nameZh = State(initialValue: exercise?.nameZh ?? "")
        _muscleGroup = State(initialValue: exercise?.muscleGroup ?? initialGroup ?? .chest)
        _equipment = State(initialValue: exercise?.equipment ?? .barbell)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        ExerciseThumbnailView(
                            mediaKey: exercise?.mediaKey,
                            size: 120,
                            cornerRadius: 18,
                            fallbackSystemImage: muscleGroup.sfSymbol
                        )
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                TextField(String(localized: "picker.name.en", comment: "English exercise name"), text: $nameEn)
                TextField(String(localized: "picker.name.zh", comment: "Chinese exercise name"), text: $nameZh)
                Picker(String(localized: "picker.muscle", comment: "Exercise muscle group"), selection: $muscleGroup) {
                    ForEach(MuscleGroup.allCases, id: \.self) { Text($0.localizedName).tag($0) }
                }
                Picker(String(localized: "picker.equipment", comment: "Exercise equipment"), selection: $equipment) {
                    ForEach(Equipment.allCases, id: \.self) { Text($0.localizedName).tag($0) }
                }
            }
            .navigationTitle(exercise == nil
                             ? String(localized: "picker.create", comment: "Create custom exercise")
                             : String(localized: "picker.edit", comment: "Edit custom exercise"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消", comment: "Cancel exercise editor")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "picker.save", comment: "Save custom exercise")) {
                        do {
                            _ = try Self.save(exercise: exercise, nameEn: nameEn, nameZh: nameZh,
                                              muscleGroup: muscleGroup, equipment: equipment, context: modelContext)
                            onSaved()
                            dismiss()
                        } catch { saveFailed = true }
                    }
                    .disabled(!Self.validName(nameEn, nameZh))
                }
            }
            .alert(String(localized: "picker.save.failed", comment: "Custom exercise save failed"), isPresented: $saveFailed) {
                Button(String(localized: "picker.ok", comment: "Dismiss exercise error"), role: .cancel) {}
            }
        }
    }

    static func validName(_ nameEn: String, _ nameZh: String) -> Bool {
        !nameEn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !nameZh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func canDelete(_ exercise: Exercise) -> Bool {
        exercise.isCustom && (exercise.workoutExercises ?? []).isEmpty && (exercise.templateExercises ?? []).isEmpty
    }

    enum SaveError: Error, Equatable { case invalidName, presetReadOnly }

    /// Persist only the editor's fields; restore them on failure without rolling
    /// back unrelated workout changes in the shared ModelContext.
    @MainActor
    @discardableResult
    static func save(exercise: Exercise?, nameEn: String, nameZh: String,
                     muscleGroup: MuscleGroup, equipment: Equipment, context: ModelContext) throws -> Exercise {
        guard validName(nameEn, nameZh) else { throw SaveError.invalidName }
        guard exercise?.isCustom != false else { throw SaveError.presetReadOnly }
        let english = nameEn.trimmingCharacters(in: .whitespacesAndNewlines)
        let chinese = nameZh.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = exercise ?? Exercise(nameEn: "", nameZh: "", muscleGroup: muscleGroup, equipment: equipment, isCustom: true)
        let original = (target.nameEn, target.nameZh, target.muscleGroup, target.equipment)
        target.nameEn = english
        target.nameZh = chinese
        target.muscleGroup = muscleGroup
        target.equipment = equipment
        if exercise == nil { context.insert(target) }
        do { try context.save() } catch {
            if exercise == nil { context.delete(target) }
            else {
                target.nameEn = original.0
                target.nameZh = original.1
                target.muscleGroup = original.2
                target.equipment = original.3
            }
            throw error
        }
        return target
    }
}
