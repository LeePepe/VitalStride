import DesignKit
import HealthKitService
import SwiftData
import SwiftUI
import VitalModels
#if canImport(UIKit)
import UIKit
#endif

struct TrainingPerformanceDetailView: View {
    @State private var state: TrainingAnalyticsState
    @State private var loadTrigger: UInt64 = 0
    @State private var retryTrigger: UInt64 = 0
    @State private var requestedWindow: TrainingAnalyticsWindow
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @Query private var observedWorkouts: [Workout]

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Environment(\.modelContext) private var modelContext
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.calendar) private var calendar
    @Environment(\.theme) private var theme

    private let autoLoadOnAppear: Bool

    static let periodSwitcherMinTapSize: CGFloat = Space.minTapTarget

    init(state: TrainingAnalyticsState? = nil, autoLoadOnAppear: Bool = true) {
        let resolved = state ?? TrainingAnalyticsState(selectedWindow: .twelveWeeks, isOverviewMode: false)
        _state = State(initialValue: resolved)
        _requestedWindow = State(initialValue: resolved.selectedWindow)
        self.autoLoadOnAppear = autoLoadOnAppear
        let lookbackStart = TrainingAnalyticsState.queryInterval(
            for: .oneYear,
            asOf: Date(),
            calendar: Calendar.current
        ).start
        _observedWorkouts = Query(
            filter: #Predicate<Workout> { workout in
                workout.startDate >= lookbackStart && workout.endDate != nil
            },
            sort: \Workout.startDate,
            order: .reverse
        )
    }

    private var workoutRevisionToken: Int {
        TrainingAnalyticsState.workoutRevisionToken(for: observedWorkouts)
    }

    static func usesSingleColumnBottomGrid(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    static func nextLoadTrigger(after current: UInt64) -> UInt64 {
        current &+ 1
    }

    private var warmAmber: Color {
        Color(hex: theme.isDark ? "#F5B82E" : "#C87D0A")
    }

    var body: some View {
        GeometryReader { geometry in
            #if os(macOS)
            let useWideColumns = geometry.size.width >= 820 && !dynamicTypeSize.isAccessibilitySize
            #else
            let useWideColumns = false
            #endif
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if let failedWindow = state.failedWindow, state.loadState.snapshot != nil {
                        windowFailureBanner(failedWindow: failedWindow)
                    }

                    switch state.loadState {
                    case .loading:
                        DesignStateView(
                            .loading,
                            title: String(
                                localized: "training_detail_loading_title",
                                defaultValue: "Loading training analytics",
                                comment: "Loading state title for training performance detail"
                            ),
                            message: String(
                                localized: "training_detail_loading_message",
                                defaultValue: "Calculating weekly volume, muscle balance, ATL/CTL/TSB, and estimated 1RM.",
                                comment: "Loading state message for training performance detail"
                            )
                        )
                    case .empty:
                        DesignStateView(
                            .empty,
                            title: String(
                                localized: "training_detail_empty_title",
                                defaultValue: "No training data in this window",
                                comment: "Empty state title for training performance detail"
                            ),
                            message: String(
                                localized: "training_detail_empty_message",
                                defaultValue: "Record a strength workout or switch to a longer window to view your trends.",
                                comment: "Empty state message for training performance detail"
                            )
                        )
                    case .error:
                        trainingErrorStateCard
                    case .populated(let snapshot):
                        summaryCardsGrid(snapshot: snapshot, useWideColumns: useWideColumns)
                    }
                }
                .padding(.horizontal, Space.md)
                .padding(.top, Space.xs)
                .padding(.bottom, 108)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            #if os(iOS)
            .simultaneousGesture(periodSwipeGesture(containerWidth: geometry.size.width))
            #endif
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingBottomPeriodSwitcher
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xs)
        }
        .navigationTitle(
            String(
                localized: "training_detail_title",
                defaultValue: "Strength & Performance",
                comment: "Navigation title for training performance analytics detail view"
            )
        )
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Text(state.selectedWindow.localizedShortLabel)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }
        }
        .sheet(item: $state.activeSheet) { sheet in
            if let snapshot = state.snapshot {
                detailSheetContent(for: sheet, snapshot: snapshot)
                    .presentationDragIndicator(.visible)
                    .presentationDetents([.large])
            }
        }
        .refreshable {
            await reloadAnalytics()
        }
        .task(id: loadTrigger) {
            guard autoLoadOnAppear || loadTrigger > 0 else { return }
            registerRevocationHandlerIfNeeded()
            await reloadAnalytics()
        }
        .onChange(of: retryTrigger) { _, _ in
            triggerRetry()
        }
        .onChange(of: workoutRevisionToken) { _, _ in
            guard autoLoadOnAppear else { return }
            triggerRefresh()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                triggerRefresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
            state.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
            triggerRefresh()
        }
        .onDisappear {
            if let token = revocationToken {
                revocationCoordinator?.unregisterHandler(token)
                revocationToken = nil
            }
            if let token = willPurgeToken {
                revocationCoordinator?.unregisterHandler(token)
                willPurgeToken = nil
            }
        }
    }

    // MARK: - Window Switching & Pure Counter Retry

    private func selectWindow(_ window: TrainingAnalyticsWindow) {
        guard window != state.selectedWindow else { return }
        state.selectedWindow = window
        requestedWindow = window
        loadTrigger = Self.nextLoadTrigger(after: loadTrigger)
    }

    private func stepWindow(by delta: Int) {
        let all = TrainingAnalyticsWindow.allCases
        guard let currentIndex = all.firstIndex(of: state.selectedWindow) else { return }
        let targetIndex = currentIndex + delta
        guard all.indices.contains(targetIndex) else { return }
        selectWindow(all[targetIndex])
    }

    private func triggerRetry() {
        requestedWindow = state.failedWindow ?? state.selectedWindow
        loadTrigger = Self.nextLoadTrigger(after: loadTrigger)
    }

    private func triggerRefresh() {
        requestedWindow = state.selectedWindow
        loadTrigger = Self.nextLoadTrigger(after: loadTrigger)
    }

    #if os(iOS)
    private func periodSwipeGesture(containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                guard value.startLocation.x >= 34,
                      value.startLocation.x <= max(34, containerWidth - 20) else {
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > max(56, abs(dy) * 1.6) else { return }
                stepWindow(by: dx < 0 ? 1 : -1)
            }
    }
    #endif

    // MARK: - Floating Liquid Glass Bottom Period Switcher

    private var floatingBottomPeriodSwitcher: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(TrainingAnalyticsWindow.allCases) { window in
                    let isCurrent = state.selectedWindow == window
                    Capsule()
                        .fill(isCurrent ? theme.accent : theme.neutrals.text3.opacity(0.38))
                        .frame(width: isCurrent ? 14 : 5, height: 5)
                }
            }
            .accessibilityHidden(true)

            HStack(spacing: 4) {
                ForEach(TrainingAnalyticsWindow.allCases) { window in
                    let isSelected = state.selectedWindow == window
                    Button {
                        selectWindow(window)
                    } label: {
                        Text(window.localizedShortLabel)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.neutrals.text2)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(theme.interactiveFill)
                                }
                            }
                            .frame(
                                minWidth: Self.periodSwitcherMinTapSize,
                                minHeight: Self.periodSwitcherMinTapSize
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .modifier(TrainingFloatingGlassCapsuleModifier(theme: theme, reduceTransparency: reduceTransparency))
        }
    }

    // MARK: - Error Card & Inline SWR Failure Banner

    private var trainingErrorStateCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.sm) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(theme.critical)
                    .accessibilityHidden(true)
                Text(
                    String(
                        localized: "training_detail_error_title",
                        defaultValue: "Unable to load training analytics",
                        comment: "Error state title for training performance detail"
                    )
                )
                .font(.headline)
                .foregroundStyle(theme.neutrals.text1)
                Text(
                    String(
                        localized: "training_detail_error_message",
                        defaultValue: "Could not read local workout records right now.",
                        comment: "Error state message for training performance detail"
                    )
                )
                .font(.subheadline)
                .foregroundStyle(theme.neutrals.text2)
                TrainingRetryControl(
                    title: String(
                        localized: "training_retry_action",
                        defaultValue: "Retry",
                        comment: "Retry loading training analytics"
                    ),
                    accessibilityIdentifier: "training_detail_error_retry_button",
                    style: .bordered,
                    retryTrigger: $retryTrigger
                )
            }
        }
    }

    private func windowFailureBanner(failedWindow: TrainingAnalyticsWindow) -> some View {
        let windowLabel = failedWindow.localizedShortLabel
        return Card {
            HStack(alignment: .center, spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(theme.warning)
                    .accessibilityHidden(true)
                Text(
                    String(
                        localized: "training_swr_refresh_failed_banner",
                        defaultValue: "Could not refresh \(windowLabel). Showing last loaded data.",
                        comment: "Inline banner when SWR refresh fails while showing cached training snapshot"
                    )
                )
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.xs)
                TrainingRetryControl(
                    title: String(
                        localized: "training_retry_action",
                        defaultValue: "Retry",
                        comment: "Retry loading training analytics"
                    ),
                    accessibilityIdentifier: "training_detail_banner_retry_button",
                    style: .plainAccent,
                    retryTrigger: $retryTrigger
                )
            }
        }
    }

    // MARK: - L2 Layout A (1 + 1 + 2 — Zero Nested CardInner Boxes)

    @ViewBuilder
    private func summaryCardsGrid(
        snapshot: TrainingPerformanceAnalyticsSnapshot,
        useWideColumns: Bool
    ) -> some View {
        if useWideColumns {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .top, spacing: Space.sm) {
                    weeklyVolumeHeroCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity, alignment: .top)
                    loadBalanceCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                HStack(alignment: .top, spacing: Space.sm) {
                    muscleBalanceMiniCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity, alignment: .top)
                    oneRMMiniCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Space.sm) {
                weeklyVolumeHeroCard(snapshot: snapshot)
                loadBalanceCard(snapshot: snapshot)
                if Self.usesSingleColumnBottomGrid(for: dynamicTypeSize) {
                    muscleBalanceMiniCard(snapshot: snapshot)
                    oneRMMiniCard(snapshot: snapshot)
                } else {
                    HStack(alignment: .top, spacing: Space.sm) {
                        muscleBalanceMiniCard(snapshot: snapshot)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        oneRMMiniCard(snapshot: snapshot)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // 1. Top Hero Card: Weekly Volume Trend
    private func weeklyVolumeHeroCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let buckets = snapshot.weeklyBuckets
        let avgWeeklyVolume = buckets.isEmpty
            ? 0
            : snapshot.totalWindowVolumeKg / Double(buckets.count)
        let hasPreviousWeek = buckets.count >= 2
        let wowDelta: Double? = hasPreviousWeek
            ? snapshot.currentWeekVolumeKg - snapshot.previousWeekVolumeKg
            : nil
        let activeDaysTotal = buckets.reduce(0) { $0 + $1.activeDaysCount }
        let axisLabels = TrainingAnalyticsFormatter.volumeAxisLabels(
            buckets: buckets,
            asOf: snapshot.asOf,
            calendar: calendar
        )
        let windowLabel = snapshot.window.localizedShortLabel

        return Button {
            state.activeSheet = .volume
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(
                        String(
                            localized: "training_l2_volume_title_window",
                            defaultValue: "Weekly Volume (\(windowLabel))",
                            comment: "L2 top hero weekly volume card title with active window"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)

                    Spacer(minLength: Space.xs)

                    HStack(spacing: 3) {
                        Text(
                            String(
                                localized: "training_l2_details_pill",
                                defaultValue: "Details",
                                comment: "Compact trailing pill button opening L3 detail sheet"
                            )
                        )
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(theme.accent.opacity(theme.isDark ? 0.18 : 0.11), in: Capsule())
                }

                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text(TrainingAnalyticsFormatter.volume(snapshot.currentWeekVolumeKg))
                        .font(.system(.title, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    if let wowDelta {
                        let arrow = wowDelta >= 0 ? "↗" : "↘"
                        HStack(spacing: 4) {
                            Text("\(arrow) \(TrainingAnalyticsFormatter.signedVolumeDelta(wowDelta))")
                                .fontWeight(.medium)
                                .foregroundStyle(wowDelta >= 0 ? theme.accent : theme.neutrals.text2)
                            Text(
                                String(
                                    localized: "training_overview_vs_last_week",
                                    defaultValue: "vs last week",
                                    comment: "Comparison suffix for weekly volume delta against previous week"
                                )
                            )
                            .foregroundStyle(theme.neutrals.text2)
                        }
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                TrainingTonalVolumeBars(
                    buckets: buckets,
                    averageVolumeKg: avgWeeklyVolume,
                    averageTag: String(
                        localized: "training_volume_avg_tag",
                        defaultValue: "Avg \(TrainingAnalyticsFormatter.volume(avgWeeklyVolume))",
                        comment: "Compact average volume tag beside dashed reference rule"
                    )
                )
                .frame(height: 76)
                .accessibilityHidden(true)

                HStack {
                    Text(axisLabels.start)
                        .foregroundStyle(theme.neutrals.text3)
                    Spacer(minLength: Space.xs)
                    Text(
                        String(
                            localized: "training_l2_window_volume_active_days",
                            defaultValue: "Total \(TrainingAnalyticsFormatter.volume(snapshot.totalWindowVolumeKg)) · \(activeDaysTotal) active days",
                            comment: "Summary meta showing total window volume and active training days"
                        )
                    )
                    .foregroundStyle(theme.neutrals.text3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    Spacer(minLength: Space.xs)
                    Text(axisLabels.end)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.accent)
                }
                .font(.caption2.monospacedDigit())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("training_l2_volume_card")
    }

    // 2. Middle Full-Width Card: Load Balance · ATL / CTL + ACWR Bullet Gauge
    private func loadBalanceCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let summary = snapshot.loadSummary
        let badge = TrainingAnalyticsFormatter.acwrBadge(for: snapshot.loadSummary.acwrStatus)
        let statusTitle: String = if let acwr = summary.acuteChronicWorkloadRatio {
            "ACWR \(TrainingAnalyticsFormatter.acwrText(acwr)) · \(badge.label)"
        } else {
            badge.label
        }

        return Button {
            state.activeSheet = .loadBalance
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(
                        String(
                            localized: "training_l2_load_balance_title",
                            defaultValue: "Load Balance · ATL / CTL",
                            comment: "L2 middle card title for ATL/CTL load balance"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)

                    Spacer(minLength: Space.xs)

                    HStack(spacing: 4) {
                        Text(statusTitle)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(acwrStatusColor(summary.acwrStatus))
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                    }
                }

                TrainingDualLoadCurveView(
                    trajectory: summary.dailyTrajectory,
                    ctlColor: theme.accent,
                    atlColor: warmAmber
                )
                .frame(height: 58)
                .accessibilityHidden(true)

                if let acwr = summary.acuteChronicWorkloadRatio {
                    TrainingACWRBulletGauge(
                        acwr: acwr,
                        accentColor: theme.accent,
                        cautionColor: warmAmber
                    )
                    .accessibilityHidden(true)
                }

                HStack(spacing: Space.sm) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 6, height: 6)
                        Text(
                            String(
                                localized: "training_l2_ctl_legend",
                                defaultValue: "Fitness CTL \(Int(summary.chronicTrainingLoad.rounded())) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.ctlDelta7d)))",
                                comment: "Compact CTL value and 7-day delta legend"
                            )
                        )
                        .foregroundStyle(theme.neutrals.text2)
                    }

                    HStack(spacing: 5) {
                        Circle()
                            .stroke(warmAmber, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.5]))
                            .frame(width: 7, height: 7)
                        Text(
                            String(
                                localized: "training_l2_atl_legend",
                                defaultValue: "Fatigue ATL \(Int(summary.acuteTrainingLoad.rounded())) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.atlDelta7d)))",
                                comment: "Compact ATL value and 7-day delta legend"
                            )
                        )
                        .foregroundStyle(theme.neutrals.text2)
                    }

                    Spacer(minLength: 2)

                    Text("TSB \(TrainingAnalyticsFormatter.signedLoadValue(summary.trainingStressBalance)) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.tsbDelta7d)))")
                        .fontWeight(.medium)
                        .foregroundStyle(theme.neutrals.text3)
                }
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("training_l2_load_card")
    }

    // 3. Bottom-Left Card: Muscle Group Balance
    private func muscleBalanceMiniCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let items = snapshot.muscleGroupBalance
        let topItems = Array(items.prefix(3))
        let totalSets = items.reduce(0) { $0 + $1.workingSetCount }
        let maxSets = max(topItems.first?.workingSetCount ?? 1, 1)
        let opacities: [Double] = [1.0, 0.68, 0.42]

        return Button {
            state.activeSheet = .muscleBalance
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(
                        String(
                            localized: "training_l2_muscle_title",
                            defaultValue: "Muscle Balance",
                            comment: "L2 bottom-left muscle group distribution card title"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(totalSets)")
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                    Text(
                        String(
                            localized: "training_metric_working_sets",
                            defaultValue: "Working Sets",
                            comment: "Weekly working sets metric title"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(1)
                }

                if topItems.isEmpty {
                    Text(
                        String(
                            localized: "training_muscle_balance_empty",
                            defaultValue: "No completed working sets recorded in the selected week.",
                            comment: "Empty state text for selected week muscle group balance"
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(theme.neutrals.text2)
                } else {
                    VStack(spacing: 7) {
                        ForEach(Array(topItems.enumerated()), id: \.element.id) { index, item in
                            let groupName = MuscleGroup(rawValue: item.muscleGroupRawValue)?.localizedName
                                ?? item.muscleGroupRawValue
                            let ratio = Double(item.workingSetCount) / Double(maxSets)
                            let barFill = theme.accent.opacity(opacities[min(index, opacities.count - 1)])
                            if dynamicTypeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                        Text(groupName)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(theme.neutrals.text2)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: Space.xs)
                                        Text("\(item.workingSetCount)")
                                            .font(.caption.weight(.medium).monospacedDigit())
                                            .foregroundStyle(theme.neutrals.text2)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(theme.inner)
                                                .frame(height: 6)
                                            Capsule()
                                                .fill(barFill)
                                                .frame(width: max(8, geo.size.width * CGFloat(ratio)), height: 6)
                                        }
                                    }
                                    .frame(height: 6)
                                }
                            } else {
                                HStack(spacing: 6) {
                                    Text(groupName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(theme.neutrals.text2)
                                        .lineLimit(1)
                                        .frame(minWidth: 34, alignment: .leading)

                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(theme.inner)
                                                .frame(height: 6)
                                            Capsule()
                                                .fill(barFill)
                                                .frame(width: max(8, geo.size.width * CGFloat(ratio)), height: 6)
                                        }
                                    }
                                    .frame(height: 6)

                                    Text("\(item.workingSetCount)")
                                        .font(.caption2.weight(.medium).monospacedDigit())
                                        .foregroundStyle(theme.neutrals.text2)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("training_l2_muscle_card")
    }

    // 4. Bottom-Right Card: Estimated 1RM
    private func oneRMMiniCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let topLift = state.selectedExerciseProgression ?? snapshot.exerciseOneRMProgressions.first

        return Button {
            state.activeSheet = .oneRM
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(
                        String(
                            localized: "training_l2_onerm_title",
                            defaultValue: "Est. 1RM",
                            comment: "L2 bottom-right estimated 1RM card title"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                }

                if let topLift {
                    Text(TrainingAnalyticsFormatter.oneRepMax(topLift.latestEstimatedOneRMKg, unit: weightUnit))
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    TrainingOneRMMiniCurveView(
                        points: topLift.points.map(\.estimatedOneRMKg),
                        accent: theme.accent
                    )
                    .frame(height: 34)
                    .accessibilityHidden(true)

                    HStack(spacing: 4) {
                        Text(topLift.displayName)
                            .foregroundStyle(theme.neutrals.text2)
                            .lineLimit(1)
                        if abs(topLift.deltaFromFirstKg) >= 0.05 {
                            Text("·")
                                .foregroundStyle(theme.neutrals.text3)
                            Text(TrainingAnalyticsFormatter.signedOneRepMaxDelta(topLift.deltaFromFirstKg, unit: weightUnit))
                                .fontWeight(.medium)
                                .foregroundStyle(topLift.deltaFromFirstKg >= 0 ? theme.accent : theme.neutrals.text2)
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                } else {
                    Text("--")
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text3)
                    Text(
                        String(
                            localized: "training_one_rm_formula_note",
                            defaultValue: "Epley estimate (1–12 reps)",
                            comment: "Footnote clarifying Epley 1RM estimation range"
                        )
                    )
                    .font(.caption2)
                    .foregroundStyle(theme.neutrals.text3)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("training_l2_onerm_card")
    }

    // MARK: - L3 Native Bottom Sheets (4 Dedicated .large Sheets)

    @ViewBuilder
    private func detailSheetContent(
        for sheet: TrainingDetailSheet,
        snapshot: TrainingPerformanceAnalyticsSnapshot
    ) -> some View {
        switch sheet {
        case .volume:
            TrainingVolumeSheet(
                snapshot: snapshot,
                selectedWeekStart: state.selectedWeekStart,
                onSelectWeek: { state.selectWeek($0) },
                onDismiss: { state.activeSheet = nil }
            )
        case .loadBalance:
            TrainingLoadBalanceSheet(
                summary: snapshot.loadSummary,
                hasHealthKitContribution: snapshot.hasHealthKitContribution,
                onDismiss: { state.activeSheet = nil }
            )
        case .muscleBalance:
            TrainingMuscleBalanceSheet(
                items: snapshot.muscleGroupBalance,
                totalVolumeKg: snapshot.totalWindowVolumeKg,
                windowLabel: snapshot.window.localizedShortLabel,
                onDismiss: { state.activeSheet = nil }
            )
        case .oneRM:
            TrainingOneRMSheet(
                progressions: snapshot.exerciseOneRMProgressions,
                selectedExerciseID: state.selectedExerciseID,
                weightUnit: weightUnit,
                onSelectExercise: { state.selectExercise($0) },
                onDismiss: { state.activeSheet = nil }
            )
        }
    }

    // MARK: - Helpers

    private func reloadAnalytics() async {
        await state.load(
            container: modelContext.container,
            service: healthKitService,
            cache: healthDataCache,
            coordinator: revocationCoordinator,
            window: requestedWindow
        )
    }

    private func registerRevocationHandlerIfNeeded() {
        if willPurgeToken == nil {
            willPurgeToken = revocationCoordinator?.registerWillPurgeHandler { newEpoch in
                state.handleHealthKitRevocation(newEpoch: newEpoch)
            }
        }
        guard revocationToken == nil else { return }
        revocationToken = revocationCoordinator?.registerHandler { _ in
            state.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
        }
    }

    private func acwrStatusColor(_ status: ACWRStatus) -> Color {
        switch status {
        case .sweetSpot, .underloaded: theme.accent
        case .highLoad: warmAmber
        case .baselineBuilding: theme.neutrals.text2
        }
    }
}

// MARK: - L3 Sheet 1: Weekly Volume Deep Dive

private struct TrainingVolumeSheet: View {
    let snapshot: TrainingPerformanceAnalyticsSnapshot
    let selectedWeekStart: Date?
    let onSelectWeek: (Date) -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.calendar) private var calendar

    private var selectedBucket: TrainingWeekBucket? {
        if let selectedWeekStart,
           let matched = snapshot.weeklyBuckets.first(where: { $0.weekStartDate == selectedWeekStart }) {
            return matched
        }
        return snapshot.weeklyBuckets.last
    }

    var body: some View {
        let hairline = 1.0 / max(1.0, displayScale)
        let bucket = selectedBucket
        let totalDuration = snapshot.weeklyBuckets.reduce(0.0) { $0 + $1.totalDurationSeconds }
        let totalActiveDays = snapshot.weeklyBuckets.reduce(0) { $0 + $1.activeDaysCount }

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    TrainingVolumeChart(
                        buckets: snapshot.weeklyBuckets,
                        selectedWeekStart: selectedWeekStart,
                        onSelectWeek: onSelectWeek
                    )

                    Card {
                        HStack {
                            Text(
                                String(
                                    localized: "training_selected_week_title",
                                    defaultValue: "Selected Week Summary",
                                    comment: "Title for selected week training summary card"
                                )
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text1)
                            Spacer()
                            if let bucket {
                                Text(
                                    TrainingAnalyticsFormatter.weekRangeLabel(
                                        start: bucket.weekStartDate,
                                        end: bucket.weekEndDate,
                                        calendar: calendar
                                    )
                                )
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text2)
                            }
                        }

                        TrainingHairlineTwoByTwoGrid(
                            topLeft: (
                                TrainingAnalyticsFormatter.volume(bucket?.volumeKg ?? 0),
                                String(localized: "training_metric_volume", defaultValue: "Volume", comment: "Weekly volume metric title")
                            ),
                            topRight: (
                                "\(bucket?.workoutCount ?? 0) · \(bucket?.workingSetCount ?? 0)",
                                String(localized: "training_sheet_sessions_sets_label", defaultValue: "Sessions · Sets", comment: "Label for sessions and working sets cell")
                            ),
                            bottomLeft: (
                                "\(bucket?.activeDaysCount ?? 0)d · \(TrainingAnalyticsFormatter.duration(bucket?.totalDurationSeconds ?? 0))",
                                String(localized: "training_sheet_active_duration_label", defaultValue: "Active Days · Duration", comment: "Label for active days and duration cell")
                            ),
                            bottomRight: (
                                "\(TrainingAnalyticsFormatter.volume(snapshot.totalWindowVolumeKg)) · \(totalActiveDays)d",
                                String(localized: "training_sheet_window_total_label", defaultValue: "Window Total (\(TrainingAnalyticsFormatter.duration(totalDuration)))", comment: "Label for window total volume and duration cell")
                            ),
                            hairline: hairline
                        )

                        Text(
                            String(
                                localized: "training_excludes_warmup_note",
                                defaultValue: "Excludes warmup and incomplete sets.",
                                comment: "Note explaining warmup and incomplete sets are excluded from volume and set count"
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(theme.neutrals.text3)
                    }

                    if let bucket {
                        selectedWeekMuscleBalanceCard(bucket: bucket)
                    }
                }
                .padding(Space.md)
            }
            .background(theme.canvas)
            .navigationTitle(
                String(
                    localized: "training_volume_chart_title",
                    defaultValue: "Weekly Volume Trend",
                    comment: "Title for weekly training volume bar chart card"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(localized: "training_sheet_done", defaultValue: "Done", comment: "Dismiss training detail sheet"),
                        action: onDismiss
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func selectedWeekMuscleBalanceCard(bucket: TrainingWeekBucket) -> some View {
        let items = bucket.muscleGroupBalance
        let maxSets = max(items.map(\.workingSetCount).max() ?? 1, 1)
        let opacities: [Double] = [1.0, 0.86, 0.72, 0.58, 0.46, 0.36, 0.28]

        Card {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(
                    String(
                        localized: "training_muscle_balance_title",
                        defaultValue: "Muscle Group Balance",
                        comment: "Title for muscle group working set balance card"
                    )
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
                Spacer(minLength: Space.xs)
                Text(
                    TrainingAnalyticsFormatter.weekRangeLabel(
                        start: bucket.weekStartDate,
                        end: bucket.weekEndDate,
                        calendar: calendar
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
            }

            if items.isEmpty {
                Text(
                    String(
                        localized: "training_muscle_balance_empty",
                        defaultValue: "No completed working sets recorded in the selected week.",
                        comment: "Empty state text for selected week muscle group balance"
                    )
                )
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
            } else {
                VStack(spacing: Space.sm) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let groupName = MuscleGroup(rawValue: item.muscleGroupRawValue)?.localizedName
                            ?? item.muscleGroupRawValue
                        let ratio = Double(item.workingSetCount) / Double(maxSets)
                        let percentage = Int((item.setShare * 100).rounded())
                        let setsShareText = String(
                            localized: "training_muscle_sets_share",
                            defaultValue: "\(item.workingSetCount) sets · \(percentage)%",
                            comment: "Working set count and share percentage for a muscle group"
                        )
                        VStack(alignment: .leading, spacing: 5) {
                            if dynamicTypeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(groupName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(theme.neutrals.text1)
                                    Text("\(setsShareText) · \(TrainingAnalyticsFormatter.volume(item.volumeKg))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(theme.neutrals.text2)
                                }
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                    Text(groupName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(theme.neutrals.text1)
                                    Spacer(minLength: Space.xs)
                                    Text(setsShareText)
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(theme.neutrals.text1)
                                    Text("· \(TrainingAnalyticsFormatter.volume(item.volumeKg))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(theme.neutrals.text3)
                                }
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(theme.inner)
                                        .frame(height: 8)
                                    Capsule()
                                        .fill(theme.accent.opacity(opacities[min(index, opacities.count - 1)]))
                                        .frame(width: max(10, geo.size.width * CGFloat(ratio)), height: 8)
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - L3 Sheet 2: Load Balance & ACWR Deep Dive

private struct TrainingLoadBalanceSheet: View {
    let summary: TrainingLoadAnalyticsSummary
    let hasHealthKitContribution: Bool
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale

    private var warmAmber: Color {
        Color(hex: theme.isDark ? "#F5B82E" : "#C87D0A")
    }

    var body: some View {
        let hairline = 1.0 / max(1.0, displayScale)
        let badge = TrainingAnalyticsFormatter.acwrBadge(for: summary.acwrStatus)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Card {
                        HStack {
                            Text(
                                String(
                                    localized: "training_acwr_section_label",
                                    defaultValue: "ACWR Workload Ratio",
                                    comment: "ACWR indicator section header"
                                )
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text1)
                            Spacer()
                            Text(
                                summary.acuteChronicWorkloadRatio.map {
                                    "\(TrainingAnalyticsFormatter.acwrText($0)) · \(badge.label)"
                                } ?? badge.label
                            )
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(summary.acwrStatus == .highLoad ? warmAmber : theme.accent)
                        }

                        if let acwr = summary.acuteChronicWorkloadRatio {
                            TrainingACWRBulletGauge(
                                acwr: acwr,
                                accentColor: theme.accent,
                                cautionColor: warmAmber
                            )
                        } else {
                            let elapsed = summary.baselineDaysElapsed
                            let required = summary.minimumACWRBaselineDays
                            Text(
                                String(
                                    localized: "training_acwr_baseline_progress",
                                    defaultValue: "Building 42-day baseline (\(elapsed)/\(required) days). ACWR unlocks after 42 calendar days.",
                                    comment: "Explanation shown when ACWR baseline has fewer than 42 days"
                                )
                            )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text2)
                        }

                        Rectangle()
                            .fill(theme.border)
                            .frame(height: hairline)

                        TrainingHairlineTwoByTwoGrid(
                            topLeft: (
                                "\(TrainingAnalyticsFormatter.loadValue(summary.chronicTrainingLoad)) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.ctlDelta7d)))",
                                String(localized: "training_sheet_ctl_7d_label", defaultValue: "Fitness CTL · 7D Delta", comment: "CTL with 7-day delta cell label")
                            ),
                            topRight: (
                                "\(TrainingAnalyticsFormatter.loadValue(summary.acuteTrainingLoad)) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.atlDelta7d)))",
                                String(localized: "training_sheet_atl_7d_label", defaultValue: "Fatigue ATL · 7D Delta", comment: "ATL with 7-day delta cell label")
                            ),
                            bottomLeft: (
                                "\(TrainingAnalyticsFormatter.signedLoadValue(summary.trainingStressBalance)) (\(TrainingAnalyticsFormatter.signedLoadValue(summary.tsbDelta7d)))",
                                String(localized: "training_sheet_tsb_7d_label", defaultValue: "Form TSB · 7D Delta", comment: "TSB with 7-day delta cell label")
                            ),
                            bottomRight: (
                                String(localized: "training_acwr_sweet_zone_range", defaultValue: "Sweet Spot 0.8–1.3", comment: "Label showing ACWR sweet spot range"),
                                String(localized: "training_sheet_acwr_zone_guide", defaultValue: "Optimal Load Corridor", comment: "Subtitle explaining ACWR sweet spot corridor")
                            ),
                            hairline: hairline
                        )
                    }

                    TrainingLoadBalanceChart(
                        summary: summary,
                        hasHealthKitContribution: hasHealthKitContribution
                    )
                }
                .padding(Space.md)
            }
            .background(theme.canvas)
            .navigationTitle(
                String(
                    localized: "training_load_balance_title",
                    defaultValue: "Fitness & Fatigue Balance",
                    comment: "Title for ATL/CTL/TSB training load balance card"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(localized: "training_sheet_done", defaultValue: "Done", comment: "Dismiss training detail sheet"),
                        action: onDismiss
                    )
                }
            }
        }
    }
}

// MARK: - L3 Sheet 3: Muscle Group Balance Deep Dive

private struct TrainingMuscleBalanceSheet: View {
    let items: [MuscleGroupBalanceItem]
    let totalVolumeKg: Double
    let windowLabel: String
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let maxSets = max(items.map(\.workingSetCount).max() ?? 1, 1)
        let totalSets = items.reduce(0) { $0 + $1.workingSetCount }
        let opacities: [Double] = [1.0, 0.86, 0.72, 0.58, 0.46, 0.36, 0.28]

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Card {
                        HStack {
                            Text(
                                String(
                                    localized: "training_muscle_balance_title",
                                    defaultValue: "Muscle Group Balance",
                                    comment: "Title for muscle group working set balance card"
                                )
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text1)
                            Spacer()
                            Text("\(windowLabel) · \(totalSets) · \(TrainingAnalyticsFormatter.volume(totalVolumeKg))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text2)
                        }

                        if items.isEmpty {
                            Text(
                                String(
                                    localized: "training_muscle_balance_empty",
                                    defaultValue: "No completed working sets recorded in the selected week.",
                                    comment: "Empty state text for selected week muscle group balance"
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(theme.neutrals.text2)
                        } else {
                            VStack(spacing: Space.sm) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    let groupName = MuscleGroup(rawValue: item.muscleGroupRawValue)?.localizedName
                                        ?? item.muscleGroupRawValue
                                    let ratio = Double(item.workingSetCount) / Double(maxSets)
                                    let percentage = Int((item.setShare * 100).rounded())
                                    VStack(alignment: .leading, spacing: 5) {
                                        let setsShareText = String(
                                            localized: "training_muscle_sets_share",
                                            defaultValue: "\(item.workingSetCount) sets · \(percentage)%",
                                            comment: "Working set count and share percentage for a muscle group"
                                        )
                                        if dynamicTypeSize.isAccessibilitySize {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(groupName)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(theme.neutrals.text1)
                                                Text("\(setsShareText) · \(TrainingAnalyticsFormatter.volume(item.volumeKg))")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(theme.neutrals.text2)
                                            }
                                        } else {
                                            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                                Text(groupName)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(theme.neutrals.text1)
                                                Spacer(minLength: Space.xs)
                                                Text(setsShareText)
                                                    .font(.caption.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(theme.neutrals.text1)
                                                Text("· \(TrainingAnalyticsFormatter.volume(item.volumeKg))")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(theme.neutrals.text3)
                                            }
                                        }

                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(theme.inner)
                                                    .frame(height: 8)
                                                Capsule()
                                                    .fill(theme.accent.opacity(opacities[min(index, opacities.count - 1)]))
                                                    .frame(width: max(10, geo.size.width * CGFloat(ratio)), height: 8)
                                            }
                                        }
                                        .frame(height: 8)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(Space.md)
            }
            .background(theme.canvas)
            .navigationTitle(
                String(
                    localized: "training_muscle_balance_title",
                    defaultValue: "Muscle Group Balance",
                    comment: "Title for muscle group working set balance card"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(localized: "training_sheet_done", defaultValue: "Done", comment: "Dismiss training detail sheet"),
                        action: onDismiss
                    )
                }
            }
        }
    }
}

// MARK: - L3 Sheet 4: Estimated 1RM Deep Dive (>= 44x44pt Exercise Selector Chips)

private struct TrainingOneRMSheet: View {
    let progressions: [ExerciseOneRMProgression]
    let selectedExerciseID: String?
    let weightUnit: WeightUnit
    let onSelectExercise: (String) -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale

    private var activeProgression: ExerciseOneRMProgression? {
        if let selectedExerciseID,
           let matched = progressions.first(where: { $0.exerciseID == selectedExerciseID }) {
            return matched
        }
        return progressions.first
    }

    var body: some View {
        let hairline = 1.0 / max(1.0, displayScale)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    TrainingOneRMChart(
                        progressions: progressions,
                        selectedExerciseID: selectedExerciseID,
                        weightUnit: weightUnit,
                        onSelectExercise: onSelectExercise
                    )

                    if let active = activeProgression {
                        Card {
                            TrainingHairlineTwoByTwoGrid(
                                topLeft: (
                                    TrainingAnalyticsFormatter.oneRepMax(active.latestEstimatedOneRMKg, unit: weightUnit),
                                    String(localized: "training_sheet_onerm_latest_label", defaultValue: "Latest Est. 1RM", comment: "Latest estimated 1RM grid cell label")
                                ),
                                topRight: (
                                    TrainingAnalyticsFormatter.signedOneRepMaxDelta(active.deltaFromFirstKg, unit: weightUnit),
                                    String(localized: "training_sheet_onerm_delta_label", defaultValue: "Window PR Delta", comment: "First-to-latest 1RM delta grid cell label")
                                ),
                                bottomLeft: (
                                    TrainingAnalyticsFormatter.oneRepMax(active.peakEstimatedOneRMKg, unit: weightUnit),
                                    String(localized: "training_sheet_onerm_peak_label", defaultValue: "Window Peak", comment: "Peak estimated 1RM grid cell label")
                                ),
                                bottomRight: (
                                    "\(active.qualifiedSessionCount)",
                                    String(localized: "training_sheet_onerm_sessions_label", defaultValue: "Qualified Sessions", comment: "Count of qualified 1RM sessions grid cell label")
                                ),
                                hairline: hairline
                            )
                        }
                    }
                }
                .padding(Space.md)
            }
            .background(theme.canvas)
            .navigationTitle(
                String(
                    localized: "training_one_rm_title",
                    defaultValue: "Estimated 1RM Progression",
                    comment: "Title for Epley estimated 1RM progression card"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(localized: "training_sheet_done", defaultValue: "Done", comment: "Dismiss training detail sheet"),
                        action: onDismiss
                    )
                }
            }
        }
    }
}

// MARK: - Shared Visual Primitives

private struct TrainingHairlineTwoByTwoGrid: View {
    let topLeft: (value: String, label: String)
    let topRight: (value: String, label: String)
    let bottomLeft: (value: String, label: String)
    let bottomRight: (value: String, label: String)
    let hairline: CGFloat

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell(topLeft)
                Rectangle()
                    .fill(theme.border)
                    .frame(width: hairline, height: 34)
                cell(topRight)
                    .padding(.leading, Space.sm)
            }
            Rectangle()
                .fill(theme.border)
                .frame(height: hairline)
            HStack(spacing: 0) {
                cell(bottomLeft)
                Rectangle()
                    .fill(theme.border)
                    .frame(width: hairline, height: 34)
                cell(bottomRight)
                    .padding(.leading, Space.sm)
            }
        }
    }

    private func cell(_ item: (value: String, label: String)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            Text(item.label)
                .font(.caption2)
                .foregroundStyle(theme.neutrals.text3)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}

private struct TrainingTonalVolumeBars: View {
    let buckets: [TrainingWeekBucket]
    let averageVolumeKg: Double
    let averageTag: String

    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = max(1, geo.size.height)
            let topPadding: CGFloat = 14
            let plotHeight = max(1, height - topPadding)
            let maxVal = max(buckets.map(\.volumeKg).max() ?? 100, 100)
            let avgRatio = min(1.0, max(0.0, averageVolumeKg / maxVal))
            let avgY = topPadding + plotHeight * (1.0 - CGFloat(avgRatio))
            let barMetrics = TrainingAnalyticsFormatter.adaptiveVolumeBarMetrics(bucketCount: buckets.count)
            let count = max(1, buckets.count)
            let barWidth = max(2, (width - barMetrics.spacing * CGFloat(count - 1)) / CGFloat(count))

            ZStack(alignment: .bottomLeading) {
                if averageVolumeKg > 0 {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: avgY))
                        path.addLine(to: CGPoint(x: width, y: avgY))
                    }
                    .stroke(
                        theme.border.opacity(theme.isDark ? 0.95 : 1.0),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }

                HStack(alignment: .bottom, spacing: barMetrics.spacing) {
                    ForEach(buckets) { bucket in
                        let isCurrent = bucket.isCurrentPartialWeek
                        let normalized = bucket.volumeKg > 0 ? max(0.08, bucket.volumeKg / maxVal) : 0.03
                        let barHeight = max(3, plotHeight * CGFloat(normalized))
                        RoundedRectangle(cornerRadius: max(1, barWidth * barMetrics.cornerRatio))
                            .fill(
                                LinearGradient(
                                    colors: isCurrent
                                        ? [theme.accent, theme.accent.opacity(theme.isDark ? 0.65 : 0.72)]
                                        : (bucket.volumeKg > 0
                                            ? [
                                                theme.accent.opacity(theme.isDark ? 0.44 : 0.36),
                                                theme.accent.opacity(theme.isDark ? 0.20 : 0.14)
                                            ]
                                            : [theme.inner, theme.inner]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: barWidth, height: barHeight)
                    }
                }

                if averageVolumeKg > 0 {
                    Text(averageTag)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.surface.opacity(0.92), in: Capsule())
                        .overlay(Capsule().stroke(theme.border.opacity(0.75), lineWidth: 0.75))
                        .position(x: max(46, width - 48), y: max(9, avgY - 12))
                }
            }
        }
    }
}

private struct TrainingDualLoadCurveView: View {
    let trajectory: [TrainingLoadDailyAnalyticsPoint]
    let ctlColor: Color
    let atlColor: Color

    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let ctlSeries = trajectory.map(\.chronicTrainingLoad)
            let atlSeries = trajectory.map(\.acuteTrainingLoad)
            if ctlSeries.count >= 2 {
                let all = ctlSeries + atlSeries
                let minV = max(0, (all.min() ?? 0) - 2)
                let maxV = max((all.max() ?? 10) + 2, minV + 5)
                let span = max(1, maxV - minV)
                let ctlPoints = mapPoints(ctlSeries, size: size, minV: minV, span: span)
                let atlPoints = mapPoints(atlSeries, size: size, minV: minV, span: span)

                ZStack {
                    trainingSmoothAreaPath(points: ctlPoints, baselineY: size.height)
                        .fill(
                            LinearGradient(
                                colors: [ctlColor.opacity(theme.isDark ? 0.24 : 0.16), ctlColor.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    trainingSmoothLinePath(points: ctlPoints)
                        .stroke(ctlColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                    trainingSmoothLinePath(points: atlPoints)
                        .stroke(
                            atlColor,
                            style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round, dash: [5, 4])
                        )

                    if let lastCTL = ctlPoints.last {
                        Circle()
                            .fill(ctlColor.opacity(0.26))
                            .frame(width: 11, height: 11)
                            .position(lastCTL)
                        Circle()
                            .fill(ctlColor)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(theme.surface, lineWidth: 1.5))
                            .position(lastCTL)
                    }

                    if let lastATL = atlPoints.last {
                        Circle()
                            .fill(atlColor.opacity(0.24))
                            .frame(width: 11, height: 11)
                            .position(lastATL)
                        Circle()
                            .fill(atlColor)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(theme.surface, lineWidth: 1.5))
                            .position(lastATL)
                    }
                }
            } else {
                Path { path in
                    let midY = size.height * 0.5
                    path.move(to: CGPoint(x: 2, y: midY))
                    path.addLine(to: CGPoint(x: size.width - 2, y: midY))
                }
                .stroke(theme.border, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            }
        }
    }

    private func mapPoints(_ series: [Double], size: CGSize, minV: Double, span: Double) -> [CGPoint] {
        let stepX = max(1, size.width - 10) / CGFloat(max(1, series.count - 1))
        return series.enumerated().map { index, value in
            let ratio = (value - minV) / span
            let x = 5 + CGFloat(index) * stepX
            let y = 6 + (1.0 - CGFloat(ratio)) * max(1, size.height - 12)
            return CGPoint(x: x, y: y)
        }
    }
}

private struct TrainingACWRBulletGauge: View {
    let acwr: Double
    let accentColor: Color
    let cautionColor: Color

    @Environment(\.theme) private var theme

    var body: some View {
        let domainMin = 0.4
        let domainMax = 1.7
        let span = domainMax - domainMin
        let sweetStart = (0.8 - domainMin) / span
        let sweetEnd = (1.3 - domainMin) / span
        let markerRatio = min(0.96, max(0.04, (acwr - domainMin) / span))

        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let centerY = geo.size.height * 0.5
                let sweetX = width * sweetStart
                let sweetW = width * (sweetEnd - sweetStart)
                let cautionX = width * sweetEnd
                let cautionW = max(8, width - cautionX)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.inner)
                        .frame(width: width, height: 8)
                        .position(x: width * 0.5, y: centerY)

                    RoundedRectangle(cornerRadius: 4)
                        .fill(accentColor.opacity(theme.isDark ? 0.28 : 0.20))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(accentColor.opacity(0.55), lineWidth: 1)
                        )
                        .frame(width: sweetW, height: 8)
                        .position(x: sweetX + sweetW * 0.5, y: centerY)

                    RoundedRectangle(cornerRadius: 4)
                        .fill(cautionColor.opacity(theme.isDark ? 0.26 : 0.20))
                        .frame(width: cautionW, height: 8)
                        .position(x: cautionX + cautionW * 0.5, y: centerY)

                    Rectangle()
                        .fill(accentColor.opacity(0.75))
                        .frame(width: 1.5, height: 12)
                        .position(x: sweetX, y: centerY)

                    Rectangle()
                        .fill(cautionColor.opacity(0.85))
                        .frame(width: 1.5, height: 12)
                        .position(x: cautionX, y: centerY)

                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(acwr > 1.3 ? cautionColor : accentColor)
                        .frame(width: 3.5, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1.5)
                                .stroke(theme.surface, lineWidth: 1)
                        )
                        .position(x: width * markerRatio, y: centerY)
                }
            }
            .frame(height: 18)

            HStack {
                Text("<0.8")
                    .foregroundStyle(theme.neutrals.text3)
                Spacer()
                Text(
                    String(
                        localized: "training_acwr_sweet_zone_range",
                        defaultValue: "Sweet Spot 0.8–1.3",
                        comment: "Label showing ACWR sweet spot range"
                    )
                )
                .fontWeight(.medium)
                .foregroundStyle(accentColor)
                Spacer()
                Text(">1.3")
                    .foregroundStyle(cautionColor)
            }
            .font(.caption2.monospacedDigit())
        }
    }
}

private struct TrainingOneRMMiniCurveView: View {
    let points: [Double]
    let accent: Color

    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            if points.count >= 2 {
                let minV = (points.min() ?? 0) - 2
                let maxV = max((points.max() ?? 10) + 2, minV + 4)
                let span = max(1, maxV - minV)
                let stepX = max(1, size.width - 10) / CGFloat(points.count - 1)
                let mapped: [CGPoint] = points.enumerated().map { index, value in
                    let ratio = (value - minV) / span
                    let x = 5 + CGFloat(index) * stepX
                    let y = 5 + (1.0 - CGFloat(ratio)) * max(1, size.height - 10)
                    return CGPoint(x: x, y: y)
                }

                ZStack {
                    trainingSmoothAreaPath(points: mapped, baselineY: size.height)
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(theme.isDark ? 0.28 : 0.18), accent.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    trainingSmoothLinePath(points: mapped)
                        .stroke(accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                    if let last = mapped.last {
                        Circle()
                            .fill(accent.opacity(0.28))
                            .frame(width: 12, height: 12)
                            .position(last)
                        Circle()
                            .fill(accent)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(Circle().stroke(theme.surface, lineWidth: 1.5))
                            .position(last)
                    }
                }
            } else {
                Path { path in
                    let midY = size.height * 0.5
                    path.move(to: CGPoint(x: 2, y: midY))
                    path.addLine(to: CGPoint(x: size.width - 2, y: midY))
                }
                .stroke(theme.border, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            }
        }
    }
}

private func trainingSmoothLinePath(points: [CGPoint]) -> Path {
    var path = Path()
    guard let first = points.first else { return path }
    path.move(to: first)
    for index in 1..<points.count {
        let previous = points[index - 1]
        let current = points[index]
        let midX = (previous.x + current.x) * 0.5
        path.addCurve(
            to: current,
            control1: CGPoint(x: midX, y: previous.y),
            control2: CGPoint(x: midX, y: current.y)
        )
    }
    return path
}

private func trainingSmoothAreaPath(points: [CGPoint], baselineY: CGFloat) -> Path {
    var path = trainingSmoothLinePath(points: points)
    guard let first = points.first, let last = points.last else { return path }
    path.addLine(to: CGPoint(x: last.x, y: baselineY))
    path.addLine(to: CGPoint(x: first.x, y: baselineY))
    path.closeSubpath()
    return path
}

// MARK: - Floating Liquid Glass Capsule Modifier

private struct TrainingFloatingGlassCapsuleModifier: ViewModifier {
    let theme: Theme
    let reduceTransparency: Bool
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let hairline = 1.0 / max(1.0, displayScale)
        if reduceTransparency {
            content
                .background(theme.surface, in: Capsule())
                .clipShape(Capsule())
                .overlay(Capsule().stroke(theme.border, lineWidth: hairline))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content
                .background(theme.surface.opacity(0.55), in: Capsule())
                .clipShape(Capsule())
                .overlay(Capsule().stroke(theme.border.opacity(0.55), lineWidth: hairline))
                .glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .background(theme.surface.opacity(0.84), in: Capsule())
                .clipShape(Capsule())
                .overlay(Capsule().stroke(theme.border, lineWidth: hairline))
        }
    }
}

// MARK: - Single Accessible Retry Control (>= 44x44pt)

#if os(iOS)
struct TrainingRetryControl: View {
    enum VisualStyle {
        case bordered
        case plainAccent
    }

    let title: String
    let accessibilityIdentifier: String
    let style: VisualStyle
    @Binding var retryTrigger: UInt64

    @Environment(\.theme) private var theme

    var body: some View {
        TrainingRetryUIButtonRepresentable(
            title: title,
            accessibilityIdentifier: accessibilityIdentifier,
            style: style,
            theme: theme,
            retryTrigger: $retryTrigger
        )
        .fixedSize()
    }
}

private struct TrainingRetryUIButtonRepresentable: UIViewRepresentable {
    let title: String
    let accessibilityIdentifier: String
    let style: TrainingRetryControl.VisualStyle
    let theme: Theme
    @Binding var retryTrigger: UInt64

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.configurationUpdateHandler = { control in
            control.alpha = control.isHighlighted ? 0.65 : 1.0
        }
        let coordinator = context.coordinator
        button.addAction(UIAction { _ in
            coordinator.incrementRetryTrigger()
        }, for: .touchUpInside)
        applyConfiguration(to: button)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.retryTrigger = $retryTrigger
        applyConfiguration(to: uiView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIButton,
        context: Context
    ) -> CGSize? {
        let intrinsic = uiView.sizeThatFits(
            CGSize(
                width: proposal.width ?? UIView.layoutFittingCompressedSize.width,
                height: proposal.height ?? UIView.layoutFittingCompressedSize.height
            )
        )
        return CGSize(
            width: max(Space.minTapTarget, ceil(intrinsic.width)),
            height: max(Space.minTapTarget, ceil(intrinsic.height))
        )
    }

    private func applyConfiguration(to button: UIButton) {
        var config = UIButton.Configuration.plain()
        var attributedTitle = AttributedString(title)
        let baseFont = UIFont.preferredFont(forTextStyle: .footnote)
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]
        ])
        attributedTitle.font = UIFont(descriptor: descriptor, size: baseFont.pointSize)
        config.attributedTitle = attributedTitle
        config.contentInsets = NSDirectionalEdgeInsets(
            top: 10,
            leading: style == .bordered ? Space.md : Space.sm,
            bottom: 10,
            trailing: style == .bordered ? Space.md : Space.sm
        )
        switch style {
        case .bordered:
            config.baseForegroundColor = UIColor(theme.neutrals.text1)
            var bg = UIBackgroundConfiguration.clear()
            bg.backgroundColor = UIColor(theme.surface)
            bg.strokeColor = UIColor(theme.border)
            bg.strokeWidth = 1
            bg.cornerRadius = Radius.control
            config.background = bg
        case .plainAccent:
            config.baseForegroundColor = UIColor(theme.accent)
        }
        button.configuration = config
        button.accessibilityLabel = title
        button.accessibilityIdentifier = accessibilityIdentifier
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(retryTrigger: $retryTrigger)
    }

    final class Coordinator {
        var retryTrigger: Binding<UInt64>
        init(retryTrigger: Binding<UInt64>) {
            self.retryTrigger = retryTrigger
        }

        @MainActor
        func incrementRetryTrigger() {
            retryTrigger.wrappedValue &+= 1
        }
    }
}
#else
struct TrainingRetryControl: View {
    enum VisualStyle {
        case bordered
        case plainAccent
    }

    let title: String
    let accessibilityIdentifier: String
    let style: VisualStyle
    @Binding var retryTrigger: UInt64

    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            retryTrigger &+= 1
        } label: {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(style == .bordered ? theme.neutrals.text1 : theme.accent)
                .padding(.horizontal, style == .bordered ? Space.md : Space.sm)
                .padding(.vertical, 10)
                .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                .background {
                    if style == .bordered {
                        RoundedRectangle(cornerRadius: Radius.control)
                            .fill(theme.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.control)
                                    .stroke(theme.border, lineWidth: 1)
                            )
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
#endif

#Preview("TrainingPerformanceDetailView — Populated Light") {
    NavigationStack {
        TrainingPerformanceDetailView(state: .previewPopulated(window: .twelveWeeks), autoLoadOnAppear: false)
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("TrainingPerformanceDetailView — Empty Dark") {
    NavigationStack {
        TrainingPerformanceDetailView(state: .previewEmpty(window: .twelveWeeks), autoLoadOnAppear: false)
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}

#Preview("TrainingPerformanceDetailView — Error Light") {
    NavigationStack {
        TrainingPerformanceDetailView(state: .previewError(window: .twelveWeeks), autoLoadOnAppear: false)
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}
