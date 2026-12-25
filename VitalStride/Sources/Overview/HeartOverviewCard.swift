import DesignKit
import HealthKitService
import SwiftUI

struct HeartOverviewCard: View {
    let state: HeartAnalyticsState
    let onRetry: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    struct HRVCorridorRulerMetrics: Equatable, Sendable {
        let bandStartRatio: Double
        let bandEndRatio: Double
        let markerRatio: Double?
        let lowerBoundInt: Int
        let upperBoundInt: Int
    }

    static func usesVerticalAccessibilityStack(for dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    /// Computes normalized 0...1 geometry ratios for the Option-2 vertical-tick HRV corridor ruler.
    /// Returns `nil` when the 60-day personal corridor is not yet established (honest degradation).
    static func hrvCorridorRulerMetrics(
        hrv: Double?,
        corridor: HeartBaselineCorridor
    ) -> HRVCorridorRulerMetrics? {
        guard corridor.isAvailable,
              let lower = corridor.lowerBound,
              let upper = corridor.upperBound,
              upper >= lower
        else {
            return nil
        }
        let span = max(8.0, upper - lower)
        let padding = max(6.0, span * 0.65)
        let domainMin = max(0.0, lower - padding)
        let domainMax = upper + padding
        let domainSpan = max(1.0, domainMax - domainMin)
        let bandStart = min(1.0, max(0.0, (lower - domainMin) / domainSpan))
        let bandEnd = min(1.0, max(bandStart, (upper - domainMin) / domainSpan))
        let marker: Double? = hrv.map { value in
            min(0.96, max(0.04, (value - domainMin) / domainSpan))
        }
        return HRVCorridorRulerMetrics(
            bandStartRatio: bandStart,
            bandEndRatio: bandEnd,
            markerRatio: marker,
            lowerBoundInt: Int(lower.rounded()),
            upperBoundInt: Int(upper.rounded())
        )
    }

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
            populatedSplitBento(analytics: analytics)
        }
    }

    // MARK: - Populated Card (H1 Split Bento: 1:1 Sleep Typography + Option-2 HRV Vertical Tick Ruler)

    @ViewBuilder
    private func populatedSplitBento(analytics: HeartWindowAnalytics) -> some View {
        if Self.usesVerticalAccessibilityStack(for: dynamicTypeSize) {
            VStack(spacing: Space.sm) {
                NavigationLink {
                    HeartDetailView()
                } label: {
                    hrvTileCard(analytics: analytics)
                }
                .buttonStyle(.plain)

                NavigationLink {
                    HeartDetailView()
                } label: {
                    rhrTileCard(analytics: analytics)
                }
                .buttonStyle(.plain)
            }
        } else {
            HStack(alignment: .top, spacing: Space.sm) {
                NavigationLink {
                    HeartDetailView()
                } label: {
                    hrvTileCard(analytics: analytics)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)

                NavigationLink {
                    HeartDetailView()
                } label: {
                    rhrTileCard(analytics: analytics)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func hrvTileCard(analytics: HeartWindowAnalytics) -> some View {
        let todayHRV = analytics.todaySlot.day?.hrvSDNN
        let displayDay = todayHRV != nil ? analytics.todaySlot.day : analytics.latestObservedHRVDay
        let displayHRV = displayDay?.hrvSDNN
        let primaryText = displayHRV.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        let rulerMetrics = Self.hrvCorridorRulerMetrics(hrv: displayHRV, corridor: analytics.hrvCorridor)
        let badge = displayDay.map { HeartAnalyticsFormatter.corridorBadge(for: $0.hrvCorridorStatus) }
        let deltaText: String? = if let hrv = displayHRV,
                                    let mean = analytics.hrvCorridor.mean,
                                    analytics.hrvCorridor.isAvailable {
            HeartAnalyticsFormatter.compactSignedDelta(hrv - mean)
        } else {
            nil
        }

        return Card {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text(String(localized: "heart_h1_hrv_title", defaultValue: "HRV", comment: "H1 split card left title: HRV"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                Text(primaryText)
                    .font(.system(.title, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                if let rulerMetrics {
                    hrvOption2VerticalRuler(metrics: rulerMetrics)
                } else {
                    hrvBaselineBuildingProgress(corridor: analytics.hrvCorridor)
                }

                hrvSubtitleRow(
                    analytics: analytics,
                    todayMissing: todayHRV == nil,
                    badge: badge,
                    deltaText: deltaText
                )
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.hrvTileAccessibilityLabel(for: analytics))
        .accessibilityHint(
            String(
                localized: "heart_overview_card_a11y_hint",
                defaultValue: "Opens detailed HRV corridor, resting heart rate, and cardio fitness trends",
                comment: "Accessibility hint for heart and recovery overview card"
            )
        )
    }

    private func hrvOption2VerticalRuler(metrics: HRVCorridorRulerMetrics) -> some View {
        let rangeLabel = String(
            localized: "heart_h1_ruler_normal_range",
            defaultValue: "Normal \(metrics.lowerBoundInt)–\(metrics.upperBoundInt)",
            comment: "Center numeric normal corridor label below HRV vertical tick ruler"
        )
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let centerY = geometry.size.height * 0.5
                let bandStartX = width * metrics.bandStartRatio
                let bandWidth = max(10, width * (metrics.bandEndRatio - metrics.bandStartRatio))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.inner)
                        .frame(width: width, height: 7)
                        .position(x: width * 0.5, y: centerY)

                    RoundedRectangle(cornerRadius: 3.5)
                        .fill(theme.accent.opacity(theme.isDark ? 0.30 : 0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5)
                                .stroke(theme.accent.opacity(0.45), lineWidth: 1)
                        )
                        .frame(width: bandWidth, height: 7)
                        .position(x: bandStartX + bandWidth * 0.5, y: centerY)

                    if let markerRatio = metrics.markerRatio {
                        let tickX = min(width - 2.5, max(2.5, width * markerRatio))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(theme.accent)
                            .frame(width: 3, height: 13)
                            .overlay(
                                RoundedRectangle(cornerRadius: 1.5)
                                    .stroke(theme.surface, lineWidth: 0.75)
                            )
                            .position(x: tickX, y: centerY)
                    }
                }
            }
            .frame(height: 14)

            HStack(spacing: 2) {
                Text(String(localized: "heart_h1_ruler_low", defaultValue: "Low", comment: "Left low boundary label under HRV ruler"))
                    .foregroundStyle(theme.neutrals.text3)
                Spacer(minLength: 2)
                Text(rangeLabel)
                    .foregroundStyle(theme.neutrals.text2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Text(String(localized: "heart_h1_ruler_high", defaultValue: "High", comment: "Right high boundary label under HRV ruler"))
                    .foregroundStyle(theme.neutrals.text3)
            }
            .font(.caption2.monospacedDigit())
        }
        .accessibilityHidden(true)
    }

    private func hrvBaselineBuildingProgress(corridor: HeartBaselineCorridor) -> some View {
        let progress = min(1.0, Double(corridor.observedDays) / Double(max(1, corridor.requiredDays)))
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.inner)
                        .frame(height: 7)
                    Capsule()
                        .fill(theme.accent.opacity(0.65))
                        .frame(width: max(8, geometry.size.width * progress), height: 7)
                }
            }
            .frame(height: 14)

            Text(
                String(
                    localized: "heart_overview_meta_building",
                    defaultValue: "Baseline \(corridor.observedDays)/\(corridor.requiredDays)d",
                    comment: "60-day HRV baseline building progress in overview metadata"
                )
            )
            .font(.caption2.monospacedDigit())
            .foregroundStyle(theme.neutrals.text3)
            .lineLimit(1)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func hrvSubtitleRow(
        analytics: HeartWindowAnalytics,
        todayMissing: Bool,
        badge: (label: String, tone: HeartPillCategory)?,
        deltaText: String?
    ) -> some View {
        if todayMissing, let staleLabel = Self.staleDateLabel(for: analytics) {
            Text(staleLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.neutrals.text2)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } else if let badge {
            HStack(spacing: 4) {
                Text(badge.label)
                    .foregroundStyle(theme.neutrals.text2)
                if let deltaText {
                    Text("·")
                        .foregroundStyle(theme.neutrals.text3)
                    Text(deltaText)
                        .fontWeight(.medium)
                        .foregroundStyle(statusTextColor(badge.tone))
                }
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        } else {
            Text(
                String(
                    localized: "heart_overview_no_today_record",
                    defaultValue: "No HRV recorded today",
                    comment: "Subtitle when today and 7-day window have no HRV record"
                )
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
            .lineLimit(1)
        }
    }

    private func rhrTileCard(analytics: HeartWindowAnalytics) -> some View {
        let todayRHR = analytics.todaySlot.day?.restingHeartRate
        let displayDay = todayRHR != nil ? analytics.todaySlot.day : analytics.latestObservedRHRDay
        let displayRHR = displayDay?.restingHeartRate
        let primaryText = displayRHR.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        let recentRHRValues = Array(analytics.calendarDays.suffix(7)).compactMap { $0.day?.restingHeartRate }
        let deltaVsBaseline: Double? = if let rhr = displayRHR,
                                          let mean = analytics.rhrCorridor.mean,
                                          analytics.rhrCorridor.isAvailable {
            rhr - mean
        } else {
            nil
        }

        return Card {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "heart.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.heartIcon)
                    .accessibilityHidden(true)
                Text(String(localized: "heart_h1_rhr_title", defaultValue: "Resting HR", comment: "H1 split card right title: Resting HR"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                Text(primaryText)
                    .font(.system(.title, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                HeartRHRMiniSparkline(values: recentRHRValues, heartColor: theme.heartIcon)
                    .frame(height: 28)
                    .accessibilityHidden(true)

                rhrSubtitleRow(
                    analytics: analytics,
                    todayMissing: todayRHR == nil,
                    deltaVsBaseline: deltaVsBaseline
                )
            }
        }
        .frame(minHeight: Space.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.rhrTileAccessibilityLabel(for: analytics))
        .accessibilityHint(
            String(
                localized: "heart_overview_card_a11y_hint",
                defaultValue: "Opens detailed HRV corridor, resting heart rate, and cardio fitness trends",
                comment: "Accessibility hint for heart and recovery overview card"
            )
        )
    }

    @ViewBuilder
    private func rhrSubtitleRow(
        analytics: HeartWindowAnalytics,
        todayMissing: Bool,
        deltaVsBaseline: Double?
    ) -> some View {
        if let deltaVsBaseline {
            HStack(spacing: 4) {
                Text(String(localized: "heart_h1_vs_baseline", defaultValue: "vs baseline", comment: "Short label for comparison against 60-day baseline"))
                    .foregroundStyle(theme.neutrals.text2)
                Text(HeartAnalyticsFormatter.compactSignedDelta(deltaVsBaseline))
                    .fontWeight(.medium)
                    .foregroundStyle(deltaVsBaseline > 0 ? theme.warning : theme.heartIcon)
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        } else if todayMissing, let latest = analytics.latestObservedRHRDay {
            let dateText = HeartAnalyticsFormatter.shortDate(latest.dayDate)
            Text(
                String(
                    localized: "heart_overview_recent_record_date",
                    defaultValue: "Latest · \(dateText)",
                    comment: "Label showing actual date of latest record when today is missing"
                )
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
            .lineLimit(1)
        } else {
            Text(
                String(
                    localized: "heart_overview_meta_building",
                    defaultValue: "Baseline \(analytics.rhrCorridor.observedDays)/\(analytics.rhrCorridor.requiredDays)d",
                    comment: "60-day baseline building progress"
                )
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(theme.neutrals.text2)
            .lineLimit(1)
        }
    }

    private func statusTextColor(_ category: HeartPillCategory) -> Color {
        switch category {
        case .success, .primary: theme.accent
        case .warning: theme.warning
        case .danger: theme.danger
        }
    }

    // MARK: - Deterministic Helpers & Accessibility Labels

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

    static func hrvTileAccessibilityLabel(for analytics: HeartWindowAnalytics) -> String {
        let todayHRV = analytics.todaySlot.day?.hrvSDNN
        let displayDay = todayHRV != nil ? analytics.todaySlot.day : analytics.latestObservedHRVDay
        let primaryText = displayDay?.hrvSDNN.map { HeartAnalyticsFormatter.milliseconds($0) } ?? "--"
        var parts: [String] = [
            String(localized: "heart_h1_hrv_title", defaultValue: "HRV", comment: "H1 split card left title: HRV"),
            primaryText
        ]
        if todayHRV == nil, let stale = staleDateLabel(for: analytics) {
            parts.append(
                String(
                    localized: "heart_overview_missing_today_badge",
                    defaultValue: "No record today",
                    comment: "Badge shown when today has no HRV record"
                )
            )
            parts.append(stale)
        }
        if let day = displayDay {
            parts.append(HeartAnalyticsFormatter.corridorBadge(for: day.hrvCorridorStatus).label)
        }
        if analytics.hrvCorridor.isAvailable,
           let lower = analytics.hrvCorridor.lowerBound,
           let upper = analytics.hrvCorridor.upperBound {
            let lowerInt = Int(lower.rounded())
            let upperInt = Int(upper.rounded())
            parts.append(
                String(
                    localized: "heart_h1_ruler_normal_range",
                    defaultValue: "Normal \(lowerInt)–\(upperInt)",
                    comment: "Center numeric normal corridor label"
                )
            )
        }
        return parts.joined(separator: ", ")
    }

    static func rhrTileAccessibilityLabel(for analytics: HeartWindowAnalytics) -> String {
        let todayRHR = analytics.todaySlot.day?.restingHeartRate
        let displayDay = todayRHR != nil ? analytics.todaySlot.day : analytics.latestObservedRHRDay
        let primaryText = displayDay?.restingHeartRate.map { HeartAnalyticsFormatter.bpm($0) } ?? "--"
        var parts: [String] = [
            String(localized: "heart_h1_rhr_title", defaultValue: "Resting HR", comment: "H1 split card right title: Resting HR"),
            primaryText
        ]
        if let rhr = displayDay?.restingHeartRate,
           let mean = analytics.rhrCorridor.mean,
           analytics.rhrCorridor.isAvailable {
            parts.append(
                String(
                    localized: "heart_rhr_delta_vs_60d",
                    defaultValue: "\(HeartAnalyticsFormatter.signedBPM(rhr - mean)) vs 60D",
                    comment: "RHR delta compared to 60-day baseline"
                )
            )
        }
        return parts.joined(separator: ", ")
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
                overviewTitleHeader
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
                overviewTitleHeader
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
        .accessibilityHidden(true)
    }

    private var errorCard: some View {
        Card {
            HStack(alignment: .center, spacing: Space.xs) {
                overviewTitleHeader
                Spacer(minLength: Space.xs)
                StatusPill(
                    String(localized: "heart_error_badge", defaultValue: "Unavailable", comment: "Heart error badge"),
                    tone: .warning
                )
            }
            HStack(alignment: .center, spacing: Space.sm) {
                Text(
                    String(
                        localized: "heart_error_message",
                        defaultValue: "Unable to load heart and recovery metrics right now.",
                        comment: "Heart error state message"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: Space.xs)

                Button(action: onRetry) {
                    Text(String(localized: "heart_retry_action", defaultValue: "Retry", comment: "Retry loading heart data"))
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.primary.primary)
                        .padding(.horizontal, Space.sm)
                        .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("heart_overview_retry_button")
                #if os(iOS)
                .overlay {
                    HeartRetryUIButtonSurface(
                        accessibilityIdentifier: "heart_overview_retry_button_surface",
                        onTap: onRetry
                    )
                }
                #endif
            }
        }
    }

    private var overviewTitleHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "heart.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(theme.heartIcon)
                .accessibilityHidden(true)
            Text(String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Heart and recovery overview card title"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.neutrals.text1)
        }
    }
}

/// Compact coral resting-heart-rate sparkline for the right H1 bento tile.
/// Honestly degrades to a dashed baseline when fewer than 2 real observations exist.
private struct HeartRHRMiniSparkline: View {
    let values: [Double]
    let heartColor: Color
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if values.count >= 2 {
                let minV = (values.min() ?? 48) - 1.0
                let maxV = (values.max() ?? 60) + 1.0
                let span = max(1.0, maxV - minV)
                let stepX = max(1, size.width - 8) / CGFloat(values.count - 1)
                let points: [CGPoint] = values.enumerated().map { index, value in
                    let ratio = (value - minV) / span
                    let x = 4 + CGFloat(index) * stepX
                    let y = 4 + (1.0 - CGFloat(ratio)) * max(1, size.height - 8)
                    return CGPoint(x: x, y: y)
                }

                ZStack {
                    smoothAreaPath(points: points, baselineY: size.height)
                        .fill(
                            LinearGradient(
                                colors: [heartColor.opacity(theme.isDark ? 0.24 : 0.16), heartColor.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    smoothLinePath(points: points)
                        .stroke(heartColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                    if let last = points.last {
                        Circle()
                            .fill(heartColor.opacity(0.24))
                            .frame(width: 11, height: 11)
                            .position(last)
                        Circle()
                            .fill(heartColor)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(theme.surface, lineWidth: 1.5))
                            .position(last)
                    }
                }
            } else {
                ZStack {
                    Path { path in
                        let midY = size.height * 0.5
                        path.move(to: CGPoint(x: 2, y: midY))
                        path.addLine(to: CGPoint(x: size.width - 2, y: midY))
                    }
                    .stroke(theme.border, style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))

                    if values.count == 1 {
                        Circle()
                            .fill(heartColor)
                            .frame(width: 6, height: 6)
                            .position(x: size.width * 0.85, y: size.height * 0.5)
                    }
                }
            }
        }
    }

    private func smoothLinePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let midX = (previous.x + current.x) * 0.5
            path.addCurve(
                to: current,
                control1: CGPoint(x: midX, y: previous.y),
                control2: CGPoint(x: midX, y: current.y)
            )
        }
        return path
    }

    private func smoothAreaPath(points: [CGPoint], baselineY: CGFloat) -> Path {
        var path = smoothLinePath(points: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: baselineY))
        path.addLine(to: CGPoint(x: first.x, y: baselineY))
        path.closeSubpath()
        return path
    }
}

#Preview("HeartOverviewCard — H1 Split Light") {
    NavigationStack {
        HeartOverviewCard(
            state: .previewPopulated(window: .sevenDays, isOverviewMode: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("HeartOverviewCard — Today Missing Dark") {
    NavigationStack {
        HeartOverviewCard(
            state: .previewPopulated(window: .sevenDays, isOverviewMode: true, todayMissing: true),
            onRetry: {}
        )
        .padding()
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
