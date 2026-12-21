import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct TrainingVolumeChart: View {
    let buckets: [TrainingWeekBucket]
    let selectedWeekStart: Date?
    let onSelectWeek: (Date) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.calendar) private var calendar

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
                            if let matched = Self.matchingBucket(
                                for: tappedDate,
                                in: buckets,
                                calendar: calendar
                            ) {
                                onSelectWeek(matched.weekStartDate)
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

    /// Resolves a tapped chart date to the containing natural calendar week bucket
    /// (`weekStart <= date < nextWeekStart`) so taps on Thursday–Sunday never snap
    /// to the following week. Falls back to clamping / nearest bucket only if the tap
    /// lands outside the plotted range.
    static func matchingBucket(
        for date: Date,
        in buckets: [TrainingWeekBucket],
        calendar: Calendar = .current
    ) -> TrainingWeekBucket? {
        guard !buckets.isEmpty else { return nil }
        if let containing = buckets.first(where: { bucket in
            let nextWeekStart = calendar.date(byAdding: .weekOfYear, value: 1, to: bucket.weekStartDate)
                ?? bucket.weekStartDate.addingTimeInterval(7 * 86_400)
            return date >= bucket.weekStartDate && date < nextWeekStart
        }) {
            return containing
        }
        if let interval = calendar.dateInterval(of: .weekOfYear, for: date) {
            let tappedWeekStart = calendar.startOfDay(for: interval.start)
            if let exactWeek = buckets.first(where: { $0.weekStartDate == tappedWeekStart }) {
                return exactWeek
            }
        }
        if let first = buckets.first, date < first.weekStartDate {
            return first
        }
        if let last = buckets.last, date >= last.weekStartDate {
            return last
        }
        return buckets.min { lhs, rhs in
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
