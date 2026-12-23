import DesignKit
import HealthKitService
import SwiftUI

struct SleepOverviewCard: View {
    let state: SleepAnalyticsState
    let onRetry: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func usesVerticalAccessibilityStack(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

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

    // MARK: - Populated Card (O3-A: Pure Typographic Dual-Metric + 1px Vertical Hairline)

    private func populatedCard(analytics: SleepWindowAnalytics) -> some View {
        let lastNight = analytics.calendarDays.last?.night
        let fallbackNight = analytics.observedNights.last
        let displayNight = lastNight ?? fallbackNight
        let primaryText = displayNight.map { SleepAnalyticsFormatter.duration($0.totalSleepDuration) } ?? "--"
        let efficiencyText = displayNight.map {
            "\(Int(($0.sleepEfficiency * 100.0).rounded()))%"
        } ?? "--"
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
        let windowLabel = displayNight.flatMap { SleepAnalyticsFormatter.sleepWindowText($0, spaced: false) }
        let trendDelta = displayNight.flatMap {
            SleepAnalyticsFormatter.signedTrendDelta(
                current: $0.totalSleepDuration,
                average: analytics.averageTotalSleep,
                observedCount: analytics.observedCount
            )
        }
        let hairlineWidth = 1.0 / max(1.0, displayScale)

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
                Spacer(minLength: Space.xs)
                headerTrailingStatus(badge: badge, lastNightMissing: lastNight == nil)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            if Self.usesVerticalAccessibilityStack(for: dynamicTypeSize) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    primarySleepMetricBlock(
                        primaryText: primaryText,
                        windowLabel: windowLabel,
                        trendDelta: trendDelta,
                        staleRecordDateLabel: staleRecordDateLabel,
                        analytics: analytics
                    )

                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(efficiencyText)
                            .font(.system(.title3, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                        Text(
                            String(
                                localized: "sleep_efficiency_label",
                                defaultValue: "Sleep efficiency",
                                comment: "Sleep efficiency subtitle label"
                            )
                        )
                        .font(.subheadline)
                        .foregroundStyle(theme.neutrals.text2)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Space.md) {
                    primarySleepMetricBlock(
                        primaryText: primaryText,
                        windowLabel: windowLabel,
                        trendDelta: trendDelta,
                        staleRecordDateLabel: staleRecordDateLabel,
                        analytics: analytics
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(theme.border)
                        .frame(width: hairlineWidth, height: 42)
                        .accessibilityHidden(true)

                    VStack(alignment: .trailing, spacing: Space.xxs) {
                        Text(efficiencyText)
                            .font(.system(.title2, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.neutrals.text1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Text(
                            String(
                                localized: "sleep_efficiency_label",
                                defaultValue: "Sleep efficiency",
                                comment: "Sleep efficiency subtitle label"
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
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
                staleRecordDateLabel: staleRecordDateLabel,
                windowLabel: windowLabel,
                trendDelta: trendDelta,
                efficiencyText: efficiencyText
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

    private var overviewTitleHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text(String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sleep overview card title"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
        }
    }

    @ViewBuilder
    private func headerTrailingStatus(
        badge: (label: String, tone: SleepPillCategory)?,
        lastNightMissing: Bool
    ) -> some View {
        if let badge {
            let lastNightPrefix = String(
                localized: "sleep_last_night_label",
                defaultValue: "Last night",
                comment: "Short label for last night"
            )
            HStack(spacing: 4) {
                Text("\(lastNightPrefix) ·")
                    .foregroundStyle(theme.neutrals.text2)
                Text(badge.label)
                    .fontWeight(.medium)
                    .foregroundStyle(statusTextColor(badge.tone))
            }
            .font(.caption)
            .lineLimit(1)
        } else if lastNightMissing {
            Text(
                String(
                    localized: "sleep_overview_missing_last_night_badge",
                    defaultValue: "Last night missing",
                    comment: "Badge shown when last night has no recorded sleep"
                )
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(theme.warning)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func primarySleepMetricBlock(
        primaryText: String,
        windowLabel: String?,
        trendDelta: String?,
        staleRecordDateLabel: String?,
        analytics: SleepWindowAnalytics
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(primaryText)
                .font(.system(.title, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if let staleRecordDateLabel {
                Text(staleRecordDateLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if windowLabel != nil || trendDelta != nil {
                HStack(spacing: 4) {
                    if let windowLabel {
                        Text(windowLabel)
                            .foregroundStyle(theme.neutrals.text2)
                    }
                    if windowLabel != nil && trendDelta != nil {
                        Text("·")
                            .foregroundStyle(theme.neutrals.text3)
                    }
                    if let trendDelta {
                        Text(trendDelta)
                            .fontWeight(.medium)
                            .foregroundStyle(theme.accent)
                    }
                }
                .font(.caption.monospacedDigit())
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            } else {
                Text(secondarySummary(for: analytics))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(2)
            }
        }
    }

    private func statusTextColor(_ tone: SleepPillCategory) -> Color {
        switch tone {
        case .success, .primary: theme.accent
        case .warning: theme.warning
        case .danger: theme.danger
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
        staleRecordDateLabel: String?,
        windowLabel: String? = nil,
        trendDelta: String? = nil,
        efficiencyText: String? = nil,
        calendar: Calendar = .current
    ) -> String {
        let lastNight = analytics.calendarDays.last?.night
        let displayNight = lastNight ?? analytics.observedNights.last
        let lastNightMissing = lastNight == nil
        let resolvedWindowLabel = windowLabel
            ?? displayNight.flatMap { SleepAnalyticsFormatter.sleepWindowText($0, spaced: false, calendar: calendar) }
        let resolvedTrendDelta = trendDelta
            ?? displayNight.flatMap {
                SleepAnalyticsFormatter.signedTrendDelta(
                    current: $0.totalSleepDuration,
                    average: analytics.averageTotalSleep,
                    observedCount: analytics.observedCount
                )
            }
        let resolvedEfficiency = efficiencyText
            ?? displayNight.map { "\(Int(($0.sleepEfficiency * 100.0).rounded()))%" }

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
        } else {
            parts.append(
                String(
                    localized: "sleep_last_night_label",
                    defaultValue: "Last night",
                    comment: "Short label for last night"
                )
            )
        }
        if let staleRecordDateLabel {
            parts.append(staleRecordDateLabel)
        }
        if let badge {
            parts.append(badge.label)
        }
        parts.append(primaryText)
        if let resolvedWindowLabel, !resolvedWindowLabel.isEmpty {
            parts.append(resolvedWindowLabel)
        }
        if let resolvedTrendDelta, !resolvedTrendDelta.isEmpty {
            parts.append(resolvedTrendDelta)
        }
        if let resolvedEfficiency, resolvedEfficiency != "--" {
            let efficiencyLabel = String(
                localized: "sleep_efficiency_label",
                defaultValue: "Sleep efficiency",
                comment: "Sleep efficiency subtitle label"
            )
            parts.append("\(efficiencyLabel) \(resolvedEfficiency)")
        }
        parts.append(secondarySummaryText(for: analytics))
        return parts.joined(separator: ", ")
    }

    // MARK: - Empty / Loading / Error States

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
                overviewTitleHeader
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
                    .frame(width: 64, height: 32)
            }
        }
        .accessibilityHidden(true)
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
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
                        .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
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
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("SleepOverviewCard — Empty & Error Dark") {
    NavigationStack {
        VStack(spacing: Space.md) {
            SleepOverviewCard(state: .previewEmpty(), onRetry: {})
            SleepOverviewCard(state: .previewError(), onRetry: {})
        }
        .padding()
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
