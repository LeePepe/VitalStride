import DesignKit
import HealthKitService
import SwiftUI

struct SleepHypnogramChart: View {
    enum DisplayMode: Equatable, Sendable {
        case compact
        case expanded

        var plotHeight: CGFloat {
            switch self {
            case .compact: 94
            case .expanded: 160
            }
        }

        var capsuleHeight: CGFloat {
            switch self {
            case .compact: 8
            case .expanded: 11
            }
        }

        var leadingLabelWidth: CGFloat {
            switch self {
            case .compact: 36
            case .expanded: 42
            }
        }
    }

    let night: SleepNightAnalytics
    var mode: DisplayMode = .expanded
    var showsStageSummaryRow: Bool = false

    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale

    private static let laneOrder: [SleepStageKind] = [.awake, .rem, .core, .deep]

    var body: some View {
        if night.intervals.isEmpty {
            Text(
                String(
                    localized: "sleep_hypnogram_empty",
                    defaultValue: "No sleep stage intervals recorded for this night.",
                    comment: "Empty hypnogram message"
                )
            )
            .font(TypeScale.meta)
            .foregroundStyle(theme.neutrals.text2)
            .frame(maxWidth: .infinity, minHeight: mode == .compact ? 76 : 112, alignment: .center)
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    laneLabelsColumn
                        .frame(width: mode.leadingLabelWidth, height: mode.plotHeight)
                        .accessibilityHidden(true)

                    ribbonCanvas
                        .frame(maxWidth: .infinity)
                        .frame(height: mode.plotHeight)
                }

                timeTicksRow

                if showsStageSummaryRow {
                    stageProportionSummaryRow
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                String(
                    localized: "sleep_hypnogram_a11y_label",
                    defaultValue: "Overnight sleep stage timeline",
                    comment: "Hypnogram accessibility label"
                )
            )
        }
    }

    private var laneLabelsColumn: some View {
        GeometryReader { geo in
            let height = geo.size.height
            ZStack(alignment: .leading) {
                ForEach(Array(Self.laneOrder.enumerated()), id: \.offset) { idx, stage in
                    let yPos = Self.laneCenterY(index: idx, totalHeight: height)
                    Text(shortLaneLabel(for: stage))
                        .font(.system(size: mode == .compact ? 10 : 11, weight: .medium))
                        .foregroundStyle(theme.neutrals.text3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .position(x: geo.size.width * 0.46, y: yPos)
                }
            }
        }
    }

    private var ribbonCanvas: some View {
        let sortedIntervals = night.intervals.sorted { $0.startDate < $1.startDate }
        let startBound = night.sleepOnset ?? sortedIntervals.first?.startDate ?? night.nightDate
        let rawEndBound = night.finalWake ?? sortedIntervals.last?.endDate ?? startBound.addingTimeInterval(3_600)
        let totalSpan = max(60.0, rawEndBound.timeIntervalSince(startBound))
        let hairline = 1.0 / max(1.0, displayScale)
        let isDark = theme.isDark
        let guideColor = theme.neutrals.border.opacity(isDark ? 0.55 : 0.72)
        let capsuleHeight = mode.capsuleHeight
        let capsuleRadius = capsuleHeight / 2.0

        return Canvas { context, size in
            let width = max(1.0, size.width)
            let height = max(1.0, size.height)

            // 1. Four faint horizontal guide rails
            for idx in 0..<Self.laneOrder.count {
                let y = Self.laneCenterY(index: idx, totalHeight: height)
                var rail = Path()
                rail.move(to: CGPoint(x: 0, y: y))
                rail.addLine(to: CGPoint(x: width, y: y))
                context.stroke(rail, with: .color(guideColor), lineWidth: hairline)
            }

            func xPosition(for date: Date) -> CGFloat {
                let ratio = min(1.0, max(0.0, date.timeIntervalSince(startBound) / totalSpan))
                return CGFloat(ratio) * width
            }

            // 2. Soft vertical glow gradient fill beneath each stage interval
            for interval in sortedIntervals {
                let x0 = xPosition(for: interval.startDate)
                let x1 = max(x0 + 2.5, xPosition(for: interval.endDate))
                let laneIdx = Self.laneIndex(for: interval.stage)
                let y = Self.laneCenterY(index: laneIdx, totalHeight: height)
                let stageColor = SleepStagePalette.color(for: interval.stage, isDark: isDark)
                let areaRect = CGRect(x: x0, y: y, width: max(0, x1 - x0), height: max(0, height - y))
                context.fill(
                    Path(areaRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            stageColor.opacity(isDark ? 0.18 : 0.13),
                            stageColor.opacity(0.0)
                        ]),
                        startPoint: CGPoint(x: areaRect.midX, y: y),
                        endPoint: CGPoint(x: areaRect.midX, y: height)
                    )
                )
            }

            // 3. Crisp 1.2pt vertical transition connector lines between adjacent intervals
            if sortedIntervals.count >= 2 {
                for idx in 0..<(sortedIntervals.count - 1) {
                    let current = sortedIntervals[idx]
                    let next = sortedIntervals[idx + 1]
                    guard current.stage != next.stage else { continue }
                    let gapSeconds = abs(next.startDate.timeIntervalSince(current.endDate))
                    guard gapSeconds <= 300 else { continue }

                    let transitionX = xPosition(for: current.endDate)
                    let yFrom = Self.laneCenterY(index: Self.laneIndex(for: current.stage), totalHeight: height)
                    let yTo = Self.laneCenterY(index: Self.laneIndex(for: next.stage), totalHeight: height)
                    let topColor = SleepStagePalette.color(
                        for: yFrom <= yTo ? current.stage : next.stage,
                        isDark: isDark
                    ).opacity(0.32)
                    let bottomColor = SleepStagePalette.color(
                        for: yFrom <= yTo ? next.stage : current.stage,
                        isDark: isDark
                    ).opacity(0.32)

                    var connector = Path()
                    connector.move(to: CGPoint(x: transitionX, y: min(yFrom, yTo)))
                    connector.addLine(to: CGPoint(x: transitionX, y: max(yFrom, yTo)))
                    context.stroke(
                        connector,
                        with: .linearGradient(
                            Gradient(colors: [topColor, bottomColor]),
                            startPoint: CGPoint(x: transitionX, y: min(yFrom, yTo)),
                            endPoint: CGPoint(x: transitionX, y: max(yFrom, yTo))
                        ),
                        style: StrokeStyle(lineWidth: 1.2, lineCap: .round)
                    )
                }
            }

            // 4. Horizontal rounded stage capsules
            for interval in sortedIntervals {
                let x0 = xPosition(for: interval.startDate)
                let rawWidth = xPosition(for: interval.endDate) - x0
                let segWidth = max(capsuleRadius * 1.4, rawWidth)
                let clampedX = min(x0, max(0, width - segWidth))
                let laneIdx = Self.laneIndex(for: interval.stage)
                let y = Self.laneCenterY(index: laneIdx, totalHeight: height)
                let rect = CGRect(
                    x: clampedX,
                    y: y - capsuleHeight / 2.0,
                    width: min(segWidth, width),
                    height: capsuleHeight
                )
                let stageColor = SleepStagePalette.color(for: interval.stage, isDark: isDark)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: capsuleRadius),
                    with: .color(stageColor)
                )
            }
        }
    }

    @ViewBuilder
    private var timeTicksRow: some View {
        if let onset = night.sleepOnset, let wake = night.finalWake, wake > onset {
            let midpoint = onset.addingTimeInterval(wake.timeIntervalSince(onset) / 2.0)
            HStack {
                Text(SleepAnalyticsFormatter.timeOfDay(onset))
                Spacer()
                Text(SleepAnalyticsFormatter.timeOfDay(midpoint))
                Spacer()
                Text(SleepAnalyticsFormatter.timeOfDay(wake))
            }
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.neutrals.text3)
            .padding(.leading, mode.leadingLabelWidth + Space.xs)
        }
    }

    private var stageProportionSummaryRow: some View {
        let totalSleep = max(1.0, night.totalSleepDuration)
        let deepPct = Int((night.deepDuration / totalSleep * 100.0).rounded())
        let corePct = Int((night.coreDuration / totalSleep * 100.0).rounded())
        let remPct = Int((night.remDuration / totalSleep * 100.0).rounded())
        let awakeText = SleepAnalyticsFormatter.duration(night.awakeDuration)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.xs) {
                stageSummaryDotItem(
                    stage: .deep,
                    text: "\(shortLaneLabel(for: .deep)) \(deepPct)%"
                )
                Text("·").foregroundStyle(theme.neutrals.text3)
                stageSummaryDotItem(
                    stage: .core,
                    text: "\(shortLaneLabel(for: .core)) \(corePct)%"
                )
                Text("·").foregroundStyle(theme.neutrals.text3)
                stageSummaryDotItem(
                    stage: .rem,
                    text: "\(shortLaneLabel(for: .rem)) \(remPct)%"
                )
                Text("·").foregroundStyle(theme.neutrals.text3)
                stageSummaryDotItem(
                    stage: .awake,
                    text: "\(shortLaneLabel(for: .awake)) \(awakeText)"
                )
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.sm) {
                    stageSummaryDotItem(stage: .deep, text: "\(shortLaneLabel(for: .deep)) \(deepPct)%")
                    stageSummaryDotItem(stage: .core, text: "\(shortLaneLabel(for: .core)) \(corePct)%")
                }
                HStack(spacing: Space.sm) {
                    stageSummaryDotItem(stage: .rem, text: "\(shortLaneLabel(for: .rem)) \(remPct)%")
                    stageSummaryDotItem(stage: .awake, text: "\(shortLaneLabel(for: .awake)) \(awakeText)")
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(theme.neutrals.text2)
    }

    private func stageSummaryDotItem(stage: SleepStageKind, text: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(SleepStagePalette.color(for: stage, isDark: theme.isDark))
                .frame(width: 6, height: 6)
            Text(text)
                .lineLimit(1)
        }
    }

    private func shortLaneLabel(for stage: SleepStageKind) -> String {
        switch stage {
        case .awake:
            String(localized: "sleep_stage_awake_short", defaultValue: "Awake", comment: "Short awake lane label")
        case .rem:
            String(localized: "sleep_stage_rem", defaultValue: "REM", comment: "REM sleep stage")
        case .core:
            String(localized: "sleep_stage_core", defaultValue: "Core", comment: "Core sleep stage")
        case .deep:
            String(localized: "sleep_stage_deep", defaultValue: "Deep", comment: "Deep sleep stage")
        }
    }

    private static func laneIndex(for stage: SleepStageKind) -> Int {
        switch stage {
        case .awake: 0
        case .rem: 1
        case .core: 2
        case .deep: 3
        }
    }

    static func laneCenterY(index: Int, totalHeight: CGFloat) -> CGFloat {
        let verticalInset = max(10.0, totalHeight * 0.12)
        let usable = max(1.0, totalHeight - verticalInset * 2.0)
        let step = usable / CGFloat(max(1, laneOrder.count - 1))
        return verticalInset + CGFloat(index) * step
    }
}

#Preview("SleepHypnogramChart — Populated Light") {
    let state = SleepAnalyticsState.previewPopulated()
    if let night = state.selectedNight {
        Card {
            SleepHypnogramChart(night: night, mode: .compact, showsStageSummaryRow: true)
        }
        .padding()
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    }
}

#Preview("SleepHypnogramChart — Empty Dark") {
    let emptyNight = SleepNightAnalytics(
        nightDate: Date(),
        bedtimeStart: nil,
        sleepOnset: nil,
        finalWake: nil,
        intervals: [],
        deepDuration: 0,
        coreDuration: 0,
        remDuration: 0,
        awakeDuration: 0,
        totalSleepDuration: 0,
        inBedDuration: 0,
        sleepEfficiency: 0,
        sleepOnsetLatency: nil,
        wakeCount: 0,
        minSleepHeartRate: nil,
        avgSleepHeartRate: nil,
        sleepHRV: nil
    )
    Card {
        SleepHypnogramChart(night: emptyNight)
    }
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
