import DesignKit
import HealthKitService
import SwiftUI

struct SleepOverviewCard: View {
    let state: SleepAnalyticsState
    let onRetry: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        switch state.loadState {
        case .loading:
            loadingPlaceholderCard
        case .empty:
            NavigationLink {
                SleepDetailView()
            } label: {
                emptyCard
            }
            .buttonStyle(.plain)
        case .error:
            errorCard
        case .populated(let analytics):
            NavigationLink {
                SleepDetailView()
            } label: {
                populatedCard(analytics: analytics)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Populated Card (Option B: Full-Width Dual-Metric)

    private func populatedCard(analytics: SleepWindowAnalytics) -> some View {
        let lastNight = analytics.calendarDays.last?.night
        let fallbackNight = analytics.observedNights.last
        let displayNight = lastNight ?? fallbackNight
        let primaryText = displayNight.map { SleepAnalyticsFormatter.duration($0.totalSleepDuration) } ?? "--"
        let badge = lastNight.map {
            SleepAnalyticsFormatter.statusBadge(
                totalSleep: $0.totalSleepDuration,
                target: analytics.debt.targetDuration
            )
        }
        let staleRecordDateLabel: String? = if lastNight == nil, let fallbackNight {
            String(
                localized: "sleep_overview_recent_record_date",
                defaultValue: "Latest · \(fallbackNight.nightDate.formatted(.dateTime.month().day()))",
                comment: "Label indicating displayed sleep duration is from an earlier night because last night was not recorded"
            )
        } else if lastNight == nil, fallbackNight == nil {
            String(
                localized: "sleep_overview_no_last_night",
                defaultValue: "No sleep recorded last night",
                comment: "Subtitle when last night and recent 7D window have no recorded sleep"
            )
        } else {
            nil
        }

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title"),
                    icon: "moon.fill"
                )
                Spacer(minLength: Space.xs)
                if let badge {
                    StatusPill(badge.label, tone: pillTone(badge.tone))
                } else if lastNight == nil {
                    StatusPill(
                        String(
                            localized: "sleep_overview_missing_last_night_badge",
                            defaultValue: "Last night missing",
                            comment: "Badge shown when last night has no recorded sleep"
                        ),
                        tone: .warning
                    )
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .bottom, spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if let staleRecordDateLabel {
                        Text(staleRecordDateLabel)
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.neutrals.text2)
                            .lineLimit(1)
                    }
                    Text(primaryText)
                        .font(TypeScale.display)
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(secondarySummary(for: analytics))
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                sevenDayMiniTrend(for: analytics)
                    .frame(width: 112, height: 40)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Self.populatedAccessibilityLabel(
                analytics: analytics,
                primaryText: primaryText,
                badge: badge,
                staleRecordDateLabel: staleRecordDateLabel
            )
        )
        .accessibilityHint(
            String(
                localized: "sleep_overview_card_a11y_hint",
                defaultValue: "Opens detailed sleep analysis and trends",
                comment: "Accessibility hint for sleep overview card"
            )
        )
    }

    @ViewBuilder
    private func sevenDayMiniTrend(for analytics: SleepWindowAnalytics) -> some View {
        let slots = Array(analytics.calendarDays.suffix(7))
        let values = slots.compactMap { $0.night?.totalSleepDuration }.map { $0 / 3_600.0 }
        if analytics.missingCount == 0, values.count >= 2 {
            Sparkline(data: values, color: theme.accent)
        } else {
            SleepGapPreservingMiniBars(
                slots: slots,
                targetHours: max(1.0, analytics.debt.targetDuration / 3_600.0)
            )
        }
    }

    private func secondarySummary(for analytics: SleepWindowAnalytics) -> String {
        Self.secondarySummaryText(for: analytics)
    }

    static func secondarySummaryText(for analytics: SleepWindowAnalytics) -> String {
        let avgText = analytics.observedCount > 0
            ? SleepAnalyticsFormatter.duration(analytics.averageTotalSleep)
            : "--"
        let debtText = analytics.debt.observedNightCount7d > 0
            ? SleepAnalyticsFormatter.signedDebtHours(analytics.debt.sevenDayDebt)
            : "--"
        let base = String(
            localized: "sleep_overview_meta_avg_debt",
            defaultValue: "7D avg \(avgText) · Debt \(debtText)",
            comment: "7-day sleep average and debt summary"
        )
        if analytics.missingCount > 0 {
            let missingCount = analytics.missingCount
            let missingText = String(
                localized: "sleep_overview_meta_missing",
                defaultValue: "\(missingCount)d missing",
                comment: "Missing nights count in 7-day window"
            )
            return "\(base) · \(missingText)"
        }
        return base
    }

    static func populatedAccessibilityLabel(
        analytics: SleepWindowAnalytics,
        primaryText: String,
        badge: (label: String, tone: SleepPillCategory)?,
        staleRecordDateLabel: String?
    ) -> String {
        let lastNightMissing = analytics.calendarDays.last?.night == nil
        var parts: [String] = [
            String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title")
        ]
        if lastNightMissing {
            parts.append(
                String(
                    localized: "sleep_overview_missing_last_night_badge",
                    defaultValue: "Last night missing",
                    comment: "Badge shown when last night has no recorded sleep"
                )
            )
        }
        if let staleRecordDateLabel {
            parts.append(staleRecordDateLabel)
        }
        parts.append(primaryText)
        if let badge {
            parts.append(badge.label)
        }
        parts.append(secondarySummaryText(for: analytics))
        return parts.joined(separator: ", ")
    }

    // MARK: - Empty / Loading / Error States

    private var emptyCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title"),
                    icon: "moon.fill"
                )
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            HStack(spacing: Space.sm) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(
                        String(
                            localized: "sleep_empty_title",
                            defaultValue: "No sleep data yet",
                            comment: "Empty sleep overview card title"
                        )
                    )
                    .font(TypeScale.title)
                    .foregroundStyle(theme.neutrals.text1)

                    Text(
                        String(
                            localized: "sleep_empty_subtitle",
                            defaultValue: "Wear Apple Watch to bed or allow Sleep access in Health to view stages and trends.",
                            comment: "Empty sleep overview card subtitle"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.neutrals.text2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var loadingPlaceholderCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title"),
                    icon: "moon.fill"
                )
                Spacer(minLength: Space.xs)
            }
            HStack(alignment: .bottom, spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    RoundedRectangle(cornerRadius: Radius.badge)
                        .fill(theme.neutrals.inner)
                        .frame(width: 108, height: 26)
                    RoundedRectangle(cornerRadius: Radius.badge)
                        .fill(theme.neutrals.inner)
                        .frame(width: 170, height: 14)
                }
                Spacer(minLength: Space.xs)
                RoundedRectangle(cornerRadius: Radius.badge)
                    .fill(theme.neutrals.inner)
                    .frame(width: 112, height: 36)
            }
        }
        .accessibilityHidden(true)
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title"),
                    icon: "moon.fill"
                )
                Spacer(minLength: Space.xs)
                StatusPill(
                    String(localized: "sleep_error_badge", defaultValue: "Unavailable", comment: "Sleep error badge"),
                    tone: .warning
                )
            }

            HStack(alignment: .center, spacing: Space.sm) {
                Text(
                    String(
                        localized: "sleep_error_message",
                        defaultValue: "Unable to load sleep data right now.",
                        comment: "Sleep load error message"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: Space.xs)

                Button(action: onRetry) {
                    Text(String(localized: "sleep_retry_action", defaultValue: "Retry", comment: "Retry loading sleep data"))
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.primary.primary)
                        .padding(.horizontal, Space.sm)
                        .frame(minHeight: Space.minTapTarget)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func pillTone(_ category: SleepPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .danger: .danger
        }
    }
}

// MARK: - Gap-Preserving 7-Slot Mini Trend

private struct SleepGapPreservingMiniBars: View {
    let slots: [SleepCalendarDaySlot]
    let targetHours: Double

    @Environment(\.theme) private var theme

    private var maxHours: Double {
        let observedMax = slots.compactMap { $0.night?.totalSleepDuration }.map { $0 / 3_600.0 }.max() ?? 8.0
        return max(observedMax, targetHours, 8.0)
    }

    var body: some View {
        GeometryReader { geometry in
            let barHeight = max(12, geometry.size.height - 6)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(slots) { slot in
                    if let night = slot.night {
                        let hours = night.totalSleepDuration / 3_600.0
                        let ratio = min(1.0, max(0.14, hours / maxHours))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(hours >= targetHours * 0.98 ? theme.accent : theme.primary.primary.opacity(0.65))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(6, barHeight * ratio))
                    } else {
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(
                                theme.neutrals.border,
                                style: StrokeStyle(lineWidth: 1, dash: [2, 2])
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: 5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

#Preview("SleepOverviewCard — Populated Light") {
    NavigationStack {
        VStack(spacing: Space.md) {
            SleepOverviewCard(state: .previewPopulated(includeMissingGap: false), onRetry: {})
            SleepOverviewCard(state: .previewPopulated(includeMissingGap: true), onRetry: {})
        }
        .padding()
    }
    .designThemePreview()
}

#Preview("SleepOverviewCard — Empty & Error Dark") {
    NavigationStack {
        VStack(spacing: Space.md) {
            SleepOverviewCard(state: .previewEmpty(), onRetry: {})
            SleepOverviewCard(state: .previewError(), onRetry: {})
        }
        .padding()
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
