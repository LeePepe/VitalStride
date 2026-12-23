import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct SleepConsistencyChart: View {
    let analytics: SleepWindowAnalytics
    var showsHeader: Bool = true

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct NightCorridorPoint: Identifiable {
        let id: Date
        let nightDate: Date
        let onsetHourFromMidnight: Double
        let wakeHourFromMidnight: Double
        let isAfterMidnight: Bool
    }

    private var corridorPoints: [NightCorridorPoint] {
        let calendar = Calendar.current
        return analytics.calendarDays.compactMap { slot in
            guard let night = slot.night,
                  let onset = night.sleepOnset,
                  let wake = night.finalWake,
                  wake > onset else {
                return nil
            }
            let (onsetHour, wakeHour) = Self.corridorWallClockHours(
                nightDate: slot.nightDate,
                onset: onset,
                wake: wake,
                calendar: calendar
            )
            return NightCorridorPoint(
                id: slot.nightDate,
                nightDate: slot.nightDate,
                onsetHourFromMidnight: onsetHour,
                wakeHourFromMidnight: wakeHour,
                isAfterMidnight: onsetHour > 0
            )
        }
    }

    private var yDomain: ClosedRange<Double> {
        let minOnset = corridorPoints.map(\.onsetHourFromMidnight).min() ?? -2.0
        let maxWake = corridorPoints.map(\.wakeHourFromMidnight).max() ?? 9.0
        let lower = floor(min(-2.0, minOnset - 0.5))
        let upper = ceil(max(9.0, maxWake + 0.5))
        return lower...upper
    }

    private var xDomain: ClosedRange<Date> {
        let first = analytics.calendarDays.first?.nightDate ?? analytics.anchorEndNight
        let last = analytics.calendarDays.last?.nightDate ?? analytics.anchorEndNight
        let paddedEnd = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last
        return first...paddedEnd
    }

    var body: some View {
        Card {
            if showsHeader {
                SectionHeader(
                    String(localized: "sleep_consistency_title", defaultValue: "Schedule & Rhythm", comment: "Sleep consistency section title"),
                    icon: "clock.arrow.2.circlepath"
                )
            }

            if corridorPoints.isEmpty {
                Text(
                    String(
                        localized: "sleep_consistency_empty",
                        defaultValue: "Not enough nights recorded to chart sleep timing.",
                        comment: "Empty consistency chart message"
                    )
                )
                .font(TypeScale.meta)
                .foregroundStyle(theme.neutrals.text2)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                Chart {
                    // Reference target bedtime corridor (22:30 to 23:30)
                    RectangleMark(
                        yStart: .value("TargetStart", -1.5),
                        yEnd: .value("TargetEnd", -0.5)
                    )
                    .foregroundStyle(theme.accent.opacity(0.10))

                    RuleMark(y: .value("Midnight", 0.0))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(theme.neutrals.border)

                    ForEach(corridorPoints) { point in
                        BarMark(
                            x: .value("Night", point.nightDate, unit: .day),
                            yStart: .value("Bedtime", point.onsetHourFromMidnight),
                            yEnd: .value("Wake", point.wakeHourFromMidnight)
                        )
                        .foregroundStyle(
                            point.isAfterMidnight
                                ? SleepStagePalette.color(for: .awake, isDark: theme.isDark)
                                : SleepStagePalette.color(for: .core, isDark: theme.isDark)
                        )
                        .cornerRadius(4)
                    }
                }
                .chartXScale(domain: xDomain)
                .chartYScale(domain: yDomain)
                .chartYAxis {
                    AxisMarks(values: .stride(by: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let hourOffset = value.as(Double.self) {
                                Text(Self.formatAxisHour(hourOffset))
                                    .font(TypeScale.meta.monospacedDigit())
                                    .foregroundStyle(theme.neutrals.text3)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: analytics.windowDays <= 7 ? 7 : 5)) { _ in
                        AxisValueLabel(format: analytics.windowDays <= 7 ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day())
                    }
                }
                .frame(height: 176)
            }

            Rectangle()
                .fill(theme.border)
                .frame(height: 1.0 / max(1.0, displayScale))
                .accessibilityHidden(true)

            consistencySummaryRow
        }
    }

    @ViewBuilder
    private var consistencySummaryRow: some View {
        let metrics = analytics.consistency
        let bedtimeText = metrics.averageBedtimeMinutesFromMidnight.map {
            SleepAnalyticsFormatter.wallClockFromMidnightMinutes($0)
        } ?? "--"
        let wakeText = metrics.averageWakeMinutesFromMidnight.map {
            SleepAnalyticsFormatter.wallClockFromMidnightMinutes($0)
        } ?? "--"
        let stdDevText = metrics.bedtimeStdDevMinutes.map {
            SleepAnalyticsFormatter.plusMinusMinutes($0)
        } ?? "--"
        let jetlagText = metrics.socialJetlagMinutes.map {
            SleepAnalyticsFormatter.minutesShort($0)
        } ?? "--"
        let hairline = 1.0 / max(1.0, displayScale)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.sm) {
                consistencyMetricRow(
                    title: String(localized: "sleep_avg_bedtime", defaultValue: "Avg Bedtime", comment: "Average bedtime label"),
                    value: bedtimeText
                )
                consistencyMetricRow(
                    title: String(localized: "sleep_avg_wake", defaultValue: "Avg Wake", comment: "Average wake label"),
                    value: wakeText
                )
                consistencyMetricRow(
                    title: String(localized: "sleep_bedtime_stddev_label", defaultValue: "Bedtime Drift", comment: "Bedtime standard deviation label"),
                    value: stdDevText
                )
                consistencyMetricRow(
                    title: String(localized: "sleep_social_jetlag_label", defaultValue: "Social Jetlag", comment: "Social jetlag label"),
                    value: jetlagText
                )
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    consistencyCell(
                        title: String(localized: "sleep_avg_bedtime", defaultValue: "Avg Bedtime", comment: "Average bedtime label"),
                        value: bedtimeText
                    )
                    Rectangle()
                        .fill(theme.border)
                        .frame(width: hairline)
                        .padding(.vertical, 2)
                        .accessibilityHidden(true)
                    consistencyCell(
                        title: String(localized: "sleep_avg_wake", defaultValue: "Avg Wake", comment: "Average wake label"),
                        value: wakeText
                    )
                    .padding(.leading, Space.md)
                }
                .padding(.bottom, Space.sm)

                Rectangle()
                    .fill(theme.border)
                    .frame(height: hairline)
                    .accessibilityHidden(true)

                HStack(spacing: 0) {
                    consistencyCell(
                        title: String(localized: "sleep_bedtime_stddev_label", defaultValue: "Bedtime Drift", comment: "Bedtime standard deviation label"),
                        value: stdDevText
                    )
                    Rectangle()
                        .fill(theme.border)
                        .frame(width: hairline)
                        .padding(.vertical, 2)
                        .accessibilityHidden(true)
                    consistencyCell(
                        title: String(localized: "sleep_social_jetlag_label", defaultValue: "Social Jetlag", comment: "Social jetlag label"),
                        value: jetlagText
                    )
                    .padding(.leading, Space.md)
                }
                .padding(.top, Space.sm)
            }
        }
    }

    private func consistencyCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.neutrals.text2)
                .lineLimit(1)
            Text(value)
                .font(.system(.title3, weight: .semibold).monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func consistencyMetricRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(theme.neutrals.text2)
            Spacer()
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(theme.neutrals.text1)
        }
        .accessibilityElement(children: .combine)
    }

    /// Computes wall-clock onset and wake Y-axis hours relative to the midnight separating
    /// `nightDate` and `nightDate + 1 day`, immune to DST spring-forward/fall-back 1h shifts.
    static func corridorWallClockHours(
        nightDate: Date,
        onset: Date,
        wake: Date,
        calendar: Calendar
    ) -> (onsetHour: Double, wakeHour: Double) {
        let midnightAnchorDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: nightDate))
            ?? calendar.startOfDay(for: nightDate)
        let onsetHour = wallClockHoursRelativeToMidnightDay(
            for: onset,
            midnightDay: midnightAnchorDay,
            calendar: calendar
        )
        let rawWakeHour = wallClockHoursRelativeToMidnightDay(
            for: wake,
            midnightDay: midnightAnchorDay,
            calendar: calendar
        )
        let elapsedHours = max(0.0, wake.timeIntervalSince(onset) / 3_600.0)
        let wakeHour: Double
        if rawWakeHour > onsetHour {
            wakeHour = rawWakeHour
        } else if elapsedHours > 0,
                  elapsedHours < 4.0,
                  calendar.isDate(onset, inSameDayAs: wake) {
            // Fall-back DST repeated 01:00 hour: wall clock stayed equal (e.g. first 01:15 -> second 01:15)
            // or moved backward (e.g. first 01:45 -> second 01:15) within the same calendar day despite
            // `wake > onset`. Preserve monotonic elapsed progression instead of zero-height or +24h jump.
            wakeHour = onsetHour + elapsedHours
        } else if rawWakeHour == onsetHour {
            wakeHour = rawWakeHour
        } else {
            wakeHour = rawWakeHour + 24.0
        }
        return (onsetHour, wakeHour)
    }

    private static func wallClockHoursRelativeToMidnightDay(
        for date: Date,
        midnightDay: Date,
        calendar: Calendar
    ) -> Double {
        let dateDay = calendar.startOfDay(for: date)
        let dayDelta = calendar.dateComponents([.day], from: midnightDay, to: dateDay).day ?? 0
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let wallHours = Double(components.hour ?? 0) + Double(components.minute ?? 0) / 60.0
        return Double(dayDelta) * 24.0 + wallHours
    }

    private static func formatAxisHour(_ hourOffset: Double) -> String {
        let normalized = (Int(hourOffset.rounded()) % 24 + 24) % 24
        return String(format: "%02d:00", normalized)
    }
}

#Preview("SleepConsistencyChart — Populated Light") {
    let state = SleepAnalyticsState.previewPopulated()
    if let analytics = state.windowAnalytics {
        ScrollView {
            SleepConsistencyChart(analytics: analytics)
                .padding()
        }
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    }
}

#Preview("SleepConsistencyChart — Gaps Dark") {
    let state = SleepAnalyticsState.previewPopulated(includeMissingGap: true)
    if let analytics = state.windowAnalytics {
        ScrollView {
            SleepConsistencyChart(analytics: analytics)
                .padding()
        }
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
        .preferredColorScheme(.dark)
    }
}
