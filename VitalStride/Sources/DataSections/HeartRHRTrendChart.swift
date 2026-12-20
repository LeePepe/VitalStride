import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HeartRHRTrendChart: View {
    let analytics: HeartWindowAnalytics
    let selectedDayDate: Date?
    let onSelectDate: (Date) -> Void

    @Environment(\.theme) private var theme
    @State private var chartSelectionDate: Date?

    private struct SegmentPoint: Identifiable {
        let id: String
        let segmentIndex: Int
        let date: Date
        let value: Double
        let isElevated: Bool
    }

    private var segments: [SegmentPoint] {
        var result: [SegmentPoint] = []
        var segmentIndex = 0
        var inSegment = false
        for slot in analytics.calendarDays {
            if let day = slot.day, let rhr = day.restingHeartRate {
                result.append(
                    SegmentPoint(
                        id: "\(segmentIndex)_\(slot.dayDate.timeIntervalSince1970)",
                        segmentIndex: segmentIndex,
                        date: slot.dayDate,
                        value: rhr,
                        isElevated: day.rhrElevatedAboveBaseline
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
        let averageText = analytics.windowAverageRHR.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let latestElevated = analytics.latestObservedRHRDay?.rhrElevatedAboveBaseline == true

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "heart_rhr_trend_title",
                        defaultValue: "Resting Heart Rate Trend",
                        comment: "Resting heart rate trend chart header"
                    ),
                    icon: "heart.fill"
                )
                Spacer(minLength: Space.xs)
                if latestElevated {
                    StatusPill(
                        String(
                            localized: "heart_rhr_elevated_pill",
                            defaultValue: "Above +1 SD",
                            comment: "Descriptive badge when resting heart rate exceeds +1 SD above 60-day baseline"
                        ),
                        tone: .warning
                    )
                }
                Text(averageText)
                    .font(TypeScale.title.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
            }

            Text(rhrSubtitle)
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)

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
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                Chart {
                    if analytics.rhrCorridor.isAvailable,
                       let mean = analytics.rhrCorridor.mean {
                        RuleMark(y: .value("Baseline", mean))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(theme.secondaryForeground)
                    }

                    if analytics.rhrCorridor.isAvailable,
                       let upper = analytics.rhrCorridor.upperBound {
                        RuleMark(y: .value("Upper", upper))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                            .foregroundStyle(theme.warning.opacity(0.75))
                    }

                    ForEach(segments) { point in
                        LineMark(
                            x: .value("Day", point.date, unit: .day),
                            y: .value("RHR", point.value),
                            series: .value("Segment", point.segmentIndex)
                        )
                        .foregroundStyle(theme.chart(1))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                        PointMark(
                            x: .value("Day", point.date, unit: .day),
                            y: .value("RHR", point.value)
                        )
                        .symbolSize(isSelected(point.date) ? 64 : 28)
                        .foregroundStyle(pointColor(for: point))
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .chartXSelection(value: $chartSelectionDate)
                .onChange(of: chartSelectionDate) { _, newDate in
                    if let newDate {
                        onSelectDate(newDate)
                    }
                }
                .frame(height: 152)
            }
        }
    }

    private func isSelected(_ date: Date) -> Bool {
        guard let selectedDayDate else { return false }
        return Calendar.current.isDate(date, inSameDayAs: selectedDayDate)
    }

    private func pointColor(for point: SegmentPoint) -> Color {
        if isSelected(point.date) {
            return theme.primary.primary
        }
        if point.isElevated {
            return theme.warning
        }
        return theme.chart(1)
    }

    private var rhrSubtitle: String {
        let observed = analytics.rhrObservedDays
        let missing = analytics.rhrMissingDays
        if analytics.rhrCorridor.isAvailable,
           let mean = analytics.rhrCorridor.mean,
           let upper = analytics.rhrCorridor.upperBound {
            let meanText = HeartAnalyticsFormatter.bpm(mean)
            let upperText = HeartAnalyticsFormatter.bpm(upper)
            return String(
                localized: "heart_rhr_subtitle_ready",
                defaultValue: "60D baseline \(meanText) (+1 SD \(upperText)) · \(observed)d observed · \(missing)d missing",
                comment: "RHR 60-day baseline and observed/missing day counts"
            )
        }
        let obs60 = analytics.rhrCorridor.observedDays
        let req60 = analytics.rhrCorridor.requiredDays
        return String(
            localized: "heart_rhr_subtitle_building",
            defaultValue: "Baseline building \(obs60)/\(req60)d · \(observed)d observed · \(missing)d missing",
            comment: "RHR baseline building progress and observed/missing day counts"
        )
    }
}
