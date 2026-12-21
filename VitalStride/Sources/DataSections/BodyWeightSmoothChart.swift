import Charts
import DesignKit
import HealthKitService
import SwiftUI
import VitalModels

struct BodyWeightSmoothChart: View {
    let points: [BodyCompositionDayPoint]
    let window: BodyCompositionWindow
    let unit: WeightUnit
    @Binding var selectedDayDate: Date?

    @Environment(\.theme) private var theme

    private var yDomain: ClosedRange<Double> {
        let values = points.flatMap { point -> [Double] in
            var result: [Double] = []
            if let raw = point.rawWeightKg {
                result.append(BodyCompositionFormatter.convertedWeight(raw, unit: unit))
            }
            if let smoothed = point.smoothedWeightKg {
                result.append(BodyCompositionFormatter.convertedWeight(smoothed, unit: unit))
            }
            return result
        }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 0...100
        }
        let span = maxVal - minVal
        let padding = max(0.8, span * 0.18)
        return (minVal - padding)...(maxVal + padding)
    }

    private var selectedPoint: BodyCompositionDayPoint? {
        guard let selectedDayDate else { return points.last }
        return points.min { lhs, rhs in
            abs(lhs.dayDate.timeIntervalSince(selectedDayDate)) < abs(rhs.dayDate.timeIntervalSince(selectedDayDate))
        }
    }

    private var xAxisFormat: Date.FormatStyle {
        switch window {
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
                        localized: "body_comp_weight_chart_title",
                        defaultValue: "7-Day Smoothed Weight",
                        comment: "7-day calendar smoothed weight chart title"
                    ),
                    icon: "chart.xyaxis.line"
                )
                Spacer(minLength: Space.xs)
                if let latest = points.last?.smoothedWeightKg {
                    StatusPill(BodyCompositionFormatter.weightString(latest, unit: unit), tone: .neutral)
                }
            }

            HStack(spacing: Space.md) {
                legendItem(
                    color: theme.chart(0),
                    label: String(
                        localized: "body_comp_legend_smoothed",
                        defaultValue: "7d calendar smooth",
                        comment: "Legend label for 7-day calendar smoothed weight line"
                    )
                )
                legendItem(
                    color: theme.neutrals.text3,
                    label: String(
                        localized: "body_comp_legend_raw",
                        defaultValue: "Daily weigh-in",
                        comment: "Legend label for raw daily weigh-in scatter points"
                    )
                )
            }
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)

            if points.isEmpty {
                Text(
                    String(
                        localized: "body_comp_weight_chart_empty",
                        defaultValue: "No weigh-ins recorded in this window.",
                        comment: "Empty weight chart message"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
            } else {
                Chart {
                    ForEach(points) { point in
                        if let raw = point.rawWeightKg {
                            let isSelected = selectedPoint?.dayDate == point.dayDate
                            PointMark(
                                x: .value("Date", point.dayDate),
                                y: .value("Weight", BodyCompositionFormatter.convertedWeight(raw, unit: unit))
                            )
                            .foregroundStyle(isSelected ? theme.chart(0) : theme.neutrals.text3.opacity(0.75))
                            .symbolSize(isSelected ? 52 : 28)
                        }

                        if let smoothed = point.smoothedWeightKg {
                            LineMark(
                                x: .value("Date", point.dayDate),
                                y: .value("Smoothed", BodyCompositionFormatter.convertedWeight(smoothed, unit: unit))
                            )
                            .foregroundStyle(theme.chart(0))
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .interpolationMethod(.catmullRom)
                        }
                    }

                    if let selectedPoint {
                        RuleMark(x: .value("Selected", selectedPoint.dayDate))
                            .foregroundStyle(theme.neutrals.text3.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartYScale(domain: yDomain)
                .chartXSelection(value: $selectedDayDate)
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
                                Text(number.formatted(.number.precision(.fractionLength(1))))
                                    .font(.caption2.monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 210)
                .accessibilityLabel(
                    String(
                        localized: "body_comp_weight_chart_a11y",
                        defaultValue: "7-day calendar smoothed weight and daily weigh-in scatter chart",
                        comment: "Accessibility label for weight smoothing chart"
                    )
                )
            }
        }
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: Space.xxs) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(label)
        }
    }
}

#Preview("Weight Smooth Chart · Light") {
    let state = BodyCompositionAnalyticsState.previewPopulated()
    return BodyWeightSmoothChart(
        points: state.analytics?.weightPoints ?? [],
        window: .thirtyDays,
        unit: .kg,
        selectedDayDate: .constant(state.selectedDayDate)
    )
    .padding()
    .designThemePreview()
}

#Preview("Weight Smooth Chart · Dark Empty") {
    BodyWeightSmoothChart(
        points: [],
        window: .thirtyDays,
        unit: .lb,
        selectedDayDate: .constant(nil)
    )
    .padding()
    .designThemePreview()
    .preferredColorScheme(.dark)
}
