import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HeartVO2MaxChart: View {
    let analytics: HeartWindowAnalytics
    var chartHeight: CGFloat = 172
    var showsOuterCard: Bool = true

    @Environment(\.theme) private var theme

    var body: some View {
        let latestText = analytics.latestVO2Max.map { HeartAnalyticsFormatter.vo2Max($0.value) } ?? "--"
        let count = analytics.vo2MaxPoints.count

        return Group {
            if showsOuterCard {
                Card {
                    headerRow(latestText: latestText, count: count)
                    chartContent
                }
            } else {
                chartContent
            }
        }
    }

    @ViewBuilder
    private func headerRow(latestText: String, count: Int) -> some View {
        HStack(alignment: .center, spacing: Space.xs) {
            SectionHeader(
                String(
                    localized: "heart_vo2_title",
                    defaultValue: "VO₂Max Long-Term Trend",
                    comment: "VO2Max long-term trend card header"
                ),
                icon: "lungs.fill"
            )
            Spacer(minLength: Space.xs)
            if let delta = analytics.vo2MaxWindowDelta {
                StatusPill(
                    HeartAnalyticsFormatter.signedVO2Delta(delta),
                    tone: delta >= 0 ? .success : .warning
                )
            }
            Text(latestText)
                .font(TypeScale.title.monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
        }

        Text(
            String(
                localized: "heart_vo2_subtitle",
                defaultValue: "mL/kg·min · \(count) recorded samples in window",
                comment: "VO2Max unit and sparse sample count"
            )
        )
        .font(TypeScale.meta.monospacedDigit())
        .foregroundStyle(theme.neutrals.text2)
    }

    @ViewBuilder
    private var chartContent: some View {
        Group {
            if analytics.vo2MaxPoints.isEmpty {
                Text(
                    String(
                        localized: "heart_vo2_empty",
                        defaultValue: "No VO₂Max estimates in this window. Outdoor walks, runs, or hikes with Apple Watch generate cardio fitness estimates.",
                        comment: "Empty VO2Max chart placeholder"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text3)
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .center)
                .multilineTextAlignment(.center)
            } else {
                Chart(analytics.vo2MaxPoints) { point in
                    if analytics.vo2MaxPoints.count >= 2 {
                        LineMark(
                            x: .value("Date", point.timestamp),
                            y: .value("VO2Max", point.value)
                        )
                        .foregroundStyle(theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    }

                    PointMark(
                        x: .value("Date", point.timestamp),
                        y: .value("VO2Max", point.value)
                    )
                    .symbolSize(36)
                    .foregroundStyle(theme.accent)
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: chartHeight)
            }
        }
    }
}
