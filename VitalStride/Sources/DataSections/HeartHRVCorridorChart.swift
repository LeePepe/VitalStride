import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HeartHRVCorridorChart: View {
    let analytics: HeartWindowAnalytics
    let selectedDayDate: Date?
    let onSelectDate: (Date) -> Void
    var chartHeight: CGFloat = 180
    var showsOuterCard: Bool = true

    @Environment(\.theme) private var theme
    @State private var chartSelectionDate: Date?

    static func showsPointMarkers(for window: HeartAnalyticsWindow) -> Bool {
        window.showsPerDayPointMarkers
    }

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
        let averageText = analytics.windowAverageHRV.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let missingCount = analytics.hrvMissingDays
        let observedCount = analytics.hrvObservedDays

        return Group {
            if showsOuterCard {
                Card {
                    headerRow(averageText: averageText, observedCount: observedCount, missingCount: missingCount)
                    chartContent
                    asOfCaption
                }
            } else {
                VStack(alignment: .leading, spacing: Space.xs) {
                    chartContent
                    asOfCaption
                }
            }
        }
    }

    @ViewBuilder
    private func headerRow(averageText: String, observedCount: Int, missingCount: Int) -> some View {
        HStack(alignment: .center, spacing: Space.xs) {
            SectionHeader(
                String(
                    localized: "heart_hrv_trend_title",
                    defaultValue: "HRV 60-Day Personal Corridor",
                    comment: "HRV 60-day personal corridor chart header"
                ),
                icon: "waveform.path.ecg"
            )
            Spacer(minLength: Space.xs)
            Text(averageText)
                .font(TypeScale.title.monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
        }

        Text(corridorSubtitle(observedCount: observedCount, missingCount: missingCount))
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
    }

    @ViewBuilder
    private var chartContent: some View {
        let showDots = Self.showsPointMarkers(for: analytics.window)
        let lastDate = segments.last?.date
        Group {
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
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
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
                        .foregroundStyle(theme.accent.opacity(0.14))
                    }

                    if analytics.hrvCorridor.isAvailable,
                       let mean = analytics.hrvCorridor.mean {
                        RuleMark(y: .value("Mean", mean))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(theme.accent.opacity(0.65))
                    }

                    ForEach(segments) { point in
                        LineMark(
                            x: .value("Day", point.date, unit: .day),
                            y: .value("HRV", point.value),
                            series: .value("Segment", point.segmentIndex)
                        )
                        .foregroundStyle(theme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                        if showDots || isSelected(point.date) || point.date == lastDate {
                            PointMark(
                                x: .value("Day", point.date, unit: .day),
                                y: .value("HRV", point.value)
                            )
                            .symbolSize(isSelected(point.date) ? 64 : (showDots ? 24 : 36))
                            .foregroundStyle(isSelected(point.date) ? theme.primary.primary : theme.accent)
                        }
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
                .frame(height: chartHeight)
            }
        }
    }

    private var asOfCaption: some View {
        Text(
            String(
                localized: "heart_hrv_corridor_asof_caption",
                defaultValue: "Reference band shows your fixed as-of 60-day personal corridor (mean ± 1 SD). Missing days leave intentional gaps.",
                comment: "Caption clarifying fixed as-of 60-day HRV corridor and gap-preserving plotting"
            )
        )
        .font(TypeScale.meta)
        .foregroundStyle(theme.neutrals.text3)
    }

    private func isSelected(_ date: Date) -> Bool {
        guard let selectedDayDate else { return false }
        return Calendar.current.isDate(date, inSameDayAs: selectedDayDate)
    }

    private func corridorSubtitle(observedCount: Int, missingCount: Int) -> String {
        if analytics.hrvCorridor.isAvailable,
           let lower = analytics.hrvCorridor.lowerBound,
           let upper = analytics.hrvCorridor.upperBound {
            let lowerInt = Int(lower.rounded())
            let upperInt = Int(upper.rounded())
            return String(
                localized: "heart_hrv_corridor_subtitle_ready",
                defaultValue: "60D corridor \(lowerInt)–\(upperInt) ms · \(observedCount)d observed · \(missingCount)d missing",
                comment: "HRV corridor range and observed/missing day counts"
            )
        }
        let obs60 = analytics.hrvCorridor.observedDays
        let req60 = analytics.hrvCorridor.requiredDays
        return String(
            localized: "heart_hrv_corridor_subtitle_building",
            defaultValue: "Baseline building \(obs60)/\(req60)d · \(observedCount)d observed · \(missingCount)d missing",
            comment: "HRV baseline building progress and observed/missing day counts"
        )
    }
}
