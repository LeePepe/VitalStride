import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct TrainingOverviewCard: View {
    let state: TrainingAnalyticsState
    let onRetry: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        switch state.loadState {
        case .loading:
            loadingCard
        case .empty:
            NavigationLink {
                TrainingPerformanceDetailView()
            } label: {
                emptyCard
            }
            .buttonStyle(.plain)
        case .error:
            errorCard
        case .populated(let snapshot):
            NavigationLink {
                TrainingPerformanceDetailView()
            } label: {
                populatedCard(snapshot: snapshot)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Populated Card (Option A: Weekly Volume Primary)

    private func populatedCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let currentWeek = snapshot.weeklyBuckets.last
        let primaryText = TrainingAnalyticsFormatter.volume(snapshot.currentWeekVolumeKg)
        let secondaryText = Self.secondarySummaryText(for: snapshot, currentWeek: currentWeek)
        let badge = TrainingAnalyticsFormatter.acwrBadge(for: snapshot.loadSummary.acwrStatus)

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_card_title",
                        defaultValue: "Strength & Performance",
                        comment: "Strength and training performance overview card title"
                    ),
                    icon: "dumbbell.fill"
                )
                Spacer(minLength: Space.xs)
                StatusPill(badge.label, tone: pillTone(badge.tone))
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .bottom, spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(primaryText)
                        .font(TypeScale.display.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(secondaryText)
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TrainingSevenDayMiniBars(slots: snapshot.lastSevenDaysVolume)
                    .frame(width: 112, height: 42)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Self.populatedAccessibilityLabel(
                primaryText: primaryText,
                secondaryText: secondaryText,
                badgeLabel: badge.label
            )
        )
        .accessibilityHint(
            String(
                localized: "training_overview_card_a11y_hint",
                defaultValue: "Opens detailed weekly volume, muscle balance, ATL/CTL/TSB, and estimated 1RM trends",
                comment: "Accessibility hint for training performance overview card"
            )
        )
    }

    static func secondarySummaryText(
        for snapshot: TrainingPerformanceAnalyticsSnapshot,
        currentWeek: TrainingWeekBucket?
    ) -> String {
        let workouts = currentWeek?.workoutCount ?? 0
        let sets = currentWeek?.workingSetCount ?? 0
        let baseSummary = String(
            localized: "training_overview_meta_sessions_sets",
            defaultValue: "\(workouts) workouts · \(sets) sets",
            comment: "Weekly workout count and completed working sets in training overview card"
        )
        if let acwr = snapshot.loadSummary.acuteChronicWorkloadRatio {
            let acwrValue = TrainingAnalyticsFormatter.acwrText(acwr)
            return "\(baseSummary) · ACWR \(acwrValue)"
        }
        return baseSummary
    }

    static func populatedAccessibilityLabel(
        primaryText: String,
        secondaryText: String,
        badgeLabel: String
    ) -> String {
        let title = String(
            localized: "training_card_title",
            defaultValue: "Strength & Performance",
            comment: "Strength and training performance overview card title"
        )
        return [title, primaryText, badgeLabel, secondaryText].joined(separator: ", ")
    }

    // MARK: - Loading / Empty / Error

    private var emptyCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_card_title",
                        defaultValue: "Strength & Performance",
                        comment: "Strength and training performance overview card title"
                    ),
                    icon: "dumbbell.fill"
                )
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            Text(
                String(
                    localized: "training_overview_empty_message",
                    defaultValue: "No strength workouts logged yet. Tap to inspect multi-week training analytics.",
                    comment: "Empty state subtitle for training overview card"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
    }

    private var loadingCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_card_title",
                        defaultValue: "Strength & Performance",
                        comment: "Strength and training performance overview card title"
                    ),
                    icon: "dumbbell.fill"
                )
                Spacer(minLength: Space.xs)
                ProgressView()
                    .controlSize(.small)
            }
            Text(
                String(
                    localized: "training_overview_loading_message",
                    defaultValue: "Loading weekly volume and training load...",
                    comment: "Loading subtitle for training overview card"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "training_card_title",
                        defaultValue: "Strength & Performance",
                        comment: "Strength and training performance overview card title"
                    ),
                    icon: "dumbbell.fill"
                )
                Spacer(minLength: Space.xs)
                Button {
                    onRetry()
                } label: {
                    Text(
                        String(
                            localized: "training_retry_action",
                            defaultValue: "Retry",
                            comment: "Retry loading training analytics"
                        )
                    )
                    .font(TypeScale.meta.weight(.semibold))
                    .foregroundStyle(theme.primary.primary)
                    .frame(minHeight: Space.minTapTarget)
                }
                .buttonStyle(.plain)
            }
            Text(
                String(
                    localized: "training_detail_error_message",
                    defaultValue: "Could not read local workout records right now.",
                    comment: "Error state message for training performance detail"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
    }

    private func pillTone(_ category: TrainingPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .neutral: .neutral
        }
    }
}

/// Compact 7-day daily strength volume mini-bars. Rest days display a faint 2pt baseline
/// without fabricating non-zero volume values.
private struct TrainingSevenDayMiniBars: View {
    let slots: [DailyVolumeSlot]
    @Environment(\.theme) private var theme

    private var maxVolume: Double {
        max(slots.map(\.volumeKg).max() ?? 0, 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let totalHeight = max(proxy.size.height, 8)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(slots) { slot in
                    let barHeight: CGFloat = if slot.volumeKg > 0 {
                        max(6, totalHeight * CGFloat(slot.volumeKg / maxVolume))
                    } else {
                        2
                    }
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(slot.volumeKg > 0 ? theme.primary.primary : theme.neutrals.text3.opacity(0.25))
                        .frame(maxWidth: .infinity)
                        .frame(height: barHeight)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

#Preview("TrainingOverviewCard — Populated Light") {
    NavigationStack {
        TrainingOverviewCard(
            state: .previewPopulated(window: .fourWeeks, isOverviewMode: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview()
}

#Preview("TrainingOverviewCard — Empty Dark") {
    NavigationStack {
        TrainingOverviewCard(
            state: .previewEmpty(window: .fourWeeks, isOverviewMode: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
