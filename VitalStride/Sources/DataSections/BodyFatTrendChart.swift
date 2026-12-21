import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct BodyFatTrendChart: View {
    let analytics: BodyCompositionAnalytics

    @Environment(\.theme) private var theme

    private var yDomain: ClosedRange<Double> {
        let values = analytics.bodyFatPoints.compactMap(\.bodyFatPercent)
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 5...35
        }
        let padding = max(1.0, (maxVal - minVal) * 0.22)
        return max(0, minVal - padding)...min(80, maxVal + padding)
    }

    private var xAxisFormat: Date.FormatStyle {
        switch analytics.window {
        case .thirtyDays, .ninetyDays:
            .dateTime.month(.abbreviated).day()
        case .sixMonths, .oneYear:
            .dateTime.month(.abbreviated)
        }
    }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "body_comp_bodyfat_chart_title",
                        defaultValue: "Body Fat Trend",
                        comment: "Sparse body fat percentage trend card title"
                    ),
                    icon: "percent"
                )
                Spacer(minLength: Space.xs)
                if let delta = analytics.windowBodyFatDeltaPercent {
                    StatusPill(BodyCompositionFormatter.signedBodyFatDeltaString(delta), tone: .neutral)
                }
            }

            if analytics.bodyFatPoints.isEmpty {
                Text(
                    String(
                        localized: "body_comp_bodyfat_empty",
                        defaultValue: "No body fat measurements in this window. Weight trends remain available.",
                        comment: "Placeholder when no body fat readings exist"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: Space.hair) {
                        Text(BodyCompositionFormatter.bodyFatPercentString(analytics.latestBodyFatPercent))
                            .font(TypeScale.display.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                        if let latestDate = analytics.latestBodyFatDate {
                            Text(
                                String(
                                    format: String(
                                        localized: "body_comp_bodyfat_meta_format",
                                        defaultValue: "Latest %@ · %d readings",
                                        comment: "Latest body fat date and observation count"
                                    ),
                                    BodyCompositionFormatter.shortMonthDay(latestDate),
                                    analytics.observedBodyFatDays
                                )
                            )
                            .font(TypeScale.meta.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text2)
                        }
                    }
                    Spacer()
                }

                Chart {
                    ForEach(analytics.bodyFatPoints) { point in
                        if let percent = point.bodyFatPercent {
                            LineMark(
                                x: .value("Date", point.dayDate),
                                y: .value("BodyFat", percent)
                            )
                            .foregroundStyle(theme.chart(2))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                            PointMark(
                                x: .value("Date", point.dayDate),
                                y: .value("BodyFat", percent)
                            )
                            .foregroundStyle(theme.chart(2))
                            .symbolSize(36)
                        }
                    }
                }
                .chartYScale(domain: yDomain)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: xAxisFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text("\(number.formatted(.number.precision(.fractionLength(1))))%")
                                    .font(.caption2.monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 170)
                .accessibilityLabel(
                    String(
                        localized: "body_comp_bodyfat_chart_a11y",
                        defaultValue: "Sparse body fat percentage trend chart",
                        comment: "Accessibility label for body fat trend chart"
                    )
                )
            }
        }
    }
}

#Preview("Body Fat Trend · Light") {
    let state = BodyCompositionAnalyticsState.previewPopulated()
    return Group {
        if let analytics = state.analytics {
            BodyFatTrendChart(analytics: analytics)
                .padding()
        }
    }
    .designThemePreview()
}

#Preview("Body Fat Trend · Dark Empty") {
    let emptyAnalytics = BodyCompositionAnalyticsCalculator.analyze(
        bodyMassPoints: [],
        window: .thirtyDays,
        asOf: Date()
    )
    return BodyFatTrendChart(analytics: emptyAnalytics)
        .padding()
        .designThemePreview()
        .preferredColorScheme(.dark)
}
