import DesignKit
import HealthKitService
import SwiftUI

struct TrainingOverviewCard: View {
    let state: TrainingAnalyticsState
    let onRetry: () -> Void

    @State private var retryTrigger: UInt64 = 0
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.calendar) private var calendar

    static func usesVerticalAccessibilityStack(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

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

    // MARK: - Populated Card (v01: 7-Day Cadence Capsule Rhythm + 3-Column KPI Footer)

    private func populatedCard(snapshot: TrainingPerformanceAnalyticsSnapshot) -> some View {
        let currentWeek = snapshot.weeklyBuckets.last
        let primaryText = TrainingAnalyticsFormatter.volume(snapshot.currentWeekVolumeKg)
        let secondaryText = Self.secondarySummaryText(for: snapshot, currentWeek: currentWeek)
        let badge = TrainingAnalyticsFormatter.acwrBadge(for: snapshot.loadSummary.acwrStatus)
        let hairline = 1.0 / max(1.0, displayScale)
        let hasPreviousWeek = snapshot.weeklyBuckets.count >= 2
        let wowDelta: Double? = hasPreviousWeek
            ? snapshot.currentWeekVolumeKg - snapshot.previousWeekVolumeKg
            : nil

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
                Spacer(minLength: Space.xs)
                Text(badge.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusTextColor(badge.tone))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            if Self.usesVerticalAccessibilityStack(for: dynamicTypeSize) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    primaryVolumeBlock(
                        primaryText: primaryText,
                        wowDelta: wowDelta
                    )
                    TrainingSevenDayCadenceDots(
                        slots: snapshot.lastSevenDaysVolume,
                        asOf: snapshot.asOf,
                        calendar: calendar
                    )
                    .accessibilityHidden(true)
                }
            } else {
                HStack(alignment: .center, spacing: Space.sm) {
                    primaryVolumeBlock(
                        primaryText: primaryText,
                        wowDelta: wowDelta
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    TrainingSevenDayCadenceDots(
                        slots: snapshot.lastSevenDaysVolume,
                        asOf: snapshot.asOf,
                        calendar: calendar
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
                }
            }

            Rectangle()
                .fill(theme.border)
                .frame(height: hairline)
                .accessibilityHidden(true)

            footerKPIStrip(snapshot: snapshot, currentWeek: currentWeek, hairline: hairline)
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

    private var overviewTitleHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "dumbbell.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text(
                String(
                    localized: "training_card_title",
                    defaultValue: "Strength & Performance",
                    comment: "Strength and training performance overview card title"
                )
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.neutrals.text1)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func primaryVolumeBlock(primaryText: String, wowDelta: Double?) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(primaryText)
                .font(.system(.title, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if let wowDelta {
                let arrow = wowDelta >= 0 ? "↗" : "↘"
                let deltaText = TrainingAnalyticsFormatter.signedVolumeDelta(wowDelta)
                HStack(spacing: 4) {
                    Text("\(arrow) \(deltaText)")
                        .fontWeight(.medium)
                        .foregroundStyle(wowDelta >= 0 ? theme.accent : theme.neutrals.text2)
                    Text(
                        String(
                            localized: "training_overview_vs_last_week",
                            defaultValue: "vs last week",
                            comment: "Comparison suffix for weekly volume delta against previous week"
                        )
                    )
                    .foregroundStyle(theme.neutrals.text2)
                }
                .font(.caption.monospacedDigit())
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            } else {
                Text(
                    String(
                        localized: "training_overview_this_week_volume",
                        defaultValue: "This week's volume",
                        comment: "Subtitle below weekly volume when prior week had no volume"
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
                .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func footerKPIStrip(
        snapshot: TrainingPerformanceAnalyticsSnapshot,
        currentWeek: TrainingWeekBucket?,
        hairline: CGFloat
    ) -> some View {
        let workoutsCount = currentWeek?.workoutCount ?? 0
        let setsCount = currentWeek?.workingSetCount ?? 0
        let acwrValue = TrainingAnalyticsFormatter.acwrText(snapshot.loadSummary.acuteChronicWorkloadRatio)

        let items: [(value: String, label: String)] = [
            (
                String(
                    localized: "training_kpi_sessions_value",
                    defaultValue: "\(workoutsCount)",
                    comment: "Numeric weekly workout count in overview footer KPI"
                ),
                String(
                    localized: "training_kpi_sessions_label",
                    defaultValue: "Workouts",
                    comment: "Label for weekly workouts KPI in overview footer"
                )
            ),
            (
                String(
                    localized: "training_kpi_sets_value",
                    defaultValue: "\(setsCount)",
                    comment: "Numeric working sets count in overview footer KPI"
                ),
                String(
                    localized: "training_kpi_sets_label",
                    defaultValue: "Working Sets",
                    comment: "Label for working sets KPI in overview footer"
                )
            ),
            (
                acwrValue,
                String(
                    localized: "training_kpi_acwr_label",
                    defaultValue: "ACWR",
                    comment: "Label for ACWR workload ratio KPI in overview footer"
                )
            )
        ]

        if Self.usesVerticalAccessibilityStack(for: dynamicTypeSize) {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(item.value)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                        Text(item.label)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text3)
                    }
                }
            }
        } else {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.value)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                            .lineLimit(1)
                        Text(item.label)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(theme.neutrals.text3)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if index < items.count - 1 {
                        Rectangle()
                            .fill(theme.border)
                            .frame(width: hairline, height: 24)
                            .padding(.trailing, Space.sm)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private func statusTextColor(_ category: TrainingPillCategory) -> Color {
        switch category {
        case .success, .primary: theme.accent
        case .warning: theme.warning
        case .neutral: theme.neutrals.text2
        }
    }

    // MARK: - Deterministic Helpers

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
                overviewTitleHeader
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
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
    }

    private var loadingCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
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
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
        }
        .accessibilityHidden(true)
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
                Spacer(minLength: Space.xs)
                StatusPill(
                    String(
                        localized: "training_error_badge",
                        defaultValue: "Unavailable",
                        comment: "Unavailable badge on training error card"
                    ),
                    tone: .warning
                )
            }
            HStack(alignment: .center, spacing: Space.sm) {
                Text(
                    String(
                        localized: "training_detail_error_message",
                        defaultValue: "Could not read local workout records right now.",
                        comment: "Error state message for training performance detail"
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: Space.xs)

                TrainingRetryControl(
                    title: String(
                        localized: "training_retry_action",
                        defaultValue: "Retry",
                        comment: "Retry loading training analytics"
                    ),
                    accessibilityIdentifier: "training_overview_retry_button",
                    style: .plainAccent,
                    retryTrigger: $retryTrigger
                )
            }
        }
        .onChange(of: retryTrigger) { _, _ in
            onRetry()
        }
    }
}

/// 7-day training cadence capsule dots: trained days fill with `theme.accent`
/// (today gets a subtle outer halo), rest days stay on `theme.inner` + `1px` `theme.border`.
private struct TrainingSevenDayCadenceDots: View {
    let slots: [DailyVolumeSlot]
    let asOf: Date
    let calendar: Calendar
    @Environment(\.theme) private var theme
    @ScaledMetric(relativeTo: .caption2) private var capsuleWidth: CGFloat = 14
    @ScaledMetric(relativeTo: .caption2) private var capsuleHeight: CGFloat = 22

    var body: some View {
        let resolvedWidth = min(max(capsuleWidth, 12), 18)
        let resolvedHeight = min(max(capsuleHeight, 18), 28)
        let haloWidth = resolvedWidth + 6
        let haloHeight = resolvedHeight + 6

        HStack(spacing: 5) {
            ForEach(slots) { slot in
                let trained = slot.workoutCount > 0 || slot.volumeKg > 0
                let isToday = calendar.isDate(slot.dayDate, inSameDayAs: asOf)
                let dayLabel = TrainingAnalyticsFormatter.cadenceDayLabel(
                    for: slot.dayDate,
                    asOf: asOf,
                    calendar: calendar
                )
                VStack(spacing: 5) {
                    ZStack {
                        if trained && isToday {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(theme.accent.opacity(theme.isDark ? 0.28 : 0.20))
                                .frame(width: haloWidth, height: haloHeight)
                        }

                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(trained ? theme.accent : theme.inner)
                            .frame(width: resolvedWidth, height: resolvedHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(trained ? Color.clear : theme.border, lineWidth: 1)
                            )
                    }
                    .frame(width: haloWidth, height: haloHeight)

                    Text(dayLabel)
                        .font(.caption2.weight(isToday ? .semibold : .regular))
                        .foregroundStyle(isToday ? theme.accent : theme.neutrals.text3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: haloWidth)
            }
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
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("TrainingOverviewCard — Empty & Error Dark") {
    NavigationStack {
        VStack(spacing: Space.md) {
            TrainingOverviewCard(
                state: .previewEmpty(window: .fourWeeks, isOverviewMode: true),
                onRetry: {}
            )
            TrainingOverviewCard(
                state: .previewError(window: .fourWeeks, isOverviewMode: true),
                onRetry: {}
            )
        }
        .padding()
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
