import Charts
import DesignKit
import HealthKitService
import SwiftUI
import VitalModels

struct BodyCompositionOverviewCard: View {
    let state: BodyCompositionAnalyticsState
    let onRetry: () -> Void

    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Environment(\.theme) private var theme

    var body: some View {
        switch state.loadState {
        case .loading:
            loadingPlaceholderCard
        case .empty:
            NavigationLink {
                BodyCompositionDetailView()
            } label: {
                emptyCard
            }
            .buttonStyle(.plain)
        case .error:
            errorCard
        case .populated(let analytics):
            NavigationLink {
                BodyCompositionDetailView()
            } label: {
                populatedCard(analytics: analytics)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Populated Card (Option B: Latest Single Weigh-In Primary)

    private func populatedCard(analytics: BodyCompositionAnalytics) -> some View {
        let primaryWeightKg = analytics.latestSingleWeightSample?.weightKg ?? analytics.latestWeightPoint?.rawWeightKg
        let primaryText = BodyCompositionFormatter.weightString(primaryWeightKg, unit: weightUnit)
        let staleDateLabel = Self.staleDateLabel(for: analytics)
        let deltaLabel = Self.sevenDayDeltaPillLabel(for: analytics, unit: weightUnit)
        let secondaryText = Self.secondarySummaryText(for: analytics, unit: weightUnit)

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_card_title",
                        defaultValue: "Body Composition",
                        comment: "Body composition overview card title"
                    ),
                    icon: "scalemass.fill"
                )
                Spacer(minLength: Space.xs)
                if let deltaLabel {
                    StatusPill(deltaLabel, tone: .neutral)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .bottom, spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if let staleDateLabel {
                        Text(staleDateLabel)
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                            .lineLimit(1)
                    }

                    Text(primaryText)
                        .font(TypeScale.display.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(secondaryText)
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                BodyCompositionMiniWeightChart(points: analytics.weightPoints, unit: weightUnit)
                    .frame(width: 112, height: 42)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Self.populatedAccessibilityLabel(
                analytics: analytics,
                primaryText: primaryText,
                staleDateLabel: staleDateLabel,
                deltaLabel: deltaLabel,
                secondaryText: secondaryText
            )
        )
    }

    // MARK: - Non-Populated States

    private var loadingPlaceholderCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_card_title",
                        defaultValue: "Body Composition",
                        comment: "Body composition overview card title"
                    ),
                    icon: "scalemass.fill"
                )
                Spacer()
                ProgressView()
                    .controlSize(.small)
            }
            Text(
                String(
                    localized: "body_comp_loading_subtitle",
                    defaultValue: "Syncing weight & body composition trends...",
                    comment: "Body composition overview loading subtitle"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
        .frame(minHeight: Space.minTapTarget)
    }

    private var emptyCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_card_title",
                        defaultValue: "Body Composition",
                        comment: "Body composition overview card title"
                    ),
                    icon: "scalemass.fill"
                )
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }
            Text("--")
                .font(TypeScale.display.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
            Text(
                String(
                    localized: "body_comp_overview_empty_subtitle",
                    defaultValue: "No weigh-ins in the last 30 days. Tap to view full history.",
                    comment: "Body composition overview empty subtitle"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
            .lineLimit(2)
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_card_title",
                        defaultValue: "Body Composition",
                        comment: "Body composition overview card title"
                    ),
                    icon: "scalemass.fill"
                )
                Spacer()
                Button(action: onRetry) {
                    Text(
                        String(
                            localized: "body_comp_retry_action",
                            defaultValue: "Retry",
                            comment: "Retry loading body composition data"
                        )
                    )
                    .font(TypeScale.meta.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text(
                String(
                    localized: "body_comp_overview_error_subtitle",
                    defaultValue: "Unable to load body composition data right now.",
                    comment: "Body composition overview error subtitle"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
        .frame(minHeight: Space.minTapTarget)
    }

    // MARK: - Formatting Helpers (Internal for Tests)

    static func staleDateLabel(
        for analytics: BodyCompositionAnalytics,
        calendar: Calendar = .current
    ) -> String? {
        guard let latestTimestamp = analytics.latestSingleWeightSample?.timestamp ?? analytics.latestWeightPoint?.dayDate else {
            return nil
        }
        let latestDay = calendar.startOfDay(for: latestTimestamp)
        let todayStart = calendar.startOfDay(for: analytics.asOf)
        guard !calendar.isDate(latestDay, inSameDayAs: todayStart) else { return nil }
        let shortDate = BodyCompositionFormatter.shortMonthDay(latestDay, calendar: calendar)
        return String(
            format: String(
                localized: "body_comp_overview_recorded_on_format",
                defaultValue: "Recorded %@",
                comment: "Honest date label when latest weigh-in is not from today"
            ),
            shortDate
        )
    }

    static func sevenDayDeltaPillLabel(
        for analytics: BodyCompositionAnalytics,
        unit: WeightUnit
    ) -> String? {
        guard let delta = analytics.sevenDayTrendDeltaKg else { return nil }
        let formatted = BodyCompositionFormatter.signedWeightDeltaString(delta, unit: unit)
        return String(
            format: String(
                localized: "body_comp_overview_7d_delta_format",
                defaultValue: "7d %@",
                comment: "7-day smoothed weight trend delta pill"
            ),
            formatted
        )
    }

    static func secondarySummaryText(
        for analytics: BodyCompositionAnalytics,
        unit: WeightUnit
    ) -> String {
        let smoothedPart = String(
            format: String(
                localized: "body_comp_overview_smoothed_format",
                defaultValue: "7d smooth %@",
                comment: "7-day smoothed weight summary"
            ),
            BodyCompositionFormatter.weightString(analytics.latestSmoothedWeightKg, unit: unit)
        )
        if let bodyFat = analytics.latestBodyFatPercent {
            let fatPart = String(
                format: String(
                    localized: "body_comp_overview_bodyfat_format",
                    defaultValue: "Body fat %@",
                    comment: "Latest body fat percentage summary"
                ),
                BodyCompositionFormatter.bodyFatPercentString(bodyFat)
            )
            return "\(smoothedPart) · \(fatPart)"
        }
        return smoothedPart
    }

    static func populatedAccessibilityLabel(
        analytics: BodyCompositionAnalytics,
        primaryText: String,
        staleDateLabel: String?,
        deltaLabel: String?,
        secondaryText: String
    ) -> String {
        var parts: [String] = [
            String(
                localized: "body_comp_card_title",
                defaultValue: "Body Composition",
                comment: "Body composition overview card title"
            ),
            primaryText,
        ]
        if let staleDateLabel {
            parts.append(staleDateLabel)
        }
        if let deltaLabel {
            parts.append(deltaLabel)
        }
        parts.append(secondaryText)
        return parts.joined(separator: ", ")
    }
}

private struct BodyCompositionMiniWeightChart: View {
    let points: [BodyCompositionDayPoint]
    let unit: WeightUnit

    @Environment(\.theme) private var theme

    private var yDomain: ClosedRange<Double> {
        let values = points.flatMap { point -> [Double] in
            var items: [Double] = []
            if let raw = point.rawWeightKg {
                items.append(BodyCompositionFormatter.convertedWeight(raw, unit: unit))
            }
            if let smoothed = point.smoothedWeightKg {
                items.append(BodyCompositionFormatter.convertedWeight(smoothed, unit: unit))
            }
            return items
        }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 0...100
        }
        let padding = max(0.5, (maxVal - minVal) * 0.2)
        return (minVal - padding)...(maxVal + padding)
    }

    var body: some View {
        Chart {
            ForEach(points) { point in
                if let raw = point.rawWeightKg {
                    PointMark(
                        x: .value("Date", point.dayDate),
                        y: .value("Raw", BodyCompositionFormatter.convertedWeight(raw, unit: unit))
                    )
                    .foregroundStyle(theme.neutrals.text3.opacity(0.6))
                    .symbolSize(14)
                }
                if let smoothed = point.smoothedWeightKg {
                    LineMark(
                        x: .value("Date", point.dayDate),
                        y: .value("Smoothed", BodyCompositionFormatter.convertedWeight(smoothed, unit: unit))
                    )
                    .foregroundStyle(theme.chart(0))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: yDomain)
    }
}

#Preview("Body Composition Card · Light") {
    NavigationStack {
        BodyCompositionOverviewCard(state: .previewPopulated(), onRetry: {})
            .padding()
    }
    .designThemePreview()
}

#Preview("Body Composition Card · Dark Empty") {
    NavigationStack {
        BodyCompositionOverviewCard(state: .previewEmpty(), onRetry: {})
            .padding()
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
