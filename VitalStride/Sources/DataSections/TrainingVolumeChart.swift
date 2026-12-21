import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct TrainingVolumeChart: View {
    let buckets: [TrainingWeekBucket]
    let selectedWeekStart: Date?
    let onSelectWeek: (Date) -> Void

    @Environment(\.theme) private var theme

    private var maxVolumeKg: Double {
        max(buckets.map(\.volumeKg).max() ?? 0, 100)
    }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_volume_chart_title",
                        defaultValue: "Weekly Volume Trend",
                        comment: "Title for weekly training volume bar chart card"
                    ),
                    icon: "chart.bar.fill"
                )
                Spacer(minLength: Space.xs)
                if let selected = buckets.first(where: { $0.weekStartDate == selectedWeekStart }) ?? buckets.last {
                    Text(TrainingAnalyticsFormatter.volume(selected.volumeKg))
                        .font(TypeScale.meta.monospacedDigit().weight(.semibold))
                        .foregroundStyle(theme.neutrals.text1)
                }
            }

            Chart(buckets) { bucket in
                let isSelected = bucket.weekStartDate == (selectedWeekStart ?? buckets.last?.weekStartDate)
                BarMark(
                    x: .value(
                        String(localized: "training_axis_week", defaultValue: "Week", comment: "X axis label for week"),
                        bucket.weekStartDate,
                        unit: .weekOfYear
                    ),
                    y: .value(
                        String(localized: "training_axis_volume", defaultValue: "Volume", comment: "Y axis label for volume"),
                        bucket.volumeKg
                    )
                )
                .foregroundStyle(
                    isSelected
                        ? theme.primary.primary
                        : (bucket.volumeKg > 0 ? theme.primary.primary.opacity(0.45) : theme.neutrals.inner)
                )
                .cornerRadius(4)
            }
            .chartYScale(domain: 0...(maxVolumeKg * 1.15))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let kg = value.as(Double.self) {
                            Text(TrainingAnalyticsFormatter.volume(kg))
                                .font(TypeScale.meta.monospacedDigit())
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(TrainingAnalyticsFormatter.shortDate(date))
                                .font(TypeScale.meta)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plotFrame = proxy.plotFrame else { return }
                            let plotOrigin = geometry[plotFrame].origin
                            let relativeX = location.x - plotOrigin.x
                            guard let tappedDate: Date = proxy.value(atX: relativeX) else { return }
                            if let nearest = nearestBucket(to: tappedDate) {
                                onSelectWeek(nearest.weekStartDate)
                            }
                        }
                }
            }
            .frame(height: 180)

            Text(
                String(
                    localized: "training_volume_chart_hint",
                    defaultValue: "Tap any week bar to inspect its volume and muscle balance.",
                    comment: "Helper hint below weekly volume bar chart"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text3)
        }
    }

    private func nearestBucket(to date: Date) -> TrainingWeekBucket? {
        buckets.min { lhs, rhs in
            abs(lhs.weekStartDate.timeIntervalSince(date)) < abs(rhs.weekStartDate.timeIntervalSince(date))
        }
    }
}

#Preview("TrainingVolumeChart — Populated Light") {
    let state = TrainingAnalyticsState.previewPopulated(window: .twelveWeeks)
    TrainingVolumeChart(
        buckets: state.snapshot?.weeklyBuckets ?? [],
        selectedWeekStart: state.selectedWeekStart,
        onSelectWeek: { _ in }
    )
    .padding()
    .designThemePreview()
}

#Preview("TrainingVolumeChart — Dark") {
    let state = TrainingAnalyticsState.previewPopulated(window: .fourWeeks)
    TrainingVolumeChart(
        buckets: state.snapshot?.weeklyBuckets ?? [],
        selectedWeekStart: state.selectedWeekStart,
        onSelectWeek: { _ in }
    )
    .padding()
    .designThemePreview()
    .preferredColorScheme(.dark)
}
