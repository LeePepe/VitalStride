import Charts
import DesignKit
import HealthKitService
import OSLog
import SwiftUI

enum SleepHeartRateDipVisualMode: Equatable, Sendable {
    case waveform(nadirIndex: Int)
    case scalarRangeBand(minBPM: Double, avgBPM: Double)
    case scalarBaseline(hasReference: Bool)
}

struct SleepDetailView: View {
    static let periodSwitcherMinTapSize: CGFloat = Space.minTapTarget

    @State private var state: SleepAnalyticsState
    @State private var couplingState = HeartSleepCouplingState()
    @State private var chartSelectionDate: Date?
    @State private var authCheckRevision: UInt64 = 0
    @State private var windowLoadTrigger: UInt64 = 0
    @State private var forceNextWindowLoad: Bool = false
    @State private var requestedWindow: SleepAnalyticsWindow
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    private let autoLoadOnAppear: Bool

    @Environment(\.healthDataCache) private var cache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let logger = Logger(subsystem: "com.vitalstride", category: "SleepDetail")

    init(state: SleepAnalyticsState? = nil, autoLoadOnAppear: Bool? = nil) {
        let resolvedState = state ?? SleepAnalyticsState(selectedWindow: .sevenDays)
        _state = State(initialValue: resolvedState)
        _requestedWindow = State(initialValue: resolvedState.selectedWindow)
        self.autoLoadOnAppear = autoLoadOnAppear ?? (state == nil)
    }

    static func usesSingleColumnBottomCards(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    @MainActor
    static func registerRevocationHandlers(
        state: SleepAnalyticsState,
        couplingState: HeartSleepCouplingState,
        on coordinator: HealthRevocationCoordinator?,
        cache: HealthDataCache? = nil,
        service: HealthKitService? = nil,
        isCouplingContextActive: (@MainActor () -> Bool)? = nil
    ) -> (willPurge: HealthRevocationCoordinator.CleanupToken, didPurge: HealthRevocationCoordinator.CleanupToken)? {
        guard let coordinator else { return nil }
        let willPurge = coordinator.registerWillPurgeHandler { [weak state, weak couplingState] newEpoch in
            state?.resetForAuthorizationRevoked(newEpoch: newEpoch)
            couplingState?.resetForAuthorizationRevoked(newEpoch: newEpoch)
        }
        let didPurge = coordinator.registerHandler { [weak state, weak couplingState, weak coordinator, weak service] persistencePurgeSucceeded in
            let epoch = coordinator?.revocationEpoch
            let succeeded = coordinator != nil && persistencePurgeSucceeded
            state?.applyCompletedPurgeOutcome(
                newEpoch: epoch,
                persistencePurgeSucceeded: succeeded
            )
            let couplingRetry: (() -> Void)? = if !succeeded, let cache {
                { [weak couplingState, weak coordinator] in
                    guard let couplingState else { return }
                    Task { @MainActor in
                        await couplingState.load(
                            cache: cache,
                            service: service,
                            coordinator: coordinator,
                            isContextActive: isCouplingContextActive
                        )
                    }
                }
            } else {
                nil
            }
            couplingState?.applyCompletedPurgeOutcome(
                newEpoch: epoch,
                persistencePurgeSucceeded: succeeded,
                onRetry: couplingRetry
            )
        }
        return (willPurge, didPurge)
    }

    @MainActor
    static func unregisterRevocationHandlers(
        willPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        didPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        from coordinator: HealthRevocationCoordinator?
    ) {
        if let willPurgeToken {
            coordinator?.unregisterHandler(willPurgeToken)
        }
        if let didPurgeToken {
            coordinator?.unregisterHandler(didPurgeToken)
        }
    }

    static func handleActiveSheetChange(
        newSheet: SleepDetailSheet?,
        couplingState: HeartSleepCouplingState
    ) {
        if newSheet != .physiology {
            couplingState.resetForSheetDismissed()
        }
    }

    /// Extracts strictly valid observed sleep durations (`> 0`) scoped to the active window's
    /// trailing 7 calendar days so the macOS 7-day trend popover never mixes nights from earlier
    /// weeks in 30D/90D windows or synthesizes `0m` when the active window has no observations.
    static func recentWindowObservedSleepDurations(for analytics: SleepWindowAnalytics) -> [Double] {
        let trailingDaysCount = min(7, max(1, analytics.windowDays))
        return analytics.calendarDays
            .suffix(trailingDaysCount)
            .compactMap { $0.night?.totalSleepDuration }
            .filter { $0.isFinite && $0 > 0 }
    }

    @MainActor
    static func physiologyAppleHealthAction(for analytics: SleepWindowAnalytics) -> PlatformHealthDetailActionButton {
        sleepDetailAppleHealthAction(
            trend: recentWindowObservedSleepDurations(for: analytics)
        )
    }

    @MainActor
    static func macOSTrendSummary(for analytics: SleepWindowAnalytics) -> Compact7DayTrendSummary {
        physiologyAppleHealthAction(for: analytics).summary
    }

    static func heartRateDipVisualMode(
        samples: [SleepHeartRatePoint],
        minHeartRate: Double?,
        avgHeartRate: Double?
    ) -> SleepHeartRateDipVisualMode {
        SleepNocturnalHeartDipWave.visualMode(
            samples: samples,
            minHeartRate: minHeartRate,
            avgHeartRate: avgHeartRate
        )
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
                        if useWideColumns {
                            wideOptionALayout(analytics: analytics)
                        } else {
                            compactOptionALayout(analytics: analytics)
                        }
                    }
                }
                .padding(.horizontal, Space.md)
                .padding(.top, Space.xs)
                .padding(.bottom, 108)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            #if os(iOS)
            .simultaneousGesture(horizontalWindowSwipeGesture(containerWidth: geometry.size.width))
            #endif
            .overlay(alignment: .bottom) {
                floatingBottomPeriodSwitcher
                    .padding(.bottom, Space.xs)
            }
        }
        .navigationTitle(String(localized: "sleep_detail_title", defaultValue: "Sleep", comment: "Sleep detail navigation title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Text(state.selectedWindow.localizedShortLabel)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                    .accessibilityLabel(
                        String(
                            localized: "sleep_current_period_a11y",
                            defaultValue: "Current window \(state.selectedWindow.localizedShortLabel)",
                            comment: "Current sleep period toolbar annotation"
                        )
                    )
            }
        }
        .sheet(item: $state.activeSheet) { sheet in
            sheetDestination(for: sheet)
                .presentationDragIndicator(.visible)
                .presentationDetents([.large])
                #if os(macOS)
                .frame(minWidth: 580, minHeight: 560)
                #endif
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        }
        .refreshable {
            guard autoLoadOnAppear else { return }
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: state.selectedWindow,
                forceRefresh: true
            )
        }
        .task(id: windowLoadTrigger) {
            guard autoLoadOnAppear else { return }
            let shouldForceRefresh = forceNextWindowLoad
            forceNextWindowLoad = false
            await state.load(
                cache: cache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: requestedWindow,
                forceRefresh: shouldForceRefresh
            )
        }
        .task(id: authCheckRevision) {
            guard autoLoadOnAppear, authCheckRevision > 0 else { return }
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
        .onChange(of: state.activeSheet) { _, newSheet in
            Self.handleActiveSheetChange(newSheet: newSheet, couplingState: couplingState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
            state.hideStaleDataForIndeterminate(targetLoadState: .loading)
            couplingState.resetForAuthorizationRevoked(newEpoch: revocationCoordinator?.revocationEpoch)
            authCheckRevision &+= 1
        }
        .onAppear {
            let sleepState = state
            if willPurgeToken == nil, revocationToken == nil,
               let tokens = Self.registerRevocationHandlers(
                state: sleepState,
                couplingState: couplingState,
                on: revocationCoordinator,
                cache: cache,
                service: healthKitService,
                isCouplingContextActive: { [weak sleepState] in sleepState?.activeSheet == .physiology }
               ) {
                willPurgeToken = tokens.willPurge
                revocationToken = tokens.didPurge
            }
            logger.info("sleep_detail_opened window_days=\(state.selectedWindow.days)")
        }
        .onDisappear {
            Self.unregisterRevocationHandlers(
                willPurgeToken: willPurgeToken,
                didPurgeToken: revocationToken,
                from: revocationCoordinator
            )
            willPurgeToken = nil
            revocationToken = nil
        }
    }

    // MARK: - Window Switching & Floating Liquid Glass Bar

    private func selectWindow(_ newWindow: SleepAnalyticsWindow) {
        if newWindow == state.selectedWindow {
            if state.loadState == .error || state.failedWindow != nil {
                triggerRefresh()
            }
            return
        }
        if reduceMotion {
            state.selectedWindow = newWindow
        } else {
            withAnimation(.snappy(duration: 0.24)) {
                state.selectedWindow = newWindow
            }
        }
        requestedWindow = newWindow
        if autoLoadOnAppear {
            windowLoadTrigger &+= 1
        }
    }

    private func stepWindow(by delta: Int) {
        let all = SleepAnalyticsWindow.allCases
        guard let currentIdx = all.firstIndex(of: state.selectedWindow) else { return }
        let targetIdx = currentIdx + delta
        guard all.indices.contains(targetIdx) else { return }
        selectWindow(all[targetIdx])
    }

    #if os(iOS)
    private func horizontalWindowSwipeGesture(containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                // Preserve iOS native left-edge interactive pop gesture without interference.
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

    private var floatingBottomPeriodSwitcher: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(SleepAnalyticsWindow.allCases) { window in
                    let isCurrent = state.selectedWindow == window
                    Capsule()
                        .fill(isCurrent ? theme.accent : theme.neutrals.text3.opacity(0.38))
                        .frame(width: isCurrent ? 14 : 5, height: 5)
                }
            }
            .accessibilityHidden(true)

            HStack(spacing: 4) {
                ForEach(SleepAnalyticsWindow.allCases) { window in
                    let isSelected = state.selectedWindow == window
                    Button {
                        selectWindow(window)
                    } label: {
                        Text(window.localizedShortLabel)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.neutrals.text2)
                            .padding(.horizontal, 18)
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
            .modifier(SleepFloatingGlassCapsuleModifier(theme: theme))
        }
    }

    private func triggerRefresh() {
        let targetWindow = state.failedWindow ?? state.selectedWindow
        requestedWindow = targetWindow
        if autoLoadOnAppear {
            forceNextWindowLoad = true
            windowLoadTrigger &+= 1
        } else {
            Task { @MainActor in
                await state.load(
                    cache: cache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: targetWindow,
                    forceRefresh: true
                )
            }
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
                        .padding(.horizontal, Space.xs)
                        .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - L2 Option A Layouts (1 Hero + 1 Trend + 2-Column Physiology & Rhythm)

    private func compactOptionALayout(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            heroHypnogramSummaryCard(analytics: analytics)
            monochromeTrendSummaryCard(analytics: analytics)
            bottomPairSummaryCards(analytics: analytics)
        }
    }

    private func wideOptionALayout(analytics: SleepWindowAnalytics) -> some View {
        HStack(alignment: .top, spacing: Space.md) {
            heroHypnogramSummaryCard(analytics: analytics)
                .frame(maxWidth: .infinity, alignment: .top)

            VStack(alignment: .leading, spacing: Space.sm) {
                monochromeTrendSummaryCard(analytics: analytics)
                bottomPairSummaryCards(analytics: analytics)
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func bottomPairSummaryCards(analytics: SleepWindowAnalytics) -> some View {
        if Self.usesSingleColumnBottomCards(for: dynamicTypeSize) {
            VStack(alignment: .leading, spacing: Space.sm) {
                physiologySummaryCard(analytics: analytics)
                scheduleRegularitySummaryCard(analytics: analytics)
            }
        } else {
            HStack(alignment: .top, spacing: Space.sm) {
                physiologySummaryCard(analytics: analytics)
                    .frame(maxWidth: .infinity, alignment: .top)
                scheduleRegularitySummaryCard(analytics: analytics)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    // MARK: - Card 1: Top Hero + Continuous Ribbon Hypnogram

    private func heroHypnogramSummaryCard(analytics: SleepWindowAnalytics) -> some View {
        let displayNight = state.selectedNight ?? analytics.observedNights.last
        return Button {
            state.activeSheet = .stages
        } label: {
            Card {
                if let night = displayNight {
                    let isLatestCalendarNight = analytics.calendarDays.last?.night?.nightDate == night.nightDate
                    let nightPrefix = isLatestCalendarNight
                        ? String(localized: "sleep_last_night_label", defaultValue: "Last night", comment: "Last night prefix")
                        : night.nightDate.formatted(.dateTime.month().day())
                    let headerLeft = if let sleepSpan = SleepAnalyticsFormatter.sleepWindowText(night, spaced: true) {
                        "\(nightPrefix) · \(sleepSpan)"
                    } else {
                        nightPrefix
                    }
                    let efficiencyPercent = Int((night.sleepEfficiency * 100.0).rounded())
                    let efficiencyLabel = String(
                        localized: "sleep_efficiency_percent_short",
                        defaultValue: "Eff. \(efficiencyPercent)%",
                        comment: "Compact efficiency percentage"
                    )
                    let trendDelta = SleepAnalyticsFormatter.signedTrendDelta(
                        current: night.totalSleepDuration,
                        average: analytics.averageTotalSleep,
                        observedCount: analytics.observedCount
                    )

                    HStack(alignment: .center, spacing: Space.xs) {
                        Text(headerLeft)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: Space.xs)
                        HStack(spacing: 3) {
                            Text(
                                String(
                                    localized: "sleep_stage_details_pill",
                                    defaultValue: "Stage details",
                                    comment: "Stage details capsule button label"
                                )
                            )
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(theme.accent.opacity(0.14), in: Capsule())
                    }

                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(SleepAnalyticsFormatter.duration(night.totalSleepDuration))
                            .font(.system(.title, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Spacer(minLength: Space.xs)

                        HStack(spacing: 4) {
                            Text(efficiencyLabel)
                                .foregroundStyle(theme.neutrals.text2)
                            if let trendDelta {
                                Text("·")
                                    .foregroundStyle(theme.neutrals.text3)
                                Text(trendDelta)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                    }

                    SleepHypnogramChart(
                        night: night,
                        mode: .compact,
                        showsStageSummaryRow: true
                    )
                } else {
                    HStack {
                        SectionHeader(
                            String(localized: "sleep_night_empty_title", defaultValue: "No sleep in this window", comment: "Empty night detail card when window has no observations"),
                            icon: "moon.zzz"
                        )
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                    }
                    Text(
                        String(
                            localized: "sleep_night_empty_subtitle",
                            defaultValue: "Try switching to 30D or 90D to inspect earlier nights.",
                            comment: "Hint to switch sleep window when current window has no recorded nights"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(theme.neutrals.text2)
                }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    // MARK: - Card 2: Option A1 Monochrome Gradient Rounded Bars (Trend & Debt)

    private func monochromeTrendSummaryCard(analytics: SleepWindowAnalytics) -> some View {
        let avgText = analytics.observedCount > 0
            ? SleepAnalyticsFormatter.duration(analytics.averageTotalSleep)
            : "--"
        let debtText = analytics.debt.observedNightCount7d > 0
            ? SleepAnalyticsFormatter.compactUnsignedDebt(analytics.debt.sevenDayDebt)
            : "--"
        let summaryMeta = String(
            localized: "sleep_trend_card_meta_avg_debt",
            defaultValue: "Avg \(avgText) · Debt \(debtText)",
            comment: "Average sleep and sleep debt compact header summary"
        )

        return Button {
            state.activeSheet = .trendAndDebt
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xs) {
                    Text(state.selectedWindow.trendSectionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: Space.xxs)

                    HStack(spacing: 4) {
                        Text(summaryMeta)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text2)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.neutrals.text3)
                    }
                }

                SleepMonochromeTrendBars(
                    analytics: analytics,
                    highlightedNightDate: (state.selectedNight ?? analytics.observedNights.last)?.nightDate
                )
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    // MARK: - Card 3: Nocturnal Physiology (Soft Glow Heart-Rate Dip Wave)

    private func physiologySummaryCard(analytics: SleepWindowAnalytics) -> some View {
        let night = state.selectedNight ?? analytics.observedNights.last
        let minHRValue = night?.minSleepHeartRate.map { "\(Int($0.rounded()))" } ?? "--"
        let hrvShort = night?.sleepHRV.map { "\(Int($0.rounded()))ms" } ?? "--"
        let avgHRShort = night?.avgSleepHeartRate.map { "\(Int($0.rounded()))" } ?? "--"
        let bottomMeta = String(
            localized: "sleep_physio_card_bottom_meta",
            defaultValue: "HRV \(hrvShort) · Avg \(avgHRShort)",
            comment: "Nocturnal physiology card bottom summary showing HRV and average sleep heart rate"
        )

        return Button {
            state.activeSheet = .physiology
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xxs) {
                    Text(
                        String(
                            localized: "sleep_physiology_title",
                            defaultValue: "Nocturnal Physiology",
                            comment: "Nocturnal physiology card header"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(minHRValue)
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                    Text(String(localized: "sleep_unit_bpm_label", defaultValue: "bpm", comment: "Beats per minute unit label"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.neutrals.text2)
                }

                SleepNocturnalHeartDipWave(
                    samples: state.selectedNightHeartRateCurve,
                    minHeartRate: night?.minSleepHeartRate,
                    avgHeartRate: night?.avgSleepHeartRate
                )
                .frame(height: 46)
                .accessibilityHidden(true)

                Text(bottomMeta)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    // MARK: - Card 4: Schedule Regularity (Option A2 · 24h Clock Sleep-Window Arc)

    private func scheduleRegularitySummaryCard(analytics: SleepWindowAnalytics) -> some View {
        let consistency = analytics.consistency
        let stdDevDigits = consistency.bedtimeStdDevMinutes.map { "±\(Int($0.rounded()))" } ?? "--"
        let hasStdDev = consistency.bedtimeStdDevMinutes != nil
        let statusLabel = SleepAnalyticsFormatter.regularityStatusLabel(
            stdDevMinutes: consistency.bedtimeStdDevMinutes,
            socialJetlagMinutes: consistency.socialJetlagMinutes
        )
        let jetlagText = consistency.socialJetlagMinutes.map { SleepAnalyticsFormatter.minutesShort($0) } ?? "--"
        let bottomMeta = String(
            localized: "sleep_regularity_card_bottom_meta",
            defaultValue: "\(statusLabel) · Jetlag \(jetlagText)",
            comment: "Schedule regularity card bottom summary with status and social jetlag"
        )

        return Button {
            state.activeSheet = .consistency
        } label: {
            Card {
                HStack(alignment: .center, spacing: Space.xxs) {
                    Text(
                        String(
                            localized: "sleep_regularity_card_title",
                            defaultValue: "Schedule Rhythm",
                            comment: "Schedule regularity card header"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.neutrals.text3)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(stdDevDigits)
                        .font(.system(.title2, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                    if hasStdDev {
                        Text(String(localized: "sleep_unit_minute_suffix", defaultValue: "m", comment: "Minute unit suffix"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.neutrals.text2)
                    }
                }

                SleepClockDialArcView(consistency: consistency)
                    .frame(height: 46)
                    .accessibilityHidden(true)

                Text(bottomMeta)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }

    // MARK: - L3 Native Bottom Sheets

    @ViewBuilder
    private func sheetDestination(for sheet: SleepDetailSheet) -> some View {
        NavigationStack {
            Group {
                if let analytics = state.windowAnalytics {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.md) {
                            switch sheet {
                            case .stages:
                                stagesSheetContent(analytics: analytics)
                            case .trendAndDebt:
                                trendAndDebtSheetContent(analytics: analytics)
                            case .physiology:
                                physiologySheetContent(analytics: analytics)
                            case .consistency:
                                consistencySheetContent(analytics: analytics)
                            }
                        }
                        .padding(Space.md)
                        .frame(maxWidth: 720, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                } else {
                    DesignStateView(
                        .empty,
                        title: String(localized: "sleep_empty_title", defaultValue: "No sleep data yet", comment: "Empty sleep title"),
                        message: String(localized: "sleep_empty_subtitle", defaultValue: "Wear Apple Watch to bed or allow Sleep access in Health to view stages and trends.", comment: "Empty sleep subtitle")
                    )
                    .padding(Space.md)
                }
            }
            .background(theme.canvas)
            .navigationTitle(sheetNavigationTitle(for: sheet))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        state.activeSheet = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.title3)
                            .foregroundStyle(theme.neutrals.text2)
                            .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "sleep_sheet_close", defaultValue: "Close", comment: "Close sleep detail sheet"))
                }
            }
        }
    }

    private func sheetNavigationTitle(for sheet: SleepDetailSheet) -> String {
        switch sheet {
        case .stages:
            String(localized: "sleep_stages_title", defaultValue: "Sleep Stages", comment: "Sleep stages sheet title")
        case .trendAndDebt:
            state.selectedWindow.trendSectionTitle
        case .physiology:
            String(localized: "sleep_physiology_title", defaultValue: "Nocturnal Physiology", comment: "Nocturnal physiology sheet title")
        case .consistency:
            String(localized: "sleep_consistency_title", defaultValue: "Schedule & Rhythm", comment: "Schedule consistency sheet title")
        }
    }

    // MARK: Sheet 1 — Sleep Stages & Expanded Hypnogram

    @ViewBuilder
    private func stagesSheetContent(analytics: SleepWindowAnalytics) -> some View {
        if let night = state.selectedNight ?? analytics.observedNights.last {
            nightStepperBar(night: night)

            Card {
                let badge = SleepAnalyticsFormatter.statusBadge(
                    totalSleep: night.totalSleepDuration,
                    target: analytics.debt.targetDuration
                )
                let efficiencyPercent = Int((night.sleepEfficiency * 100.0).rounded())
                let inBedText = SleepAnalyticsFormatter.duration(night.inBedDuration)

                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(SleepAnalyticsFormatter.duration(night.totalSleepDuration))
                            .font(.system(.largeTitle, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                        Text(
                            String(
                                localized: "sleep_in_bed_efficiency_meta",
                                defaultValue: "In bed \(inBedText) · \(efficiencyPercent)% efficiency",
                                comment: "In bed duration and sleep efficiency summary"
                            )
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                    }
                    Spacer()
                    StatusPill(badge.label, tone: pillTone(badge.tone))
                }

                SleepHypnogramChart(night: night, mode: .expanded, showsStageSummaryRow: false)

                Rectangle()
                    .fill(theme.border)
                    .frame(height: 1.0 / max(1.0, displayScale))
                    .accessibilityHidden(true)

                stageHairlineList(night: night)
            }
        } else {
            Card {
                SectionHeader(
                    String(localized: "sleep_night_empty_title", defaultValue: "No sleep in this window", comment: "Empty night detail card"),
                    icon: "moon.zzz"
                )
            }
        }
    }

    private func stageHairlineList(night: SleepNightAnalytics) -> some View {
        let totalSleep = max(1.0, night.totalSleepDuration)
        let hairline = 1.0 / max(1.0, displayScale)
        let isDark = theme.isDark

        return VStack(spacing: 0) {
            stageRow(
                color: SleepStagePalette.color(for: .deep, isDark: isDark),
                title: String(localized: "sleep_stage_deep", defaultValue: "Deep", comment: "Deep sleep stage"),
                duration: night.deepDuration,
                detail: "\(Int((night.deepDuration / totalSleep * 100.0).rounded()))%"
            )
            Rectangle().fill(theme.border).frame(height: hairline).accessibilityHidden(true)
            stageRow(
                color: SleepStagePalette.color(for: .core, isDark: isDark),
                title: String(localized: "sleep_stage_core", defaultValue: "Core", comment: "Core sleep stage"),
                duration: night.coreDuration,
                detail: "\(Int((night.coreDuration / totalSleep * 100.0).rounded()))%"
            )
            Rectangle().fill(theme.border).frame(height: hairline).accessibilityHidden(true)
            stageRow(
                color: SleepStagePalette.color(for: .rem, isDark: isDark),
                title: String(localized: "sleep_stage_rem", defaultValue: "REM", comment: "REM sleep stage"),
                duration: night.remDuration,
                detail: "\(Int((night.remDuration / totalSleep * 100.0).rounded()))%"
            )
            Rectangle().fill(theme.border).frame(height: hairline).accessibilityHidden(true)
            stageRow(
                color: SleepStagePalette.color(for: .awake, isDark: isDark),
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

    // MARK: Sheet 2 — Stacked Stage Trend + Stephen Few Bullet Sleep Debt

    private func trendAndDebtSheetContent(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            stackedTrendCard(analytics: analytics)
            stephenFewSleepDebtCard(debt: analytics.debt)
        }
    }

    // MARK: Sheet 3 — Nocturnal Physiology 2x2 Hairline Grid + Coupling & Health Actions

    private func physiologySheetContent(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if let night = state.selectedNight ?? analytics.observedNights.last {
                nightStepperBar(night: night)
                nocturnalPhysiologyDetailCard(night: night)
            }

            AIDataAnalysisSection(sampleType: .sleepAnalysis)

            Card {
                let sleepState = state
                NavigationLink {
                    HeartSleepCouplingDetailView(
                        state: couplingState,
                        isContextActive: { [weak sleepState] in sleepState?.activeSheet == .physiology }
                    )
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

                Rectangle()
                    .fill(theme.border)
                    .frame(height: 1.0 / max(1.0, displayScale))
                    .accessibilityHidden(true)

                Self.physiologyAppleHealthAction(for: analytics)
            }
        }
    }

    // MARK: Sheet 4 — Schedule Regularity & Corridor

    private func consistencySheetContent(analytics: SleepWindowAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            Card {
                HStack(alignment: .center, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(
                            SleepAnalyticsFormatter.regularityStatusLabel(
                                stdDevMinutes: analytics.consistency.bedtimeStdDevMinutes,
                                socialJetlagMinutes: analytics.consistency.socialJetlagMinutes
                            )
                        )
                        .font(.headline)
                        .foregroundStyle(theme.neutrals.text1)

                        Text(
                            String(
                                localized: "sleep_regularity_sheet_subtitle",
                                defaultValue: "24-hour sleep window anchor across observed nights",
                                comment: "Schedule regularity sheet subtitle"
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(theme.neutrals.text2)
                    }
                    Spacer(minLength: Space.xs)
                }

                SleepClockDialArcView(consistency: analytics.consistency, dialDiameter: 56)
                    .frame(height: 64)
            }

            SleepConsistencyChart(analytics: analytics, showsHeader: true)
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

    private func nocturnalPhysiologyDetailCard(night: SleepNightAnalytics) -> some View {
        let latencyText = night.sleepOnsetLatency.map { SleepAnalyticsFormatter.duration($0) } ?? "--"
        let bedtimeText = night.bedtimeStart.map { SleepAnalyticsFormatter.timeOfDay($0) } ?? "--"
        let minHRText = night.minSleepHeartRate.map { SleepAnalyticsFormatter.bpm($0) } ?? "--"
        let avgHRText = night.avgSleepHeartRate.map { SleepAnalyticsFormatter.bpm($0) } ?? "--"
        let hrvText = night.sleepHRV.map { SleepAnalyticsFormatter.milliseconds($0) } ?? "--"
        let inBedText = SleepAnalyticsFormatter.duration(night.inBedDuration)
        let efficiencyPercent = Int((night.sleepEfficiency * 100.0).rounded())
        let hairline = 1.0 / max(1.0, displayScale)

        return Card {
            SectionHeader(
                String(localized: "sleep_physiology_title", defaultValue: "Nocturnal Physiology", comment: "Nocturnal physiology card header"),
                icon: "waveform.path.ecg"
            )

            SleepNocturnalHeartDipWave(
                samples: state.selectedNightHeartRateCurve,
                minHeartRate: night.minSleepHeartRate,
                avgHeartRate: night.avgSleepHeartRate
            )
            .frame(height: 84)
            .accessibilityHidden(true)

            Rectangle()
                .fill(theme.border)
                .frame(height: hairline)
                .accessibilityHidden(true)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.sm) {
                    physiologyHairlineCell(
                        title: String(localized: "sleep_min_hr", defaultValue: "Min Sleep HR", comment: "Minimum sleep heart rate label"),
                        value: minHRText,
                        subtitle: String(localized: "sleep_avg_hr_sublabel", defaultValue: "Avg \(avgHRText)", comment: "Average sleep heart rate sublabel")
                    )
                    physiologyHairlineCell(
                        title: String(localized: "sleep_hrv", defaultValue: "Sleep HRV", comment: "Sleep HRV label"),
                        value: hrvText,
                        subtitle: String(localized: "sleep_hrv_window_sublabel", defaultValue: "Sleep window SDNN", comment: "Sleep window HRV SDNN sublabel")
                    )
                    physiologyHairlineCell(
                        title: String(localized: "sleep_onset_latency", defaultValue: "Onset Latency", comment: "Sleep onset latency label"),
                        value: latencyText,
                        subtitle: String(localized: "sleep_bedtime_start_sublabel", defaultValue: "In bed \(bedtimeText)", comment: "Bedtime start sublabel")
                    )
                    physiologyHairlineCell(
                        title: String(localized: "sleep_in_bed_duration_label", defaultValue: "Time in Bed", comment: "In-bed duration label"),
                        value: inBedText,
                        subtitle: String(localized: "sleep_efficiency_percent_short", defaultValue: "Eff. \(efficiencyPercent)%", comment: "Efficiency sublabel")
                    )
                }
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        physiologyHairlineCell(
                            title: String(localized: "sleep_min_hr", defaultValue: "Min Sleep HR", comment: "Minimum sleep heart rate label"),
                            value: minHRText,
                            subtitle: String(localized: "sleep_avg_hr_sublabel", defaultValue: "Avg \(avgHRText)", comment: "Average sleep heart rate sublabel")
                        )
                        Rectangle()
                            .fill(theme.border)
                            .frame(width: hairline)
                            .padding(.vertical, 2)
                            .accessibilityHidden(true)
                        physiologyHairlineCell(
                            title: String(localized: "sleep_hrv", defaultValue: "Sleep HRV", comment: "Sleep HRV label"),
                            value: hrvText,
                            subtitle: String(localized: "sleep_hrv_window_sublabel", defaultValue: "Sleep window SDNN", comment: "Sleep window HRV SDNN sublabel")
                        )
                        .padding(.leading, Space.md)
                    }
                    .padding(.bottom, Space.sm)

                    Rectangle()
                        .fill(theme.border)
                        .frame(height: hairline)
                        .accessibilityHidden(true)

                    HStack(spacing: 0) {
                        physiologyHairlineCell(
                            title: String(localized: "sleep_onset_latency", defaultValue: "Onset Latency", comment: "Sleep onset latency label"),
                            value: latencyText,
                            subtitle: String(localized: "sleep_bedtime_start_sublabel", defaultValue: "In bed \(bedtimeText)", comment: "Bedtime start sublabel")
                        )
                        Rectangle()
                            .fill(theme.border)
                            .frame(width: hairline)
                            .padding(.vertical, 2)
                            .accessibilityHidden(true)
                        physiologyHairlineCell(
                            title: String(localized: "sleep_in_bed_duration_label", defaultValue: "Time in Bed", comment: "In-bed duration label"),
                            value: inBedText,
                            subtitle: String(localized: "sleep_efficiency_percent_short", defaultValue: "Eff. \(efficiencyPercent)%", comment: "Efficiency sublabel")
                        )
                        .padding(.leading, Space.md)
                    }
                    .padding(.top, Space.sm)
                }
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

    private func physiologyHairlineCell(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
                .lineLimit(1)
            Text(value)
                .font(.system(.title3, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(theme.neutrals.text3)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func stackedTrendCard(analytics: SleepWindowAnalytics) -> some View {
        let hasObservedNights = analytics.observedCount > 0
        let avgEfficiency = Int((analytics.averageEfficiency * 100).rounded())
        let targetHours = analytics.debt.targetDuration / 3_600.0
        let targetMetCount = analytics.targetMetCount
        let windowDays = analytics.windowDays
        let isDark = theme.isDark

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
                    .font(.system(.title, weight: .semibold).monospacedDigit())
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

            if let selected = state.selectedNight {
                Text(
                    "\(SleepAnalyticsFormatter.nightTitle(selected)) · \(SleepAnalyticsFormatter.duration(selected.totalSleepDuration))"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.accent)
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
                        .foregroundStyle(SleepStagePalette.color(for: .deep, isDark: isDark).opacity(opacity))

                        BarMark(
                            x: .value("Night", slot.nightDate, unit: .day),
                            y: .value("Core", night.coreDuration / 3_600.0)
                        )
                        .foregroundStyle(SleepStagePalette.color(for: .core, isDark: isDark).opacity(opacity))

                        BarMark(
                            x: .value("Night", slot.nightDate, unit: .day),
                            y: .value("REM", night.remDuration / 3_600.0)
                        )
                        .foregroundStyle(SleepStagePalette.color(for: .rem, isDark: isDark).opacity(opacity))

                        if night.awakeDuration > 0 {
                            BarMark(
                                x: .value("Night", slot.nightDate, unit: .day),
                                y: .value("Awake", night.awakeDuration / 3_600.0)
                            )
                            .foregroundStyle(SleepStagePalette.color(for: .awake, isDark: isDark).opacity(opacity))
                        }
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

    private func stephenFewSleepDebtCard(debt: SleepCalendarDebt) -> some View {
        let has7d = debt.observedNightCount7d > 0
        let has14d = debt.observedNightCount14d > 0
        let sevenDayText = has7d ? SleepAnalyticsFormatter.compactUnsignedDebt(debt.sevenDayDebt) : "--"
        let fourteenDayText = has14d ? SleepAnalyticsFormatter.compactUnsignedDebt(debt.fourteenDayDebt) : "--"
        let missing7 = debt.missingNightCount7d
        let missing14 = debt.missingNightCount14d
        let hairline = 1.0 / max(1.0, displayScale)

        return Card {
            SectionHeader(
                String(localized: "sleep_debt_title", defaultValue: "Sleep Debt", comment: "Sleep debt card header"),
                icon: "battery.50percent"
            )

            stephenFewBulletRow(
                title: String(localized: "sleep_debt_7d", defaultValue: "7D Debt", comment: "7-day sleep debt label"),
                valueText: sevenDayText,
                debtHours: has7d ? debt.sevenDayDebt / 3_600.0 : 0,
                maxScaleHours: 8.0,
                cautionThresholdHours: 2.0,
                highThresholdHours: 5.0
            )

            Rectangle()
                .fill(theme.border)
                .frame(height: hairline)
                .accessibilityHidden(true)

            stephenFewBulletRow(
                title: String(localized: "sleep_debt_14d", defaultValue: "14D Debt", comment: "14-day sleep debt label"),
                valueText: fourteenDayText,
                debtHours: has14d ? debt.fourteenDayDebt / 3_600.0 : 0,
                maxScaleHours: 14.0,
                cautionThresholdHours: 4.0,
                highThresholdHours: 9.0
            )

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

    private func stephenFewBulletRow(
        title: String,
        valueText: String,
        debtHours: Double,
        maxScaleHours: Double,
        cautionThresholdHours: Double,
        highThresholdHours: Double
    ) -> some View {
        let safeRatio = min(1.0, max(0.0, debtHours / max(1.0, maxScaleHours)))
        let cautionFraction = min(1.0, max(0.0, cautionThresholdHours / max(1.0, maxScaleHours)))
        let highFraction = min(1.0, max(cautionFraction, highThresholdHours / max(1.0, maxScaleHours)))
        let barColor: Color = if debtHours >= highThresholdHours {
            theme.danger
        } else if debtHours >= cautionThresholdHours {
            SleepStagePalette.color(for: .awake, isDark: theme.isDark)
        } else {
            theme.accent
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(theme.neutrals.text2)
                Spacer()
                Text(valueText)
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
            }

            GeometryReader { geo in
                let totalW = max(1.0, geo.size.width)
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(theme.inner)
                            .frame(width: totalW * cautionFraction)
                        Rectangle()
                            .fill(theme.border.opacity(0.65))
                            .frame(width: totalW * (highFraction - cautionFraction))
                        Rectangle()
                            .fill(SleepStagePalette.color(for: .awake, isDark: theme.isDark).opacity(0.18))
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(barColor)
                        .frame(width: max(4, totalW * safeRatio), height: 6)

                    Rectangle()
                        .fill(theme.neutrals.text2.opacity(0.65))
                        .frame(width: 2, height: 14)
                        .offset(x: totalW * cautionFraction - 1)
                }
            }
            .frame(height: 14)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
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

// MARK: - Floating Liquid Glass Capsule Modifier (Self-Contained for iOS & macOS)

private struct SleepFloatingGlassCapsuleModifier: ViewModifier {
    let theme: Theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let hairline = 1.0 / max(1.0, displayScale)
        if reduceTransparency {
            content
                .background(theme.surface, in: Capsule())
                .clipShape(Capsule())
                .overlay(Capsule().stroke(theme.border, lineWidth: hairline))
        } else if #available(iOS 26.0, macOS 26.0, *), !Self.isRunningUnderXCTest {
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

// MARK: - Option A1: Monochrome Poolside Teal Gradient Rounded Bars

private struct SleepMonochromeTrendBars: View {
    let analytics: SleepWindowAnalytics
    let highlightedNightDate: Date?

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale

    private var targetHours: Double {
        max(1.0, analytics.debt.targetDuration / 3_600.0)
    }

    private var maxDisplayHours: Double {
        let maxObserved = analytics.observedNights.map { $0.totalSleepDuration / 3_600.0 }.max() ?? 8.0
        return max(maxObserved * 1.08, targetHours * 1.15, 9.0)
    }

    var body: some View {
        let slots = analytics.calendarDays
        let latestObservedDate = highlightedNightDate ?? analytics.observedNights.last?.nightDate
        let hairline = 1.0 / max(1.0, displayScale)
        let targetLabel = SleepAnalyticsFormatter.targetHoursShort(analytics.debt.targetDuration)

        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                GeometryReader { geo in
                    let width = max(1.0, geo.size.width)
                    let height = max(1.0, geo.size.height)
                    let count = max(1, slots.count)
                    let slotWidth = width / CGFloat(count)
                    let spacing: CGFloat = count <= 30 ? 3 : 1.2
                    let rawBarW = (width - spacing * CGFloat(max(0, count - 1))) / CGFloat(count)
                    let barWidth: CGFloat = count <= 7 ? min(22, max(14, slotWidth * 0.56)) : max(1.6, rawBarW)
                    let cornerRadius: CGFloat = count <= 7 ? 7 : min(4, barWidth / 2.0)
                    let targetY = height * CGFloat(1.0 - min(1.0, max(0.0, targetHours / maxDisplayHours)))

                    ZStack(alignment: .topLeading) {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: targetY))
                            path.addLine(to: CGPoint(x: width, y: targetY))
                        }
                        .stroke(
                            theme.accent.opacity(0.45),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )

                        ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                            if let night = slot.night {
                                let hours = night.totalSleepDuration / 3_600.0
                                let ratio = min(1.0, max(0.10, hours / maxDisplayHours))
                                let barHeight = max(8, height * CGFloat(ratio))
                                let xPos: CGFloat = count <= 7
                                    ? slotWidth * CGFloat(index) + (slotWidth - barWidth) / 2.0
                                    : CGFloat(index) * (barWidth + spacing)
                                let isHighlighted = slot.nightDate == latestObservedDate
                                let isTargetMet = night.totalSleepDuration >= analytics.debt.targetDuration * 0.98
                                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

                                Group {
                                    if isHighlighted {
                                        shape.fill(SleepStagePalette.trendHighlightGradient(isDark: theme.isDark))
                                    } else if isTargetMet {
                                        shape.fill(SleepStagePalette.trendMetBarColor(isDark: theme.isDark))
                                    } else {
                                        shape
                                            .fill(theme.inner)
                                            .overlay(shape.stroke(theme.border, lineWidth: hairline))
                                    }
                                }
                                .frame(width: barWidth, height: barHeight)
                                .offset(x: xPos, y: height - barHeight)
                            }
                        }
                    }
                }
                .frame(height: 72)

                Text(targetLabel)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.accent)
                    .frame(width: 28, alignment: .trailing)
            }

            axisLabelsRow(slots: slots, highlightedDate: latestObservedDate)
                .padding(.trailing, 34)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func axisLabelsRow(slots: [SleepCalendarDaySlot], highlightedDate: Date?) -> some View {
        if slots.count <= 7 {
            HStack(spacing: 0) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                    let isLastSlot = index == slots.count - 1
                    let isHighlighted = slot.nightDate == highlightedDate
                    let label = isLastSlot
                        ? String(localized: "sleep_weekday_last_night_short", defaultValue: "Last", comment: "Short axis label for last night")
                        : slot.nightDate.formatted(.dateTime.weekday(.narrow))
                    Text(label)
                        .font(.system(size: 10, weight: isHighlighted || isLastSlot ? .semibold : .regular))
                        .foregroundStyle(isHighlighted || isLastSlot ? theme.accent : theme.neutrals.text3)
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                }
            }
        } else if let first = slots.first?.nightDate, let last = slots.last?.nightDate {
            let mid = slots[slots.count / 2].nightDate
            HStack {
                Text(first.formatted(.dateTime.month(.defaultDigits).day()))
                Spacer()
                Text(mid.formatted(.dateTime.month(.defaultDigits).day()))
                Spacer()
                Text(last.formatted(.dateTime.month(.defaultDigits).day()))
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.accent)
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(theme.neutrals.text3)
        }
    }
}

// MARK: - Oura-Style Soft Glow Heart-Rate Dip Wave

struct SleepNocturnalHeartDipWave: View {
    let samples: [SleepHeartRatePoint]
    let minHeartRate: Double?
    let avgHeartRate: Double?

    @Environment(\.theme) private var theme

    static func visualMode(
        samples: [SleepHeartRatePoint],
        minHeartRate: Double?,
        avgHeartRate: Double?
    ) -> SleepHeartRateDipVisualMode {
        let validSamples = samples.filter { $0.bpm.isFinite && $0.bpm > 0 }
        if validSamples.count >= 3,
           let firstDate = validSamples.first?.date,
           let lastDate = validSamples.last?.date,
           lastDate > firstDate,
           let nadirIdx = validSamples.enumerated().min(by: { $0.element.bpm < $1.element.bpm })?.offset {
            return .waveform(nadirIndex: nadirIdx)
        }
        if let minBPM = minHeartRate, minBPM.isFinite, minBPM > 0,
           let avgBPM = avgHeartRate, avgBPM.isFinite, avgBPM > 0 {
            return .scalarRangeBand(minBPM: min(minBPM, avgBPM), avgBPM: max(minBPM, avgBPM))
        }
        let hasReference = (minHeartRate.map { $0.isFinite && $0 > 0 } ?? false)
            || (avgHeartRate.map { $0.isFinite && $0 > 0 } ?? false)
        return .scalarBaseline(hasReference: hasReference)
    }

    var body: some View {
        let coral = theme.heartIcon
        let validSamples = samples.filter { $0.bpm.isFinite && $0.bpm > 0 }
        let mode = Self.visualMode(
            samples: validSamples,
            minHeartRate: minHeartRate,
            avgHeartRate: avgHeartRate
        )
        Canvas { context, size in
            let width = max(1.0, size.width)
            let height = max(1.0, size.height)
            let topPad: CGFloat = 6
            let bottomPad: CGFloat = 7
            let usableH = max(8.0, height - topPad - bottomPad)

            switch mode {
            case .waveform(let nadirIdx):
                let values = validSamples.map(\.bpm)
                let minVal = min(values.min() ?? 48, minHeartRate ?? 200)
                let maxVal = max(values.max() ?? 62, avgHeartRate ?? 0, minVal + 4)
                let span = max(4.0, maxVal - minVal)
                let startT = validSamples.first?.date.timeIntervalSince1970 ?? 0
                let endT = validSamples.last?.date.timeIntervalSince1970 ?? (startT + 1)
                let timeSpan = max(1.0, endT - startT)

                func mapPoint(_ sample: SleepHeartRatePoint) -> CGPoint {
                    let xRatio = min(1.0, max(0.0, (sample.date.timeIntervalSince1970 - startT) / timeSpan))
                    let yRatio = min(1.0, max(0.0, (sample.bpm - minVal) / span))
                    return CGPoint(
                        x: CGFloat(xRatio) * width,
                        y: topPad + usableH * CGFloat(1.0 - yRatio)
                    )
                }

                if let avg = avgHeartRate {
                    let avgRatio = min(1.0, max(0.0, (avg - minVal) / span))
                    let avgY = topPad + usableH * CGFloat(1.0 - avgRatio)
                    var avgLine = Path()
                    avgLine.move(to: CGPoint(x: 0, y: avgY))
                    avgLine.addLine(to: CGPoint(x: width, y: avgY))
                    context.stroke(
                        avgLine,
                        with: .color(theme.neutrals.border.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                }

                let pts = validSamples.map(mapPoint)
                let linePath = Self.smoothCubicPath(through: pts)

                var areaPath = linePath
                if let lastPt = pts.last, let firstPt = pts.first {
                    areaPath.addLine(to: CGPoint(x: lastPt.x, y: height))
                    areaPath.addLine(to: CGPoint(x: firstPt.x, y: height))
                    areaPath.closeSubpath()
                }

                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [coral.opacity(0.24), coral.opacity(0.0)]),
                        startPoint: CGPoint(x: width * 0.5, y: topPad),
                        endPoint: CGPoint(x: width * 0.5, y: height)
                    )
                )
                context.stroke(
                    linePath,
                    with: .color(coral),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                )

                if pts.indices.contains(nadirIdx) {
                    let nadirPt = pts[nadirIdx]
                    let haloRect = CGRect(x: nadirPt.x - 6, y: nadirPt.y - 6, width: 12, height: 12)
                    let coreRect = CGRect(x: nadirPt.x - 3, y: nadirPt.y - 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: haloRect), with: .color(coral.opacity(0.26)))
                    context.fill(Path(ellipseIn: coreRect), with: .color(coral))
                }
            case .scalarRangeBand(let minBPM, let avgBPM):
                // Honest scalar min-to-average band across full width: zero fabricated waveform
                // and zero fake timestamp nadir position when sample series has fewer than 3 points.
                let avgY = topPad + usableH * 0.28
                let spreadRatio = min(1.0, max(0.22, (avgBPM - minBPM) / 14.0))
                let minY = min(height - bottomPad, avgY + usableH * 0.56 * CGFloat(spreadRatio))
                let bandRect = CGRect(x: 0, y: avgY, width: width, height: max(2.0, minY - avgY))
                context.fill(
                    Path(roundedRect: bandRect, cornerRadius: 3),
                    with: .linearGradient(
                        Gradient(colors: [coral.opacity(0.10), coral.opacity(0.22)]),
                        startPoint: CGPoint(x: width * 0.5, y: avgY),
                        endPoint: CGPoint(x: width * 0.5, y: minY)
                    )
                )
                var avgRule = Path()
                avgRule.move(to: CGPoint(x: 0, y: avgY))
                avgRule.addLine(to: CGPoint(x: width, y: avgY))
                context.stroke(
                    avgRule,
                    with: .color(theme.neutrals.border.opacity(0.9)),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
                var minRule = Path()
                minRule.move(to: CGPoint(x: 0, y: minY))
                minRule.addLine(to: CGPoint(x: width, y: minY))
                context.stroke(
                    minRule,
                    with: .color(coral.opacity(0.82)),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                )
            case .scalarBaseline(let hasReference):
                let midY = height * 0.52
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: midY))
                baseline.addLine(to: CGPoint(x: width, y: midY))
                context.stroke(
                    baseline,
                    with: .color(hasReference ? coral.opacity(0.55) : theme.neutrals.border),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
            }
        }
    }

    private static func smoothCubicPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 1 else { return path }
        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            let midX = (prev.x + curr.x) * 0.5
            path.addCurve(
                to: curr,
                control1: CGPoint(x: midX, y: prev.y),
                control2: CGPoint(x: midX, y: curr.y)
            )
        }
        return path
    }
}

// MARK: - Option A2: 24-Hour Clock Sleep-Window Arc

private struct SleepClockDialArcView: View {
    let consistency: SleepConsistencyMetrics
    var dialDiameter: CGFloat = 40

    @Environment(\.theme) private var theme

    var body: some View {
        let bedtimeText = consistency.averageBedtimeMinutesFromMidnight.map {
            SleepAnalyticsFormatter.wallClockFromMidnightMinutes($0)
        } ?? "--:--"
        let wakeText = consistency.averageWakeMinutesFromMidnight.map {
            SleepAnalyticsFormatter.wallClockFromMidnightMinutes($0)
        } ?? "--:--"

        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: "sleep_dial_asleep_short", defaultValue: "Sleep", comment: "Short asleep label beside 24h dial"))
                    .font(.system(size: 10))
                    .foregroundStyle(theme.neutrals.text3)
                    .lineLimit(1)
                Text(bedtimeText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            dialRingCanvas
                .frame(width: dialDiameter, height: dialDiameter)

            VStack(alignment: .trailing, spacing: 1) {
                Text(String(localized: "sleep_dial_wake_short", defaultValue: "Wake", comment: "Short wake label beside 24h dial"))
                    .font(.system(size: 10))
                    .foregroundStyle(theme.neutrals.text3)
                    .lineLimit(1)
                Text(wakeText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var dialRingCanvas: some View {
        let strokeWidth: CGFloat = 5.5
        let radius = (dialDiameter - strokeWidth) / 2.0
        let arcAngles: (startDegrees: Double, endDegrees: Double, sweepDegrees: Double, trimFraction: Double)? =
            if let bed = consistency.averageBedtimeMinutesFromMidnight,
               let wake = consistency.averageWakeMinutesFromMidnight {
                SleepClockDialMath.sleepArcAngles(
                    bedtimeMinutesFromMidnight: bed,
                    wakeMinutesFromMidnight: wake
                )
            } else {
                nil
            }

        return ZStack {
            Circle()
                .stroke(theme.inner, lineWidth: strokeWidth)

            Canvas { context, size in
                let center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
                let innerR = max(2.0, radius - strokeWidth * 0.72)
                let outerR = max(innerR + 2.5, radius - strokeWidth * 0.25)
                for tickAngle in [-90.0, 0.0, 90.0, 180.0] {
                    let p0 = SleepClockDialMath.pointOnCircle(center: center, radius: innerR, angleDegrees: tickAngle)
                    let p1 = SleepClockDialMath.pointOnCircle(center: center, radius: outerR, angleDegrees: tickAngle)
                    var tick = Path()
                    tick.move(to: p0)
                    tick.addLine(to: p1)
                    context.stroke(tick, with: .color(theme.neutrals.text3.opacity(0.55)), lineWidth: 1.0)
                }
            }

            if let arcAngles {
                Circle()
                    .trim(from: 0, to: arcAngles.trimFraction)
                    .stroke(
                        SleepStagePalette.trendHighlightGradient(isDark: theme.isDark),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(arcAngles.startDegrees))
                    .padding(strokeWidth / 2.0)

                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
                    let startPt = SleepClockDialMath.pointOnCircle(
                        center: center,
                        radius: radius,
                        angleDegrees: arcAngles.startDegrees
                    )
                    let endPt = SleepClockDialMath.pointOnCircle(
                        center: center,
                        radius: radius,
                        angleDegrees: arcAngles.endDegrees
                    )
                    for pt in [startPt, endPt] {
                        let dotRect = CGRect(x: pt.x - 1.7, y: pt.y - 1.7, width: 3.4, height: 3.4)
                        context.fill(Path(ellipseIn: dotRect), with: .color(theme.surface))
                    }
                }
            }
        }
    }
}

#Preview("SleepDetailView — Populated Light") {
    NavigationStack {
        SleepDetailView(state: .previewPopulated(includeMissingGap: true))
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("SleepDetailView — Empty Dark") {
    NavigationStack {
        SleepDetailView(state: .previewEmpty())
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
