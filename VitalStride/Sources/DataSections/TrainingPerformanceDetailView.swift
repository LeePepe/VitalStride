import DesignKit
import HealthKitService
import SwiftData
import SwiftUI
import VitalModels

struct TrainingPerformanceDetailView: View {
    @State private var state: TrainingAnalyticsState
    @State private var loadTrigger: UInt64 = 0
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Environment(\.modelContext) private var modelContext
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    init(state: TrainingAnalyticsState? = nil) {
        let resolved = state ?? TrainingAnalyticsState(selectedWindow: .twelveWeeks, isOverviewMode: false)
        _state = State(initialValue: resolved)
    }

    var body: some View {
        GeometryReader { geometry in
            let useTwoColumns = geometry.size.width >= 820
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    DesignSegmentedBar(
                        items: TrainingAnalyticsWindow.allCases.map { ($0, $0.localizedShortLabel) },
                        selection: Binding(
                            get: { state.selectedWindow },
                            set: { newWindow in
                                guard newWindow != state.selectedWindow else { return }
                                state.selectedWindow = newWindow
                                loadTrigger &+= 1
                            }
                        )
                    )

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
                        DesignStateView(
                            .error,
                            title: String(
                                localized: "training_detail_error_title",
                                defaultValue: "Unable to load training analytics",
                                comment: "Error state title for training performance detail"
                            ),
                            message: String(
                                localized: "training_detail_error_message",
                                defaultValue: "Could not read local workout records right now.",
                                comment: "Error state message for training performance detail"
                            ),
                            actionTitle: String(
                                localized: "training_retry_action",
                                defaultValue: "Retry",
                                comment: "Retry loading training analytics"
                            ),
                            action: { loadTrigger &+= 1 }
                        )
                    case .populated(let snapshot):
                        if useTwoColumns {
                            HStack(alignment: .top, spacing: Space.md) {
                                leftSummaryColumn(snapshot: snapshot)
                                    .frame(maxWidth: .infinity, alignment: .top)
                                rightTrendsColumn(snapshot: snapshot)
                                    .frame(maxWidth: .infinity, alignment: .top)
                            }
                        } else {
                            leftSummaryColumn(snapshot: snapshot)
                            rightTrendsColumn(snapshot: snapshot)
                        }
                    }
                }
                .padding(Space.md)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .navigationTitle(
            String(
                localized: "training_detail_title",
                defaultValue: "Strength & Performance",
                comment: "Navigation title for training performance analytics detail view"
            )
        )
        .refreshable {
            await reloadAnalytics()
        }
        .task(id: loadTrigger) {
            registerRevocationHandlerIfNeeded()
            await reloadAnalytics()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                loadTrigger &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
            state.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
            loadTrigger &+= 1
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

    // MARK: - Columns

    @ViewBuilder
    private func leftSummaryColumn(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            selectedWeekOverviewCard(snapshot: snapshot)
            muscleGroupBalanceCard(items: state.selectedWeekMuscleGroupBalance)
        }
    }

    @ViewBuilder
    private func rightTrendsColumn(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            TrainingVolumeChart(
                buckets: snapshot.weeklyBuckets,
                selectedWeekStart: state.selectedWeekStart,
                onSelectWeek: { state.selectWeek($0) }
            )
            TrainingLoadBalanceChart(
                summary: snapshot.loadSummary,
                hasHealthKitContribution: snapshot.hasHealthKitContribution
            )
            TrainingOneRMChart(
                progressions: snapshot.exerciseOneRMProgressions,
                selectedExerciseID: state.selectedExerciseID,
                weightUnit: weightUnit,
                onSelectExercise: { state.selectExercise($0) }
            )
        }
    }

    // MARK: - Card 1: Selected Week Overview + ACWR Sweet Spot

    private func selectedWeekOverviewCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let bucket = state.selectedWeekBucket ?? snapshot.weeklyBuckets.last
        let badge = TrainingAnalyticsFormatter.acwrBadge(for: snapshot.loadSummary.acwrStatus)

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_selected_week_title",
                        defaultValue: "Selected Week Summary",
                        comment: "Title for selected week training summary card"
                    ),
                    icon: "dumbbell.fill"
                )
                Spacer(minLength: Space.xs)
                if let bucket {
                    Text(TrainingAnalyticsFormatter.weekRangeLabel(start: bucket.weekStartDate, end: bucket.weekEndDate))
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                }
            }

            HStack(spacing: Space.sm) {
                summaryTile(
                    title: String(localized: "training_metric_volume", defaultValue: "Volume", comment: "Weekly volume metric title"),
                    value: TrainingAnalyticsFormatter.volume(bucket?.volumeKg ?? 0)
                )
                summaryTile(
                    title: String(localized: "training_metric_working_sets", defaultValue: "Working Sets", comment: "Weekly working sets metric title"),
                    value: "\(bucket?.workingSetCount ?? 0)"
                )
                summaryTile(
                    title: String(localized: "training_metric_sessions", defaultValue: "Sessions", comment: "Weekly workout sessions metric title"),
                    value: "\(bucket?.workoutCount ?? 0)"
                )
            }

            Text(
                String(
                    localized: "training_excludes_warmup_note",
                    defaultValue: "Excludes warmup and incomplete sets.",
                    comment: "Note explaining warmup and incomplete sets are excluded from volume and set count"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)

            Divider()

            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(
                        String(
                            localized: "training_acwr_section_label",
                            defaultValue: "ACWR Workload Ratio",
                            comment: "ACWR indicator section header"
                        )
                    )
                    .font(TypeScale.meta.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    Spacer(minLength: Space.xs)
                    StatusPill(badge.label, tone: pillTone(badge.tone))
                }

                if let acwr = snapshot.loadSummary.acuteChronicWorkloadRatio {
                    acwrGaugeBar(acwr: acwr)
                } else {
                    let elapsed = snapshot.loadSummary.baselineDaysElapsed
                    let required = snapshot.loadSummary.minimumACWRBaselineDays
                    Text(
                        String(
                            localized: "training_acwr_baseline_progress",
                            defaultValue: "Building 42-day baseline (\(elapsed)/\(required) days). ACWR unlocks after 42 calendar days.",
                            comment: "Explanation shown when ACWR baseline has fewer than 42 days"
                        )
                    )
                    .font(TypeScale.meta.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                }
            }
        }
    }

    private func summaryTile(title: String, value: String) -> some View {
        CardInner {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(1)
                Text(value)
                    .font(TypeScale.title.monospacedDigit().weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func acwrGaugeBar(acwr: Double) -> some View {
        let clampedFraction = min(max(acwr / 2.0, 0), 1)
        let sweetStart: CGFloat = 0.8 / 2.0
        let sweetWidth: CGFloat = (1.3 - 0.8) / 2.0

        return VStack(alignment: .leading, spacing: Space.xxs) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.neutrals.inner)
                        .frame(height: 8)
                    Capsule()
                        .fill(theme.success.opacity(0.35))
                        .frame(width: width * sweetWidth, height: 8)
                        .offset(x: width * sweetStart)
                    Circle()
                        .fill(theme.primary.primary)
                        .frame(width: 14, height: 14)
                        .offset(x: max(0, min(width - 14, width * clampedFraction - 7)))
                }
            }
            .frame(height: 16)

            HStack {
                Text("0.0")
                Spacer()
                Text(
                    String(
                        localized: "training_acwr_sweet_zone_range",
                        defaultValue: "Sweet Spot 0.8–1.3",
                        comment: "Label showing ACWR sweet spot range"
                    )
                )
                Spacer()
                Text(TrainingAnalyticsFormatter.acwrText(acwr))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.neutrals.text1)
            }
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.neutrals.text3)
        }
    }

    // MARK: - Card 2: Muscle Group Working-Set Balance

    private func muscleGroupBalanceCard(items: [MuscleGroupBalanceItem]) -> some View {
        Card {
            SectionHeader(
                String(
                    localized: "training_muscle_balance_title",
                    defaultValue: "Muscle Group Balance",
                    comment: "Title for muscle group working set balance card"
                ),
                icon: "figure.arms.open"
            )

            if items.isEmpty {
                Text(
                    String(
                        localized: "training_muscle_balance_empty",
                        defaultValue: "No completed working sets recorded in the selected week.",
                        comment: "Empty state text for selected week muscle group balance"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
            } else {
                VStack(spacing: Space.sm) {
                    ForEach(items) { item in
                        let groupName = MuscleGroup(rawValue: item.muscleGroupRawValue)?.localizedName
                            ?? item.muscleGroupRawValue
                        let percentage = Int((item.setShare * 100).rounded())
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            HStack {
                                Text(groupName)
                                    .font(TypeScale.meta.weight(.medium))
                                    .foregroundStyle(theme.neutrals.text1)
                                Spacer()
                                Text(
                                    String(
                                        localized: "training_muscle_sets_share",
                                        defaultValue: "\(item.workingSetCount) sets · \(percentage)%",
                                        comment: "Working set count and share percentage for a muscle group"
                                    )
                                )
                                .font(TypeScale.meta.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text2)
                            }
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(theme.neutrals.inner)
                                    Capsule()
                                        .fill(theme.primary.primary)
                                        .frame(width: max(4, proxy.size.width * CGFloat(item.setShare)))
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func reloadAnalytics() async {
        await state.load(
            container: modelContext.container,
            service: healthKitService,
            cache: healthDataCache,
            coordinator: revocationCoordinator,
            window: state.selectedWindow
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

    private func pillTone(_ category: TrainingPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .neutral: .neutral
        }
    }
}

#Preview("TrainingPerformanceDetailView — Populated Light") {
    NavigationStack {
        TrainingPerformanceDetailView(state: .previewPopulated(window: .twelveWeeks))
    }
    .designThemePreview()
}

#Preview("TrainingPerformanceDetailView — Empty Dark") {
    NavigationStack {
        TrainingPerformanceDetailView(state: .previewEmpty(window: .twelveWeeks))
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
