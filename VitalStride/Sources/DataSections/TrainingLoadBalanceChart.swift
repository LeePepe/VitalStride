import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct TrainingLoadBalanceChart: View {
    let summary: TrainingLoadAnalyticsSummary
    let hasHealthKitContribution: Bool

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var seriesMax: Double {
        let peakATL = summary.dailyTrajectory.map(\.acuteTrainingLoad).max() ?? 0
        let peakCTL = summary.dailyTrajectory.map(\.chronicTrainingLoad).max() ?? 0
        return max(peakATL, peakCTL, 10)
    }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_load_balance_title",
                        defaultValue: "Fitness & Fatigue Balance",
                        comment: "Title for ATL/CTL/TSB training load balance card"
                    ),
                    icon: "waveform.path.ecg"
                )
                Spacer(minLength: Space.xs)
                StatusPill(
                    hasHealthKitContribution
                        ? String(
                            localized: "training_load_source_blended",
                            defaultValue: "Strength + Apple Health",
                            comment: "Badge when training load blends local strength and HealthKit cardio"
                        )
                        : String(
                            localized: "training_load_source_local",
                            defaultValue: "Local Strength Only",
                            comment: "Badge when training load is calculated from local strength workouts only"
                        ),
                    tone: hasHealthKitContribution ? .primary : .neutral
                )
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: Space.xs) {
                    loadMetricTiles
                }
            } else {
                HStack(spacing: Space.sm) {
                    loadMetricTiles
                }
            }

            if !summary.dailyTrajectory.isEmpty {
                Chart {
                    ForEach(summary.dailyTrajectory) { point in
                        LineMark(
                            x: .value("Date", point.dayDate),
                            y: .value("Load", point.chronicTrainingLoad),
                            series: .value("Series", "CTL")
                        )
                        .foregroundStyle(theme.primary.primary)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                        LineMark(
                            x: .value("Date", point.dayDate),
                            y: .value("Load", point.acuteTrainingLoad),
                            series: .value("Series", "ATL")
                        )
                        .foregroundStyle(theme.warning)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [4, 3]))
                    }
                }
                .chartYScale(domain: 0...(seriesMax * 1.15))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel {
                            if let date = value.as(Date.self) {
                                Text(TrainingAnalyticsFormatter.shortDate(date))
                                    .font(.caption2)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let load = value.as(Double.self) {
                                Text("\(Int(load.rounded()))")
                                    .font(.caption2.monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 170)

                HStack(spacing: Space.md) {
                    legendDot(
                        color: theme.primary.primary,
                        label: String(
                            localized: "training_metric_ctl",
                            defaultValue: "CTL (42d)",
                            comment: "Chronic training load metric title"
                        )
                    )
                    legendDot(
                        color: theme.warning,
                        label: String(
                            localized: "training_metric_atl",
                            defaultValue: "ATL (7d)",
                            comment: "Acute training load metric title"
                        )
                    )
                }
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)

                if summary.hasDurationEstimatedHealthKitLoad || summary.totalDurationEstimateLoad > 0 {
                    Text(
                        String(
                            localized: "training_load_duration_estimate_note",
                            defaultValue: "Includes duration-based estimate for workouts without continuous HR.",
                            comment: "Footnote disclosing that HealthKit workouts without verified continuous HR coverage use a duration-based estimate rather than Banister TRIMP"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(theme.neutrals.text3)
                }
            } else {
                Text(
                    String(
                        localized: "training_load_empty_trajectory",
                        defaultValue: "Complete workouts to build your 7-day ATL and 42-day CTL curves.",
                        comment: "Empty state text for ATL/CTL chart"
                    )
                )
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
            }
        }
    }

    private func loadMetricTile(
        title: String,
        value: String,
        subtitle: String,
        accentColor: Color
    ) -> some View {
        let isAccessibility = dynamicTypeSize.isAccessibilitySize
        return CardInner {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(isAccessibility ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                Text(value)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(accentColor)
                    .lineLimit(isAccessibility ? nil : 1)
                    .minimumScaleFactor(isAccessibility ? 1.0 : 0.8)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(theme.neutrals.text3)
                    .lineLimit(isAccessibility ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var loadMetricTiles: some View {
        loadMetricTile(
            title: String(localized: "training_metric_atl", defaultValue: "ATL (7d)", comment: "Acute training load metric title"),
            value: TrainingAnalyticsFormatter.loadValue(summary.acuteTrainingLoad),
            subtitle: String(localized: "training_metric_atl_sub", defaultValue: "Fatigue", comment: "ATL subtitle"),
            accentColor: theme.warning
        )
        loadMetricTile(
            title: String(localized: "training_metric_ctl", defaultValue: "CTL (42d)", comment: "Chronic training load metric title"),
            value: TrainingAnalyticsFormatter.loadValue(summary.chronicTrainingLoad),
            subtitle: String(localized: "training_metric_ctl_sub", defaultValue: "Fitness", comment: "CTL subtitle"),
            accentColor: theme.primary.primary
        )
        loadMetricTile(
            title: String(localized: "training_metric_tsb", defaultValue: "TSB", comment: "Training stress balance metric title"),
            value: TrainingAnalyticsFormatter.signedLoadValue(summary.trainingStressBalance),
            subtitle: String(localized: "training_metric_tsb_sub", defaultValue: "Form", comment: "TSB subtitle"),
            accentColor: summary.trainingStressBalance >= 0 ? theme.success : theme.warning
        )
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: Space.xxs) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(label)
        }
    }
}

#Preview("TrainingLoadBalanceChart — Local Light") {
    let state = TrainingAnalyticsState.previewPopulated(window: .twelveWeeks)
    if let snapshot = state.snapshot {
        TrainingLoadBalanceChart(
            summary: snapshot.loadSummary,
            hasHealthKitContribution: false
        )
        .padding()
        .designThemePreview()
    }
}

#Preview("TrainingLoadBalanceChart — Blended Dark") {
    let state = TrainingAnalyticsState.previewPopulated(window: .twelveWeeks)
    if let snapshot = state.snapshot {
        TrainingLoadBalanceChart(
            summary: snapshot.loadSummary,
            hasHealthKitContribution: true
        )
        .padding()
        .designThemePreview()
        .preferredColorScheme(.dark)
    }
}
