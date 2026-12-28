import Charts
import DesignKit
import HealthKitService
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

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
                            TrainingOneRMChipControl(
                                title: progression.displayName,
                                isSelected: isSelected,
                                accessibilityIdentifier: "training_onerm_chip_\(progression.exerciseID)"
                            ) {
                                onSelectExercise(progression.exerciseID)
                            }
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

// MARK: - Accessible Rectangular >= 44x44pt Exercise Selector Chip

#if os(iOS)
private struct TrainingOneRMChipControl: View {
    let title: String
    let isSelected: Bool
    let accessibilityIdentifier: String
    let onSelect: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        TrainingOneRMChipUIButton(
            title: title,
            isSelected: isSelected,
            accessibilityIdentifier: accessibilityIdentifier,
            theme: theme,
            onSelect: onSelect
        )
        .fixedSize()
    }
}

private struct TrainingOneRMChipUIButton: UIViewRepresentable {
    let title: String
    let isSelected: Bool
    let accessibilityIdentifier: String
    let theme: Theme
    let onSelect: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.isAccessibilityElement = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.configurationUpdateHandler = { control in
            control.alpha = control.isHighlighted ? 0.72 : 1.0
        }
        let coordinator = context.coordinator
        button.addAction(UIAction { _ in
            coordinator.onSelect()
        }, for: .touchUpInside)
        applyConfiguration(to: button)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.onSelect = onSelect
        applyConfiguration(to: uiView)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIButton,
        context: Context
    ) -> CGSize? {
        let intrinsic = uiView.sizeThatFits(
            CGSize(
                width: proposal.width ?? UIView.layoutFittingCompressedSize.width,
                height: proposal.height ?? UIView.layoutFittingCompressedSize.height
            )
        )
        return CGSize(
            width: max(Space.minTapTarget, ceil(intrinsic.width)),
            height: max(Space.minTapTarget, ceil(intrinsic.height))
        )
    }

    private func applyConfiguration(to button: UIButton) {
        var config = UIButton.Configuration.plain()
        var attributedTitle = AttributedString(title)
        let baseFont = UIFont.preferredFont(forTextStyle: .subheadline)
        let descriptor = baseFont.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: isSelected ? UIFont.Weight.semibold : UIFont.Weight.medium]
        ])
        attributedTitle.font = UIFont(descriptor: descriptor, size: baseFont.pointSize)
        config.attributedTitle = attributedTitle
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        config.baseForegroundColor = UIColor(isSelected ? theme.onInteractiveFill : theme.neutrals.text2)
        var bg = UIBackgroundConfiguration.clear()
        bg.backgroundColor = UIColor(isSelected ? theme.interactiveFill : theme.surface)
        bg.strokeColor = isSelected ? .clear : UIColor(theme.border)
        bg.strokeWidth = isSelected ? 0 : 1
        bg.cornerRadius = Space.minTapTarget / 2
        config.background = bg
        button.configuration = config
        button.accessibilityLabel = title
        button.accessibilityIdentifier = accessibilityIdentifier
        button.accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    final class Coordinator {
        var onSelect: () -> Void
        init(onSelect: @escaping () -> Void) {
            self.onSelect = onSelect
        }
    }
}
#else
private struct TrainingOneRMChipControl: View {
    let title: String
    let isSelected: Bool
    let accessibilityIdentifier: String
    let onSelect: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: onSelect) {
            Text(title)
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
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
