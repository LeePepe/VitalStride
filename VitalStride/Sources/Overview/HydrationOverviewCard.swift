import DesignKit
import HealthKitService
import SwiftUI

struct HydrationOverviewCard: View {
    let state: HydrationAnalyticsState
    let onQuickLog: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        let summary = state.summary
        let isSaving = state.mutationStatus == .saving
        let stepLabel = "+\(HydrationFormatting.millilitersText(state.stepMilliliters))"

        ZStack {
            HydrationVesselBackground(
                fillRatio: summary.todayProgressRatio,
                previewFillRatio: state.canWriteHydration ? state.previewProgressRatio : nil,
                waterColor: theme.accent,
                surfaceColor: theme.surface,
                cornerRadius: Radius.card
            )

            VStack(alignment: .leading, spacing: Space.sm) {
                NavigationLink {
                    HydrationDetailView(state: state)
                } label: {
                    HStack(alignment: .center, spacing: Space.xs) {
                        SectionHeader(
                            String(
                                localized: "hydration_card_title",
                                defaultValue: "Hydration",
                                comment: "Hydration overview card title"
                            ),
                            icon: "drop.fill"
                        )
                        Spacer(minLength: Space.xs)
                        StatusPill(
                            HydrationFormatting.percentText(summary.todayProgressRatio),
                            tone: summary.todayProgressRatio >= 1 ? .success : .primary
                        )
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.tertiaryForeground)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(alignment: .bottom, spacing: Space.sm) {
                    NavigationLink {
                        HydrationDetailView(state: state)
                    } label: {
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(HydrationFormatting.litersText(summary.todayTotalMilliliters))
                                .font(TypeScale.display.monospacedDigit())
                                .foregroundStyle(theme.foreground)
                                .contentTransition(.numericText())
                                .lineLimit(1)

                            Text(
                                String(
                                    localized: "hydration_overview_goal_meta",
                                    defaultValue: "Goal \(HydrationFormatting.litersText(summary.goalMilliliters))",
                                    comment: "Hydration overview card goal subtitle"
                                )
                            )
                            .font(TypeScale.meta.monospacedDigit())
                            .foregroundStyle(theme.secondaryForeground)
                            .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if state.canWriteHydration {
                        Button(action: onQuickLog) {
                            HStack(spacing: Space.hair) {
                                if isSaving {
                                    ProgressView()
                                        .tint(theme.onInteractiveFill)
                                } else {
                                    Image(systemName: "drop.fill")
                                        .font(.caption.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                                Text(stepLabel)
                                    .font(TypeScale.meta.weight(.semibold).monospacedDigit())
                            }
                            .foregroundStyle(theme.onInteractiveFill)
                            .padding(.horizontal, Space.sm)
                            .frame(minHeight: Space.minTapTarget)
                            .background(theme.interactiveFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityLabel(
                            String(
                                localized: "hydration_overview_quick_add_a11y",
                                defaultValue: "Quick add water",
                                comment: "Overview card quick add water accessibility label"
                            )
                        )
                    }
                }
            }
            .padding(Space.md)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }
}

#Preview("HydrationOverviewCard — Light") {
    NavigationStack {
        HydrationOverviewCard(state: HydrationAnalyticsState(), onQuickLog: {})
            .padding()
    }
    .designThemePreview(seed: .ocean, neutral: .slate)
}

#Preview("HydrationOverviewCard — Dark") {
    NavigationStack {
        HydrationOverviewCard(state: HydrationAnalyticsState(), onQuickLog: {})
            .padding()
    }
    .designThemePreview(seed: .ocean, neutral: .slate)
    .preferredColorScheme(.dark)
}
