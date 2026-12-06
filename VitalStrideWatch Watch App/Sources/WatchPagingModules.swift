import DesignKit
import HealthKitService
import SwiftUI

// MARK: - Dual-Axis Navigation Enums

public enum WatchHorizontalTab: Int, Hashable, Sendable, CaseIterable {
    case controls = 0
    case workout = 1
}

public enum WatchVerticalPage: Int, Hashable, Sendable, CaseIterable {
    case currentSet = 0
    case hrMetabolic = 1
    case progressUpNext = 2
}

// MARK: - Paging Formatters (arm64_32 Int64-safe)

enum WatchPagingFormatters {
    /// Remaining rest countdown (`"01:12"`). Returns `nil` when `restEndsAt`
    /// is nil or already elapsed (`<= now`).
    static func formatRestRemaining(until restEndsAt: Date?, now: Date) -> String? {
        guard let restEndsAt else { return nil }
        let remaining = Int(ceil(restEndsAt.timeIntervalSince(now)))
        guard remaining > 0 else { return nil }
        let minutes = remaining / 60
        let seconds = remaining % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// `"Rest 01:12"` / `"休息 01:12"` pill string.
    static func formatRestPill(remaining: String) -> String {
        String(
            format: String(
                localized: "watch.rest.pill",
                defaultValue: "Rest %@",
                comment: "Watch Page 1 inline Aqua Splash rest countdown badge"
            ),
            remaining
        )
    }

    /// `"132 / 158"` or `"-- / --"` before first sample.
    static func formatAvgPeakCompact(averageBPM: Int?, peakBPM: Int?) -> String {
        let avg = averageBPM.map { String(format: "%lld", Int64($0)) } ?? "--"
        let peak = peakBPM.map { String(format: "%lld", Int64($0)) } ?? "--"
        return "\(avg) / \(peak)"
    }

    /// `"246"` or `"--"` before first active energy sample.
    static func formatActiveEnergyValue(_ kcal: Int?) -> String {
        guard let kcal, kcal >= 0 else { return "--" }
        return String(format: "%lld", Int64(kcal))
    }

    /// `"9/16 sets"` or `"6 sets"` in freeform mode (arm64_32 Int64-safe).
    static func formatProgressCompleted(_ progress: WatchProgressDisplay?) -> String {
        let done = Int64(max(0, progress?.completedSetCount ?? 0))
        let total = Int64(max(0, progress?.totalSetCount ?? 0))
        if total > 0 {
            return String(
                format: String(
                    localized: "watch.progress.completedOfTotal",
                    defaultValue: "Done %lld/%lld",
                    comment: "Watch Page 3 completed/total sets label"
                ),
                done,
                total
            )
        }
        return String(
            format: String(
                localized: "watch.progress.freeformSets",
                defaultValue: "%lld sets",
                comment: "Watch Page 3 freeform completed set count"
            ),
            done
        )
    }

    /// Completion fraction `0...1` for the Aqua Splash progress ring.
    static func progressFraction(_ progress: WatchProgressDisplay?) -> Double {
        guard let progress, progress.totalSetCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(progress.completedSetCount) / Double(progress.totalSetCount)))
    }

    /// `"56%"` for planned workouts, or freeform subtitle when total == 0.
    static func formatProgressPercent(_ progress: WatchProgressDisplay?) -> String {
        guard let progress, progress.totalSetCount > 0 else {
            return WatchPagingStrings.progressFreeformSubtitle
        }
        let pct = Int64((progressFraction(progress) * 100).rounded())
        return String(
            format: String(
                localized: "watch.progress.percent",
                defaultValue: "%lld%% complete",
                comment: "Watch Page 3 percentage complete label"
            ),
            pct
        )
    }
}

// MARK: - Localized Strings (English defaultValue + bilingual Localizable.xcstrings)

enum WatchPagingStrings {
    static var pausedPill: String {
        String(
            localized: "watch.status.paused",
            defaultValue: "Paused",
            comment: "Watch Page 1 compact status pill when workout is paused"
        )
    }

    static var sectionControls: String {
        String(
            localized: "watch.section.controls",
            defaultValue: "CONTROLS",
            comment: "Watch Controls page top-left section label"
        )
    }

    static var sectionHRMetabolic: String {
        String(
            localized: "watch.section.hrMetabolic",
            defaultValue: "HR & KCAL",
            comment: "Watch Page 2 top-left section label"
        )
    }

    static var sectionProgress: String {
        String(
            localized: "watch.section.progress",
            defaultValue: "PROGRESS",
            comment: "Watch Page 3 top-left section label"
        )
    }

    static var pauseWorkout: String {
        String(
            localized: "watch.controls.pauseWorkout",
            defaultValue: "Pause",
            comment: "Watch Controls page upper card button: pause workout"
        )
    }

    static var resumeWorkout: String {
        String(
            localized: "watch.controls.resumeWorkout",
            defaultValue: "Resume",
            comment: "Watch Controls page upper card button: resume paused workout"
        )
    }

    static var endAndSave: String {
        String(
            localized: "watch.controls.endAndSave",
            defaultValue: "End & Save",
            comment: "Watch Controls page lower destructive card button"
        )
    }

    static var endConfirmTitle: String {
        String(
            localized: "watch.controls.endConfirmTitle",
            defaultValue: "End & save workout?",
            comment: "Watch Controls confirmation dialog title"
        )
    }

    static var endConfirmButton: String {
        String(
            localized: "watch.controls.endConfirmButton",
            defaultValue: "End & Save",
            comment: "Watch Controls confirmation dialog destructive button"
        )
    }

    static var cancel: String {
        String(
            localized: "watch.controls.cancel",
            defaultValue: "Cancel",
            comment: "Watch Controls confirmation dialog cancel button"
        )
    }

    static var metricAvgPeakLabel: String {
        String(
            localized: "watch.page2.avgPeakLabel",
            defaultValue: "Avg / Peak",
            comment: "Watch Page 2 bottom-left metric slot label"
        )
    }

    static var metricActiveKcalLabel: String {
        String(
            localized: "watch.page2.activeKcalLabel",
            defaultValue: "Active kcal",
            comment: "Watch Page 2 bottom-right metric slot label"
        )
    }

    static var kcalUnit: String {
        String(
            localized: "watch.unit.kcal",
            defaultValue: "kcal",
            comment: "Watch kilocalorie unit"
        )
    }

    static var progressFreeformSubtitle: String {
        String(
            localized: "watch.progress.freeformSubtitle",
            defaultValue: "Freeform",
            comment: "Watch Page 3 progress card subtitle when no planned total sets"
        )
    }

    static var upNextEyebrow: String {
        String(
            localized: "watch.upNext.eyebrow",
            defaultValue: "UP NEXT",
            comment: "Watch Page 3 Up Next card eyebrow"
        )
    }

    static var upNextFinalTitle: String {
        String(
            localized: "watch.upNext.finalTitle",
            defaultValue: "Final Exercise",
            comment: "Watch Page 3 Up Next fallback title on last exercise"
        )
    }

    static var upNextFinalSubtitle: String {
        String(
            localized: "watch.upNext.finalSubtitle",
            defaultValue: "Finish strong to wrap up",
            comment: "Watch Page 3 Up Next fallback subtitle on last exercise"
        )
    }
}

// MARK: - Top-Left Section Eyebrow (100% Top-Right System Clock Clearance)

struct WatchTopSectionHeaderModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let title: String

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchAccent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .padding(.leading, 2)
    }
}

// MARK: - Page 1 Inline Badges (Paused Pill & Live Rest Countdown Pill)

struct WatchPausedStatusPillModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        let pauseTint = theme.heartRateZoneForeground(4)
        Text(WatchPagingStrings.pausedPill)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(dimmed ? theme.watchText2 : pauseTint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(pauseTint.opacity(dimmed ? 0.08 : 0.18))
            )
            .overlay(
                Capsule()
                    .strokeBorder(pauseTint.opacity(dimmed ? 0.25 : 0.45), lineWidth: 1)
            )
            .accessibilityLabel(WatchPagingStrings.pausedPill)
    }
}

struct WatchRestCountdownBadgeModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let restEndsAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let remaining = WatchPagingFormatters.formatRestRemaining(
                until: restEndsAt,
                now: context.date
            ) {
                let text = WatchPagingFormatters.formatRestPill(remaining: remaining)
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.system(size: 9.5, weight: .bold))
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchAccent)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(theme.watchAccent.opacity(dimmed ? 0.08 : 0.16))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(theme.watchAccent.opacity(dimmed ? 0.24 : 0.48), lineWidth: 1)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
            }
        }
    }
}

// MARK: - Leading Controls Page (`WatchControlsPageModule`)

/// Anti-mis-touch horizontal leading controls page (`tag: .controls`).
/// Keeps top-right 100% clear for the watchOS system clock and separates
/// Pause/Resume and End & Save onto two generous full-width cards with an
/// explicit confirmation dialog before ending the workout.
public struct WatchControlsPageModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var showingEndConfirmation = false

    let isPaused: Bool
    let isSaving: Bool
    let onTogglePauseResume: () -> Void
    let onConfirmEndAndSave: () -> Void

    public init(
        isPaused: Bool,
        isSaving: Bool = false,
        onTogglePauseResume: @escaping () -> Void = {},
        onConfirmEndAndSave: @escaping () -> Void = {}
    ) {
        self.isPaused = isPaused
        self.isSaving = isSaving
        self.onTogglePauseResume = onTogglePauseResume
        self.onConfirmEndAndSave = onConfirmEndAndSave
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WatchTopSectionHeaderModule(title: WatchPagingStrings.sectionControls)

            Spacer(minLength: 6)

            pauseResumeButton
            endAndSaveButton
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.watchCanvas)
        .confirmationDialog(
            WatchPagingStrings.endConfirmTitle,
            isPresented: $showingEndConfirmation,
            titleVisibility: .visible
        ) {
            Button(WatchPagingStrings.endConfirmButton, role: .destructive) {
                onConfirmEndAndSave()
            }
            Button(WatchPagingStrings.cancel, role: .cancel) {}
        }
    }

    private var pauseResumeButton: some View {
        let iconName = isPaused ? "play.fill" : "pause.fill"
        let title = isPaused ? WatchPagingStrings.resumeWorkout : WatchPagingStrings.pauseWorkout
        let iconTint = isPaused ? theme.watchAccent : theme.heartRateZoneForeground(4)

        return Button(action: onTogglePauseResume) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(dimmed ? theme.watchText2 : iconTint)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 62, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(dimmed ? theme.watchCanvas : theme.watchSlot)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        dimmed ? theme.watchTrack : Color.white.opacity(0.06),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .accessibilityLabel(title)
    }

    private var endAndSaveButton: some View {
        Button {
            showingEndConfirmation = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.heartAlert)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(WatchPagingStrings.endAndSave)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 62, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(dimmed ? theme.watchCanvas : theme.heartAlert.opacity(0.24))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        dimmed ? theme.watchTrack : theme.heartAlert,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .accessibilityLabel(WatchPagingStrings.endAndSave)
    }
}

// MARK: - Page 2 · HR Five-Zone Spectrum & Active Energy (`WatchHRMetabolicPageModule`)

/// Vertical Page 2:
/// - Top-left section eyebrow (`HR & KCAL`, `#87CED2`); top-right 100% clear.
/// - `#141919` Spectrum Card: `#E63946` `heart.fill` + large monospaced BPM +
///   current `Z1–Z5` capsule + 5-segment horizontal zone spectrum bar where the
///   active zone expands/illuminates at 100% opacity and inactive zones sit at 28%.
/// - Bottom 2-column `#1E2525` Bento Row: `Avg / Peak` BPM + `Active kcal`.
public struct WatchHRMetabolicPageModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed

    let hr: HRDisplayState
    let averageBPM: Int?
    let peakBPM: Int?
    let activeEnergyKcal: Int?

    public init(
        hr: HRDisplayState,
        averageBPM: Int?,
        peakBPM: Int?,
        activeEnergyKcal: Int?
    ) {
        self.hr = hr
        self.averageBPM = averageBPM
        self.peakBPM = peakBPM
        self.activeEnergyKcal = activeEnergyKcal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WatchTopSectionHeaderModule(title: WatchPagingStrings.sectionHRMetabolic)

            Spacer(minLength: 4)

            spectrumCard

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                avgPeakSlot
                activeEnergySlot
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.watchCanvas)
    }

    private var activeZone: Int? {
        if case .connected(_, let zone) = hr {
            return zone
        }
        return nil
    }

    private var spectrumCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 4) {
                liveBPMHeader
                Spacer(minLength: 4)
                WatchHRZonePillModule(hr: hr, variant: .semantic)
            }

            zoneSpectrumBar

            zoneAxisTicks
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.05),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var liveBPMHeader: some View {
        switch hr {
        case .connected(let bpm, _):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                WatchHeartIconModule(size: 13)
                Text("\(bpm)")
                    .font(.system(size: 28, weight: .bold).monospacedDigit())
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(WatchModuleStrings.bpmUnit)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(theme.watchText3)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchModuleStrings.listHR)
            .accessibilityValue("\(bpm) \(WatchModuleStrings.bpmUnit)")

        case .connectedNoData:
            HStack(alignment: .center, spacing: 4) {
                WatchHeartIconModule(size: 13)
                Text("···")
                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                    .foregroundStyle(theme.watchText2)
                Text(WatchModuleStrings.bpmUnit)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(theme.watchText3)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchModuleStrings.listHR)
            .accessibilityValue(WatchModuleStrings.hrCollecting)

        case .notConnected:
            HStack(alignment: .center, spacing: 4) {
                WatchHeartIconModule(size: 13)
                Text("--")
                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                    .foregroundStyle(theme.watchText3)
                Text(WatchModuleStrings.bpmUnit)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(theme.watchText3)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchModuleStrings.listHR)
            .accessibilityValue(WatchModuleStrings.hrNotConnected)
        }
    }

    private var zoneSpectrumBar: some View {
        HStack(alignment: .center, spacing: 4) {
            zoneSpectrumSegment(1)
            zoneSpectrumSegment(2)
            zoneSpectrumSegment(3)
            zoneSpectrumSegment(4)
            zoneSpectrumSegment(5)
        }
        .frame(height: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchPagingStrings.sectionHRMetabolic)
        .accessibilityValue(
            activeZone.map { WatchModuleStrings.hrZoneSemantic($0) }
                ?? WatchModuleStrings.hrCollecting
        )
    }

    private func zoneSpectrumSegment(_ zone: Int) -> some View {
        let isCurrent = activeZone == zone
        let zoneColor = theme.heartRateZoneForeground(zone)
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(
                dimmed
                    ? (isCurrent ? theme.watchText2 : theme.watchTrack)
                    : zoneColor.opacity(isCurrent ? 1.0 : 0.28)
            )
            .frame(height: isCurrent ? 12 : 7)
            .frame(maxWidth: .infinity)
    }

    private var zoneAxisTicks: some View {
        HStack(spacing: 4) {
            zoneAxisTick(1)
            zoneAxisTick(2)
            zoneAxisTick(3)
            zoneAxisTick(4)
            zoneAxisTick(5)
        }
        .accessibilityHidden(true)
    }

    private func zoneAxisTick(_ zone: Int) -> some View {
        let isCurrent = activeZone == zone
        return Text("Z\(zone)")
            .font(.system(size: 9, weight: isCurrent ? .bold : .medium).monospacedDigit())
            .foregroundStyle(
                isCurrent && !dimmed
                    ? theme.heartRateZoneForeground(zone)
                    : theme.watchText3
            )
            .frame(maxWidth: .infinity)
    }

    private var avgPeakSlot: some View {
        let value = WatchPagingFormatters.formatAvgPeakCompact(
            averageBPM: averageBPM,
            peakBPM: peakBPM
        )
        return VStack(alignment: .leading, spacing: 5) {
            Text(WatchPagingStrings.metricAvgPeakLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.watchText3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchSlot)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.04),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchPagingStrings.metricAvgPeakLabel)
        .accessibilityValue(value)
    }

    private var activeEnergySlot: some View {
        let kcalValue = WatchPagingFormatters.formatActiveEnergyValue(activeEnergyKcal)
        let energyTint = theme.heartRateZoneForeground(4)
        return VStack(alignment: .leading, spacing: 5) {
            Text(WatchPagingStrings.metricActiveKcalLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.watchText3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                Text(kcalValue)
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(
                        dimmed
                            ? theme.watchText2
                            : (activeEnergyKcal != nil ? energyTint : theme.watchText2)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(WatchPagingStrings.kcalUnit)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(theme.watchText3)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchSlot)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.04),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchPagingStrings.metricActiveKcalLabel)
        .accessibilityValue("\(kcalValue) \(WatchPagingStrings.kcalUnit)")
    }
}

// MARK: - Page 3 · Total Progress Ring & Up Next (`WatchProgressUpNextPageModule`)

/// Vertical Page 3:
/// - Top-left section eyebrow (`PROGRESS`, `#87CED2`); top-right 100% clear.
/// - `#141919` Progress Card: 44pt Aqua Splash circular ring (`#252C2C` track)
///   paired with monospaced completed/total sets + percentage (or freeform sets).
/// - `#1E2525` Up Next Card: `UP NEXT` eyebrow + 2-line `nextExerciseName` +
///   `nextExerciseSummary` (or final-exercise completion prompt).
public struct WatchProgressUpNextPageModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed

    let progress: WatchProgressDisplay?
    let nextExerciseName: String?
    let nextExerciseSummary: String?

    public init(
        progress: WatchProgressDisplay?,
        nextExerciseName: String?,
        nextExerciseSummary: String?
    ) {
        self.progress = progress
        self.nextExerciseName = nextExerciseName
        self.nextExerciseSummary = nextExerciseSummary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WatchTopSectionHeaderModule(title: WatchPagingStrings.sectionProgress)

            Spacer(minLength: 4)

            progressCard

            Spacer(minLength: 4)

            upNextCard
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.watchCanvas)
    }

    private var progressCard: some View {
        let fraction = WatchPagingFormatters.progressFraction(progress)
        let titleText = WatchPagingFormatters.formatProgressCompleted(progress)
        let subtitleText = WatchPagingFormatters.formatProgressPercent(progress)
        let ringCenterText = WatchWorkoutFormatters.formatSetsBand(progress)

        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(theme.watchTrack, lineWidth: 5)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(
                        dimmed ? theme.watchText2 : theme.watchAccent,
                        style: StrokeStyle(lineWidth: 5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Text(ringCenterText)
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(subtitleText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(dimmed ? theme.watchText3 : theme.watchAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.05),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchPagingStrings.sectionProgress)
        .accessibilityValue("\(titleText), \(subtitleText)")
    }

    private var upNextCard: some View {
        let hasNext = !(nextExerciseName ?? "").isEmpty
        let title = hasNext ? (nextExerciseName ?? "") : WatchPagingStrings.upNextFinalTitle
        let subtitle: String = {
            if hasNext, let summary = nextExerciseSummary, !summary.isEmpty {
                return summary
            }
            return hasNext ? "" : WatchPagingStrings.upNextFinalSubtitle
        }()

        return VStack(alignment: .leading, spacing: 5) {
            Text(WatchPagingStrings.upNextEyebrow)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(theme.watchText3)
                .lineLimit(1)

            Text(title)
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(
                        dimmed
                            ? theme.watchText3
                            : (hasNext ? theme.watchAccent : theme.watchText2)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchSlot)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.04),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchPagingStrings.upNextEyebrow)
        .accessibilityValue(subtitle.isEmpty ? title : "\(title) · \(subtitle)")
    }
}
