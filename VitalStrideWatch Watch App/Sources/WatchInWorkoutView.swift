import DesignKit
import HealthKitService
import SwiftUI

// MARK: - WatchInWorkoutView
//
// Composes the `v01 · Dual-Layer Basalt Bento` default (`fullInfo`) and
// the three companion presets (`hrFocus`, `list`, `nextFocus`) from the
// Pantone 2027 Scheme C ("Poolside Play") modules in
// `WatchWorkoutModules.swift` and the merged display state produced by
// `WatchWorkoutViewModel`.
//
// Design & Safety Contract (`design.md` §3 & §6):
//   * One screen, no vertical scroll. Primary Lagoon CTA locked bottom
//     with horizontal + bottom inset (`padding(.horizontal, 6)` +
//     `padding(.bottom, 2)`) to avoid curved OLED bezel corner clipping.
//   * Top-Right Safe-Area Clearance: NEVER render a custom clock or sets
//     badge on the top-right (`topRightCustomClockOrSetsBadge == 0`) so
//     the watchOS system clock is 100% unobstructed.
//   * Dual-Layer Basalt Bento (`v01` / `.fullInfo`):
//       - Tier 1: Left-aligned Aqua Splash timer pill (`#87CED2`)
//       - Tier 2: `#141919` (`watchCard`) primary exercise Bento card
//       - Tier 3: `#1E2525` (`watchSlot`) heart rate (`#E63946`
//         `heart.fill`) + live `Z1–Z5` zone capsule slot
//       - Tier 4: Inset `#0B7275` (`interactiveFill`) Lagoon CTA capsule
//   * AOD (`@Environment(\.isLuminanceReduced)`) and Reduce Motion:
//     dimmed surfaces and zero flashing animations.
//   * Privacy §I: zero health values in logs.

struct WatchInWorkoutView: View {
    @ObservedObject var viewModel: WatchWorkoutViewModel
    var onSessionEnded: @MainActor () -> Void = {}

    @State private var horizontalTab: WatchHorizontalTab = .workout
    @State private var verticalPage: WatchVerticalPage = .currentSet

    var body: some View {
        WatchDualAxisWorkoutView(
            display: viewModel.display,
            horizontalTab: $horizontalTab,
            verticalPage: $verticalPage,
            onCompleteSet: { viewModel.sendCompleteSet() },
            onTogglePauseResume: { viewModel.togglePauseResume() },
            onConfirmEndAndSave: {
                let notifyEnded = onSessionEnded
                viewModel.endAndSaveWorkout(onEnded: notifyEnded)
            }
        )
        .onAppear {
            viewModel.onRemoteSessionEnded = onSessionEnded
        }
    }
}

/// Dual-axis watchOS workout container:
/// - Outer horizontal `TabView`: leading anti-mis-touch Controls page
///   (`.controls = 0`) + main workout column (`.workout = 1`, default).
/// - Inner vertical `TabView` (`.tabViewStyle(.verticalPage)`):
///   Page 1 Current Set & Rest Countdown, Page 2 Z1–Z5 Spectrum & Active kcal,
///   Page 3 Total Progress Ring & Up Next.
struct WatchDualAxisWorkoutView: View {
    @Environment(\.theme) private var theme
    let display: WatchWorkoutDisplayState
    @Binding var horizontalTab: WatchHorizontalTab
    @Binding var verticalPage: WatchVerticalPage
    var onCompleteSet: () -> Void = {}
    var onTogglePauseResume: () -> Void = {}
    var onConfirmEndAndSave: () -> Void = {}

    var body: some View {
        if display.saving == .saving {
            WatchSavingOverlayModule()
        } else {
            TabView(selection: $horizontalTab) {
                WatchControlsPageModule(
                    isPaused: display.isPaused,
                    isSaving: display.saving == .saving,
                    onTogglePauseResume: onTogglePauseResume,
                    onConfirmEndAndSave: onConfirmEndAndSave
                )
                .tag(WatchHorizontalTab.controls)

                verticalWorkoutPages
                    .tag(WatchHorizontalTab.workout)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(theme.watchCanvas)
        }
    }

    private var verticalWorkoutPages: some View {
        TabView(selection: $verticalPage) {
            WatchInWorkoutCore(
                display: display,
                onCompleteSet: onCompleteSet
            )
            .tag(WatchVerticalPage.currentSet)

            WatchHRMetabolicPageModule(
                hr: display.hr,
                averageBPM: display.averageBPM,
                peakBPM: display.peakBPM,
                activeEnergyKcal: display.activeEnergyKcal
            )
            .tag(WatchVerticalPage.hrMetabolic)

            WatchProgressUpNextPageModule(
                progress: display.progress,
                nextExerciseName: display.nextExerciseName,
                nextExerciseSummary: display.nextExerciseSummary
            )
            .tag(WatchVerticalPage.progressUpNext)
        }
        .tabViewStyle(.verticalPage)
    }
}

/// Value-driven inner composer — pure view over `WatchWorkoutDisplayState`.
struct WatchInWorkoutCore: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let display: WatchWorkoutDisplayState
    var onCompleteSet: () -> Void = {}

    var body: some View {
        content
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(theme.watchCanvas)
            .foregroundStyle(theme.watchText1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.2),
                value: display.config
            )
    }

    @ViewBuilder
    private var content: some View {
        if display.saving == .saving {
            WatchSavingOverlayModule()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                presetTiers
                Spacer(minLength: 3)
                WatchPrimaryActionModule(
                    nextSet: display.nextSet,
                    onCompleteSet: onCompleteSet,
                    onFinish: onCompleteSet,
                    onLogSet: onCompleteSet
                )
            }
        }
    }

    @ViewBuilder
    private var presetTiers: some View {
        switch display.config.preset {
        case .fullInfo:
            fullInfoTiers
        case .hrFocus:
            hrFocusTiers
        case .list:
            listTiers
        case .nextFocus:
            nextFocusTiers
        }
    }

    // MARK: - A. fullInfo (`v01 · Dual-Layer Basalt Bento` — DEFAULT)

    @ViewBuilder
    private var fullInfoTiers: some View {
        // Tier 1 · Top Safe Band: left-aligned Aqua Splash timer pill ONLY;
        // strictly yields top-right to watchOS system clock (`design.md` §3.1 & §6).
        topSafeTimerBand
        Spacer(minLength: 4)

        // Tier 2 · Primary `#141919` Exercise Basalt Bento Card
        if display.config.enabledModules.contains(.nextSet) {
            WatchExerciseBentoCardModule(
                exerciseName: display.currentExerciseName,
                nextSet: display.nextSet,
                progress: display.progress,
                showDots: false,
                restEndsAt: display.restEndsAt
            )
            Spacer(minLength: 4)
        }

        // Tier 3 · Secondary `#1E2525` Heart Rate & Z1–Z5 Zone Slot
        WatchHRBentoSlotModule(
            hr: display.hr,
            showZonePill: display.config.enabledModules.contains(.hrZone),
            averageBPM: display.averageBPM,
            peakBPM: display.peakBPM,
            showAvgPeak: false
        )
    }

    // MARK: - B. hrFocus — Oversized HR Basalt Card

    @ViewBuilder
    private var hrFocusTiers: some View {
        topSafeTimerBand
        WatchHRHeroCenteredModule(
            hr: display.hr,
            showZonePill: display.config.enabledModules.contains(.hrZone),
            averageBPM: display.config.enabledModules.contains(.hrAvgPeak) ? display.averageBPM : nil,
            peakBPM: display.config.enabledModules.contains(.hrAvgPeak) ? display.peakBPM : nil
        )
        if display.config.enabledModules.contains(.nextSet) {
            WatchNextSetBlockModule(
                nextSet: display.nextSet,
                showDots: display.config.enabledModules.contains(.setDots),
                variant: .regular
            )
        }
    }

    // MARK: - C. list — Compact Basalt Labeled Rows

    @ViewBuilder
    private var listTiers: some View {
        topSafeTimerBand
        VStack(spacing: 0) {
            WatchListHRRow(hr: display.hr)
            if display.config.enabledModules.contains(.nextSet) {
                WatchListNextSetRow(nextSet: display.nextSet)
            }
            if display.config.enabledModules.contains(.elapsed) {
                WatchListDurationRow(elapsedSeconds: display.elapsedSeconds)
            }
            if display.config.enabledModules.contains(.hrAvgPeak) {
                WatchListAvgPeakRow(
                    averageBPM: display.averageBPM,
                    peakBPM: display.peakBPM
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(theme.watchCard)
        )
    }

    // MARK: - D. nextFocus — Top HR Chip + Exercise Bento Hero

    @ViewBuilder
    private var nextFocusTiers: some View {
        WatchHRBandChipModule(
            hr: display.hr,
            elapsedSeconds: display.elapsedSeconds,
            showZonePill: display.config.enabledModules.contains(.hrZone),
            showElapsed: display.config.enabledModules.contains(.elapsed)
        )
        if display.config.enabledModules.contains(.nextSet) {
            WatchNextSetBlockModule(
                nextSet: display.nextSet,
                showDots: display.config.enabledModules.contains(.setDots),
                variant: .hero
            )
        }
    }

    // MARK: - Top Safe Band (strictly yields top-right to watchOS system clock)

    @ViewBuilder
    private var topSafeTimerBand: some View {
        if display.config.enabledModules.contains(.elapsed) || display.isPaused {
            HStack(spacing: 4) {
                if display.config.enabledModules.contains(.elapsed) {
                    WatchTopTimerPillModule(elapsedSeconds: display.elapsedSeconds)
                }
                if display.isPaused {
                    WatchPausedStatusPillModule()
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 2)
        }
    }
}

// MARK: - Preview harness

#if DEBUG
enum WatchInWorkoutViewPreview {
    static let sampleNextSet = WatchNextSetDisplay(
        id: UUID(),
        index: 2,
        total: 4,
        exerciseName: "Dumbbell Lateral Raise",
        targetReps: 12,
        targetWeightKg: 15,
        isLastSetOfWorkout: false
    )

    static let toggleableModules: [WatchScreenConfig.Module] = [
        .clock, .elapsed, .setsTotal, .hrZone, .hrAvgPeak, .nextSet, .setDots
    ]

    static let lockedModules: Set<WatchScreenConfig.Module> = [.heartRate, .primaryAction]

    static func makeState(
        preset: WatchScreenConfig.Preset,
        enabled: Set<WatchScreenConfig.Module>? = nil,
        hr: HRDisplayState = .connected(bpm: 132, zone: 3),
        nextSet: WatchNextSetDisplay? = sampleNextSet,
        elapsed: TimeInterval? = 765,
        setsDone: Int = 1,
        setsTotal: Int = 4,
        avg: Int? = 122,
        peak: Int? = 141,
        activeEnergyKcal: Int? = 246,
        isPaused: Bool = false,
        restEndsAt: Date? = nil,
        nextExerciseName: String? = "Incline Dumbbell Press",
        nextExerciseSummary: String? = "4 sets · 24 kg × 10",
        saving: WorkoutSavingState = .idle,
        connection: WatchConnectionState = .reachable
    ) -> WatchWorkoutDisplayState {
        let modules = enabled ?? Set(WatchScreenConfig.Module.allCases)
        let config = WatchScreenConfig(
            preset: preset,
            enabledModules: modules,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        return WatchWorkoutDisplayState(
            config: config,
            hr: hr,
            elapsedSeconds: elapsed,
            progress: WatchProgressDisplay(
                completedSetCount: setsDone,
                totalSetCount: setsTotal
            ),
            currentExerciseName: nextSet?.exerciseName,
            nextSet: nextSet,
            averageBPM: avg,
            peakBPM: peak,
            activeEnergyKcal: activeEnergyKcal,
            isPaused: isPaused,
            restEndsAt: restEndsAt,
            nextExerciseName: nextExerciseName,
            nextExerciseSummary: nextExerciseSummary,
            connection: connection,
            saving: saving
        )
    }

    struct Fixture: Identifiable {
        let id: String
        let preset: WatchScreenConfig.Preset
        let enabled: Set<WatchScreenConfig.Module>
    }

    static func allOnFixtures() -> [Fixture] {
        WatchScreenConfig.Preset.allCases.map { preset in
            Fixture(
                id: "\(preset.rawValue) · all",
                preset: preset,
                enabled: Set(WatchScreenConfig.Module.allCases)
            )
        }
    }

    static func lockedOnlyFixtures() -> [Fixture] {
        WatchScreenConfig.Preset.allCases.map { preset in
            Fixture(
                id: "\(preset.rawValue) · locked only",
                preset: preset,
                enabled: lockedModules
            )
        }
    }

    static func singleToggleOffFixtures() -> [Fixture] {
        var out: [Fixture] = []
        for preset in WatchScreenConfig.Preset.allCases {
            for turnedOff in toggleableModules {
                let enabled = Set(WatchScreenConfig.Module.allCases).subtracting([turnedOff])
                out.append(
                    Fixture(
                        id: "\(preset.rawValue) · no \(turnedOff.rawValue)",
                        preset: preset,
                        enabled: enabled
                    )
                )
            }
        }
        return out
    }

    static func allToggleCombinationsFixtures() -> [Fixture] {
        var out: [Fixture] = []
        out.reserveCapacity(WatchScreenConfig.Preset.allCases.count * (1 << toggleableModules.count))
        for preset in WatchScreenConfig.Preset.allCases {
            for mask in 0..<(1 << toggleableModules.count) {
                var enabled = lockedModules
                var flags: [String] = []
                for (bitIndex, module) in toggleableModules.enumerated() {
                    if (mask >> bitIndex) & 1 == 1 {
                        enabled.insert(module)
                        flags.append(String(module.rawValue.prefix(2)))
                    }
                }
                let bits = String(mask, radix: 2)
                let padded = String(repeating: "0", count: toggleableModules.count - bits.count) + bits
                let label = flags.isEmpty ? "locked only" : flags.joined(separator: "+")
                out.append(
                    Fixture(
                        id: "\(preset.rawValue) · \(padded) · \(label)",
                        preset: preset,
                        enabled: enabled
                    )
                )
            }
        }
        return out
    }
}

private struct WatchMatrixStrip: View {
    let title: String
    let fixtures: [WatchInWorkoutViewPreview.Fixture]
    var hr: HRDisplayState = .connected(bpm: 132, zone: 3)
    var nextSet: WatchNextSetDisplay? = WatchInWorkoutViewPreview.sampleNextSet
    var saving: WorkoutSavingState = .idle
    var connection: WatchConnectionState = .reachable

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.caption.bold())
                    .padding(.horizontal, 4)
                ForEach(fixtures) { fixture in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(fixture.id)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        WatchInWorkoutCore(
                            display: WatchInWorkoutViewPreview.makeState(
                                preset: fixture.preset,
                                enabled: fixture.enabled,
                                hr: hr,
                                nextSet: nextSet,
                                saving: saving,
                                connection: connection
                            )
                        )
                        .border(Color.gray.opacity(0.3), width: 0.5)
                    }
                }
            }
            .padding(8)
        }
    }
}

// MARK: Per-preset single-viewport previews

#Preview("v01 · fullInfo (Basalt Bento default)") {
    WatchInWorkoutCore(display: WatchInWorkoutViewPreview.makeState(preset: .fullInfo))
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("B · hrFocus (default)") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(
            preset: .hrFocus,
            enabled: [.elapsed, .setsTotal, .hrZone, .hrAvgPeak, .heartRate, .primaryAction]
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("C · list (default)") {
    WatchInWorkoutCore(display: WatchInWorkoutViewPreview.makeState(preset: .list))
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("D · nextFocus (default)") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(
            preset: .nextFocus,
            enabled: [.elapsed, .hrZone, .setDots, .nextSet, .heartRate, .primaryAction]
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("HR — not connected · freeform") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(
            preset: .fullInfo,
            hr: .notConnected,
            nextSet: nil,
            elapsed: 0,
            setsDone: 0,
            setsTotal: 0,
            avg: nil,
            peak: nil,
            connection: .unreachable
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("HR — collecting") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(
            preset: .fullInfo,
            hr: .connectedNoData,
            avg: nil,
            peak: nil
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Last set of workout (Z5)") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(
            preset: .fullInfo,
            hr: .connected(bpm: 176, zone: 5),
            nextSet: WatchNextSetDisplay(
                id: UUID(),
                index: 4,
                total: 4,
                exerciseName: "Deadlift",
                targetReps: 5,
                targetWeightKg: 100,
                isLastSetOfWorkout: true
            ),
            setsDone: 3,
            setsTotal: 4
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Session saving") {
    WatchInWorkoutCore(
        display: WatchInWorkoutViewPreview.makeState(preset: .fullInfo, saving: .saving)
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Matrix — all toggles ON (4 presets)") {
    WatchMatrixStrip(
        title: "All toggles ON",
        fixtures: WatchInWorkoutViewPreview.allOnFixtures()
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Matrix — locked-only (4 presets)") {
    WatchMatrixStrip(
        title: "Locked-only (HR + action)",
        fixtures: WatchInWorkoutViewPreview.lockedOnlyFixtures()
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}
#endif
