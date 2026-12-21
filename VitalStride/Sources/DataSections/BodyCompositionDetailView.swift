import DesignKit
import HealthKitService
import SwiftUI
import VitalModels

struct BodyCompositionDetailView: View {
    @State private var localState: BodyCompositionAnalyticsState
    @State private var windowLoadTrigger: UInt64 = 0
    @State private var requestedWindow: BodyCompositionWindow
    @State private var localWillPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var localDidPurgeToken: HealthRevocationCoordinator.CleanupToken?
    private let usesInjectedState: Bool

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Environment(\.healthDataCache) private var cache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.theme) private var theme

    init(state: BodyCompositionAnalyticsState? = nil) {
        let resolved = state ?? BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
        _localState = State(initialValue: resolved)
        _requestedWindow = State(initialValue: resolved.selectedWindow)
        self.usesInjectedState = state != nil
    }

    var body: some View {
        GeometryReader { geometry in
            let useTwoColumns = geometry.size.width >= 820
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    DesignSegmentedBar(
                        items: BodyCompositionWindow.allCases.map { ($0, $0.localizedShortLabel) },
                        selection: Binding(
                            get: { localState.selectedWindow },
                            set: { newWindow in
                                selectWindow(newWindow)
                            }
                        )
                    )

                    if let failedWindow = localState.failedWindow, localState.analytics != nil {
                        windowFailureBanner(failedWindow: failedWindow)
                    }

                    switch localState.loadState {
                    case .loading:
                        DesignStateView(
                            .loading,
                            title: String(
                                localized: "body_comp_loading_title",
                                defaultValue: "Loading body composition",
                                comment: "Body composition detail loading title"
                            ),
                            message: String(
                                localized: "body_comp_loading_message",
                                defaultValue: "Computing 7-day calendar smoothed weight, body fat, and lean mass.",
                                comment: "Body composition detail loading message"
                            )
                        )
                    case .empty:
                        DesignStateView(
                            .empty,
                            title: String(
                                localized: "body_comp_empty_title",
                                defaultValue: "No body composition records in this window",
                                comment: "Body composition empty state title"
                            ),
                            message: String(
                                localized: "body_comp_empty_subtitle",
                                defaultValue: "Try switching to 90D, 6M, or 1Y, or allow Body Measurements access in Apple Health.",
                                comment: "Body composition empty state message"
                            )
                        )
                    case .error:
                        DesignStateView(
                            .error,
                            title: String(
                                localized: "body_comp_error_title",
                                defaultValue: "Unable to load body composition",
                                comment: "Body composition error state title"
                            ),
                            message: String(
                                localized: "body_comp_error_message",
                                defaultValue: "Unable to read weight and body composition samples right now.",
                                comment: "Body composition error state message"
                            ),
                            actionTitle: String(
                                localized: "body_comp_retry_action",
                                defaultValue: "Retry",
                                comment: "Retry loading body composition data"
                            ),
                            action: { triggerRefresh(window: localState.failedWindow ?? localState.selectedWindow) }
                        )
                    case .populated(let analytics):
                        if useTwoColumns {
                            HStack(alignment: .top, spacing: Space.md) {
                                snapshotColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                                trendsColumn(analytics: analytics)
                                    .frame(maxWidth: .infinity, alignment: .top)
                            }
                        } else {
                            snapshotColumn(analytics: analytics)
                            trendsColumn(analytics: analytics)
                        }

                        PlatformHealthDetailActionButton(
                            title: String(
                                localized: "body_comp_apple_health_action",
                                defaultValue: "Open Body Measurements in Apple Health",
                                comment: "Button to open Body Measurements in Apple Health"
                            ),
                            trend: analytics.weightPoints.compactMap(\.smoothedWeightKg)
                        )
                    }
                }
                .padding(Space.md)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
            }
        }
        .navigationTitle(
            String(
                localized: "body_comp_card_title",
                defaultValue: "Body Composition",
                comment: "Body composition detail navigation title"
            )
        )
        .task(id: windowLoadTrigger) {
            guard !usesInjectedState else { return }
            await loadForWindow(requestedWindow)
        }
        .onAppear {
            guard !usesInjectedState else { return }
            registerLocalRevocationHandlersIfNeeded()
        }
        .onDisappear {
            guard !usesInjectedState else { return }
            unregisterLocalRevocationHandlers()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard !usesInjectedState, newPhase == .active else { return }
            triggerRefresh(window: localState.selectedWindow)
        }
    }

    // MARK: - Columns

    private func snapshotColumn(analytics: BodyCompositionAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            selectedDaySnapshotCard(analytics: analytics)
            massSplitCard(analytics: analytics)
        }
    }

    private func trendsColumn(analytics: BodyCompositionAnalytics) -> some View {
        VStack(alignment: .leading, spacing: Space.md) {
            BodyWeightSmoothChart(
                points: analytics.weightPoints,
                window: analytics.window,
                unit: weightUnit,
                selectedDayDate: Binding(
                    get: { localState.selectedDayDate },
                    set: { localState.selectedDayDate = $0 }
                )
            )
            BodyFatTrendChart(analytics: analytics)
        }
    }

    // MARK: - Card 1: Selected Day Snapshot

    private func selectedDaySnapshotCard(analytics: BodyCompositionAnalytics) -> some View {
        let point = localState.selectedDayPoint ?? analytics.latestWeightPoint ?? analytics.bodyFatPoints.last
        let deltaVsSmooth: Double? = if let raw = point?.rawWeightKg, let smoothed = point?.smoothedWeightKg {
            raw - smoothed
        } else {
            nil
        }
        let displayBodyFat = point?.bodyFatPercent
        let displayBMI = point?.bmi

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_snapshot_title",
                        defaultValue: "Selected Day Snapshot",
                        comment: "Selected day body composition snapshot card title"
                    ),
                    icon: "scalemass.fill"
                )
                Spacer(minLength: Space.xs)
                if let dayDate = point?.dayDate {
                    StatusPill(BodyCompositionFormatter.shortMonthDay(dayDate), tone: .neutral)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text(BodyCompositionFormatter.weightString(point?.rawWeightKg, unit: weightUnit))
                    .font(TypeScale.display.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                if let deltaVsSmooth {
                    Text(
                        String(
                            format: String(
                                localized: "body_comp_vs_smooth_format",
                                defaultValue: "%@ vs 7d smooth",
                                comment: "Difference between raw weight and 7-day smoothed trend"
                            ),
                            BodyCompositionFormatter.signedWeightDeltaString(deltaVsSmooth, unit: weightUnit)
                        )
                    )
                    .font(TypeScale.meta.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                }
            }

            HStack(spacing: Space.sm) {
                CardInner {
                    VStack(alignment: .leading, spacing: Space.hair) {
                        Text(
                            String(
                                localized: "body_comp_metric_bodyfat",
                                defaultValue: "Body Fat",
                                comment: "Body fat metric label"
                            )
                        )
                        .font(TypeScale.meta)
                        .foregroundStyle(theme.neutrals.text2)
                        Text(BodyCompositionFormatter.bodyFatPercentString(displayBodyFat))
                            .font(TypeScale.num.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                CardInner {
                    VStack(alignment: .leading, spacing: Space.hair) {
                        Text("BMI")
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                        Text(BodyCompositionFormatter.bmiString(displayBMI))
                            .font(TypeScale.num.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Card 2: Lean Mass vs Fat Mass Split

    private func massSplitCard(analytics: BodyCompositionAnalytics) -> some View {
        let selectedSplit = selectedPointSplit(analytics: analytics)
        let split = selectedSplit ?? analytics.massSplit
        let isFallbackSplitDate: Bool = {
            guard selectedSplit == nil,
                  let split,
                  let selectedDay = localState.selectedDayPoint?.dayDate else {
                return false
            }
            return !Calendar.current.isDate(split.observedDate, inSameDayAs: selectedDay)
        }()

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_split_title",
                        defaultValue: "Lean vs Fat Mass",
                        comment: "Lean mass versus fat mass split card title"
                    ),
                    icon: "figure.stand"
                )
                Spacer(minLength: Space.xs)
                if let split {
                    StatusPill(
                        split.isDerivedFromBodyFat
                            ? String(
                                localized: "body_comp_split_derived_badge",
                                defaultValue: "Estimated from Body Fat",
                                comment: "Badge when lean mass is derived from body fat percentage"
                            )
                            : String(
                                localized: "body_comp_split_direct_badge",
                                defaultValue: "Direct Lean Mass",
                                comment: "Badge when lean mass comes directly from HealthKit leanBodyMass"
                            ),
                        tone: .neutral
                    )
                }
            }

            if let split {
                if isFallbackSplitDate {
                    Text(
                        String(
                            format: String(
                                localized: "body_comp_overview_recorded_on_format",
                                defaultValue: "Recorded %@",
                                comment: "Honest date label when latest weigh-in is not from today"
                            ),
                            BodyCompositionFormatter.shortMonthDay(split.observedDate)
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                }

                GeometryReader { proxy in
                    let leanWidth = max(0, proxy.size.width * split.leanMassShare)
                    HStack(spacing: 2) {
                        Capsule()
                            .fill(theme.chart(0))
                            .frame(width: leanWidth)
                        Capsule()
                            .fill(theme.chart(2).opacity(0.85))
                    }
                }
                .frame(height: 10)
                .accessibilityHidden(true)

                HStack(spacing: Space.sm) {
                    CardInner {
                        VStack(alignment: .leading, spacing: Space.hair) {
                            Text(
                                String(
                                    localized: "body_comp_lean_mass_label",
                                    defaultValue: "Lean Mass",
                                    comment: "Lean body mass label"
                                )
                            )
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                            Text(BodyCompositionFormatter.weightString(split.leanMassKg, unit: weightUnit))
                                .font(TypeScale.num.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text1)
                            Text(BodyCompositionFormatter.sharePercentString(split.leanMassShare))
                                .font(TypeScale.meta.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    CardInner {
                        VStack(alignment: .leading, spacing: Space.hair) {
                            Text(
                                String(
                                    localized: "body_comp_fat_mass_label",
                                    defaultValue: "Fat Mass",
                                    comment: "Body fat mass label"
                                )
                            )
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                            Text(BodyCompositionFormatter.weightString(split.fatMassKg, unit: weightUnit))
                                .font(TypeScale.num.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text1)
                            Text(BodyCompositionFormatter.sharePercentString(split.fatMassShare))
                                .font(TypeScale.meta.monospacedDigit())
                                .foregroundStyle(theme.neutrals.text2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Text(
                    String(
                        localized: "body_comp_split_empty",
                        defaultValue: "Record lean body mass or body fat percentage to see your lean vs fat mass split.",
                        comment: "Placeholder when neither lean mass nor body fat is available"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
            }
        }
    }

    private func windowFailureBanner(failedWindow: BodyCompositionWindow) -> some View {
        Card {
            HStack(spacing: Space.sm) {
                Text(
                    String(
                        format: String(
                            localized: "body_comp_window_failed_format",
                            defaultValue: "Failed to load %@ window. Showing previous data.",
                            comment: "Banner shown when switching body composition window fails"
                        ),
                        failedWindow.localizedShortLabel
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                Spacer()
                Button(
                    String(
                        localized: "body_comp_retry_action",
                        defaultValue: "Retry",
                        comment: "Retry loading body composition data"
                    )
                ) {
                    triggerRefresh(window: failedWindow)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private func selectedPointSplit(analytics: BodyCompositionAnalytics) -> BodyMassSplit? {
        guard let point = localState.selectedDayPoint,
              let totalWeight = point.rawWeightKg else {
            return nil
        }
        return BodyCompositionAnalyticsCalculator.massSplit(
            totalWeightKg: totalWeight,
            leanBodyMassKg: point.leanBodyMassKg,
            bodyFatPercent: point.bodyFatPercent,
            observedDate: point.dayDate
        )
    }

    private func triggerRefresh(window: BodyCompositionWindow) {
        requestedWindow = window
        windowLoadTrigger &+= 1
    }

    private func selectWindow(_ newWindow: BodyCompositionWindow) {
        guard newWindow != localState.selectedWindow else { return }
        localState.selectedWindow = newWindow
        requestedWindow = newWindow
        windowLoadTrigger &+= 1
    }

    private func loadForWindow(_ window: BodyCompositionWindow) async {
        _ = await localState.verifyAndLoad(
            window: window,
            cache: cache,
            service: healthKitService,
            coordinator: revocationCoordinator
        )
    }

    private func registerLocalRevocationHandlersIfNeeded() {
        guard localWillPurgeToken == nil, localDidPurgeToken == nil, let revocationCoordinator else { return }
        localWillPurgeToken = revocationCoordinator.registerWillPurgeHandler { newEpoch in
            localState.resetForRevocation(newEpoch: newEpoch)
        }
        localDidPurgeToken = revocationCoordinator.registerHandler { _ in
            localState.resetForRevocation(newEpoch: revocationCoordinator.revocationEpoch)
        }
    }

    private func unregisterLocalRevocationHandlers() {
        if let token = localWillPurgeToken {
            revocationCoordinator?.unregisterHandler(token)
        }
        if let token = localDidPurgeToken {
            revocationCoordinator?.unregisterHandler(token)
        }
        localWillPurgeToken = nil
        localDidPurgeToken = nil
    }
}

#Preview("Body Composition Detail · Light") {
    NavigationStack {
        BodyCompositionDetailView(state: .previewPopulated())
    }
    .designThemePreview()
}

#Preview("Body Composition Detail · Dark Empty") {
    NavigationStack {
        BodyCompositionDetailView(state: .previewEmpty())
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
