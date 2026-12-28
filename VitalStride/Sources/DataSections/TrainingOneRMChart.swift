import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct TrainingOneRMChart: View {
    let progressions: [ExerciseOneRMProgression]
    let selectedExerciseID: String?
    let weightUnit: WeightUnit
    let onSelectExercise: (String) -> Void

    @Environment(\.theme) private var theme

    private var activeProgression: ExerciseOneRMProgression? {
        if let selectedExerciseID,
           let matched = progressions.first(where: { $0.exerciseID == selectedExerciseID }) {
            return matched
        }
        return progressions.first
    }

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                Text(
                    String(
                        localized: "training_one_rm_title",
                        defaultValue: "Estimated 1RM Progression",
                        comment: "Title for Epley estimated 1RM progression card"
                    )
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
                Spacer(minLength: Space.xs)
                if let active = activeProgression {
                    Text(TrainingAnalyticsFormatter.oneRepMax(active.latestEstimatedOneRMKg, unit: weightUnit))
                        .font(.headline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                }
            }

            if progressions.isEmpty {
                Text(
                    String(
                        localized: "training_one_rm_empty",
                        defaultValue: "Complete non-warmup, non-assisted working sets in the 1–12 rep range to track estimated 1RM.",
                        comment: "Empty state text when no qualified 1RM observations exist"
                    )
                )
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.xs) {
                        ForEach(progressions) { progression in
                            let isSelected = progression.exerciseID == activeProgression?.exerciseID
                            Button {
                                onSelectExercise(progression.exerciseID)
                            } label: {
                                Text(progression.displayName)
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? theme.onInteractiveFill : theme.neutrals.text2)
                                    .padding(.horizontal, 14)
                                    .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? theme.interactiveFill : theme.surface)
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(isSelected ? Color.clear : theme.border, lineWidth: 1)
                                    )
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("training_onerm_chip_\(progression.exerciseID)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                if let active = activeProgression {
                    let values = active.points.map {
                        TrainingAnalyticsFormatter.oneRepMaxValue($0.estimatedOneRMKg, unit: weightUnit)
                    }
                    let minVal = (values.min() ?? 0) * 0.92
                    let maxVal = max((values.max() ?? 10) * 1.08, minVal + 5)

                    Chart(active.points) { point in
                        let displayValue = TrainingAnalyticsFormatter.oneRepMaxValue(
                            point.estimatedOneRMKg,
                            unit: weightUnit
                        )
                        LineMark(
                            x: .value("Date", point.dayDate),
                            y: .value("1RM", displayValue)
                        )
                        .foregroundStyle(theme.primary.primary)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                        PointMark(
                            x: .value("Date", point.dayDate),
                            y: .value("1RM", displayValue)
                        )
                        .symbolSize(36)
                        .foregroundStyle(theme.primary.primary)
                    }
                    .chartYScale(domain: minVal...maxVal)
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
                                if let num = value.as(Double.self) {
                                    Text("\(Int(num.rounded())) \(weightUnit.rawValue)")
                                        .font(.caption2.monospacedDigit())
                                }
                            }
                        }
                    }
                    .frame(height: 170)

                    HStack(spacing: Space.md) {
                        Text(
                            String(
                                localized: "training_one_rm_peak",
                                defaultValue: "Peak \(TrainingAnalyticsFormatter.oneRepMax(active.peakEstimatedOneRMKg, unit: weightUnit))",
                                comment: "Peak estimated 1RM label"
                            )
                        )
                        if abs(active.deltaFromFirstKg) >= 0.05 {
                            Text(TrainingAnalyticsFormatter.signedOneRepMaxDelta(active.deltaFromFirstKg, unit: weightUnit))
                                .fontWeight(.semibold)
                                .foregroundStyle(active.deltaFromFirstKg >= 0 ? theme.accent : theme.neutrals.text2)
                        }
                        Spacer()
                        Text(
                            String(
                                localized: "training_one_rm_formula_note",
                                defaultValue: "Epley estimate (1–12 reps)",
                                comment: "Footnote clarifying Epley 1RM estimation range"
                            )
                        )
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text3)
                }
            }
        }
    }
}

#Preview("TrainingOneRMChart — Populated Light") {
    let state = TrainingAnalyticsState.previewPopulated(window: .twelveWeeks)
    TrainingOneRMChart(
        progressions: state.snapshot?.exerciseOneRMProgressions ?? [],
        selectedExerciseID: state.selectedExerciseID,
        weightUnit: .kg,
        onSelectExercise: { _ in }
    )
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("TrainingOneRMChart — Empty Dark") {
    TrainingOneRMChart(
        progressions: [],
        selectedExerciseID: nil,
        weightUnit: .lb,
        onSelectExercise: { _ in }
    )
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
