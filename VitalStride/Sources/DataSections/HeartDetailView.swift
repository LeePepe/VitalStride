import DesignKit
import HealthKitService
import OSLog
import SwiftUI

struct HeartDetailView: View {
    @State private var state: HeartAnalyticsState
    @State private var authCheckRevision: UInt64 = 0
    @State private var windowLoadTrigger: UInt64 = 0
    @State private var requestedWindow: HeartAnalyticsWindow
    @State private var showMoreAnalysis = false
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?

    @Environment(\.healthDataCache) private var cache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    private let logger = Logger(subsystem: "com.vitalstride", category: "HeartDetail")

    init(state: HeartAnalyticsState? = nil) {
        let resolved = state ?? HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        _state = State(initialValue: resolved)
        _requestedWindow = State(initialValue: resolved.selectedWindow)
    }

    var body: some View {
        GeometryReader { geometry in
            let useTwoColumns = geometry.size.width >= 820
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    DesignSegmentedBar(
                        items: HeartAnalyticsWindow.allCases.map { ($0, $0.localizedShortLabel) },
                        selection: Binding(
                            get: { state.selectedWindow },
                            set: { newWindow in
                                guard newWindow != state.selectedWindow else { return }
                                state.selectedWindow = newWindow
                                requestedWindow = newWindow
                                windowLoadTrigger &+= 1
                            }
                        )
                    )

                    if let failedWindow = state.failedWindow, state.loadState.windowAnalytics != nil {
                        windowFailureBanner(failedWindow: failedWindow)
                    }

                    switch state.loadState {
                    case .loading:
                        DesignStateView(
                            .loading,
                            title: String(
                                localized: "heart_loading_title",
                                defaultValue: "Loading heart & recovery analytics",
                                comment: "Loading heart analytics title"
                            ),
                            message: String(
                                localized: "heart_loading_message",
                                defaultValue: "Calculating 60-day HRV corridor, resting heart rate, and cardio fitness.",
                                comment: "Loading heart analytics message"
                            )
                        )
                    case .empty:
                        DesignStateView(
                            .empty,
                            title: String(
                                localized: "heart_empty_title",
                                defaultValue: "No heart & recovery data in this window",
                                comment: "Empty heart analytics title"
                            ),
                            message: String(
                                localized: "heart_empty_subtitle",
                                defaultValue: "Try switching to 30D, 90D, or 1Y, or allow Heart permissions in Apple Health.",
                                comment: "Empty heart analytics subtitle"
                            )
                        )
                    case .error:
                        DesignStateView(
                            .error,
                            title: String(
                                localized: "heart_error_title",
                                defaultValue: "Unable to load heart data",
                                comment: "Heart error state title"
                            ),
                            message: String(
                                localized: "heart_error_message",
                                defaultValue: "Unable to load heart and recovery metrics right now.",
                                comment: "Heart error state message"
                            ),
                            actionTitle: String(
                                localized: "heart_retry_action",
                                defaultValue: "Retry",
                                comment: "Retry loading heart data"
                            ),
                            action: { triggerRefresh() }
                        )
                    case .populated(let analytics):
                        if useTwoColumns {
                            HStack(alignment: .top, spacing: Space.md) {
                                dailySnapshotColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                                multiPeriodTrendsColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                            }
                        } else {
                            dailySnapshotColumn(analytics: analytics)
                            multiPeriodTrendsColumn(analytics: analytics)
                        }

                        moreAnalysisSection(analytics: analytics)

                        PlatformHealthDetailActionButton(
                            title: String(
                                localized: "heart_apple_health_action",
                                defaultValue: "Open Heart Data in Apple Health",
                                comment: "Button to open Apple Health for heart metrics"
                            ),
                            trend: analytics.calendarDays.compactMap { $0.day?.hrvSDNN }
                        )
                    }
                }
                .padding(Space.md)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .navigationTitle(
            String(
                localized: "heart_detail_title",
                defaultValue: "Heart & Recovery",
                comment: "Heart and recovery detail navigation title"
            )
        )
        .refreshable {
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: state.selectedWindow,
                forceRefresh: true
            )
        }
        .task(id: windowLoadTrigger) {
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: requestedWindow
            )
        }
        .task(id: authCheckRevision) {
            guard authCheckRevision > 0 else { return }
            await state.revalidateOnForeground(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: state.selectedWindow
            )
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                authCheckRevision &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
            state.resetForAuthorizationRevoked(newEpoch: revocationCoordinator?.revocationEpoch)
            authCheckRevision &+= 1
        }
        .onAppear {
            if revocationToken == nil {
                revocationToken = revocationCoordinator?.registerHandler { persistencePurgeSucceeded in
                    state.resetForAuthorizationRevoked(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: persistencePurgeSucceeded
                    )
                }
            }
            logger.info("heart_detail_opened window_days=\(state.selectedWindow.dayCount)")
        }
        .onDisappear {
            if let token = revocationToken {
                revocationCoordinator?.unregisterHandler(token)
                revocationToken = nil
            }
        }
    }

    // MARK: - Actions

    private func triggerRefresh() {
        let targetWindow = state.failedWindow ?? state.selectedWindow
        requestedWindow = targetWindow
        Task {
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: targetWindow,
                forceRefresh: true
            )
        }
    }

    private func selectDayAndLoadHR(_ targetDay: Date?) {
        guard let targetDay else { return }
        Task {
            await state.loadSelectedDayHeartRate(
                dayDate: targetDay,
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator
            )
        }
    }

    // MARK: - Banner

    private func windowFailureBanner(failedWindow: HeartAnalyticsWindow) -> some View {
        let label = failedWindow.localizedShortLabel
        return Card {
            HStack(spacing: Space.sm) {
                Text(
                    String(
                        localized: "heart_window_switch_failed",
                        defaultValue: "Unable to load \(label) heart data.",
                        comment: "Inline banner when switching heart window fails while retaining previous data"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                Spacer(minLength: Space.xs)
                Button {
                    triggerRefresh()
                } label: {
                    Text(String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"))
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.primary.primary)
                        .frame(minHeight: Space.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Left / Top Column: Daily Autonomic Snapshot

    @ViewBuilder
    private func dailySnapshotColumn(analytics: HeartWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if let day = state.selectedDay {
                dayStepperBar(day: day)
                autonomicRecoveryCard(day: day, analytics: analytics)
                allDayHeartRateCard(day: day)
            } else {
                Card {
                    SectionHeader(
                        String(
                            localized: "heart_day_empty_title",
                            defaultValue: "No daily heart snapshot in this window",
                            comment: "Empty daily snapshot card title"
                        ),
                        icon: "heart.slash"
                    )
                    Text(
                        String(
                            localized: "heart_day_empty_subtitle",
                            defaultValue: "Switch to a wider window (30D, 90D, or 1Y) to inspect earlier daily records.",
                            comment: "Hint to switch heart window when current window has no daily records"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                }
            }
        }
    }

    private func dayStepperBar(day: HeartDayAnalytics) -> some View {
        HStack(spacing: Space.xs) {
            Button {
                selectDayAndLoadHR(state.stepToPreviousDay())
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state.canStepToPreviousDay ? theme.neutrals.text1 : theme.neutrals.text3)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.canStepToPreviousDay)
            .accessibilityLabel(String(localized: "heart_prev_day", defaultValue: "Previous day", comment: "Previous recorded day button"))

            Spacer(minLength: Space.xxs)

            Text(HeartAnalyticsFormatter.dayTitle(day.dayDate))
                .font(TypeScale.title.monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: Space.xxs)

            Button {
                selectDayAndLoadHR(state.stepToNextDay())
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state.canStepToNextDay ? theme.neutrals.text1 : theme.neutrals.text3)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.canStepToNextDay)
            .accessibilityLabel(String(localized: "heart_next_day", defaultValue: "Next day", comment: "Next recorded day button"))
        }
        .padding(.horizontal, Space.xs)
        .background(theme.neutrals.card, in: RoundedRectangle(cornerRadius: Radius.control))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.control)
                .stroke(theme.neutrals.border, lineWidth: 1)
        )
    }

    private func autonomicRecoveryCard(
        day: HeartDayAnalytics,
        analytics: HeartWindowAnalytics
    ) -> some View {
        let badge = HeartAnalyticsFormatter.corridorBadge(for: day.hrvCorridorStatus)
        let hrvValueText = day.hrvSDNN.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let hrvDeltaText: String = if let hrv = day.hrvSDNN, let mean = analytics.hrvCorridor.mean, analytics.hrvCorridor.isAvailable {
            String(
                localized: "heart_delta_vs_60d",
                defaultValue: "\(HeartAnalyticsFormatter.signedMilliseconds(hrv - mean)) vs 60D",
                comment: "HRV delta compared to 60-day personal mean"
            )
        } else {
            String(
                localized: "heart_baseline_building_short",
                defaultValue: "Baseline \(analytics.hrvCorridor.observedDays)/\(analytics.hrvCorridor.requiredDays)d",
                comment: "Short 60-day baseline building progress"
            )
        }

        let rhrValueText = day.restingHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let rhrDeltaText: String = if let rhr = day.restingHeartRate, let mean = analytics.rhrCorridor.mean, analytics.rhrCorridor.isAvailable {
            String(
                localized: "heart_rhr_delta_vs_60d",
                defaultValue: "\(HeartAnalyticsFormatter.signedBPM(rhr - mean)) vs 60D",
                comment: "RHR delta compared to 60-day baseline"
            )
        } else {
            String(
                localized: "heart_baseline_building_short",
                defaultValue: "Baseline \(analytics.rhrCorridor.observedDays)/\(analytics.rhrCorridor.requiredDays)d",
                comment: "Short 60-day baseline building progress"
            )
        }

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "heart_autonomic_card_title",
                        defaultValue: "Autonomic Recovery",
                        comment: "Daily autonomic recovery card header"
                    ),
                    icon: "waveform.path.ecg"
                )
                Spacer(minLength: Space.xs)
                StatusPill(badge.label, tone: pillTone(badge.tone))
            }

            HStack(spacing: Space.xs) {
                metricInnerCell(
                    title: String(localized: "heart_metric_hrv", defaultValue: "HRV (SDNN)", comment: "HRV metric label"),
                    value: hrvValueText,
                    subtitle: hrvDeltaText
                )
                metricInnerCell(
                    title: String(localized: "heart_metric_rhr", defaultValue: "Resting HR", comment: "Resting heart rate label"),
                    value: rhrValueText,
                    subtitle: rhrDeltaText
                )
            }

            corridorPositionBar(day: day, corridor: analytics.hrvCorridor)
        }
    }

    @ViewBuilder
    private func corridorPositionBar(
        day: HeartDayAnalytics,
        corridor: HeartBaselineCorridor
    ) -> some View {
        if corridor.isAvailable,
           let lower = corridor.lowerBound,
           let upper = corridor.upperBound,
           let mean = corridor.mean {
            let span = max(1.0, upper - lower)
            let domainLow = max(0.0, lower - span * 0.5)
            let domainHigh = upper + span * 0.5
            let domainSpan = max(1.0, domainHigh - domainLow)
            let corridorStartFrac = (lower - domainLow) / domainSpan
            let corridorEndFrac = (upper - domainLow) / domainSpan
            let markerFrac: Double? = day.hrvSDNN.map { min(1.0, max(0.0, ($0 - domainLow) / domainSpan)) }

            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack {
                    Text(
                        String(
                            localized: "heart_corridor_bar_label",
                            defaultValue: "60-Day HRV Corridor",
                            comment: "Label for 60-day HRV corridor position bar"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                    Spacer()
                    Text("\(Int(lower.rounded()))–\(Int(upper.rounded())) ms (avg \(Int(mean.rounded())))")
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                }

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(theme.neutrals.border)
                            .frame(height: 8)

                        Capsule()
                            .fill(theme.accent.opacity(0.35))
                            .frame(
                                width: max(8, geometry.size.width * (corridorEndFrac - corridorStartFrac)),
                                height: 8
                            )
                            .offset(x: geometry.size.width * corridorStartFrac)

                        if let markerFrac {
                            Circle()
                                .fill(theme.primary.primary)
                                .frame(width: 12, height: 12)
                                .offset(x: max(0, min(geometry.size.width - 12, geometry.size.width * markerFrac - 6)))
                        }
                    }
                }
                .frame(height: 12)
                .accessibilityHidden(true)
            }
        } else {
            let progress = min(1.0, Double(corridor.observedDays) / Double(max(1, corridor.requiredDays)))
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack {
                    Text(
                        String(
                            localized: "heart_corridor_building_title",
                            defaultValue: "60-Day Corridor Progress",
                            comment: "Progress bar title when 60-day baseline has fewer than 14 observed days"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                    Spacer()
                    Text("\(corridor.observedDays)/\(corridor.requiredDays)")
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                }
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.neutrals.border)
                        Capsule()
                            .fill(theme.accent)
                            .frame(width: geometry.size.width * progress)
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
        }
    }

    private func allDayHeartRateCard(day: HeartDayAnalytics) -> some View {
        let hrSummary: SelectedDayHeartRateSummary? = if let loaded = state.selectedDayHeartRate,
                                                         Calendar.current.isDate(loaded.dayDate, inSameDayAs: day.dayDate) {
            loaded
        } else {
            nil
        }
        let minText = hrSummary?.minHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let avgText = hrSummary?.avgHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let maxText = hrSummary?.maxHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "heart_all_day_hr_title",
                        defaultValue: "All-Day Heart Rate",
                        comment: "All-day heart rate distribution card header"
                    ),
                    icon: "heart.circle.fill"
                )
                Spacer(minLength: Space.xs)
                if state.isLoadingSelectedDayHeartRate {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack(spacing: Space.xs) {
                compactInnerCell(
                    title: String(localized: "heart_hr_min", defaultValue: "Min", comment: "Minimum heart rate label"),
                    value: minText
                )
                compactInnerCell(
                    title: String(localized: "heart_hr_avg", defaultValue: "Avg", comment: "Average heart rate label"),
                    value: avgText
                )
                compactInnerCell(
                    title: String(localized: "heart_hr_max", defaultValue: "Max", comment: "Maximum heart rate label"),
                    value: maxText
                )
            }
        }
    }

    private func metricInnerCell(title: String, value: String, subtitle: String) -> some View {
        CardInner {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                Text(value)
                    .font(TypeScale.display.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(TypeScale.meta.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func compactInnerCell(title: String, value: String) -> some View {
        CardInner {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                Text(value)
                    .font(TypeScale.title.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Right / Bottom Column: Multi-Period Trends

    private func multiPeriodTrendsColumn(analytics: HeartWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HeartHRVCorridorChart(
                analytics: analytics,
                selectedDayDate: state.selectedDay?.dayDate,
                onSelectDate: { date in
                    selectDayAndLoadHR(state.selectDay(near: date))
                }
            )

            HeartRHRTrendChart(
                analytics: analytics,
                selectedDayDate: state.selectedDay?.dayDate,
                onSelectDate: { date in
                    selectDayAndLoadHR(state.selectDay(near: date))
                }
            )

            HeartVO2MaxChart(analytics: analytics)
        }
    }

    // MARK: - Bottom Lazy Local-Only "More Analysis"

    private func moreAnalysisSection(analytics: HeartWindowAnalytics) -> some View {
        Card {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showMoreAnalysis.toggle()
                }
            } label: {
                HStack(spacing: Space.xs) {
                    SectionHeader(
                        String(
                            localized: "heart_more_analysis_title",
                            defaultValue: "More Analysis",
                            comment: "Expandable local-only heart recovery analysis section header"
                        ),
                        icon: "text.magnifyingglass"
                    )
                    Spacer(minLength: Space.xs)
                    Image(systemName: showMoreAnalysis ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                }
                .frame(maxWidth: .infinity, minHeight: Space.minTapTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showMoreAnalysis {
                HeartLocalAnalysisContent(analytics: analytics)
            }
        }
    }

    private func pillTone(_ category: HeartPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .danger: .danger
        }
    }
}

/// Lazily mounted local-only heart recovery interpretation view.
/// Generates deterministic copy strictly from `HeartWindowAnalytics` with zero network
/// requests and zero remote AI providers.
private struct HeartLocalAnalysisContent: View {
    let analytics: HeartWindowAnalytics
    @Environment(\.theme) private var theme

    var body: some View {
        let insights = HeartLocalNarrativeBuilder.buildInsights(from: analytics)
        VStack(alignment: .leading, spacing: Space.sm) {
            Divider().overlay(theme.neutrals.border)

            ForEach(insights) { item in
                HStack(alignment: .top, spacing: Space.xs) {
                    Image(systemName: item.icon)
                        .font(.subheadline)
                        .foregroundStyle(theme.accent)
                        .frame(width: 20, alignment: .center)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(item.title)
                            .font(TypeScale.body.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text1)
                        Text(item.detail)
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Text(
                String(
                    localized: "heart_local_only_footnote",
                    defaultValue: "Computed on-device from your Apple Health records. No health metrics are sent to external servers.",
                    comment: "Privacy footnote confirming local-only deterministic heart analysis"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)
        }
    }
}

#Preview("HeartDetailView — Populated Light") {
    NavigationStack {
        HeartDetailView(state: .previewPopulated(window: .thirtyDays, isOverviewMode: false))
    }
    .designThemePreview()
}

#Preview("HeartDetailView — Empty Dark") {
    NavigationStack {
        HeartDetailView(state: .previewEmpty(isOverviewMode: false))
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
