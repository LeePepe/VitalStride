import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HeartVO2MaxChart: View {
    let analytics: HeartWindowAnalytics

    @Environment(\.theme) private var theme

    var body: some View {
        let latestText = analytics.latestVO2Max.map { HeartAnalyticsFormatter.vo2Max($0.value) } ?? "--"
        let count = analytics.vo2MaxPoints.count

        return Card {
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
                        .foregroundStyle(theme.chart(2))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }

                    PointMark(
                        x: .value("Date", point.timestamp),
                        y: .value("VO2Max", point.value)
                    )
                    .symbolSize(40)
                    .foregroundStyle(theme.chart(2))
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 144)
            }
        }
    }
}
