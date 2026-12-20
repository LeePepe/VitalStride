import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct SleepHypnogramChart: View {
    let night: SleepNightAnalytics

    @Environment(\.theme) private var theme

    private static let laneOrder: [SleepStageKind] = [.awake, .rem, .core, .deep]

    var body: some View {
        if night.intervals.isEmpty {
            Text(
                String(
                    localized: "sleep_hypnogram_empty",
                    defaultValue: "No sleep stage intervals recorded for this night.",
                    comment: "Empty hypnogram message"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .center)
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                Chart {
                    ForEach(night.intervals) { interval in
                        BarMark(
                            xStart: .value("Start", interval.startDate),
                            xEnd: .value("End", interval.endDate),
                            y: .value("Stage", stageLabel(for: interval.stage))
                        )
                        .foregroundStyle(stageColor(for: interval.stage))
                        .cornerRadius(4)
                    }
                }
                .chartYScale(domain: Self.laneOrder.map { stageLabel(for: $0) })
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisValueLabel {
                            if let label = value.as(String.self) {
                                Text(label)
                                    .font(TypeScale.meta)
                                    .foregroundStyle(theme.neutrals.text2)
                            }
                        }
                    }
                }
                .frame(height: 148)

                timeTicksRow
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                String(
                    localized: "sleep_hypnogram_a11y_label",
                    defaultValue: "Overnight sleep stage timeline",
                    comment: "Hypnogram accessibility label"
                )
            )
        }
    }

    @ViewBuilder
    private var timeTicksRow: some View {
        if let onset = night.sleepOnset, let wake = night.finalWake, wake > onset {
            let midpoint = onset.addingTimeInterval(wake.timeIntervalSince(onset) / 2.0)
            HStack {
                Text(SleepAnalyticsFormatter.timeOfDay(onset))
                Spacer()
                Text(SleepAnalyticsFormatter.timeOfDay(midpoint))
                Spacer()
                Text(SleepAnalyticsFormatter.timeOfDay(wake))
            }
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.neutrals.text3)
            .padding(.leading, 44)
        }
    }

    private func stageLabel(for stage: SleepStageKind) -> String {
        switch stage {
        case .awake:
            String(localized: "sleep_stage_awake", defaultValue: "Awake", comment: "Awake sleep stage")
        case .rem:
            String(localized: "sleep_stage_rem", defaultValue: "REM", comment: "REM sleep stage")
        case .core:
            String(localized: "sleep_stage_core", defaultValue: "Core", comment: "Core sleep stage")
        case .deep:
            String(localized: "sleep_stage_deep", defaultValue: "Deep", comment: "Deep sleep stage")
        }
    }

    private func stageColor(for stage: SleepStageKind) -> Color {
        switch stage {
        case .deep: theme.chart(3)
        case .core: theme.chart(0)
        case .rem: theme.chart(2)
        case .awake: theme.secondaryForeground
        }
    }
}

#Preview("SleepHypnogramChart — Populated Light") {
    let state = SleepAnalyticsState.previewPopulated()
    if let night = state.selectedNight {
        Card {
            SleepHypnogramChart(night: night)
        }
        .padding()
        .designThemePreview()
    }
}

#Preview("SleepHypnogramChart — Empty Dark") {
    let emptyNight = SleepNightAnalytics(
        nightDate: Date(),
        bedtimeStart: nil,
        sleepOnset: nil,
        finalWake: nil,
        intervals: [],
        deepDuration: 0,
        coreDuration: 0,
        remDuration: 0,
        awakeDuration: 0,
        totalSleepDuration: 0,
        inBedDuration: 0,
        sleepEfficiency: 0,
        sleepOnsetLatency: nil,
        wakeCount: 0,
        minSleepHeartRate: nil,
        avgSleepHeartRate: nil,
        sleepHRV: nil
    )
    Card {
        SleepHypnogramChart(night: emptyNight)
    }
    .padding()
    .designThemePreview()
    .preferredColorScheme(.dark)
}
