import Charts
import DesignKit
import HealthKitService
import OSLog
import SwiftUI

struct HeartDetailView: View {
    @State private var state: HeartAnalyticsState
    @State private var authCheckRevision: UInt64 = 0
    @State private var windowLoadTrigger: UInt64 = 0
    @State private var forceNextWindowLoad = false
    @State private var requestedWindow: HeartAnalyticsWindow
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?

    @Environment(\.healthDataCache) private var cache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.theme) private var theme

    private let logger = Logger(subsystem: "com.vitalstride", category: "HeartDetail")
    private let autoLoadOnAppear: Bool

    static let periodSwitcherMinTapSize: CGFloat = Space.minTapTarget

    init(state: HeartAnalyticsState? = nil, autoLoadOnAppear: Bool = true) {
        let resolved = state ?? HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        _state = State(initialValue: resolved)
        _requestedWindow = State(initialValue: resolved.selectedWindow)
        self.autoLoadOnAppear = autoLoadOnAppear
    }

    static func usesSingleColumnBottomGrid(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    static func recentWindowObservedHRVValues(for analytics: HeartWindowAnalytics) -> [Double] {
        let trailingDaysCount = min(7, max(1, analytics.calendarDays.count))
        return analytics.calendarDays
            .suffix(trailingDaysCount)
            .compactMap { $0.day?.hrvSDNN }
            .filter { $0.isFinite && $0 > 0 }
    }

    /// Trailing 7 calendar-day HRV slots preserving missing-day gaps (`nil`) without
    /// compressing earlier observations into the 7-day calendar window.
    static func recentWindowCalendarHRVSlots(for analytics: HeartWindowAnalytics) -> [Double?] {
        let trailingDaysCount = min(7, max(1, analytics.calendarDays.count))
        return analytics.calendarDays
            .suffix(trailingDaysCount)
            .map { slot -> Double? in
                guard let value = slot.day?.hrvSDNN, value.isFinite, value > 0 else {
                    return nil
                }
                return value
            }
    }

    /// Returns `true` only when `dayDate` matches both the analytics snapshot's `asOf` day
    /// and the current local calendar day (`now`), preventing stale post-midnight snapshots
    /// from mislabeling a prior calendar day as "Today".
    static func isSameCurrentLocalDay(
        _ dayDate: Date,
        asOf: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        calendar.isDate(dayDate, inSameDayAs: asOf)
            && calendar.isDate(dayDate, inSameDayAs: now)
    }

    static func hrvCorridorEndAxisLabel(
        endDay: Date?,
        asOf: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let targetDay = endDay ?? asOf
        if isSameCurrentLocalDay(targetDay, asOf: asOf, now: now, calendar: calendar) {
            return String(localized: "heart_axis_today", defaultValue: "Today", comment: "Chart right axis label for today")
        }
        return HeartAnalyticsFormatter.shortDate(targetDay)
    }

    static func allDayAverageSubtitle(
        for summary: SelectedDayHeartRateSummary?,
        asOf: Date = Date(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let summary, let avgHR = summary.avgHeartRate else {
            return String(
                localized: "heart_l2_allday_coupling_hint",
                defaultValue: "Tap for daily HR & sleep coupling",
                comment: "Fallback subtitle when daily HR has not been sampled yet"
            )
        }
        let avgInt = Int(avgHR.rounded())
        if isSameCurrentLocalDay(summary.dayDate, asOf: asOf, now: now, calendar: calendar) {
            return String(
                localized: "heart_l2_allday_avg_coupling",
                defaultValue: "Today avg \(avgInt) · Sleep coupling",
                comment: "Bottom-left all-day HR subtitle when showing today's average BPM and sleep coupling hint"
            )
        }
        let dateText = HeartAnalyticsFormatter.shortDate(summary.dayDate)
        return String(
            localized: "heart_l2_allday_dated_avg_coupling",
            defaultValue: "\(dateText) avg \(avgInt) · Sleep coupling",
            comment: "Bottom-left all-day HR subtitle when showing a prior observed day's average BPM and sleep coupling hint"
        )
    }

    static func allDayMetricLabels(
        for dayDate: Date?,
        asOf: Date = Date(),
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (min: String, avg: String, max: String) {
        guard let dayDate else {
            return (
                min: String(localized: "heart_hr_min", defaultValue: "Min", comment: "Minimum heart rate label"),
                avg: String(localized: "heart_hr_avg", defaultValue: "Avg", comment: "Average heart rate label"),
                max: String(localized: "heart_hr_max", defaultValue: "Max", comment: "Maximum heart rate label")
            )
        }
        if isSameCurrentLocalDay(dayDate, asOf: asOf, now: now, calendar: calendar) {
            return (
                min: String(localized: "heart_sheet_hr_today_min", defaultValue: "Today Min", comment: "Sheet 3 today's minimum heart rate label"),
                avg: String(localized: "heart_sheet_hr_today_avg", defaultValue: "Today Avg", comment: "Sheet 3 today's average heart rate label"),
                max: String(localized: "heart_sheet_hr_today_max", defaultValue: "Today Max", comment: "Sheet 3 today's maximum heart rate label")
            )
        }
        let dateText = HeartAnalyticsFormatter.shortDate(dayDate)
        return (
            min: String(localized: "heart_sheet_hr_dated_min", defaultValue: "\(dateText) Min", comment: "Sheet 3 prior observed day minimum heart rate label"),
            avg: String(localized: "heart_sheet_hr_dated_avg", defaultValue: "\(dateText) Avg", comment: "Sheet 3 prior observed day average heart rate label"),
            max: String(localized: "heart_sheet_hr_dated_max", defaultValue: "\(dateText) Max", comment: "Sheet 3 prior observed day maximum heart rate label")
        )
    }

    static func heartDetailAppleHealthAction(trend: [Double]) -> PlatformHealthDetailActionButton {
        PlatformHealthDetailActionButton(
            title: String(
                localized: "heart_apple_health_action",
                defaultValue: "Open Heart Data in Apple Health",
                comment: "Button to open Apple Health for heart metrics"
            ),
            trend: trend,
            valueFormatter: { HeartAnalyticsFormatter.milliseconds($0) },
            emptyPlaceholder: "--"
        )
    }

    static func heartDetailAppleHealthAction(calendarSlots: [Double?]) -> PlatformHealthDetailActionButton {
        PlatformHealthDetailActionButton(
            title: String(
                localized: "heart_apple_health_action",
                defaultValue: "Open Heart Data in Apple Health",
                comment: "Button to open Apple Health for heart metrics"
            ),
            calendarSlots: calendarSlots,
            valueFormatter: { HeartAnalyticsFormatter.milliseconds($0) },
            emptyPlaceholder: "--"
        )
    }

    @MainActor
    static func macOSTrendSummary(for analytics: HeartWindowAnalytics) -> Compact7DayTrendSummary {
        heartDetailAppleHealthAction(calendarSlots: recentWindowCalendarHRVSlots(for: analytics)).summary
    }

    var body: some View {
        GeometryReader { geometry in
            let useWideColumns = geometry.size.width >= 820 && !dynamicTypeSize.isAccessibilitySize
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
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
                        heartErrorStateCard
                    case .populated(let analytics):
                        summaryCardsGrid(analytics: analytics, useWideColumns: useWideColumns)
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
                localized: "heart_detail_title",
                defaultValue: "Heart & Recovery",
                comment: "Heart and recovery detail navigation title"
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
            if let analytics = state.windowAnalytics {
                detailSheetContent(for: sheet, analytics: analytics)
                    .presentationDragIndicator(.visible)
                    .presentationDetents([.large])
            }
        }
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
            guard autoLoadOnAppear || windowLoadTrigger > 0 else { return }
            let shouldForce = forceNextWindowLoad
            forceNextWindowLoad = false
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: requestedWindow,
                forceRefresh: shouldForce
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
            state.hideStaleDataForIndeterminate(targetLoadState: .loading)
            authCheckRevision &+= 1
        }
        .onAppear {
            if willPurgeToken == nil {
                willPurgeToken = revocationCoordinator?.registerWillPurgeHandler { newEpoch in
                    state.resetForAuthorizationRevoked(newEpoch: newEpoch)
                    state.scrubInMemoryHealthValuesBeforePurge()
                }
            }
            if revocationToken == nil {
                revocationToken = revocationCoordinator?.registerHandler { persistencePurgeSucceeded in
                    state.applyCompletedPurgeOutcome(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: persistencePurgeSucceeded
                    )
                }
            }
            logger.info("heart_detail_opened window_days=\(state.selectedWindow.dayCount)")
        }
        .onDisappear {
            if let token = willPurgeToken {
                revocationCoordinator?.unregisterHandler(token)
                willPurgeToken = nil
            }
            if let token = revocationToken {
                revocationCoordinator?.unregisterHandler(token)
                revocationToken = nil
            }
        }
    }

    // MARK: - Window Switching & Pure Counter Retry

    private func selectWindow(_ window: HeartAnalyticsWindow) {
        guard window != state.selectedWindow else { return }
        state.selectedWindow = window
        requestedWindow = window
        forceNextWindowLoad = false
        windowLoadTrigger = Self.nextRetryLoadTrigger(after: windowLoadTrigger)
    }

    private func stepWindow(by delta: Int) {
        let all = HeartAnalyticsWindow.allCases
        guard let currentIndex = all.firstIndex(of: state.selectedWindow) else { return }
        let targetIndex = currentIndex + delta
        guard all.indices.contains(targetIndex) else { return }
        selectWindow(all[targetIndex])
    }

    private func triggerRefresh() {
        let targetWindow = state.failedWindow ?? state.selectedWindow
        requestedWindow = targetWindow
        forceNextWindowLoad = true
        windowLoadTrigger = Self.nextRetryLoadTrigger(after: windowLoadTrigger)
    }

    static func nextRetryLoadTrigger(after current: UInt64) -> UInt64 {
        current &+ 1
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

    #if os(iOS)
    private func periodSwipeGesture(containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                // Exclude left-edge navigation back-swipe and right-edge gesture margins.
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
                ForEach(HeartAnalyticsWindow.allCases) { window in
                    let isCurrent = state.selectedWindow == window
                    Capsule()
                        .fill(isCurrent ? theme.accent : theme.neutrals.text3.opacity(0.38))
                        .frame(width: isCurrent ? 14 : 5, height: 5)
                }
            }
            .accessibilityHidden(true)

            HStack(spacing: 4) {
                ForEach(HeartAnalyticsWindow.allCases) { window in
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
            .modifier(HeartFloatingGlassCapsuleModifier(theme: theme, reduceTransparency: reduceTransparency))
        }
    }

    // MARK: - Banner

    private var heartErrorStateCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Space.sm) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.title2)
                    .foregroundStyle(theme.critical)
                    .accessibilityHidden(true)
                Text(
                    String(
                        localized: "heart_error_title",
                        defaultValue: "Unable to load heart data",
                        comment: "Heart error state title"
                    )
                )
                .font(.headline)
                .foregroundStyle(theme.neutrals.text1)
                .fixedSize(horizontal: false, vertical: true)
                Text(
                    String(
                        localized: "heart_error_message",
                        defaultValue: "Unable to load heart and recovery metrics right now.",
                        comment: "Heart error state message"
                    )
                )
                .font(.subheadline)
                .foregroundStyle(theme.neutrals.text2)
                .fixedSize(horizontal: false, vertical: true)
                HeartRetryControl(
                    title: String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"),
                    accessibilityIdentifier: "heart_detail_retry_button",
                    style: .bordered,
                    action: triggerRefresh
                )
            }
            .padding(.vertical, Space.sm)
        }
    }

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
                        .padding(.horizontal, Space.sm)
                        .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - L2 Summary Grid (v01 Plan A: 1 + 1 + 2, Zero Nested CardInner)

    @ViewBuilder
    private func summaryCardsGrid(analytics: HeartWindowAnalytics, useWideColumns: Bool) -> some View {
        if useWideColumns {
            HStack(alignment: .top, spacing: Space.md) {
                hrvSummaryCard(analytics: analytics)
                    .frame(maxWidth: .infinity, alignment: .top)

                VStack(alignment: .leading, spacing: Space.sm) {
                    rhrSummaryCard(analytics: analytics)
                    bottomPairSummaryCards(analytics: analytics)
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        } else {
            hrvSummaryCard(analytics: analytics)
            rhrSummaryCard(analytics: analytics)
            bottomPairSummaryCards(analytics: analytics)
        }
    }

    @ViewBuilder
    private func bottomPairSummaryCards(analytics: HeartWindowAnalytics) -> some View {
        if Self.usesSingleColumnBottomGrid(for: dynamicTypeSize) {
            VStack(alignment: .leading, spacing: Space.sm) {
                allDayHeartRateSummaryCard(analytics: analytics)
                vo2MaxSummaryCard(analytics: analytics)
            }
        } else {
            HStack(alignment: .top, spacing: Space.sm) {
                allDayHeartRateSummaryCard(analytics: analytics)
                    .frame(maxWidth: .infinity, alignment: .top)
                vo2MaxSummaryCard(analytics: analytics)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    // Card 1: HRV · 60-Day Baseline Corridor
    private func hrvSummaryCard(analytics: HeartWindowAnalytics) -> some View {
        let latestHRVDay = analytics.todaySlot.day?.hrvSDNN != nil
            ? analytics.todaySlot.day
            : analytics.latestObservedHRVDay
        let primaryText = latestHRVDay?.hrvSDNN.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let badge = latestHRVDay.map { HeartAnalyticsFormatter.corridorBadge(for: $0.hrvCorridorStatus) }
        let avgText: String = if let avg = analytics.windowAverageHRV {
            String(
                localized: "heart_l2_hrv_avg_short",
                defaultValue: "Avg \(HeartAnalyticsFormatter.milliseconds(avg))",
                comment: "Short window average HRV label"
            )
        } else {
            "--"
        }
        let deltaText: String? = if let hrv = latestHRVDay?.hrvSDNN,
                                    let avg = analytics.windowAverageHRV {
            HeartAnalyticsFormatter.compactSignedDelta(hrv - avg) + " ms"
        } else {
            nil
        }

        return Button {
            state.activeSheet = .hrvCorridor
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(theme.accent)
                            .accessibilityHidden(true)
                        Text(
                            String(
                                localized: "heart_l2_hrv_card_title",
                                defaultValue: "HRV · 60D Corridor",
                                comment: "L2 HRV 60-day baseline corridor card title"
                            )
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)
                    }
                    Spacer(minLength: 4)
                    if let badge {
                        HStack(spacing: 3) {
                            Text(badge.label)
                                .font(.caption.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(statusTextColor(badge.tone))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(statusTextColor(badge.tone).opacity(theme.isDark ? 0.18 : 0.12), in: Capsule())
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                            .accessibilityHidden(true)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text(primaryText)
                        .font(.system(.title, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    HStack(spacing: 4) {
                        Text(avgText)
                            .foregroundStyle(theme.neutrals.text2)
                        if let deltaText {
                            Text("·")
                                .foregroundStyle(theme.neutrals.text3)
                            Text(deltaText)
                                .fontWeight(.medium)
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }

                HeartHRVCompactCorridorChart(analytics: analytics)
                    .frame(height: 84)
                    .accessibilityHidden(true)

                HStack {
                    if let firstDate = analytics.calendarDays.first?.dayDate {
                        Text(HeartAnalyticsFormatter.shortDate(firstDate))
                    }
                    Spacer()
                    if analytics.hrvCorridor.isAvailable,
                       let lower = analytics.hrvCorridor.lowerBound,
                       let upper = analytics.hrvCorridor.upperBound {
                        let lowerInt = Int(lower.rounded())
                        let upperInt = Int(upper.rounded())
                        Text(
                            String(
                                localized: "heart_l2_corridor_range_axis",
                                defaultValue: "60D baseline \(lowerInt)–\(upperInt) ms",
                                comment: "Center axis label showing 60-day HRV corridor range"
                            )
                        )
                        .foregroundStyle(theme.neutrals.text2)
                    } else {
                        Text(
                            String(
                                localized: "heart_overview_meta_building",
                                defaultValue: "Baseline \(analytics.hrvCorridor.observedDays)/\(analytics.hrvCorridor.requiredDays)d",
                                comment: "60-day HRV baseline building progress"
                            )
                        )
                        .foregroundStyle(theme.neutrals.text2)
                    }
                    Spacer()
                    Text(
                        Self.hrvCorridorEndAxisLabel(
                            endDay: analytics.calendarDays.last?.dayDate,
                            asOf: analytics.asOf
                        )
                    )
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.neutrals.text3)
            }
        }
        .buttonStyle(.plain)
    }

    // Card 2: Resting Heart Rate (Full-Width)
    private func rhrSummaryCard(analytics: HeartWindowAnalytics) -> some View {
        let latestRHRDay = analytics.todaySlot.day?.restingHeartRate != nil
            ? analytics.todaySlot.day
            : analytics.latestObservedRHRDay
        let primaryText = latestRHRDay?.restingHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let deltaText: String? = if let rhr = latestRHRDay?.restingHeartRate,
                                    let mean = analytics.rhrCorridor.mean,
                                    analytics.rhrCorridor.isAvailable {
            HeartAnalyticsFormatter.compactSignedDelta(rhr - mean) + " bpm"
        } else {
            nil
        }

        return Button {
            state.activeSheet = .restingHeartRate
        } label: {
            Card {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "heart.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.heartIcon)
                        .accessibilityHidden(true)
                    Text(analytics.window.rhrCardTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Text(primaryText)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.neutrals.text1)
                        if let deltaText {
                            Text("·")
                                .foregroundStyle(theme.neutrals.text3)
                            Text(deltaText)
                                .fontWeight(.medium)
                                .foregroundStyle(theme.heartIcon)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                            .accessibilityHidden(true)
                    }
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                }

                HeartRHRCompactWaveChart(analytics: analytics)
                    .frame(height: 62)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }

    // Card 3 (Bottom-Left): All-Day Heart Rate
    private func allDayHeartRateSummaryCard(analytics: HeartWindowAnalytics) -> some View {
        let slots = state.recentSevenDayHeartRateSlots(analytics: analytics)
        let activeSummary = state.selectedDayHeartRate?.hasData == true
            ? state.selectedDayHeartRate
            : slots.last(where: { $0.summary?.hasData == true })?.summary
        let rangeText: String = if let minHR = activeSummary?.minHeartRate,
                                   let maxHR = activeSummary?.maxHeartRate {
            "\(Int(minHR.rounded()))–\(Int(maxHR.rounded()))"
        } else {
            "--"
        }
        let subtitleText = Self.allDayAverageSubtitle(
            for: activeSummary,
            asOf: analytics.asOf
        )

        return Button {
            state.activeSheet = .allDayHeartRate
        } label: {
            Card {
                HStack(spacing: 4) {
                    Text(
                        String(
                            localized: "heart_all_day_hr_title",
                            defaultValue: "All-Day Heart Rate",
                            comment: "All-day heart rate distribution card header"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(rangeText)
                            .font(.system(.title3, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                        if rangeText != "--" {
                            Text("bpm")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.neutrals.text2)
                        }
                    }

                    HeartAllDayRangeCapsuleStrip(slots: slots, heartColor: theme.heartIcon)
                        .frame(height: 54)
                        .accessibilityHidden(true)

                    Text(subtitleText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // Card 4 (Bottom-Right): VO2Max Stephen Few Bullet Bar
    private func vo2MaxSummaryCard(analytics: HeartWindowAnalytics) -> some View {
        let latestVO2 = analytics.latestVO2Max?.value
        let valueText = latestVO2.map { HeartAnalyticsFormatter.vo2Max($0) } ?? "--"
        let grade = latestVO2.map { HeartVO2MaxGrade.classify($0) }
        let deltaText: String? = analytics.vo2MaxWindowDelta.map { delta in
            let windowLabel = analytics.window.localizedShortLabel
            return "\(windowLabel) \(HeartAnalyticsFormatter.signedVO2Delta(delta))"
        }

        return Button {
            state.activeSheet = .vo2Max
        } label: {
            Card {
                HStack(spacing: 4) {
                    Text(String(localized: "heart_l2_vo2_short_title", defaultValue: "VO₂Max", comment: "Short VO2Max card title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(valueText)
                            .font(.system(.title3, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                            .lineLimit(1)
                        if latestVO2 != nil {
                            Text("mL/kg")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(theme.neutrals.text2)
                        }
                    }

                    HeartVO2BulletBarView(latestVO2: latestVO2)
                        .frame(height: 54)
                        .accessibilityHidden(true)

                    HStack(spacing: 4) {
                        if let grade {
                            Text(grade.localizedLabel)
                                .fontWeight(.medium)
                                .foregroundStyle(theme.accent)
                            if let deltaText {
                                Text("·")
                                    .foregroundStyle(theme.neutrals.text3)
                                Text(deltaText)
                                    .foregroundStyle(theme.neutrals.text2)
                            }
                        } else {
                            Text(String(localized: "heart_l2_vo2_no_data", defaultValue: "No estimates yet", comment: "Empty VO2Max card footer"))
                                .foregroundStyle(theme.neutrals.text3)
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - L3 Native Bottom Sheets (4 Sheets)

    @ViewBuilder
    private func detailSheetContent(for sheet: HeartDetailSheet, analytics: HeartWindowAnalytics) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    switch sheet {
                    case .hrvCorridor:
                        hrvSheetBody(analytics: analytics)
                    case .restingHeartRate:
                        rhrSheetBody(analytics: analytics)
                    case .allDayHeartRate:
                        allDayHeartRateSheetBody(analytics: analytics)
                    case .vo2Max:
                        vo2MaxSheetBody(analytics: analytics)
                    }
                }
                .padding(Space.md)
            }
            .background(theme.canvas)
            .navigationTitle(sheetNavigationTitle(for: sheet))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "heart_sheet_done", defaultValue: "Done", comment: "Dismiss heart detail sheet button")) {
                        state.activeSheet = nil
                    }
                    .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private func sheetNavigationTitle(for sheet: HeartDetailSheet) -> String {
        switch sheet {
        case .hrvCorridor:
            String(localized: "heart_l2_hrv_card_title", defaultValue: "HRV · 60D Corridor", comment: "HRV sheet title")
        case .restingHeartRate:
            String(localized: "heart_rhr_trend_title", defaultValue: "Resting Heart Rate Trend", comment: "RHR sheet title")
        case .allDayHeartRate:
            String(localized: "heart_all_day_hr_title", defaultValue: "All-Day Heart Rate", comment: "All-day HR sheet title")
        case .vo2Max:
            String(localized: "heart_vo2_title", defaultValue: "VO₂Max Long-Term Trend", comment: "VO2Max sheet title")
        }
    }

    // Sheet 1: HRV 60-Day Baseline Corridor
    @ViewBuilder
    private func hrvSheetBody(analytics: HeartWindowAnalytics) -> some View {
        let activeDay = state.selectedDay ?? analytics.latestObservedHRVDay
        let heroText = activeDay?.hrvSDNN.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let badge = activeDay.map { HeartAnalyticsFormatter.corridorBadge(for: $0.hrvCorridorStatus) }

        Card {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(heroText)
                    .font(.system(.largeTitle, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                if let badge {
                    StatusPill(badge.label, tone: pillTone(badge.tone))
                }
                Spacer()
            }

            if let day = activeDay {
                Text(HeartAnalyticsFormatter.dayTitle(day.dayDate))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
            }

            HeartHRVCorridorChart(
                analytics: analytics,
                selectedDayDate: state.selectedDay?.dayDate,
                onSelectDate: { date in
                    selectDayAndLoadHR(state.selectDay(near: date))
                },
                chartHeight: 184,
                showsOuterCard: false
            )
        }

        let avgText = analytics.windowAverageHRV.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let corridorRange: String = if analytics.hrvCorridor.isAvailable,
                                       let lower = analytics.hrvCorridor.lowerBound,
                                       let upper = analytics.hrvCorridor.upperBound {
            "\(Int(lower.rounded()))–\(Int(upper.rounded())) ms"
        } else {
            "\(analytics.hrvCorridor.observedDays)/\(analytics.hrvCorridor.requiredDays)d"
        }
        let observedText = "\(analytics.hrvObservedDays) / \(analytics.window.dayCount)"
        let verdictText = badge?.label ?? "--"

        HeartTwoByTwoHairlineGrid(
            cells: [
                .init(
                    label: String(localized: "heart_sheet_window_avg", defaultValue: "Window Avg", comment: "Sheet grid label: window average"),
                    value: avgText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_60d_corridor", defaultValue: "60D Corridor (±1 SD)", comment: "Sheet grid label: 60-day corridor"),
                    value: corridorRange,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_observed_days", defaultValue: "Observed Days", comment: "Sheet grid label: observed days"),
                    value: observedText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_recovery_verdict", defaultValue: "Recovery Status", comment: "Sheet grid label: recovery status"),
                    value: verdictText,
                    accent: true
                )
            ],
            accentColor: theme.accent
        )

        localInsightsCard(analytics: analytics)
    }

    // Sheet 2: Resting Heart Rate
    @ViewBuilder
    private func rhrSheetBody(analytics: HeartWindowAnalytics) -> some View {
        let activeDay = state.selectedDay ?? analytics.latestObservedRHRDay
        let heroText = activeDay?.restingHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let elevatedDays = analytics.calendarDays.compactMap(\.day).filter(\.rhrElevatedAboveBaseline).count

        Card {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(heroText)
                    .font(.system(.largeTitle, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                if activeDay?.rhrElevatedAboveBaseline == true {
                    StatusPill(
                        String(
                            localized: "heart_rhr_elevated_pill",
                            defaultValue: "Above +1 SD",
                            comment: "Descriptive badge when resting heart rate exceeds +1 SD above 60-day baseline"
                        ),
                        tone: .warning
                    )
                }
                Spacer()
            }

            HeartRHRTrendChart(
                analytics: analytics,
                selectedDayDate: state.selectedDay?.dayDate,
                onSelectDate: { date in
                    selectDayAndLoadHR(state.selectDay(near: date))
                },
                chartHeight: 184,
                showsOuterCard: false
            )
        }

        let avgText = analytics.windowAverageRHR.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let baselineText = analytics.rhrCorridor.mean.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let observedText = "\(analytics.rhrObservedDays) / \(analytics.window.dayCount)"

        HeartTwoByTwoHairlineGrid(
            cells: [
                .init(
                    label: String(localized: "heart_sheet_window_avg", defaultValue: "Window Avg", comment: "Sheet grid label: window average"),
                    value: avgText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_60d_baseline", defaultValue: "60D Baseline", comment: "Sheet grid label: 60-day baseline"),
                    value: baselineText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_elevated_days", defaultValue: "Elevated Days (+1 SD)", comment: "Sheet grid label: elevated RHR days"),
                    value: "\(elevatedDays)",
                    accent: elevatedDays > 0
                ),
                .init(
                    label: String(localized: "heart_sheet_observed_days", defaultValue: "Observed Days", comment: "Sheet grid label: observed days"),
                    value: observedText,
                    accent: false
                )
            ],
            accentColor: theme.heartIcon
        )
    }

    // Sheet 3: All-Day Heart Rate & Heart-Sleep Coupling Entry
    @ViewBuilder
    private func allDayHeartRateSheetBody(analytics: HeartWindowAnalytics) -> some View {
        let slots = state.recentSevenDayHeartRateSlots(analytics: analytics)
        let selectedDay = state.selectedDay
        let hrSummary: SelectedDayHeartRateSummary? = if let day = selectedDay,
                                                         let loaded = state.selectedDayHeartRate,
                                                         Calendar.current.isDate(loaded.dayDate, inSameDayAs: day.dayDate) {
            loaded
        } else {
            slots.last(where: { $0.summary?.hasData == true })?.summary
        }

        if let day = selectedDay {
            dayStepperBar(day: day)
        }

        Card {
            HStack(alignment: .center) {
                Text(
                    String(
                        localized: "heart_sheet_daily_range_title",
                        defaultValue: "Daily Heart Rate Range",
                        comment: "Sheet 3 daily heart rate range section title"
                    )
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
                Spacer()
                if state.isLoadingSelectedDayHeartRate {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HeartAllDayRangeCapsuleStrip(slots: slots, heartColor: theme.heartIcon)
                .frame(height: 112)
        }

        let minText = hrSummary?.minHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let avgText = hrSummary?.avgHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let maxText = hrSummary?.maxHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let spanText: String = if let minV = hrSummary?.minHeartRate, let maxV = hrSummary?.maxHeartRate {
            "\(Int((maxV - minV).rounded())) bpm"
        } else {
            "--"
        }
        let metricLabels = Self.allDayMetricLabels(
            for: hrSummary?.dayDate ?? selectedDay?.dayDate,
            asOf: analytics.asOf
        )

        HeartTwoByTwoHairlineGrid(
            cells: [
                .init(label: metricLabels.min, value: minText, accent: false),
                .init(label: metricLabels.avg, value: avgText, accent: true),
                .init(label: metricLabels.max, value: maxText, accent: false),
                .init(label: String(localized: "heart_sheet_hr_span", defaultValue: "Daily Span", comment: "Daily heart rate span"), value: spanText, accent: false)
            ],
            accentColor: theme.heartIcon
        )

        NavigationLink {
            HeartSleepCouplingDetailView()
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.sm) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(theme.heartIcon.opacity(theme.isDark ? 0.18 : 0.12))
                            .frame(width: 40, height: 40)
                        Image(systemName: "waveform.path.ecg")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.heartIcon)
                    }
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            String(
                                localized: "heart_sheet_coupling_entry_title",
                                defaultValue: "Heart & Sleep Coupling Analysis",
                                comment: "Navigation entry to HeartSleepCouplingDetailView from Sheet 3"
                            )
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)

                        Text(
                            String(
                                localized: "heart_sheet_coupling_entry_subtitle",
                                defaultValue: "Inspect nocturnal heart rate dip, HRV, and sleep recovery alignment",
                                comment: "Subtitle for heart-sleep coupling navigation entry"
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(theme.neutrals.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: Space.xs)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: Space.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Self.heartDetailAppleHealthAction(calendarSlots: Self.recentWindowCalendarHRVSlots(for: analytics))
    }

    // Sheet 4: VO2Max Long-Term Trend
    @ViewBuilder
    private func vo2MaxSheetBody(analytics: HeartWindowAnalytics) -> some View {
        let latestVO2 = analytics.latestVO2Max?.value
        let latestText = latestVO2.map { HeartAnalyticsFormatter.vo2Max($0) } ?? "--"
        let grade = latestVO2.map { HeartVO2MaxGrade.classify($0) }
        let deltaText = analytics.vo2MaxWindowDelta.map { HeartAnalyticsFormatter.signedVO2Delta($0) } ?? "--"

        Card {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(latestText)
                    .font(.system(.largeTitle, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                if latestVO2 != nil {
                    Text("mL/kg·min")
                        .font(.subheadline)
                        .foregroundStyle(theme.neutrals.text2)
                }
                Spacer()
                if let grade {
                    StatusPill(grade.localizedLabel, tone: .primary)
                }
            }

            HeartVO2BulletBarView(latestVO2: latestVO2)
                .frame(height: 54)

            HeartVO2MaxChart(
                analytics: analytics,
                chartHeight: 176,
                showsOuterCard: false
            )
        }

        HeartTwoByTwoHairlineGrid(
            cells: [
                .init(
                    label: String(localized: "heart_sheet_vo2_latest", defaultValue: "Latest VO₂Max", comment: "Sheet grid label: latest VO2Max"),
                    value: latestText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_vo2_delta", defaultValue: "Window Change", comment: "Sheet grid label: VO2Max window change"),
                    value: deltaText,
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_vo2_samples", defaultValue: "Recorded Samples", comment: "Sheet grid label: VO2Max sample count"),
                    value: "\(analytics.vo2MaxPoints.count)",
                    accent: false
                ),
                .init(
                    label: String(localized: "heart_sheet_vo2_grade", defaultValue: "Cardio Level", comment: "Sheet grid label: VO2Max cardio fitness grade"),
                    value: grade?.localizedLabel ?? "--",
                    accent: true
                )
            ],
            accentColor: theme.accent
        )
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

    private func localInsightsCard(analytics: HeartWindowAnalytics) -> some View {
        let insights = HeartLocalNarrativeBuilder.buildInsights(from: analytics)
        return Card {
            SectionHeader(
                String(
                    localized: "heart_more_analysis_title",
                    defaultValue: "More Analysis",
                    comment: "Local-only heart recovery analysis section header"
                ),
                icon: "text.magnifyingglass"
            )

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

    private func statusTextColor(_ category: HeartPillCategory) -> Color {
        switch category {
        case .success, .primary: theme.accent
        case .warning: theme.warning
        case .danger: theme.danger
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

// MARK: - L2 Compact Charts

private struct HeartHRVCompactCorridorChart: View {
    let analytics: HeartWindowAnalytics
    @Environment(\.theme) private var theme

    private struct SegmentPoint: Identifiable {
        let id: String
        let segmentIndex: Int
        let date: Date
        let value: Double
    }

    private var segments: [SegmentPoint] {
        var result: [SegmentPoint] = []
        var segmentIndex = 0
        var inSegment = false
        for slot in analytics.calendarDays {
            if let hrv = slot.day?.hrvSDNN {
                result.append(
                    SegmentPoint(
                        id: "\(segmentIndex)_\(slot.dayDate.timeIntervalSince1970)",
                        segmentIndex: segmentIndex,
                        date: slot.dayDate,
                        value: hrv
                    )
                )
                inSegment = true
            } else if inSegment {
                segmentIndex += 1
                inSegment = false
            }
        }
        return result
    }

    private var xDomain: ClosedRange<Date> {
        let first = analytics.calendarDays.first?.dayDate ?? analytics.asOf
        let last = analytics.calendarDays.last?.dayDate ?? analytics.asOf
        let paddedEnd = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
        return first...paddedEnd
    }

    var body: some View {
        let lastPoint = segments.last
        if segments.isEmpty {
            Text(
                String(
                    localized: "heart_hrv_chart_empty",
                    defaultValue: "No HRV records in this window.",
                    comment: "Empty HRV chart placeholder"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            Chart {
                if analytics.hrvCorridor.isAvailable,
                   let lower = analytics.hrvCorridor.lowerBound,
                   let upper = analytics.hrvCorridor.upperBound {
                    RectangleMark(
                        xStart: .value("Start", xDomain.lowerBound),
                        xEnd: .value("End", xDomain.upperBound),
                        yStart: .value("Lower", lower),
                        yEnd: .value("Upper", upper)
                    )
                    .foregroundStyle(theme.accent.opacity(theme.isDark ? 0.20 : 0.14))
                }

                if analytics.hrvCorridor.isAvailable,
                   let mean = analytics.hrvCorridor.mean {
                    RuleMark(y: .value("Mean", mean))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(theme.accent.opacity(0.45))
                }

                ForEach(segments) { point in
                    LineMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("HRV", point.value),
                        series: .value("Segment", point.segmentIndex)
                    )
                    .foregroundStyle(theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }

                if let lastPoint {
                    PointMark(
                        x: .value("Day", lastPoint.date, unit: .day),
                        y: .value("HRV", lastPoint.value)
                    )
                    .symbolSize(52)
                    .foregroundStyle(theme.accent)
                }
            }
            .chartXScale(domain: xDomain)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
        }
    }
}

struct HeartRHRCompactWaveChart: View {
    let analytics: HeartWindowAnalytics
    @Environment(\.theme) private var theme

    private struct SegmentPoint: Identifiable {
        let id: String
        let segmentIndex: Int
        let date: Date
        let value: Double
    }

    private var segments: [SegmentPoint] {
        var result: [SegmentPoint] = []
        var segmentIndex = 0
        var inSegment = false
        for slot in analytics.calendarDays {
            if let rhr = slot.day?.restingHeartRate {
                result.append(
                    SegmentPoint(
                        id: "\(segmentIndex)_\(slot.dayDate.timeIntervalSince1970)",
                        segmentIndex: segmentIndex,
                        date: slot.dayDate,
                        value: rhr
                    )
                )
                inSegment = true
            } else if inSegment {
                segmentIndex += 1
                inSegment = false
            }
        }
        return result
    }

    private var xDomain: ClosedRange<Date> {
        let first = analytics.calendarDays.first?.dayDate ?? analytics.asOf
        let last = analytics.calendarDays.last?.dayDate ?? analytics.asOf
        let paddedEnd = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
        return first...paddedEnd
    }

    private var yDomain: ClosedRange<Double> {
        var values = segments.map(\.value)
        if analytics.rhrCorridor.isAvailable, let mean = analytics.rhrCorridor.mean {
            values.append(mean)
        }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 45...75
        }
        return Self.safeYDomain(minValue: minVal, maxValue: maxVal)
    }

    static func safeYDomain(minValue: Double, maxValue: Double) -> ClosedRange<Double> {
        let lowInput = min(minValue, maxValue)
        let highInput = max(minValue, maxValue)
        let padding = max(3.0, (highInput - lowInput) * 0.25)
        let lower = max(0.0, min(lowInput - padding, lowInput - 3.0))
        let upper = max(lower + 1.0, highInput + padding)
        return lower...upper
    }

    var body: some View {
        let lastPoint = segments.last
        let baselineY = yDomain.lowerBound
        if segments.isEmpty {
            Text(
                String(
                    localized: "heart_rhr_chart_empty",
                    defaultValue: "No resting heart rate records in this window.",
                    comment: "Empty RHR chart placeholder"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            Chart {
                if analytics.rhrCorridor.isAvailable,
                   let mean = analytics.rhrCorridor.mean {
                    RuleMark(y: .value("Baseline", mean))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(theme.neutrals.text3.opacity(0.55))
                        .annotation(position: .top, alignment: .trailing) {
                            Text("\(Int(mean.rounded()))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text3)
                        }
                }

                ForEach(segments) { point in
                    AreaMark(
                        x: .value("Day", point.date, unit: .day),
                        yStart: .value("Floor", baselineY),
                        yEnd: .value("RHR", point.value),
                        series: .value("SegmentArea", point.segmentIndex)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                theme.heartIcon.opacity(0.24),
                                theme.heartIcon.opacity(0.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("RHR", point.value),
                        series: .value("Segment", point.segmentIndex)
                    )
                    .foregroundStyle(theme.heartIcon)
                    .lineStyle(StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }

                if let lastPoint {
                    PointMark(
                        x: .value("Day", lastPoint.date, unit: .day),
                        y: .value("RHR", lastPoint.value)
                    )
                    .symbolSize(48)
                    .foregroundStyle(theme.heartIcon)
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
        }
    }
}

private struct HeartAllDayRangeCapsuleStrip: View {
    let slots: [(dayDate: Date, summary: SelectedDayHeartRateSummary?)]
    let heartColor: Color
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geometry in
            let observedMins = slots.compactMap { $0.summary?.minHeartRate }
            let observedMaxs = slots.compactMap { $0.summary?.maxHeartRate }
            let minHR = min(45.0, (observedMins.min() ?? 48.0) - 4.0)
            let maxHR = max(150.0, (observedMaxs.max() ?? 142.0) + 6.0)
            let span = max(20.0, maxHR - minHR)
            let count = max(1, slots.count)
            let spacing: CGFloat = 7
            let barWidth = max(6, (geometry.size.width - spacing * CGFloat(count - 1)) / CGFloat(count))

            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(slots.enumerated()), id: \.offset) { index, slot in
                    let isLatest = index == slots.count - 1
                    ZStack(alignment: .top) {
                        Capsule()
                            .fill(theme.inner)
                            .frame(width: barWidth, height: geometry.size.height)

                        if let summary = slot.summary,
                           let minVal = summary.minHeartRate,
                           let maxVal = summary.maxHeartRate {
                            let clampedTop = min(maxHR, max(minHR, maxVal))
                            let clampedBottom = min(clampedTop, max(minHR, minVal))
                            let topOffset = CGFloat((maxHR - clampedTop) / span) * geometry.size.height
                            let bottomOffset = CGFloat((maxHR - clampedBottom) / span) * geometry.size.height
                            let barHeight = max(10, bottomOffset - topOffset)

                            Capsule()
                                .fill(isLatest ? heartColor : heartColor.opacity(theme.isDark ? 0.40 : 0.30))
                                .frame(width: barWidth, height: barHeight)
                                .offset(y: topOffset)
                        }
                    }
                }
            }
        }
    }
}

private struct HeartVO2BulletBarView: View {
    let latestVO2: Double?
    @Environment(\.theme) private var theme

    var body: some View {
        let activeGrade = latestVO2.map { HeartVO2MaxGrade.classify($0) }
        let position = latestVO2.map { HeartVO2MaxGrade.normalizedPosition(for: $0) }
        let segmentColors: [Color] = [
            theme.neutrals.text3.opacity(theme.isDark ? 0.24 : 0.18),
            theme.accent.opacity(theme.isDark ? 0.24 : 0.18),
            theme.accent.opacity(theme.isDark ? 0.44 : 0.34),
            theme.accent.opacity(theme.isDark ? 0.68 : 0.56)
        ]

        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)

            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                ZStack(alignment: .leading) {
                    HStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(segmentColors[index])
                                .frame(height: 10)
                        }
                    }

                    if let position {
                        let markerX = min(width - 7, max(7, width * position))
                        Circle()
                            .fill(theme.accent.opacity(0.28))
                            .frame(width: 18, height: 18)
                            .position(x: markerX, y: 9)
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(theme.surface, lineWidth: 2))
                            .position(x: markerX, y: 9)
                    }
                }
            }
            .frame(height: 18)

            HStack(spacing: 0) {
                ForEach(HeartVO2MaxGrade.allCases, id: \.rawValue) { grade in
                    let isCurrent = grade == activeGrade
                    Text(grade.localizedLabel)
                        .font(.system(size: 10, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? theme.accent : theme.neutrals.text3)
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Shared 2x2 Hairline Metric Grid

private struct HeartTwoByTwoHairlineGrid: View {
    struct CellItem {
        let label: String
        let value: String
        let accent: Bool
    }

    let cells: [CellItem]
    let accentColor: Color
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                gridCell(at: 0)
                Rectangle().fill(theme.border).frame(width: 1)
                gridCell(at: 1)
            }
            .fixedSize(horizontal: false, vertical: true)

            Rectangle().fill(theme.border).frame(height: 1)

            HStack(spacing: 0) {
                gridCell(at: 2)
                Rectangle().fill(theme.border).frame(width: 1)
                gridCell(at: 3)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.inner))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.inner)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func gridCell(at index: Int) -> some View {
        if cells.indices.contains(index) {
            let cell = cells[index]
            VStack(alignment: .leading, spacing: 4) {
                Text(cell.label)
                    .font(.caption)
                    .foregroundStyle(theme.neutrals.text3)
                Text(cell.value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(cell.accent ? accentColor : theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Floating Liquid Glass Capsule Modifier

private struct HeartFloatingGlassCapsuleModifier: ViewModifier {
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

#if os(iOS)
/// Single production Retry control backed by `UIButton` on iOS (with `UIButton.Configuration`,
/// Dynamic Type, pressed-state feedback, `>= 44x44pt` hit target, and full VoiceOver traits)
/// so rendering, hit-testing, VoiceOver, and UIKit action dispatch all use the exact same control.
struct HeartRetryControl: View {
    enum VisualStyle {
        case bordered
        case plainAccent
    }

    let title: String
    let accessibilityIdentifier: String
    let style: VisualStyle
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HeartRetryUIButtonRepresentable(
            title: title,
            accessibilityIdentifier: accessibilityIdentifier,
            style: style,
            theme: theme,
            onTap: action
        )
        .fixedSize()
    }
}

private struct HeartRetryUIButtonRepresentable: UIViewRepresentable {
    let title: String
    let accessibilityIdentifier: String
    let style: HeartRetryControl.VisualStyle
    let theme: Theme
    let onTap: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.configurationUpdateHandler = { control in
            control.alpha = control.isHighlighted ? 0.65 : 1.0
        }
        button.addAction(UIAction { _ in
            context.coordinator.onTap()
        }, for: .touchUpInside)
        applyConfiguration(to: button)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.onTap = onTap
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
        attributedTitle.font = UIFont.preferredFont(forTextStyle: .footnote)
            .withWeight(.semibold)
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
            config.baseForegroundColor = UIColor(theme.primary.primary)
        }
        button.configuration = config
        button.accessibilityIdentifier = accessibilityIdentifier
        button.accessibilityLabel = title
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    @MainActor
    final class Coordinator {
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
#else
struct HeartRetryControl: View {
    enum VisualStyle {
        case bordered
        case plainAccent
    }

    let title: String
    let accessibilityIdentifier: String
    let style: VisualStyle
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.meta.weight(.semibold))
                .foregroundStyle(style == .bordered ? theme.neutrals.text1 : theme.primary.primary)
                .padding(.horizontal, style == .bordered ? Space.md : Space.sm)
                .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                .background(style == .bordered ? theme.surface : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .stroke(style == .bordered ? theme.border : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
#endif

#Preview("HeartDetailView — Populated Light") {
    NavigationStack {
        HeartDetailView(state: .previewPopulated(window: .thirtyDays, isOverviewMode: false))
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("HeartDetailView — Empty Dark") {
    NavigationStack {
        HeartDetailView(state: .previewEmpty(isOverviewMode: false))
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}

#Preview("HeartRetryControl — Bordered Light") {
    VStack(spacing: Space.md) {
        HeartRetryControl(
            title: String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"),
            accessibilityIdentifier: "heart_detail_retry_button",
            style: .bordered,
            action: {}
        )
        HeartRetryControl(
            title: String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"),
            accessibilityIdentifier: "heart_overview_retry_button",
            style: .plainAccent,
            action: {}
        )
    }
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("HeartRetryControl — Error Dark") {
    let errorState = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
    errorState.markError()
    return NavigationStack {
        HeartDetailView(state: errorState, autoLoadOnAppear: false)
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
