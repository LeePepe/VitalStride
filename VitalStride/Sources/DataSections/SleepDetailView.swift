import Charts
import DesignKit
import HealthKitService
import OSLog
import SwiftUI

struct SleepDetailView: View {
    @State private var state: SleepAnalyticsState
    @State private var couplingState = HeartSleepCouplingState()
    @State private var chartSelectionDate: Date?
    @State private var authCheckRevision: UInt64 = 0
    @State private var windowLoadTrigger: UInt64 = 0
    @State private var requestedWindow: SleepAnalyticsWindow
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @Environment(\.healthDataCache) private var cache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    private let logger = Logger(subsystem: "com.vitalstride", category: "SleepDetail")

    init(state: SleepAnalyticsState? = nil) {
        let resolvedState = state ?? SleepAnalyticsState(selectedWindow: .sevenDays)
        _state = State(initialValue: resolvedState)
        _requestedWindow = State(initialValue: resolvedState.selectedWindow)
    }

    var body: some View {
        GeometryReader { geometry in
            let useTwoColumns = geometry.size.width >= 820
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    DesignSegmentedBar(
                        items: SleepAnalyticsWindow.allCases.map { ($0, $0.localizedShortLabel) },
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
                            title: String(localized: "sleep_loading_title", defaultValue: "Loading sleep analysis", comment: "Loading sleep analysis title"),
                            message: String(localized: "sleep_loading_message", defaultValue: "Calculating overnight stages, debt, and schedule rhythm.", comment: "Loading sleep analysis message")
                        )
                    case .empty:
                        DesignStateView(
                            .empty,
                            title: String(localized: "sleep_empty_title", defaultValue: "No sleep data yet", comment: "Empty sleep title"),
                            message: String(localized: "sleep_empty_subtitle", defaultValue: "Wear Apple Watch to bed or allow Sleep access in Health to view stages and trends.", comment: "Empty sleep subtitle")
                        )
                    case .error:
                        DesignStateView(
                            .error,
                            title: String(localized: "sleep_error_title", defaultValue: "Unable to load sleep data", comment: "Sleep error title"),
                            message: String(localized: "sleep_error_message", defaultValue: "Unable to load sleep data right now.", comment: "Sleep error message"),
                            actionTitle: String(localized: "sleep_retry_action", defaultValue: "Retry", comment: "Retry loading sleep data"),
                            action: { triggerRefresh() }
                        )
                    case .populated(let analytics):
                        if useTwoColumns {
                            HStack(alignment: .top, spacing: Space.md) {
                                nightDetailColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                                trendsAndRhythmColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                            }
                        } else {
                            nightDetailColumn(analytics: analytics)
                            trendsAndRhythmColumn(analytics: analytics)
                        }

                        moreAnalysisSection

                        sleepDetailAppleHealthAction(
                            trend: analytics.observedNights.map(\.totalSleepDuration)
                        )
                    }
                }
                .padding(Space.md)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .navigationTitle(String(localized: "sleep_detail_title", defaultValue: "Sleep", comment: "Sleep detail navigation title"))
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
            state.resetForAuthorizationRevoked()
            authCheckRevision &+= 1
        }
        .onAppear {
            if revocationToken == nil {
                revocationToken = revocationCoordinator?.registerHandler { persistencePurgeSucceeded in
                    state.resetForAuthorizationRevoked(persistencePurgeSucceeded: persistencePurgeSucceeded)
                }
            }
            logger.info("sleep_detail_opened window_days=\(state.selectedWindow.days)")
        }
        .onDisappear {
            if let token = revocationToken {
                revocationCoordinator?.unregisterHandler(token)
                revocationToken = nil
            }
        }
    }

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

    private func windowFailureBanner(failedWindow: SleepAnalyticsWindow) -> some View {
        let windowLabel = failedWindow.localizedShortLabel
        return Card {
            HStack(spacing: Space.sm) {
                Text(
                    String(
                        localized: "sleep_window_switch_failed",
                        defaultValue: "Unable to load \(windowLabel) sleep data.",
                        comment: "Inline banner when switching sleep window fails while keeping previous data"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                Spacer(minLength: Space.xs)
                Button {
                    triggerRefresh()
                } label: {
                    Text(String(localized: "sleep_retry_action", defaultValue: "Retry", comment: "Retry loading sleep data"))
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.primary.primary)
                        .frame(minHeight: Space.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var moreAnalysisSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            AIDataAnalysisSection(sampleType: .sleepAnalysis)

            Card {
                NavigationLink {
                    HeartSleepCouplingDetailView(state: couplingState)
                        .task {
                            await couplingState.load(cache: cache)
                        }
                } label: {
                    HStack(spacing: Space.xs) {
                        Label(
                            String(
                                localized: "heart_sleep_coupling_entry",
                                defaultValue: "Heart & Sleep coupling",
                                comment: "Heart and sleep detail entry"
                            ),
                            systemImage: "heart.text.square.fill"
                        )
                        .font(TypeScale.body.weight(.medium))
                        .foregroundStyle(theme.neutrals.text1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                    }
                    .frame(maxWidth: .infinity, minHeight: Space.minTapTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Section 1: Night Detail

    @ViewBuilder
    private func nightDetailColumn(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if let night = state.selectedNight {
                nightStepperBar(night: night)
                nightHeroAndHypnogramCard(night: night, targetDuration: analytics.debt.targetDuration)
                stageBreakdownCard(night: night)
                nocturnalPhysiologyCard(night: night)
            } else {
                Card {
                    SectionHeader(
                        String(localized: "sleep_night_empty_title", defaultValue: "No sleep in this window", comment: "Empty night detail card when window has no observations but 14D debt exists"),
                        icon: "moon.zzz"
                    )
                    Text(
                        String(
                            localized: "sleep_night_empty_subtitle",
                            defaultValue: "Try switching to 30D or 90D to inspect earlier nights.",
                            comment: "Hint to switch sleep window when current window has no recorded nights"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                }
            }
        }
    }

    private func nightStepperBar(night: SleepNightAnalytics) -> some View {
        HStack(spacing: Space.xs) {
            Button {
                state.stepToPreviousNight()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state.canStepToPreviousNight ? theme.neutrals.text1 : theme.neutrals.text3)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.canStepToPreviousNight)
            .accessibilityLabel(String(localized: "sleep_prev_night", defaultValue: "Previous night", comment: "Previous recorded night button"))

            Spacer(minLength: Space.xxs)

            Text(SleepAnalyticsFormatter.nightTitle(night))
                .font(TypeScale.title.monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: Space.xxs)

            Button {
                state.stepToNextNight()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state.canStepToNextNight ? theme.neutrals.text1 : theme.neutrals.text3)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.canStepToNextNight)
            .accessibilityLabel(String(localized: "sleep_next_night", defaultValue: "Next night", comment: "Next recorded night button"))
        }
        .padding(.horizontal, Space.xs)
        .background(theme.neutrals.card, in: RoundedRectangle(cornerRadius: Radius.control))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.control)
                .stroke(theme.neutrals.border, lineWidth: 1)
        )
    }

    private func nightHeroAndHypnogramCard(
        night: SleepNightAnalytics,
        targetDuration: TimeInterval
    ) -> some View {
        let badge = SleepAnalyticsFormatter.statusBadge(
            totalSleep: night.totalSleepDuration,
            target: targetDuration
        )
        let targetRatio = targetDuration > 0 ? night.totalSleepDuration / targetDuration : 0
        let efficiencyPercent = Int((night.sleepEfficiency * 100).rounded())
        let inBedText = SleepAnalyticsFormatter.duration(night.inBedDuration)

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_night_overview_title", defaultValue: "Overnight Summary", comment: "Overnight summary section header"),
                    icon: "moon.stars.fill"
                )
                Spacer(minLength: Space.xs)
                StatusPill(badge.label, tone: pillTone(badge.tone))
            }

            HStack(alignment: .center, spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(SleepAnalyticsFormatter.duration(night.totalSleepDuration))
                        .font(TypeScale.display)
                        .foregroundStyle(theme.neutrals.text1)

                    Text(
                        String(
                            localized: "sleep_in_bed_efficiency_meta",
                            defaultValue: "In bed \(inBedText) · \(efficiencyPercent)% efficiency",
                            comment: "In bed duration and sleep efficiency summary"
                        )
                    )
                    .font(TypeScale.meta.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                RingGauge(value: targetRatio, size: 56, stroke: 6, color: theme.accent)
                    .accessibilityLabel(
                        String(
                            localized: "sleep_target_gauge_a11y",
                            defaultValue: "Sleep target completion \(Int(min(1, max(0, targetRatio)) * 100)) percent",
                            comment: "Target completion ring accessibility label"
                        )
                    )
            }

            Divider()
                .overlay(theme.neutrals.border)

            SleepHypnogramChart(night: night)
        }
    }

    private func stageBreakdownCard(night: SleepNightAnalytics) -> some View {
        let totalOccupied = max(1, night.totalSleepDuration + night.awakeDuration)
        let deepFraction = night.deepDuration / totalOccupied
        let coreFraction = night.coreDuration / totalOccupied
        let remFraction = night.remDuration / totalOccupied
        let awakeFraction = night.awakeDuration / totalOccupied

        return Card {
            SectionHeader(
                String(localized: "sleep_stages_title", defaultValue: "Sleep Stages", comment: "Sleep stages breakdown header"),
                icon: "chart.bar.xaxis"
            )

            GeometryReader { geometry in
                HStack(spacing: 2) {
                    if deepFraction > 0 {
                        Rectangle().fill(theme.chart(3)).frame(width: geometry.size.width * deepFraction)
                    }
                    if coreFraction > 0 {
                        Rectangle().fill(theme.chart(0)).frame(width: geometry.size.width * coreFraction)
                    }
                    if remFraction > 0 {
                        Rectangle().fill(theme.chart(2)).frame(width: geometry.size.width * remFraction)
                    }
                    if awakeFraction > 0 {
                        Rectangle().fill(theme.secondaryForeground).frame(width: geometry.size.width * awakeFraction)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)

            VStack(spacing: 0) {
                stageRow(
                    color: theme.chart(3),
                    title: String(localized: "sleep_stage_deep", defaultValue: "Deep", comment: "Deep sleep stage"),
                    duration: night.deepDuration,
                    detail: "\(Int((night.deepDuration / max(1, night.totalSleepDuration) * 100).rounded()))%"
                )
                Divider().overlay(theme.neutrals.border)
                stageRow(
                    color: theme.chart(0),
                    title: String(localized: "sleep_stage_core", defaultValue: "Core", comment: "Core sleep stage"),
                    duration: night.coreDuration,
                    detail: "\(Int((night.coreDuration / max(1, night.totalSleepDuration) * 100).rounded()))%"
                )
                Divider().overlay(theme.neutrals.border)
                stageRow(
                    color: theme.chart(2),
                    title: String(localized: "sleep_stage_rem", defaultValue: "REM", comment: "REM sleep stage"),
                    duration: night.remDuration,
                    detail: "\(Int((night.remDuration / max(1, night.totalSleepDuration) * 100).rounded()))%"
                )
                Divider().overlay(theme.neutrals.border)
                stageRow(
                    color: theme.secondaryForeground,
                    title: String(localized: "sleep_stage_waso", defaultValue: "Awake (WASO)", comment: "Wake after sleep onset stage"),
                    duration: night.awakeDuration,
                    detail: String(
                        localized: "sleep_wake_count_meta",
                        defaultValue: "\(night.wakeCount) wakes",
                        comment: "Mid-sleep wake count"
                    )
                )
            }
        }
    }

    private func stageRow(color: Color, title: String, duration: TimeInterval, detail: String) -> some View {
        HStack(spacing: Space.xs) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(title)
                .font(TypeScale.body)
                .foregroundStyle(theme.neutrals.text1)
            Spacer()
            Text(SleepAnalyticsFormatter.duration(duration))
                .font(TypeScale.num.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
            Text(detail)
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
    }

    private func nocturnalPhysiologyCard(night: SleepNightAnalytics) -> some View {
        let latencyText = night.sleepOnsetLatency.map { SleepAnalyticsFormatter.duration($0) } ?? "--"
        let minHRText = night.minSleepHeartRate.map { SleepAnalyticsFormatter.bpm($0) } ?? "--"
        let hrvText = night.sleepHRV.map { SleepAnalyticsFormatter.milliseconds($0) } ?? "--"

        return Card {
            SectionHeader(
                String(localized: "sleep_physiology_title", defaultValue: "Nocturnal Physiology", comment: "Nocturnal physiology card header"),
                icon: "waveform.path.ecg"
            )

            HStack(spacing: Space.xs) {
                physiologyCell(
                    title: String(localized: "sleep_onset_latency", defaultValue: "Onset Latency", comment: "Sleep onset latency label"),
                    value: latencyText
                )
                physiologyCell(
                    title: String(localized: "sleep_min_hr", defaultValue: "Min Sleep HR", comment: "Minimum sleep heart rate label"),
                    value: minHRText
                )
                physiologyCell(
                    title: String(localized: "sleep_hrv", defaultValue: "Sleep HRV", comment: "Sleep HRV label"),
                    value: hrvText
                )
            }

            Text(
                String(
                    localized: "sleep_physiology_footnote",
                    defaultValue: "Calculated strictly from samples recorded within the sleep window.",
                    comment: "Footnote explaining sleep window physiology filtering"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)
        }
    }

    private func physiologyCell(title: String, value: String) -> some View {
        CardInner {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(value)
                    .font(TypeScale.title.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Section 2: Trends & Rhythm

    @ViewBuilder
    private func trendsAndRhythmColumn(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            stackedTrendCard(analytics: analytics)
            sleepDebtCard(debt: analytics.debt)
            SleepConsistencyChart(analytics: analytics)
        }
    }

    private func stackedTrendCard(analytics: SleepWindowAnalytics) -> some View {
        let hasObservedNights = analytics.observedCount > 0
        let avgEfficiency = Int((analytics.averageEfficiency * 100).rounded())
        let targetHours = analytics.debt.targetDuration / 3_600.0
        let targetMetCount = analytics.targetMetCount
        let windowDays = analytics.windowDays

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_trends_title", defaultValue: "Duration & Stage Trend", comment: "Duration and stage trend card header"),
                    icon: "chart.bar.fill"
                )
                Spacer(minLength: Space.xs)
                if hasObservedNights {
                    StatusPill(
                        String(
                            localized: "sleep_efficiency_pill",
                            defaultValue: "\(avgEfficiency)% eff.",
                            comment: "Average sleep efficiency pill"
                        ),
                        tone: avgEfficiency >= 85 ? .success : .primary
                    )
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(hasObservedNights ? SleepAnalyticsFormatter.duration(analytics.averageTotalSleep) : "--")
                    .font(TypeScale.display)
                    .foregroundStyle(theme.neutrals.text1)
                Text(
                    String(
                        localized: "sleep_target_met_meta",
                        defaultValue: "\(targetMetCount)/\(windowDays) nights on target",
                        comment: "Nights meeting sleep target in window"
                    )
                )
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
            }

            Chart {
                ForEach(analytics.calendarDays) { slot in
                    if let night = slot.night {
                        let isSelected = state.selectedNight?.nightDate == night.nightDate
                        let opacity = isSelected ? 1.0 : 0.72
                        BarMark(
                            x: .value("Night", slot.nightDate, unit: .day),
                            y: .value("Deep", night.deepDuration / 3_600.0)
                        )
                        .foregroundStyle(theme.chart(3).opacity(opacity))

                        BarMark(
                            x: .value("Night", slot.nightDate, unit: .day),
                            y: .value("Core", night.coreDuration / 3_600.0)
                        )
                        .foregroundStyle(theme.chart(0).opacity(opacity))

                        BarMark(
                            x: .value("Night", slot.nightDate, unit: .day),
                            y: .value("REM", night.remDuration / 3_600.0)
                        )
                        .foregroundStyle(theme.chart(2).opacity(opacity))
                    }
                }

                RuleMark(y: .value("Target", targetHours))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(theme.accent)
            }
            .chartXScale(domain: trendXDomain(for: analytics))
            .chartXSelection(value: $chartSelectionDate)
            .onChange(of: chartSelectionDate) { _, newValue in
                if let newValue {
                    state.selectNight(near: newValue)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: analytics.windowDays <= 7 ? 7 : 5)) { _ in
                    AxisValueLabel(format: analytics.windowDays <= 7 ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day())
                }
            }
            .chartYAxis {
                AxisMarks(values: .stride(by: 2)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let hours = value.as(Double.self) {
                            Text(SleepAnalyticsFormatter.axisHours(Int(hours)))
                                .font(TypeScale.meta.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text3)
                        }
                    }
                }
            }
            .frame(height: 190)

            if analytics.missingCount > 0 {
                let missingCount = analytics.missingCount
                Text(
                    String(
                        localized: "sleep_trend_missing_footnote",
                        defaultValue: "\(missingCount) unrecorded nights left blank in this window.",
                        comment: "Footnote explaining blank gaps for missing nights"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text3)
            }
        }
    }

    private func sleepDebtCard(debt: SleepCalendarDebt) -> some View {
        let has7d = debt.observedNightCount7d > 0
        let has14d = debt.observedNightCount14d > 0
        let sevenDayText = has7d ? SleepAnalyticsFormatter.signedDebtHours(debt.sevenDayDebt) : "--"
        let fourteenDayText = has14d ? SleepAnalyticsFormatter.signedDebtHours(debt.fourteenDayDebt) : "--"
        let missing7 = debt.missingNightCount7d
        let missing14 = debt.missingNightCount14d

        return Card {
            SectionHeader(
                String(localized: "sleep_debt_title", defaultValue: "Sleep Debt", comment: "Sleep debt card header"),
                icon: "battery.50percent"
            )

            HStack(spacing: Space.xs) {
                debtMetricCell(
                    title: String(localized: "sleep_debt_7d", defaultValue: "7D Debt", comment: "7-day sleep debt label"),
                    value: sevenDayText,
                    ratio: has7d ? min(1.0, debt.sevenDayDebt / max(1.0, debt.targetDuration * 2.0)) : 0,
                    tint: has7d && debt.sevenDayDebt > 3 * 3_600 ? theme.warning : theme.accent
                )
                debtMetricCell(
                    title: String(localized: "sleep_debt_14d", defaultValue: "14D Debt", comment: "14-day sleep debt label"),
                    value: fourteenDayText,
                    ratio: has14d ? min(1.0, debt.fourteenDayDebt / max(1.0, debt.targetDuration * 3.0)) : 0,
                    tint: has14d && debt.fourteenDayDebt > 6 * 3_600 ? theme.danger : theme.primary.primary
                )
            }

            Text(
                String(
                    localized: "sleep_debt_missing_summary",
                    defaultValue: "Missing nights: 7D \(missing7) · 14D \(missing14)",
                    comment: "Missing nights count for 7-day and 14-day sleep debt windows"
                )
            )
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
        }
    }

    private func debtMetricCell(
        title: String,
        value: String,
        ratio: Double,
        tint: Color
    ) -> some View {
        CardInner {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                Text(value)
                    .font(TypeScale.title.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.neutrals.border)
                        Capsule()
                            .fill(tint)
                            .frame(width: geometry.size.width * min(1.0, max(0.0, ratio)))
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func trendXDomain(for analytics: SleepWindowAnalytics) -> ClosedRange<Date> {
        let first = analytics.calendarDays.first?.nightDate ?? analytics.anchorEndNight
        let last = analytics.calendarDays.last?.nightDate ?? analytics.anchorEndNight
        let paddedEnd = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
        return first...paddedEnd
    }

    private func pillTone(_ category: SleepPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .danger: .danger
        }
    }
}

#Preview("SleepDetailView — Populated Light") {
    NavigationStack {
        SleepDetailView(state: .previewPopulated(includeMissingGap: true))
    }
    .designThemePreview()
}

#Preview("SleepDetailView — Empty Dark") {
    NavigationStack {
        SleepDetailView(state: .previewEmpty())
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
