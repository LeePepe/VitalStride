import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HeartOverviewCard: View {
    let state: HeartAnalyticsState
    let onRetry: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        switch state.loadState {
        case .loading:
            loadingPlaceholderCard
        case .empty:
            NavigationLink {
                HeartDetailView()
            } label: {
                emptyCard
            }
            .buttonStyle(.plain)
        case .error:
            errorCard
        case .populated(let analytics):
            NavigationLink {
                HeartDetailView()
            } label: {
                populatedCard(analytics: analytics)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Populated Card (Option A: HRV Primary)

    private func populatedCard(analytics: HeartWindowAnalytics) -> some View {
        let todayHRV = analytics.todaySlot.day?.hrvSDNN
        let latestHRVDay = analytics.latestObservedHRVDay
        let primaryText: String = if let todayHRV {
            HeartAnalyticsFormatter.milliseconds(todayHRV)
        } else if let latest = latestHRVDay, let latestHRV = latest.hrvSDNN {
            HeartAnalyticsFormatter.milliseconds(latestHRV)
        } else {
            "--"
        }

        let todayMissing = todayHRV == nil
        let staleRecordDateLabel = Self.staleDateLabel(for: analytics)
        let badge: (label: String, tone: HeartPillCategory)? = if let todayDay = analytics.todaySlot.day, todayHRV != nil {
            HeartAnalyticsFormatter.corridorBadge(for: todayDay.hrvCorridorStatus)
        } else {
            nil
        }

        return Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(
                        localized: "heart_card_title",
                        defaultValue: "Heart & Recovery",
                        comment: "Heart and recovery overview card title"
                    ),
                    icon: "heart.fill"
                )
                Spacer(minLength: Space.xs)
                if let badge {
                    StatusPill(badge.label, tone: pillTone(badge.tone))
                } else if todayMissing {
                    StatusPill(
                        String(
                            localized: "heart_overview_missing_today_badge",
                            defaultValue: "No record today",
                            comment: "Badge shown when today has no HRV record"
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
                        .font(TypeScale.display.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(Self.secondarySummaryText(for: analytics))
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.neutrals.text2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HeartSevenDayMiniCorridorChart(analytics: analytics)
                    .frame(width: 112, height: 42)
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
                localized: "heart_overview_card_a11y_hint",
                defaultValue: "Opens detailed HRV corridor, resting heart rate, and cardio fitness trends",
                comment: "Accessibility hint for heart and recovery overview card"
            )
        )
    }

    static func staleDateLabel(for analytics: HeartWindowAnalytics) -> String? {
        guard analytics.todaySlot.day?.hrvSDNN == nil else { return nil }
        if let latest = analytics.latestObservedHRVDay {
            let dateText = HeartAnalyticsFormatter.shortDate(latest.dayDate)
            return String(
                localized: "heart_overview_recent_record_date",
                defaultValue: "Latest · \(dateText)",
                comment: "Label showing actual date of latest HRV record when today is missing"
            )
        }
        return String(
            localized: "heart_overview_no_today_record",
            defaultValue: "No HRV recorded today",
            comment: "Subtitle when today and 7-day window have no HRV record"
        )
    }

    static func secondarySummaryText(for analytics: HeartWindowAnalytics) -> String {
        let rhrValue = analytics.todaySlot.day?.restingHeartRate ?? analytics.latestObservedRHRDay?.restingHeartRate
        let rhrText = rhrValue.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let rhrPart = String(
            localized: "heart_overview_meta_rhr",
            defaultValue: "RHR \(rhrText)",
            comment: "Resting heart rate part of overview card metadata"
        )

        if analytics.hrvCorridor.isAvailable,
           let lower = analytics.hrvCorridor.lowerBound,
           let upper = analytics.hrvCorridor.upperBound {
            let lowerInt = Int(lower.rounded())
            let upperInt = Int(upper.rounded())
            let corridorPart = String(
                localized: "heart_overview_meta_corridor",
                defaultValue: "60D \(lowerInt)–\(upperInt) ms",
                comment: "60-day HRV corridor range part of overview metadata"
            )
            return "\(rhrPart) · \(corridorPart)"
        }

        let obs = analytics.hrvCorridor.observedDays
        let req = analytics.hrvCorridor.requiredDays
        let buildingPart = String(
            localized: "heart_overview_meta_building",
            defaultValue: "Baseline \(obs)/\(req)d",
            comment: "60-day HRV baseline building progress in overview metadata"
        )
        return "\(rhrPart) · \(buildingPart)"
    }

    static func populatedAccessibilityLabel(
        analytics: HeartWindowAnalytics,
        primaryText: String,
        badge: (label: String, tone: HeartPillCategory)?,
        staleRecordDateLabel: String?
    ) -> String {
        let todayMissing = analytics.todaySlot.day?.hrvSDNN == nil
        var parts: [String] = [
            String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Heart and recovery overview card title")
        ]
        if todayMissing {
            parts.append(
                String(
                    localized: "heart_overview_missing_today_badge",
                    defaultValue: "No record today",
                    comment: "Badge shown when today has no HRV record"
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
                    String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Heart and recovery overview card title"),
                    icon: "heart.fill"
                )
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            Text(
                String(
                    localized: "heart_overview_empty_message",
                    defaultValue: "No recent HRV or resting heart rate records. Tap to view longer windows.",
                    comment: "Empty heart overview card subtitle"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
    }

    private var loadingPlaceholderCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                SectionHeader(
                    String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Heart and recovery overview card title"),
                    icon: "heart.fill"
                )
                Spacer(minLength: Space.xs)
                ProgressView()
                    .controlSize(.small)
            }
            Text(
                String(
                    localized: "heart_overview_loading_message",
                    defaultValue: "Loading 60-day HRV corridor...",
                    comment: "Loading heart overview card subtitle"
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
                    String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Heart and recovery overview card title"),
                    icon: "heart.fill"
                )
                Spacer(minLength: Space.xs)
                Button {
                    onRetry()
                } label: {
                    Text(String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"))
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.primary.primary)
                        .frame(minHeight: Space.minTapTarget)
                }
                .buttonStyle(.plain)
            }
            Text(
                String(
                    localized: "heart_error_message",
                    defaultValue: "Unable to load heart and recovery metrics right now.",
                    comment: "Heart error state message"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
        }
    }

    private func pillTone(_ category: HeartPillCategory) -> PillTone {
        switch category {
        case .success: .success
        case .primary: .primary
        case .warning: .warning
        case .danger: .danger
        }
    }
}

/// Compact 7-day HRV corridor mini-chart for `HeartOverviewCard`.
/// Plots missing days as genuine gaps (never zero-filled, never bridged across empty slots).
private struct HeartSevenDayMiniCorridorChart: View {
    let analytics: HeartWindowAnalytics
    @Environment(\.theme) private var theme

    private struct MiniPoint: Identifiable {
        let id: String
        let segmentIndex: Int
        let dayIndex: Int
        let value: Double
    }

    private var points: [MiniPoint] {
        let slots = Array(analytics.calendarDays.suffix(7))
        var result: [MiniPoint] = []
        var segmentIndex = 0
        var inSegment = false
        for (index, slot) in slots.enumerated() {
            if let hrv = slot.day?.hrvSDNN {
                result.append(
                    MiniPoint(
                        id: "\(segmentIndex)_\(index)",
                        segmentIndex: segmentIndex,
                        dayIndex: index,
                        value: hrv
                    )
                )
                inSegment = true
            } else if inSegment {
                segmentIndex += 1
                inSegment = false
            }
        }
        return result
    }

    var body: some View {
        Chart {
            if analytics.hrvCorridor.isAvailable,
               let lower = analytics.hrvCorridor.lowerBound,
               let upper = analytics.hrvCorridor.upperBound {
                RectangleMark(
                    xStart: .value("Start", 0),
                    xEnd: .value("End", 6),
                    yStart: .value("Lower", lower),
                    yEnd: .value("Upper", upper)
                )
                .foregroundStyle(theme.accent.opacity(0.18))
            }

            ForEach(points) { point in
                LineMark(
                    x: .value("Day", point.dayIndex),
                    y: .value("HRV", point.value),
                    series: .value("Segment", point.segmentIndex)
                )
                .foregroundStyle(theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                PointMark(
                    x: .value("Day", point.dayIndex),
                    y: .value("HRV", point.value)
                )
                .symbolSize(16)
                .foregroundStyle(theme.accent)
            }
        }
        .chartXScale(domain: 0...6)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
    }
}

#Preview("HeartOverviewCard — Populated Light") {
    NavigationStack {
        HeartOverviewCard(
            state: .previewPopulated(window: .sevenDays, isOverviewMode: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview()
}

#Preview("HeartOverviewCard — Today Missing Dark") {
    NavigationStack {
        HeartOverviewCard(
            state: .previewPopulated(window: .sevenDays, isOverviewMode: true, todayMissing: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
