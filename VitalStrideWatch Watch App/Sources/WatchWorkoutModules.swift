import DesignKit
import HealthKitService
import SwiftUI

// MARK: - WatchWorkoutModules
//
// Reusable, preset-agnostic display modules for the watch in-workout
// screen (`v01 · Dual-Layer Basalt Bento` + Pantone 2027 Scheme C
// "Poolside Play" tokens).
//
// Design & Engineering Contract
// -----------------------------
// * Every module accepts pure value inputs — no view-model handle, no
//   closure to a service.
// * Token-only styling from `Theme` (`watchCanvas`, `watchCard`,
//   `watchSlot`, `watchTrack`, `watchText1..3`, `watchAccent`,
//   `heartAlert`, `interactiveFill`, `onInteractiveFill`,
//   `heartRateZoneForeground/Background/Border`). Zero raw hex!
// * `arm64_32` `%lld` Safety: EVERY integer argument passed to a `%lld`
//   placeholder in `String(format:)` MUST be explicitly cast to
//   `Int64(...)` to prevent 32-bit stack slot over-read (`4294967297`).
// * Zero pulse dot adjacent to BPM digits (`heart.fill` in `#E63946`
//   replaces any leading dot so `68` never reads as `.68`).
// * Zero hardcoded Chinese string literals (`String(localized:)` with
//   English `defaultValue:` only).
// * Privacy §I: HR values are display-only; never logged or persisted.

// MARK: - Formatters (shared, deterministic, arm64_32-safe)

enum WatchWorkoutFormatters {
    /// "24:18" (< 1h `mm:ss`) or "01:24:18" (≥ 1h `HH:MM:SS`). Nil → "00:00".
    static func formatElapsed(_ seconds: TimeInterval?) -> String {
        let total = max(0, Int(seconds ?? 0))
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3600
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// "6/12". Explicit `Int64` casts guarantee `arm64_32` `%lld` safety.
    static func formatSetsBand(_ progress: WatchProgressDisplay?) -> String {
        let done = Int64(max(0, progress?.completedSetCount ?? 0))
        let total = Int64(max(0, progress?.totalSetCount ?? 0))
        return String(
            format: String(
                localized: "watch.band.sets",
                defaultValue: "%lld/%lld",
                comment: "Watch session band: completed/total sets"
            ),
            done,
            total
        )
    }

    /// 24h clock "HH:MM".
    static func formatClock(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    /// "15 kg" / "17.5 kg" / "—".
    static func formatWeight(_ kg: Double?) -> String {
        guard let kg, kg > 0 else { return "—" }
        if kg == kg.rounded() {
            return String(
                format: String(
                    localized: "watch.weight.kgInt",
                    defaultValue: "%lld kg",
                    comment: "Watch integer weight in kilograms"
                ),
                Int64(kg.rounded())
            )
        }
        return String(
            format: String(
                localized: "watch.weight.kgDecimal",
                defaultValue: "%.1f kg",
                comment: "Watch 1-decimal weight in kilograms"
            ),
            kg
        )
    }

    /// "8 reps × 60 kg" — reps + weight combined form.
    static func formatSetTarget(reps: Int?, weightKg: Double?) -> String {
        let repsCount = Int64(max(0, reps ?? 0))
        let weight = formatWeight(weightKg)
        return String(
            format: String(
                localized: "watch.set.format",
                defaultValue: "%lld reps × %@",
                comment: "Watch next-set target format (reps × weight)"
            ),
            repsCount,
            weight
        )
    }

    /// `v01` Tier-2 Row-2 combined meta line:
    /// - With weight + reps: `"Set 2 / 4 · 15 kg × 12"`
    /// - With reps only (bodyweight / nil weight): `"Set 2 / 4 · 12 reps"`
    /// - With weight only: `"Set 2 / 4 · 15 kg"`
    /// - Without target load/reps: `"Set 2 / 4"`
    static func formatBentoSetMeta(_ nextSet: WatchNextSetDisplay?) -> String {
        guard let nextSet, nextSet.total > 0 else {
            return WatchModuleStrings.bentoNoPlanMeta
        }
        let index64 = Int64(max(1, nextSet.index))
        let total64 = Int64(max(1, nextSet.total))
        let hasWeight = (nextSet.targetWeightKg ?? 0) > 0
        let hasReps = (nextSet.targetReps ?? 0) > 0

        if hasWeight, let reps = nextSet.targetReps, hasReps {
            let weightText = formatWeight(nextSet.targetWeightKg)
            return String(
                format: String(
                    localized: "watch.bento.setLoadMeta",
                    defaultValue: "Set %lld / %lld · %@ × %lld",
                    comment: "Watch v01 primary card row 2: set ordinal + weight × reps"
                ),
                index64,
                total64,
                weightText,
                Int64(reps)
            )
        }

        if let reps = nextSet.targetReps, hasReps {
            return String(
                format: String(
                    localized: "watch.bento.setRepsMeta",
                    defaultValue: "Set %lld / %lld · %lld reps",
                    comment: "Watch v01 primary card row 2: set ordinal + bodyweight reps"
                ),
                index64,
                total64,
                Int64(reps)
            )
        }

        if hasWeight {
            let weightText = formatWeight(nextSet.targetWeightKg)
            return String(
                format: String(
                    localized: "watch.bento.setWeightMeta",
                    defaultValue: "Set %lld / %lld · %@",
                    comment: "Watch v01 primary card row 2: set ordinal + weight only"
                ),
                index64,
                total64,
                weightText
            )
        }

        return WatchModuleStrings.nextSetProgress(index: nextSet.index, total: nextSet.total)
    }

    /// Primary CTA label for `WatchPrimaryActionModule` (`v01` Tier 4):
    /// - Freeform / nil `nextSet` → `"Log Set"`
    /// - Final set of workout → `"Finish Workout"`
    /// - Active planned set N → `"Complete Set N"`
    static func formatPrimaryActionLabel(for nextSet: WatchNextSetDisplay?) -> String {
        guard let nextSet else {
            return WatchModuleStrings.actionLogSet
        }
        if nextSet.isLastSetOfWorkout {
            return WatchModuleStrings.actionFinish
        }
        return WatchModuleStrings.actionCompleteSetIndexed(nextSet.index)
    }

    /// Semantic `Z1–Z5` zone label (`"Z3 Aerobic"`).
    static func formatZoneSemantic(_ zone: Int) -> String {
        WatchModuleStrings.hrZoneSemantic(zone)
    }

    /// Short `Z1–Z5` zone label (`"Z3"`).
    static func formatZoneShort(_ zone: Int) -> String {
        WatchModuleStrings.hrZoneShort(zone)
    }

    /// Long `Zone 1–5` label (`"Zone 3"`).
    static func formatZoneLong(_ zone: Int) -> String {
        WatchModuleStrings.hrZoneLong(zone)
    }

    /// Average / peak HR summary (`"avg 122 · peak 141"`).
    static func formatAvgPeak(avg: Int, peak: Int) -> String {
        WatchModuleStrings.hrAvgPeak(avg: avg, peak: peak)
    }

    /// Set ordinal (`"Set 2 of 4"`).
    static func formatNextSetProgress(index: Int, total: Int) -> String {
        WatchModuleStrings.nextSetProgress(index: index, total: total)
    }
}

// MARK: - Localized helpers

enum WatchModuleStrings {
    static var hrNotConnected: String {
        String(
            localized: "watch.hr.notConnected",
            defaultValue: "Not Connected",
            comment: "Watch HR pill: sensor/session not connected"
        )
    }
    static var hrCollecting: String {
        String(
            localized: "watch.hr.collecting",
            defaultValue: "Collecting…",
            comment: "Watch HR pill: session active, awaiting first heart rate sample"
        )
    }
    static var hrConnecting: String {
        String(
            localized: "watch.hr.connecting",
            defaultValue: "Connecting",
            comment: "Watch HR pill: legacy connecting copy"
        )
    }
    static var hrHintStart: String {
        String(
            localized: "watch.hr.hint.start",
            defaultValue: "Start a workout to connect HR",
            comment: "Watch HR hero sub-label when not connected"
        )
    }
    static var nextSetLabel: String {
        String(
            localized: "watch.nextSet.label",
            defaultValue: "Next set",
            comment: "Watch next-set block header"
        )
    }
    static var nextSetFreeform: String {
        String(
            localized: "watch.nextSet.freeform",
            defaultValue: "Freeform Workout",
            comment: "Watch exercise card fallback title when in freeform mode"
        )
    }
    static var nextSetNoPlan: String {
        String(
            localized: "watch.nextSet.noplan",
            defaultValue: "No planned sets",
            comment: "Watch next-set block: freeform session body copy"
        )
    }
    static var bentoNoPlanMeta: String {
        String(
            localized: "watch.bento.noPlanMeta",
            defaultValue: "No planned sets · sync on iPhone",
            comment: "Watch v01 primary card row 2 fallback when no planned sets exist"
        )
    }
    static var bentoAllSetsDoneMeta: String {
        String(
            localized: "watch.bento.allSetsDoneMeta",
            defaultValue: "All planned sets completed",
            comment: "Watch v01 primary card row 2 when all planned sets are done"
        )
    }
    static var nextSetLast: String {
        String(
            localized: "watch.nextSet.last",
            defaultValue: "Last set",
            comment: "Watch next-set block header for the final set of the workout"
        )
    }
    static var listHR: String {
        String(
            localized: "watch.list.hr",
            defaultValue: "HR",
            comment: "Watch list preset row label: heart rate"
        )
    }
    static var listNextSet: String {
        String(
            localized: "watch.list.nextSet",
            defaultValue: "Next",
            comment: "Watch list preset row label: next set"
        )
    }
    static var listDuration: String {
        String(
            localized: "watch.list.duration",
            defaultValue: "Duration",
            comment: "Watch list preset row label: elapsed duration"
        )
    }
    static var listAvgPeak: String {
        String(
            localized: "watch.list.avgPeak",
            defaultValue: "Avg / Peak",
            comment: "Watch list preset row label: HR avg/peak"
        )
    }
    static var actionCompleteSet: String {
        String(
            localized: "watch.action.completeSet",
            defaultValue: "Complete Set",
            comment: "Watch primary action: complete current set"
        )
    }
    static func actionCompleteSetIndexed(_ index: Int) -> String {
        String(
            format: String(
                localized: "watch.action.completeSetIndexed",
                defaultValue: "Complete Set %lld",
                comment: "Watch v01 primary CTA: complete set N"
            ),
            Int64(max(1, index))
        )
    }
    static var actionLogSet: String {
        String(
            localized: "watch.action.logSet",
            defaultValue: "Log Set",
            comment: "Watch primary action: log a set in freeform mode"
        )
    }
    static var actionFinish: String {
        String(
            localized: "watch.action.finish",
            defaultValue: "Finish Workout",
            comment: "Watch primary action: finish workout on final set"
        )
    }
    static var saving: String {
        String(
            localized: "watch.saving",
            defaultValue: "Saving workout…",
            comment: "Watch saving overlay"
        )
    }
    static var bpmUnit: String {
        "BPM"
    }

    static func hrZoneSemantic(_ z: Int) -> String {
        let clamped = min(5, max(1, z))
        switch clamped {
        case 1:
            return String(
                localized: "watch.hr.zone1Semantic",
                defaultValue: "Z1 Recovery",
                comment: "Watch Z1 heart rate zone badge (<60% MaxHR)"
            )
        case 2:
            return String(
                localized: "watch.hr.zone2Semantic",
                defaultValue: "Z2 Fat Burn",
                comment: "Watch Z2 heart rate zone badge (60-69% MaxHR)"
            )
        case 3:
            return String(
                localized: "watch.hr.zone3Semantic",
                defaultValue: "Z3 Aerobic",
                comment: "Watch Z3 heart rate zone badge (70-79% MaxHR)"
            )
        case 4:
            return String(
                localized: "watch.hr.zone4Semantic",
                defaultValue: "Z4 Threshold",
                comment: "Watch Z4 heart rate zone badge (80-89% MaxHR)"
            )
        default:
            return String(
                localized: "watch.hr.zone5Semantic",
                defaultValue: "Z5 Max",
                comment: "Watch Z5 heart rate zone badge (>=90% MaxHR)"
            )
        }
    }

    static func hrZoneLong(_ z: Int) -> String {
        String(
            format: String(
                localized: "watch.hr.zone",
                defaultValue: "Zone %lld",
                comment: "Watch HR zone pill long form"
            ),
            Int64(min(5, max(1, z)))
        )
    }

    static func hrZoneShort(_ z: Int) -> String {
        String(
            format: String(
                localized: "watch.hr.zoneShort",
                defaultValue: "Z%lld",
                comment: "Watch HR zone pill compact form"
            ),
            Int64(min(5, max(1, z)))
        )
    }

    static func hrAvgPeak(avg: Int, peak: Int) -> String {
        String(
            format: String(
                localized: "watch.hr.avgPeak",
                defaultValue: "avg %lld · peak %lld",
                comment: "Watch HR avg/peak inline line"
            ),
            Int64(avg),
            Int64(peak)
        )
    }

    static func nextSetProgress(index: Int, total: Int) -> String {
        String(
            format: String(
                localized: "watch.nextSet.progress",
                defaultValue: "Set %lld of %lld",
                comment: "Watch next-set block progress ordinal"
            ),
            Int64(max(0, index)),
            Int64(max(0, total))
        )
    }
}

// MARK: - Zone → Scheme C color/tone

/// Maps an HR zone (1…5) to DesignKit `PillTone` for legacy pill callers.
func watchZoneTone(_ zone: Int) -> PillTone {
    switch zone {
    case 1: return .neutral
    case 2, 3: return .primary
    case 4: return .warning
    default: return .danger
    }
}

/// Maps an HR zone (1…5) to the Pantone Scheme C `Z1–Z5` foreground token.
func watchZoneColor(_ zone: Int, theme: Theme) -> Color {
    theme.heartRateZoneForeground(zone)
}

// MARK: - Tier 1 · Top Safe Band Timer Pill (`v01` Aqua Splash Capsule)

/// Left-aligned Aqua Splash (`theme.watchAccent` `#87CED2`) timer pill with
/// `16%` translucent fill and `45%` 1pt border. Yields the top-right safe
/// area strictly to the watchOS system clock (`design.md` §3 Tier 1 & §6).
public struct WatchTopTimerPillModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let elapsedSeconds: TimeInterval?

    public init(elapsedSeconds: TimeInterval?) {
        self.elapsedSeconds = elapsedSeconds
    }

    public var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { _ in
            let text = WatchWorkoutFormatters.formatElapsed(elapsedSeconds)
            Text(text)
                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchAccent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(theme.watchAccent.opacity(dimmed ? 0.08 : 0.16))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            theme.watchAccent.opacity(dimmed ? 0.24 : 0.45),
                            lineWidth: 1
                        )
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(WatchModuleStrings.listDuration)
                .accessibilityValue(text)
        }
    }
}

// MARK: - Tier 2 · Primary Exercise Basalt Card (`v01` `#141919` Card)

/// Primary `#141919` (`theme.watchCard`) Bento card (`16pt` radius, `10pt`
/// padding, `Color.white.opacity(0.05)` 1pt hairline):
/// - Row 1: Adaptive 2-line exercise name (`15pt` bold, `.lineLimit(2)` +
///   `.minimumScaleFactor(0.82)` + `.fixedSize(horizontal: false, vertical: true)`)
/// - Row 2: Tabular Aqua Splash sets & load line (`11.5pt` bold `.monospacedDigit()`),
///   gracefully falling back when in freeform / all sets completed.
/// - Optional Row 3: Live Aqua Splash rest countdown badge when `restEndsAt > now`.
public struct WatchExerciseBentoCardModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let exerciseName: String?
    let nextSet: WatchNextSetDisplay?
    let progress: WatchProgressDisplay?
    let showDots: Bool
    let restEndsAt: Date?

    public init(
        exerciseName: String?,
        nextSet: WatchNextSetDisplay?,
        progress: WatchProgressDisplay? = nil,
        showDots: Bool = false,
        restEndsAt: Date? = nil
    ) {
        self.exerciseName = exerciseName
        self.nextSet = nextSet
        self.progress = progress
        self.showDots = showDots
        self.restEndsAt = restEndsAt
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(resolvedTitle)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)

            Text(resolvedMeta)
                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText3 : metaColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            if restEndsAt != nil {
                WatchRestCountdownBadgeModule(restEndsAt: restEndsAt)
            }

            if showDots, let nextSet, nextSet.total > 0 {
                WatchSetDotsModule(currentIndex: nextSet.index, total: nextSet.total)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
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
        .accessibilityLabel(resolvedTitle)
        .accessibilityValue(resolvedMeta)
    }

    private var resolvedTitle: String {
        if let nextSet, !nextSet.exerciseName.isEmpty {
            return nextSet.exerciseName
        }
        if let exerciseName, !exerciseName.isEmpty {
            return exerciseName
        }
        return WatchModuleStrings.nextSetFreeform
    }

    private var resolvedMeta: String {
        if let nextSet {
            return WatchWorkoutFormatters.formatBentoSetMeta(nextSet)
        }
        if let progress, progress.totalSetCount > 0, progress.completedSetCount >= progress.totalSetCount {
            return WatchModuleStrings.bentoAllSetsDoneMeta
        }
        return WatchModuleStrings.bentoNoPlanMeta
    }

    private var metaColor: Color {
        nextSet != nil ? theme.watchAccent : theme.watchText2
    }
}

// MARK: - Tier 3 · Secondary Heart Rate & Zone Slot (`v01` `#1E2525` Slot)

/// Explicit red `heart.fill` icon (`theme.heartAlert` `#E63946`). Replaces
/// the legacy pulse circle dot everywhere so BPM digits never suffer from
/// the `.68` decimal point illusion (`design.md` §3 Tier 3 & §6).
public struct WatchHeartIconModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let size: CGFloat

    public init(size: CGFloat = 11.5) {
        self.size = size
    }

    public var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(dimmed ? theme.heartAlert.opacity(0.65) : theme.heartAlert)
            .accessibilityHidden(true)
    }
}

/// Secondary `#1E2525` (`theme.watchSlot`) Heart Rate & Zone slot (`13pt`
/// radius, `horizontal: 8, vertical: 7` padding, `HStack` space-between):
/// - Left: `#E63946` `heart.fill` (`4pt` spacing) + tabular `16.5pt` bold
///   BPM (`#F5F3EE`) + `BPM` unit (`#7D8889`, `9.5pt` bold).
/// - Right: Colored `Z1–Z5` capsule (`theme.heartRateZoneForeground/Background/Border`)
///   or honest status pill (`Collecting…` / `Not Connected`).
public struct WatchHRBentoSlotModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let hr: HRDisplayState
    let showZonePill: Bool
    let averageBPM: Int?
    let peakBPM: Int?
    let showAvgPeak: Bool

    public init(
        hr: HRDisplayState,
        showZonePill: Bool = true,
        averageBPM: Int? = nil,
        peakBPM: Int? = nil,
        showAvgPeak: Bool = false
    ) {
        self.hr = hr
        self.showZonePill = showZonePill
        self.averageBPM = averageBPM
        self.peakBPM = peakBPM
        self.showAvgPeak = showAvgPeak
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 4) {
                leftReadout
                Spacer(minLength: 4)
                rightBadge
            }
            if showAvgPeak, averageBPM != nil || peakBPM != nil {
                WatchHRAvgPeakModule(averageBPM: averageBPM, peakBPM: peakBPM)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(dimmed ? theme.watchCanvas : theme.watchSlot)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    dimmed ? theme.watchTrack : Color.white.opacity(0.04),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var leftReadout: some View {
        switch hr {
        case .connected(let bpm, _):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                WatchHeartIconModule(size: 11.5)
                Text("\(bpm)")
                    .font(.system(size: 17, weight: .bold).monospacedDigit())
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
                WatchHeartIconModule(size: 11.5)
                Text("···")
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(theme.watchText2)
                Text(WatchModuleStrings.bpmUnit)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(theme.watchText3)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchModuleStrings.listHR)
            .accessibilityValue(WatchModuleStrings.hrCollecting)

        case .notConnected:
            HStack(alignment: .center, spacing: 5) {
                WatchHeartIconModule(size: 11.5)
                Text(WatchModuleStrings.listHR)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(theme.watchText2)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var rightBadge: some View {
        switch hr {
        case .connected(_, let zone):
            if showZonePill, let z = zone {
                WatchHRZonePillModule(hr: .connected(bpm: 0, zone: z), variant: .semantic)
            }
        case .connectedNoData:
            WatchHRZonePillModule(hr: .connectedNoData, variant: .semantic)
        case .notConnected:
            WatchHRZonePillModule(hr: .notConnected, variant: .semantic)
        }
    }
}

// MARK: - Secondary Band & Preset Modules (clock · elapsed · sets)

/// 24h clock "HH:MM" for non-default presets if explicitly requested;
/// never placed on the top-right so watchOS system clock stays clear.
public struct WatchClockModule: View {
    @Environment(\.theme) private var theme

    public init() {}

    public var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { context in
            let text = WatchWorkoutFormatters.formatClock(context.date)
            Text(text)
                .font(TypeScale.meta)
                .fontWeight(.semibold)
                .foregroundStyle(theme.watchText2)
                .monospacedDigit()
                .accessibilityLabel(text)
        }
    }
}

/// Elapsed training time module.
public struct WatchElapsedModule: View {
    @Environment(\.theme) private var theme
    let elapsedSeconds: TimeInterval?
    let variant: Variant

    public enum Variant { case band, hero }

    public init(elapsedSeconds: TimeInterval?, variant: Variant = .band) {
        self.elapsedSeconds = elapsedSeconds
        self.variant = variant
    }

    public var body: some View {
        switch variant {
        case .band:
            WatchTopTimerPillModule(elapsedSeconds: elapsedSeconds)
        case .hero:
            TimelineView(.periodic(from: Date(), by: 1)) { _ in
                let text = WatchWorkoutFormatters.formatElapsed(elapsedSeconds)
                Text(text)
                    .font(TypeScale.metricXL)
                    .foregroundStyle(theme.watchText1)
                    .accessibilityLabel(WatchModuleStrings.listDuration)
                    .accessibilityValue(text)
            }
        }
    }
}

/// Total-sets progress badge ("6/12").
public struct WatchSetsBandModule: View {
    @Environment(\.theme) private var theme
    let progress: WatchProgressDisplay?

    public init(progress: WatchProgressDisplay?) {
        self.progress = progress
    }

    public var body: some View {
        let text = WatchWorkoutFormatters.formatSetsBand(progress)
        Label(text, systemImage: "circle.lefthalf.filled")
            .font(TypeScale.meta.monospacedDigit())
            .foregroundStyle(theme.watchText2)
            .labelStyle(.titleAndIcon)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                String(
                    localized: "watch.a11y.setsProgress",
                    defaultValue: "Sets progress",
                    comment: "Watch band a11y label for sets progress module"
                )
            )
            .accessibilityValue(text)
    }
}

// MARK: - Heart-rate modules (Preset-shared, zero leading dot)

/// HR number rendered in tabular digits. Never preceded by a circle dot.
public struct WatchHRNumberModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let hr: HRDisplayState
    let font: Font

    public init(hr: HRDisplayState, font: Font = TypeScale.metricXL) {
        self.hr = hr
        self.font = font
    }

    public var body: some View {
        switch hr {
        case .connected(let bpm, _):
            Text("\(bpm)")
                .font(font.monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                .accessibilityLabel(WatchModuleStrings.listHR)
                .accessibilityValue("\(bpm) \(WatchModuleStrings.bpmUnit)")
        case .connectedNoData:
            Text("···")
                .font(font.monospacedDigit())
                .foregroundStyle(theme.watchText3)
                .accessibilityLabel(WatchModuleStrings.listHR)
                .accessibilityValue(WatchModuleStrings.hrCollecting)
        case .notConnected:
            EmptyView()
        }
    }
}

/// Scheme C `Z1–Z5` Heart Rate Zone capsule (`design.md` §2.4 & §3 Tier 3).
/// Uses `theme.heartRateZoneForeground/Background/Border` tokens and
/// renders honest status pills (`Collecting…` / `Not Connected`) when no
/// live sample has arrived.
public struct WatchHRZonePillModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let hr: HRDisplayState
    let variant: Variant

    public enum Variant {
        case semantic
        case long
        case short
    }

    public init(hr: HRDisplayState, variant: Variant = .semantic) {
        self.hr = hr
        self.variant = variant
    }

    public var body: some View {
        switch hr {
        case .connected(_, let zone):
            if let z = zone {
                let text = zoneText(for: z)
                Text(text)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(
                        dimmed ? theme.watchText2 : theme.heartRateZoneForeground(z)
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(
                                dimmed
                                    ? Color.clear
                                    : theme.heartRateZoneBackground(z)
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                dimmed
                                    ? theme.watchTrack
                                    : theme.heartRateZoneBorder(z),
                                lineWidth: 1
                            )
                    )
                    .accessibilityLabel(WatchModuleStrings.hrZoneSemantic(z))
            } else {
                EmptyView()
            }

        case .connectedNoData:
            Text(WatchModuleStrings.hrCollecting)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(dimmed ? theme.watchText2 : theme.watchAccent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(dimmed ? Color.clear : theme.watchAccent.opacity(0.14))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            dimmed ? theme.watchTrack : theme.watchAccent.opacity(0.36),
                            lineWidth: 1
                        )
                )
                .accessibilityLabel(WatchModuleStrings.hrCollecting)

        case .notConnected:
            Text(WatchModuleStrings.hrNotConnected)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(theme.watchText2)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(dimmed ? Color.clear : theme.watchTrack.opacity(0.65))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(theme.watchTrack, lineWidth: 1)
                )
                .accessibilityLabel(WatchModuleStrings.hrNotConnected)
        }
    }

    private func zoneText(for z: Int) -> String {
        switch variant {
        case .semantic:
            return WatchModuleStrings.hrZoneSemantic(z)
        case .long:
            return WatchModuleStrings.hrZoneLong(z)
        case .short:
            return WatchModuleStrings.hrZoneShort(z)
        }
    }
}

/// Avg/peak inline line (`"avg 122 · peak 141"`).
public struct WatchHRAvgPeakModule: View {
    @Environment(\.theme) private var theme
    let averageBPM: Int?
    let peakBPM: Int?

    public init(averageBPM: Int?, peakBPM: Int?) {
        self.averageBPM = averageBPM
        self.peakBPM = peakBPM
    }

    public var body: some View {
        let text = displayText
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(theme.watchText3)
            .lineLimit(1)
            .accessibilityLabel(WatchModuleStrings.listAvgPeak)
            .accessibilityValue(text)
    }

    private var displayText: String {
        if let avg = averageBPM, let peak = peakBPM {
            return WatchModuleStrings.hrAvgPeak(avg: avg, peak: peak)
        }
        let avg = averageBPM.map { String($0) } ?? "—"
        let peak = peakBPM.map { String($0) } ?? "—"
        return String(
            format: String(
                localized: "watch.hr.avgPeakPlaceholder",
                defaultValue: "avg %@ · peak %@",
                comment: "Watch HR avg/peak placeholder form when either value is nil"
            ),
            avg,
            peak
        )
    }
}

/// Full HR hero row using `#E63946` `heart.fill` (never a leading dot).
public struct WatchHRHeroModule: View {
    @Environment(\.theme) private var theme
    let hr: HRDisplayState
    let font: Font

    public init(hr: HRDisplayState, font: Font = TypeScale.metricXL) {
        self.hr = hr
        self.font = font
    }

    public var body: some View {
        if case .notConnected = hr {
            VStack(alignment: .leading, spacing: 4) {
                WatchHRZonePillModule(hr: .notConnected, variant: .semantic)
                Text(WatchModuleStrings.hrHintStart)
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.watchText3)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    WatchHeartIconModule(size: 14)
                    WatchHRNumberModule(hr: hr, font: font)
                }
                Text(WatchModuleStrings.bpmUnit)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.watchText3)
                    .padding(.leading, 18)
            }
        }
    }
}

/// Centered oversized HR hero for the `hrFocus` preset (`#141919` basalt card,
/// red `heart.fill`, Z1–Z5 semantic pill).
public struct WatchHRHeroCenteredModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let hr: HRDisplayState
    let showZonePill: Bool
    let averageBPM: Int?
    let peakBPM: Int?

    public init(
        hr: HRDisplayState,
        showZonePill: Bool = true,
        averageBPM: Int? = nil,
        peakBPM: Int? = nil
    ) {
        self.hr = hr
        self.showZonePill = showZonePill
        self.averageBPM = averageBPM
        self.peakBPM = peakBPM
    }

    public var body: some View {
        Group {
            if case .notConnected = hr {
                VStack(spacing: 6) {
                    WatchHRZonePillModule(hr: .notConnected, variant: .semantic)
                    Text(WatchModuleStrings.hrHintStart)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.watchText3)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        WatchHeartIconModule(size: 15)
                        WatchHRNumberModule(
                            hr: hr,
                            font: .system(size: 38, weight: .bold).monospacedDigit()
                        )
                        Text(WatchModuleStrings.bpmUnit)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(theme.watchText3)
                    }
                    HStack(spacing: 6) {
                        if showZonePill {
                            WatchHRZonePillModule(hr: hr, variant: .semantic)
                        }
                        if averageBPM != nil || peakBPM != nil {
                            WatchHRAvgPeakModule(averageBPM: averageBPM, peakBPM: peakBPM)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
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
}

/// Compact band-row HR chip for `nextFocus` preset — keeps top-right empty
/// for the watchOS system clock (`design.md` §6).
public struct WatchHRBandChipModule: View {
    @Environment(\.theme) private var theme
    let hr: HRDisplayState
    let elapsedSeconds: TimeInterval?
    let showZonePill: Bool
    let showElapsed: Bool

    public init(
        hr: HRDisplayState,
        elapsedSeconds: TimeInterval? = nil,
        showZonePill: Bool = true,
        showElapsed: Bool = true
    ) {
        self.hr = hr
        self.elapsedSeconds = elapsedSeconds
        self.showZonePill = showZonePill
        self.showElapsed = showElapsed
    }

    public var body: some View {
        HStack(spacing: 6) {
            if showElapsed {
                WatchTopTimerPillModule(elapsedSeconds: elapsedSeconds)
            }
            if case .notConnected = hr {
                WatchHRZonePillModule(hr: .notConnected, variant: .short)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    WatchHeartIconModule(size: 10.5)
                    WatchHRNumberModule(
                        hr: hr,
                        font: .system(size: 14, weight: .bold).monospacedDigit()
                    )
                    if showZonePill {
                        WatchHRZonePillModule(hr: hr, variant: .short)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Next-set modules

/// Set-progress dot rail (capped to fit compact watch width without overflow).
public struct WatchSetDotsModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let currentIndex: Int
    let total: Int

    private static let maxVisibleDots = 8

    public init(currentIndex: Int, total: Int) {
        self.currentIndex = currentIndex
        self.total = total
    }

    public var body: some View {
        let clampedTotal = max(total, 1)
        let dotCount = min(clampedTotal, Self.maxVisibleDots)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(1...dotCount, id: \.self) { i in
                    Circle()
                        .fill(fill(for: i))
                        .frame(width: 6, height: 6)
                        .overlay(
                            Circle()
                                .stroke(
                                    theme.watchAccent.opacity(i == currentIndex && !dimmed ? 0.35 : 0),
                                    lineWidth: 2
                                )
                        )
                }
            }
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(
                localized: "watch.a11y.setDots",
                defaultValue: "Set dots",
                comment: "Watch next-set a11y label for the set dots array"
            )
        )
        .accessibilityValue(
            WatchModuleStrings.nextSetProgress(index: currentIndex, total: clampedTotal)
        )
    }

    private func fill(for i: Int) -> Color {
        if dimmed {
            return i <= currentIndex ? theme.watchText3 : theme.watchTrack
        }
        if i <= currentIndex {
            return theme.watchAccent
        }
        return theme.watchTrack
    }
}

/// Next-set block used by secondary presets (`hrFocus` / `nextFocus`).
public struct WatchNextSetBlockModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let nextSet: WatchNextSetDisplay?
    let showDots: Bool
    let variant: Variant

    public enum Variant { case regular, hero }

    public init(
        nextSet: WatchNextSetDisplay?,
        showDots: Bool = true,
        variant: Variant = .regular
    ) {
        self.nextSet = nextSet
        self.showDots = showDots
        self.variant = variant
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: variant == .hero ? 6 : 4) {
            if let s = nextSet {
                if variant == .hero {
                    heroBody(for: s)
                } else {
                    regularBody(for: s)
                }
                if showDots {
                    WatchSetDotsModule(currentIndex: s.index, total: s.total)
                }
            } else {
                Text(WatchModuleStrings.nextSetFreeform)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(dimmed ? theme.watchText2 : theme.watchText1)
                Text(WatchModuleStrings.bentoNoPlanMeta)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.watchText3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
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
        .accessibilityElement(children: .contain)
    }

    private func heroBody(for s: WatchNextSetDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.exerciseName)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(nsText1)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)
            Text(WatchWorkoutFormatters.formatBentoSetMeta(s))
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText3 : theme.watchAccent)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    private func regularBody(for s: WatchNextSetDisplay) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(s.exerciseName)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(nsText1)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .fixedSize(horizontal: false, vertical: true)
            Text(WatchWorkoutFormatters.formatBentoSetMeta(s))
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(dimmed ? theme.watchText3 : theme.watchAccent)
                .lineLimit(1)
        }
    }

    private var nsText1: Color {
        dimmed ? theme.watchText2 : theme.watchText1
    }
}

// MARK: - List preset rows

private struct WatchListRow: View {
    @Environment(\.theme) private var theme
    let label: String
    let value: String
    let tint: Color?
    var leadingHeart: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(theme.watchText3)
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if leadingHeart {
                    WatchHeartIconModule(size: 10)
                }
                Text(value)
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(tint ?? theme.watchText1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.vertical, 5)
        .overlay(
            Rectangle()
                .fill(theme.watchTrack)
                .frame(height: 1),
            alignment: .bottom
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

public struct WatchListHRRow: View {
    @Environment(\.theme) private var theme
    let hr: HRDisplayState

    public init(hr: HRDisplayState) {
        self.hr = hr
    }

    public var body: some View {
        WatchListRow(
            label: WatchModuleStrings.listHR,
            value: valueText,
            tint: tint,
            leadingHeart: true
        )
    }

    private var valueText: String {
        switch hr {
        case .connected(let bpm, let zone):
            if let z = zone {
                return "\(bpm) · \(WatchModuleStrings.hrZoneShort(z))"
            }
            return "\(bpm)"
        case .connectedNoData:
            return WatchModuleStrings.hrCollecting
        case .notConnected:
            return WatchModuleStrings.hrNotConnected
        }
    }

    private var tint: Color? {
        if case .connected(_, let zone) = hr, let z = zone {
            return watchZoneColor(z, theme: theme)
        }
        return theme.watchText2
    }
}

public struct WatchListNextSetRow: View {
    @Environment(\.theme) private var theme
    let nextSet: WatchNextSetDisplay?

    public init(nextSet: WatchNextSetDisplay?) {
        self.nextSet = nextSet
    }

    public var body: some View {
        WatchListRow(
            label: WatchModuleStrings.listNextSet,
            value: valueText,
            tint: nextSet != nil ? theme.watchAccent : theme.watchText2
        )
    }

    private var valueText: String {
        guard let s = nextSet else {
            return WatchModuleStrings.nextSetFreeform
        }
        let target = WatchWorkoutFormatters.formatSetTarget(
            reps: s.targetReps,
            weightKg: s.targetWeightKg
        )
        return "\(s.exerciseName) · \(target)"
    }
}

public struct WatchListDurationRow: View {
    @Environment(\.theme) private var theme
    let elapsedSeconds: TimeInterval?

    public init(elapsedSeconds: TimeInterval?) {
        self.elapsedSeconds = elapsedSeconds
    }

    public var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { _ in
            WatchListRow(
                label: WatchModuleStrings.listDuration,
                value: WatchWorkoutFormatters.formatElapsed(elapsedSeconds),
                tint: theme.watchAccent
            )
        }
    }
}

public struct WatchListAvgPeakRow: View {
    let averageBPM: Int?
    let peakBPM: Int?

    public init(averageBPM: Int?, peakBPM: Int?) {
        self.averageBPM = averageBPM
        self.peakBPM = peakBPM
    }

    public var body: some View {
        let avg = averageBPM.map { String($0) } ?? "—"
        let peak = peakBPM.map { String($0) } ?? "—"
        return WatchListRow(
            label: WatchModuleStrings.listAvgPeak,
            value: "\(avg) / \(peak)",
            tint: nil
        )
    }
}

// MARK: - Tier 4 · Inset Lagoon Primary CTA (`v01` `#0B7275` Capsule)

/// Locked-bottom primary CTA (`design.md` §3 Tier 4):
/// - Outer horizontal inset (`padding(.horizontal, 6)` + `padding(.bottom, 2)`)
///   protects against 41/42/45/46/49mm curved OLED bezel corner clipping.
/// - Solid Lagoon Deep capsule (`theme.interactiveFill` `#0B7275`, minHeight 38pt)
///   with pure white foreground (`theme.onInteractiveFill` `#FFFFFF`, 5.71:1 AA).
/// - Leading checkmark + localized CTA (`✓ Complete Set N` / `✓ Finish Workout` /
///   `✓ Log Set`).
/// - Under AOD (`isLuminanceReduced`), switches to a quiet outlined capsule.
public struct WatchPrimaryActionModule: View {
    @Environment(\.theme) private var theme
    @Environment(\.isLuminanceReduced) private var dimmed
    let nextSet: WatchNextSetDisplay?
    let onCompleteSet: () -> Void
    let onFinish: () -> Void
    let onLogSet: () -> Void

    public init(
        nextSet: WatchNextSetDisplay?,
        onCompleteSet: @escaping () -> Void = {},
        onFinish: @escaping () -> Void = {},
        onLogSet: @escaping () -> Void = {}
    ) {
        self.nextSet = nextSet
        self.onCompleteSet = onCompleteSet
        self.onFinish = onFinish
        self.onLogSet = onLogSet
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11.5, weight: .heavy))
                    .accessibilityHidden(true)
                Text(label)
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(dimmed ? theme.watchText2 : theme.onInteractiveFill)
        .background(
            Capsule()
                .fill(dimmed ? Color.clear : theme.interactiveFill)
                .overlay(
                    Capsule()
                        .strokeBorder(
                            dimmed ? theme.watchTrack : Color.white.opacity(0.18),
                            lineWidth: dimmed ? 1.2 : 0.75
                        )
                )
        )
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }

    private var label: String {
        WatchWorkoutFormatters.formatPrimaryActionLabel(for: nextSet)
    }

    private func action() {
        if nextSet == nil {
            onLogSet()
        } else if nextSet?.isLastSetOfWorkout == true {
            onFinish()
        } else {
            onCompleteSet()
        }
    }
}

// MARK: - Saving overlay

/// Full-screen `"Saving workout…"` overlay for `WorkoutSavingState.saving`.
public struct WatchSavingOverlayModule: View {
    @Environment(\.theme) private var theme

    public init() {}

    public var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .tint(theme.watchAccent)
            Text(WatchModuleStrings.saving)
                .font(TypeScale.meta)
                .foregroundStyle(theme.watchText2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.watchCanvas)
        .accessibilityLabel(WatchModuleStrings.saving)
    }
}

// MARK: - Previews

#Preview("v01 Exercise Bento Card — active") {
    WatchExerciseBentoCardModule(
        exerciseName: "Dumbbell Lateral Raise",
        nextSet: WatchNextSetDisplay(
            id: UUID(),
            index: 2,
            total: 4,
            exerciseName: "Dumbbell Lateral Raise",
            targetReps: 12,
            targetWeightKg: 15,
            isLastSetOfWorkout: false
        )
    )
    .padding(8)
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("v01 HR Bento Slot — Zone 3") {
    WatchHRBentoSlotModule(hr: .connected(bpm: 132, zone: 3))
        .padding(8)
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("v01 HR Bento Slot — collecting & disconnected") {
    VStack(spacing: 8) {
        WatchHRBentoSlotModule(hr: .connectedNoData)
        WatchHRBentoSlotModule(hr: .notConnected)
    }
    .padding(8)
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Primary action — complete / finish / freeform") {
    VStack(spacing: 8) {
        WatchPrimaryActionModule(
            nextSet: WatchNextSetDisplay(
                id: UUID(),
                index: 2,
                total: 4,
                exerciseName: "Squat",
                targetReps: 8,
                targetWeightKg: 60,
                isLastSetOfWorkout: false
            )
        )
        WatchPrimaryActionModule(
            nextSet: WatchNextSetDisplay(
                id: UUID(),
                index: 4,
                total: 4,
                exerciseName: "Squat",
                targetReps: 8,
                targetWeightKg: 60,
                isLastSetOfWorkout: true
            )
        )
        WatchPrimaryActionModule(nextSet: nil)
    }
    .padding(8)
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}
