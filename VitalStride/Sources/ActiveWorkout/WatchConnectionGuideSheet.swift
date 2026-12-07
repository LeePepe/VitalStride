import DesignKit
import HealthKitService
import SwiftUI

/// Live `Z1–Z5` heart rate zone tier (`1...5`) derived via `HeartRateZoneCalculator`.
///
/// Mirrors `HealthKitService.HeartRateZone` (`z1 = 1 ... z5 = 5`) cleanly inside
/// the `VitalStride` app module without colliding with the pre-existing history
/// `VitalStride.HeartRateZone` struct or the `HealthKitService` class name.
enum WorkoutHeartRateZone: Int, CaseIterable, Sendable, Equatable {
    case z1 = 1
    case z2 = 2
    case z3 = 3
    case z4 = 4
    case z5 = 5
}

// MARK: - HeartRateZoneDisplay

/// Shared iOS presentation and zone resolution helper for `Z1–Z5` heart rate badges.
///
/// Privacy (Constitution §I): operates purely in-memory for UI rendering;
/// never logs, prints, or persists BPM, age, or `maxHeartRate`.
enum HeartRateZoneDisplay {
    static func resolveZone(
        from state: HeartRateDisplayState,
        maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    ) -> WorkoutHeartRateZone? {
        guard case .value(let bpm) = state else { return nil }
        return resolveZone(forBPM: Int(bpm.rounded()), maxHeartRate: maxHeartRate)
    }

    static func resolveZone(
        forBPM bpm: Int?,
        maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    ) -> WorkoutHeartRateZone? {
        guard let bpm, bpm > 0, bpm <= 300 else { return nil }
        let calculated = HeartRateZoneCalculator.zone(forBPM: bpm, maxHeartRate: maxHeartRate)
        return WorkoutHeartRateZone(rawValue: calculated.rawValue)
    }

    static func shortLabel(for zone: WorkoutHeartRateZone) -> String {
        switch zone {
        case .z1:
            return String(
                localized: "active_workout.heart_rate.zone.z1.short",
                defaultValue: "Z1",
                comment: "Compact heart rate zone 1 badge"
            )
        case .z2:
            return String(
                localized: "active_workout.heart_rate.zone.z2.short",
                defaultValue: "Z2",
                comment: "Compact heart rate zone 2 badge"
            )
        case .z3:
            return String(
                localized: "active_workout.heart_rate.zone.z3.short",
                defaultValue: "Z3",
                comment: "Compact heart rate zone 3 badge"
            )
        case .z4:
            return String(
                localized: "active_workout.heart_rate.zone.z4.short",
                defaultValue: "Z4",
                comment: "Compact heart rate zone 4 badge"
            )
        case .z5:
            return String(
                localized: "active_workout.heart_rate.zone.z5.short",
                defaultValue: "Z5",
                comment: "Compact heart rate zone 5 badge"
            )
        }
    }

    static func fullLabel(for zone: WorkoutHeartRateZone) -> String {
        switch zone {
        case .z1:
            return String(
                localized: "active_workout.heart_rate.zone.z1.full",
                defaultValue: "Z1 Recovery",
                comment: "Full heart rate zone 1 badge label"
            )
        case .z2:
            return String(
                localized: "active_workout.heart_rate.zone.z2.full",
                defaultValue: "Z2 Fat Burn",
                comment: "Full heart rate zone 2 badge label"
            )
        case .z3:
            return String(
                localized: "active_workout.heart_rate.zone.z3.full",
                defaultValue: "Z3 Aerobic",
                comment: "Full heart rate zone 3 badge label"
            )
        case .z4:
            return String(
                localized: "active_workout.heart_rate.zone.z4.full",
                defaultValue: "Z4 Threshold",
                comment: "Full heart rate zone 4 badge label"
            )
        case .z5:
            return String(
                localized: "active_workout.heart_rate.zone.z5.full",
                defaultValue: "Z5 Max",
                comment: "Full heart rate zone 5 badge label"
            )
        }
    }
}

struct HeartRateZoneBadge: View {
    @Environment(\.theme) private var theme

    let zone: WorkoutHeartRateZone
    var isCompact: Bool = true

    var body: some View {
        let index = zone.rawValue
        let text = isCompact
            ? HeartRateZoneDisplay.shortLabel(for: zone)
            : HeartRateZoneDisplay.fullLabel(for: zone)
        Text(text)
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(theme.heartRateZoneForeground(index))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, isCompact ? 6 : 8)
            .padding(.vertical, 2)
            .background(theme.heartRateZoneBackground(index), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(theme.heartRateZoneBorder(index), lineWidth: 1)
            }
            .accessibilityLabel(HeartRateZoneDisplay.fullLabel(for: zone))
            .accessibilityIdentifier(isCompact ? "workout_hr_zone_badge_compact" : "workout_hr_zone_badge_full")
    }
}

// MARK: - WatchConnectionGuideModel

/// Pure, unit-testable state resolution model for the non-intrusive
/// `WatchConnectionGuideSheet` and `WatchScreenSettingsView` connection summary.
struct WatchConnectionGuideModel: Equatable, Sendable {
    enum CheckStatus: String, Equatable, Sendable {
        case ok
        case warning
        case error
    }

    enum CheckKind: String, CaseIterable, Identifiable, Equatable, Sendable {
        case supported
        case paired
        case installed
        case reachable

        var id: String { rawValue }
    }

    struct ChecklistItem: Identifiable, Equatable, Sendable {
        let kind: CheckKind
        let status: CheckStatus
        let title: String
        let statusText: String

        var id: String { kind.rawValue }
    }

    enum GuidanceCategory: String, Equatable, Sendable {
        case unsupportedDevice
        case pairAppleWatch
        case installWatchApp
        case wakeWatchOrStartWorkout
        case ready
    }

    enum ActionFeedback: Equatable, Sendable {
        case idle
        case checking
        case ready
        case needsAttention(message: String)
    }

    /// Non-intrusive redline invariant: entering `ActiveWorkoutView` NEVER
    /// auto-presents any Watch alert or sheet.
    static let initialPresentationState = false

    let connectionState: WatchConnectionState
    let resolvedDiagnostics: WatchConnectivityDiagnostics
    let checklist: [ChecklistItem]
    let guidanceCategory: GuidanceCategory
    let statusBadgeTitle: String
    let statusBadgeStatus: CheckStatus
    let guidanceTitle: String
    let guidanceBody: String
    let guidanceSteps: [String]

    init(
        connectionState: WatchConnectionState,
        diagnostics: WatchConnectivityDiagnostics? = nil
    ) {
        self.connectionState = connectionState
        let resolved = Self.resolveDiagnostics(
            connectionState: connectionState,
            diagnostics: diagnostics
        )
        self.resolvedDiagnostics = resolved
        self.checklist = Self.buildChecklist(from: resolved)

        let category = Self.resolveGuidanceCategory(
            connectionState: connectionState,
            diagnostics: resolved
        )
        self.guidanceCategory = category
        self.statusBadgeTitle = Self.statusBadgeTitle(for: connectionState)
        self.statusBadgeStatus = Self.statusBadgeStatus(for: connectionState)
        self.guidanceTitle = Self.guidanceTitle(for: category)
        self.guidanceBody = Self.guidanceBody(for: category)
        self.guidanceSteps = Self.guidanceSteps(for: category)
    }

    static func resolveDiagnostics(
        connectionState: WatchConnectionState,
        diagnostics: WatchConnectivityDiagnostics?
    ) -> WatchConnectivityDiagnostics {
        if let diagnostics {
            return diagnostics
        }
        switch connectionState {
        case .unsupported:
            return WatchConnectivityDiagnostics(
                isSupported: false,
                isPaired: false,
                isWatchAppInstalled: false,
                isReachable: false
            )
        case .notPaired:
            return WatchConnectivityDiagnostics(
                isSupported: true,
                isPaired: false,
                isWatchAppInstalled: false,
                isReachable: false
            )
        case .notInstalled:
            return WatchConnectivityDiagnostics(
                isSupported: true,
                isPaired: true,
                isWatchAppInstalled: false,
                isReachable: false
            )
        case .unreachable:
            return WatchConnectivityDiagnostics(
                isSupported: true,
                isPaired: true,
                isWatchAppInstalled: true,
                isReachable: false
            )
        case .reachable:
            return WatchConnectivityDiagnostics(
                isSupported: true,
                isPaired: true,
                isWatchAppInstalled: true,
                isReachable: true
            )
        }
    }

    static func resolveGuidanceCategory(
        connectionState: WatchConnectionState,
        diagnostics: WatchConnectivityDiagnostics
    ) -> GuidanceCategory {
        if !diagnostics.isSupported || connectionState == .unsupported {
            return .unsupportedDevice
        }
        if !diagnostics.isPaired || connectionState == .notPaired {
            return .pairAppleWatch
        }
        if !diagnostics.isWatchAppInstalled || connectionState == .notInstalled {
            return .installWatchApp
        }
        if !diagnostics.isReachable || connectionState == .unreachable {
            return .wakeWatchOrStartWorkout
        }
        return .ready
    }

    static func shouldAllowTapToPresentGuide(for state: HeartRateDisplayState) -> Bool {
        switch state {
        case .disconnected, .awaiting:
            return true
        case .value:
            return false
        }
    }

    static func statusBadgeStatus(for state: WatchConnectionState) -> CheckStatus {
        switch state {
        case .reachable:
            return .ok
        case .unreachable:
            return .warning
        case .notInstalled, .notPaired, .unsupported:
            return .error
        }
    }

    static func statusBadgeTitle(for state: WatchConnectionState) -> String {
        switch state {
        case .reachable:
            return String(
                localized: "watch_guide.status.reachable",
                defaultValue: "Connected & Ready",
                comment: "Watch connection status badge: reachable"
            )
        case .unreachable:
            return String(
                localized: "watch_guide.status.unreachable",
                defaultValue: "Installed · Asleep",
                comment: "Watch connection status badge: unreachable"
            )
        case .notInstalled:
            return String(
                localized: "watch_guide.status.not_installed",
                defaultValue: "Watch App Not Installed",
                comment: "Watch connection status badge: app not installed"
            )
        case .notPaired:
            return String(
                localized: "watch_guide.status.not_paired",
                defaultValue: "No Watch Paired",
                comment: "Watch connection status badge: not paired"
            )
        case .unsupported:
            return String(
                localized: "watch_guide.status.unsupported",
                defaultValue: "Not Supported",
                comment: "Watch connection status badge: unsupported"
            )
        }
    }

    private static func buildChecklist(
        from diag: WatchConnectivityDiagnostics
    ) -> [ChecklistItem] {
        let supportedStatus: CheckStatus = diag.isSupported ? .ok : .error
        let pairedStatus: CheckStatus = !diag.isSupported ? .error : (diag.isPaired ? .ok : .error)
        let installedStatus: CheckStatus = (!diag.isSupported || !diag.isPaired)
            ? .error
            : (diag.isWatchAppInstalled ? .ok : .warning)
        let reachableStatus: CheckStatus = (!diag.isSupported || !diag.isPaired)
            ? .error
            : (diag.isReachable ? .ok : .warning)

        return [
            ChecklistItem(
                kind: .supported,
                status: supportedStatus,
                title: String(
                    localized: "watch_guide.check.supported",
                    defaultValue: "WatchConnectivity supported on this device",
                    comment: "Watch connection checklist item 1"
                ),
                statusText: diag.isSupported
                    ? String(
                        localized: "watch_guide.check.state.supported_yes",
                        defaultValue: "Supported",
                        comment: "Checklist value: supported"
                    )
                    : String(
                        localized: "watch_guide.check.state.supported_no",
                        defaultValue: "Unsupported",
                        comment: "Checklist value: unsupported"
                    )
            ),
            ChecklistItem(
                kind: .paired,
                status: pairedStatus,
                title: String(
                    localized: "watch_guide.check.paired",
                    defaultValue: "Apple Watch paired with iPhone",
                    comment: "Watch connection checklist item 2"
                ),
                statusText: diag.isPaired
                    ? String(
                        localized: "watch_guide.check.state.paired_yes",
                        defaultValue: "Paired",
                        comment: "Checklist value: paired"
                    )
                    : String(
                        localized: "watch_guide.check.state.paired_no",
                        defaultValue: "Not Paired",
                        comment: "Checklist value: not paired"
                    )
            ),
            ChecklistItem(
                kind: .installed,
                status: installedStatus,
                title: String(
                    localized: "watch_guide.check.installed",
                    defaultValue: "VitalStride installed on Apple Watch",
                    comment: "Watch connection checklist item 3"
                ),
                statusText: diag.isWatchAppInstalled
                    ? String(
                        localized: "watch_guide.check.state.installed_yes",
                        defaultValue: "Installed",
                        comment: "Checklist value: installed"
                    )
                    : String(
                        localized: "watch_guide.check.state.installed_no",
                        defaultValue: "Not Installed",
                        comment: "Checklist value: not installed"
                    )
            ),
            ChecklistItem(
                kind: .reachable,
                status: reachableStatus,
                title: String(
                    localized: "watch_guide.check.reachable",
                    defaultValue: "Watch reachable & live HR ready",
                    comment: "Watch connection checklist item 4"
                ),
                statusText: diag.isReachable
                    ? String(
                        localized: "watch_guide.check.state.reachable_yes",
                        defaultValue: "Ready",
                        comment: "Checklist value: reachable"
                    )
                    : String(
                        localized: "watch_guide.check.state.reachable_no",
                        defaultValue: "Standby",
                        comment: "Checklist value: standby / unreachable"
                    )
            )
        ]
    }

    private static func guidanceTitle(for category: GuidanceCategory) -> String {
        switch category {
        case .installWatchApp:
            return String(
                localized: "watch_guide.guidance.install.title",
                defaultValue: "Install VitalStride on Apple Watch",
                comment: "Watch guide primary card title when watch app is not installed"
            )
        case .wakeWatchOrStartWorkout:
            return String(
                localized: "watch_guide.guidance.wake.title",
                defaultValue: "Wake Apple Watch for Live Heart Rate",
                comment: "Watch guide primary card title when watch is unreachable"
            )
        case .pairAppleWatch:
            return String(
                localized: "watch_guide.guidance.pair.title",
                defaultValue: "Pair Your Apple Watch",
                comment: "Watch guide primary card title when no watch is paired"
            )
        case .unsupportedDevice:
            return String(
                localized: "watch_guide.guidance.unsupported.title",
                defaultValue: "Apple Watch Connection Unavailable",
                comment: "Watch guide primary card title when unsupported"
            )
        case .ready:
            return String(
                localized: "watch_guide.guidance.ready.title",
                defaultValue: "Apple Watch Connected",
                comment: "Watch guide primary card title when connected and ready"
            )
        }
    }

    private static func guidanceBody(for category: GuidanceCategory) -> String {
        switch category {
        case .installWatchApp:
            return String(
                localized: "watch_guide.guidance.install.body",
                defaultValue: "Your Apple Watch is paired, but the Watch companion app isn't installed yet. Install it via the Watch app or TestFlight to stream live heart rate and complete sets from your wrist.",
                comment: "Watch guide explanation for installing Watch app"
            )
        case .wakeWatchOrStartWorkout:
            return String(
                localized: "watch_guide.guidance.wake.body",
                defaultValue: "VitalStride is installed on your Apple Watch, but the watch is currently asleep or out of active session range.",
                comment: "Watch guide explanation for waking Watch"
            )
        case .pairAppleWatch:
            return String(
                localized: "watch_guide.guidance.pair.body",
                defaultValue: "You can continue logging workouts normally on iPhone. Pair an Apple Watch anytime to enable live heart rate zones.",
                comment: "Watch guide explanation when no Watch is paired"
            )
        case .unsupportedDevice:
            return String(
                localized: "watch_guide.guidance.unsupported.body",
                defaultValue: "This device does not support Apple Watch companion sessions. Workout logging remains fully available.",
                comment: "Watch guide explanation when WatchConnectivity is unsupported"
            )
        case .ready:
            return String(
                localized: "watch_guide.guidance.ready.body",
                defaultValue: "Your Apple Watch is reachable. Live Z1–Z5 heart rate zones will update automatically as samples arrive.",
                comment: "Watch guide explanation when Watch is reachable"
            )
        }
    }

    private static func guidanceSteps(for category: GuidanceCategory) -> [String] {
        switch category {
        case .installWatchApp:
            return [
                String(
                    localized: "watch_guide.guidance.install.step1",
                    defaultValue: "Open the Watch app or TestFlight on your iPhone.",
                    comment: "Install guide step 1"
                ),
                String(
                    localized: "watch_guide.guidance.install.step2",
                    defaultValue: "Select VitalStride and turn on \"Show App on Apple Watch\" or tap Install.",
                    comment: "Install guide step 2"
                ),
                String(
                    localized: "watch_guide.guidance.install.step3",
                    defaultValue: "Once installed, tap \"Re-check & Wake Watch\" below.",
                    comment: "Install guide step 3"
                )
            ]
        case .wakeWatchOrStartWorkout:
            return [
                String(
                    localized: "watch_guide.guidance.wake.step1",
                    defaultValue: "Raise your wrist or tap the Apple Watch screen to wake it.",
                    comment: "Wake guide step 1"
                ),
                String(
                    localized: "watch_guide.guidance.wake.step2",
                    defaultValue: "Open VitalStride on Apple Watch and tap \"Start Workout\" if it hasn't started.",
                    comment: "Wake guide step 2"
                ),
                String(
                    localized: "watch_guide.guidance.wake.step3",
                    defaultValue: "Tap \"Re-check & Wake Watch\" below to reconnect immediately.",
                    comment: "Wake guide step 3"
                )
            ]
        case .pairAppleWatch:
            return [
                String(
                    localized: "watch_guide.guidance.pair.step1",
                    defaultValue: "Open the Apple Watch app on iPhone and pair your watch.",
                    comment: "Pair guide step 1"
                ),
                String(
                    localized: "watch_guide.guidance.pair.step2",
                    defaultValue: "Keep Bluetooth and Wi-Fi enabled on both devices, then re-check.",
                    comment: "Pair guide step 2"
                )
            ]
        case .unsupportedDevice:
            return []
        case .ready:
            return [
                String(
                    localized: "watch_guide.guidance.ready.step1",
                    defaultValue: "Keep VitalStride active on your wrist for continuous Z1–Z5 heart rate feedback.",
                    comment: "Ready guide step 1"
                )
            ]
        }
    }
}

// MARK: - WatchConnectionCoordinator

/// Injectable async operations used by `WatchConnectionGuideSheet` and `WatchScreenSettingsView`.
struct WatchConnectionCheckSnapshot: Equatable, Sendable {
    let state: WatchConnectionState
    let diagnostics: WatchConnectivityDiagnostics?
}

struct WatchConnectionRefreshOutcome: Equatable, Sendable {
    let state: WatchConnectionState
    let diagnostics: WatchConnectivityDiagnostics?
    let didWakeWatchApp: Bool
}

struct WatchConnectionActions: Sendable {
    var loadSnapshot: @Sendable () async -> WatchConnectionCheckSnapshot
    var recheckAndWake: @Sendable () async -> WatchConnectionRefreshOutcome

    static func live(
        healthKitService: HealthKitService,
        sessionManager: (any WorkoutSessionManaging)? = nil
    ) -> WatchConnectionActions {
        WatchConnectionActions(
            loadSnapshot: {
                let manager = sessionManager ?? healthKitService.makeWorkoutSessionManager()
                let state = await manager.refreshWatchConnectionState()
                let diag = await manager.watchConnectivityDiagnostics()
                return WatchConnectionCheckSnapshot(state: state, diagnostics: diag)
            },
            recheckAndWake: {
                let manager = sessionManager ?? healthKitService.makeWorkoutSessionManager()
                let initialState = await manager.refreshWatchConnectionState()
                let initialDiag = await manager.watchConnectivityDiagnostics()
                let resolvedDiag = WatchConnectionGuideModel.resolveDiagnostics(
                    connectionState: initialState,
                    diagnostics: initialDiag
                )
                var woke = false
                if resolvedDiag.isSupported && resolvedDiag.isPaired && resolvedDiag.isWatchAppInstalled {
                    woke = await healthKitService.startWatchAppForStrengthWorkout()
                }
                let updatedState = await manager.refreshWatchConnectionState()
                let updatedDiag = await manager.watchConnectivityDiagnostics()
                return WatchConnectionRefreshOutcome(
                    state: updatedState,
                    diagnostics: updatedDiag,
                    didWakeWatchApp: woke
                )
            }
        )
    }
}

// MARK: - WatchConnectionGuideSheet

struct WatchConnectionGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    @State private var connectionState: WatchConnectionState
    @State private var diagnostics: WatchConnectivityDiagnostics?
    @State private var feedback: WatchConnectionGuideModel.ActionFeedback = .idle

    private let actions: WatchConnectionActions
    private let autoLoadOnAppear: Bool
    private let onStateUpdated: ((WatchConnectionState) -> Void)?

    init(
        initialState: WatchConnectionState = .notInstalled,
        initialDiagnostics: WatchConnectivityDiagnostics? = nil,
        autoLoadOnAppear: Bool = true,
        actions: WatchConnectionActions,
        onStateUpdated: ((WatchConnectionState) -> Void)? = nil
    ) {
        self._connectionState = State(initialValue: initialState)
        self._diagnostics = State(initialValue: initialDiagnostics)
        self.autoLoadOnAppear = autoLoadOnAppear
        self.actions = actions
        self.onStateUpdated = onStateUpdated
    }

    private var guideModel: WatchConnectionGuideModel {
        WatchConnectionGuideModel(
            connectionState: connectionState,
            diagnostics: diagnostics
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    headerStatusCard
                    primaryGuidanceCard
                    checklistCard
                    feedbackBanner
                    primaryActionButton
                }
                .padding(.horizontal, Space.md)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.lg)
            }
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle(
                String(
                    localized: "watch_guide.nav_title",
                    defaultValue: "Apple Watch Connection",
                    comment: "Navigation title for Watch connection troubleshooting sheet"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(
                            localized: "watch_guide.done",
                            defaultValue: "Done",
                            comment: "Dismiss Watch connection guide sheet"
                        )
                    ) {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.accent)
                }
            }
            .task {
                guard autoLoadOnAppear else { return }
                let snapshot = await actions.loadSnapshot()
                connectionState = snapshot.state
                diagnostics = snapshot.diagnostics
                onStateUpdated?(snapshot.state)
            }
        }
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("watch_connection_guide_sheet")
    }

    private var headerStatusCard: some View {
        let model = guideModel
        return HStack(alignment: .center, spacing: Space.sm) {
            ZStack {
                Circle()
                    .fill(statusColor(for: model.statusBadgeStatus).opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: "applewatch.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(statusColor(for: model.statusBadgeStatus))
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(
                    String(
                        localized: "watch_guide.header.subtitle",
                        defaultValue: "Current Link Status",
                        comment: "Watch guide header subtitle"
                    )
                )
                .font(.caption)
                .foregroundStyle(theme.secondaryForeground)

                Text(model.statusBadgeTitle)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(theme.foreground)
            }

            Spacer(minLength: 0)

            statusPill(status: model.statusBadgeStatus, text: model.statusBadgeTitle)
        }
        .padding(Space.cardPadding)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        }
    }

    private var primaryGuidanceCard: some View {
        let model = guideModel
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .center, spacing: Space.xs) {
                Image(systemName: guidanceIcon(for: model.guidanceCategory))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text(model.guidanceTitle)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.foreground)
            }

            Text(model.guidanceBody)
                .font(.footnote)
                .foregroundStyle(theme.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            if !model.guidanceSteps.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(Array(model.guidanceSteps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: Space.xs) {
                            Text("\(index + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(theme.onInteractiveFill)
                                .frame(width: 18, height: 18)
                                .background(theme.interactiveFill, in: Circle())
                                .padding(.top, 1)
                                .accessibilityHidden(true)

                            Text(step)
                                .font(.footnote)
                                .foregroundStyle(theme.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        }
        .accessibilityIdentifier("watch_guide_primary_guidance_card")
    }

    private var checklistCard: some View {
        let model = guideModel
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text(
                String(
                    localized: "watch_guide.checklist.header",
                    defaultValue: "Connection Diagnostics",
                    comment: "Section title for 4-row Watch connection checklist"
                )
            )
            .font(.subheadline.weight(.bold))
            .foregroundStyle(theme.foreground)

            VStack(spacing: Space.xs) {
                ForEach(model.checklist) { item in
                    HStack(alignment: .center, spacing: Space.sm) {
                        Image(systemName: statusIcon(for: item.status))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(statusColor(for: item.status))
                            .frame(width: 20)
                            .accessibilityHidden(true)

                        Text(item.title)
                            .font(.footnote)
                            .foregroundStyle(theme.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(item.statusText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(statusColor(for: item.status))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        }
        .accessibilityIdentifier("watch_guide_checklist_card")
    }

    @ViewBuilder
    private var feedbackBanner: some View {
        switch feedback {
        case .idle, .checking:
            EmptyView()
        case .ready:
            HStack(spacing: Space.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.success)
                    .accessibilityHidden(true)
                Text(
                    String(
                        localized: "watch_guide.feedback.ready",
                        defaultValue: "Apple Watch is reachable and ready for live heart rate.",
                        comment: "Success feedback after re-checking Watch connection"
                    )
                )
                .font(.footnote.weight(.medium))
                .foregroundStyle(theme.foreground)
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .needsAttention(let message):
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .top, spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.warning)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(theme.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    Task { await performRecheckAndWake() }
                } label: {
                    Text(
                        String(
                            localized: "watch_guide.action.retry",
                            defaultValue: "Retry Check",
                            comment: "Retry connection check button in error banner"
                        )
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.accent)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var primaryActionButton: some View {
        let isChecking = feedback == .checking
        return Button {
            Task { await performRecheckAndWake() }
        } label: {
            HStack(spacing: Space.xs) {
                if isChecking {
                    ProgressView()
                        .tint(theme.onInteractiveFill)
                } else {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(
                    String(
                        localized: "watch_guide.action.recheck_and_wake",
                        defaultValue: "Re-check & Wake Watch",
                        comment: "Primary solid Lagoon Deep button in Watch connection guide sheet"
                    )
                )
                .font(.subheadline.weight(.bold))
            }
            .foregroundStyle(theme.onInteractiveFill)
            .frame(maxWidth: .infinity, minHeight: max(48, Space.minTapTarget))
            .background(theme.interactiveFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isChecking)
        .accessibilityIdentifier("watch_guide_recheck_wake_button")
    }

    private func performRecheckAndWake() async {
        feedback = .checking
        let outcome = await actions.recheckAndWake()
        connectionState = outcome.state
        diagnostics = outcome.diagnostics
        onStateUpdated?(outcome.state)

        if outcome.state == .reachable {
            feedback = .ready
        } else if outcome.didWakeWatchApp {
            feedback = .needsAttention(
                message: String(
                    localized: "watch_guide.feedback.wake_sent",
                    defaultValue: "Wake signal sent to Apple Watch. Raise your wrist and unlock the watch if needed.",
                    comment: "Feedback when startWatchApp succeeded but WCSession is still waking"
                )
            )
        } else {
            feedback = .needsAttention(
                message: String(
                    localized: "watch_guide.feedback.still_disconnected",
                    defaultValue: "Still unable to reach Apple Watch. Follow the steps above and try again.",
                    comment: "Feedback when re-check did not find a reachable Watch"
                )
            )
        }
    }

    private func statusPill(
        status: WatchConnectionGuideModel.CheckStatus,
        text: String
    ) -> some View {
        let color = statusColor(for: status)
        return Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(color.opacity(0.32), lineWidth: 1)
            }
    }

    private func statusIcon(for status: WatchConnectionGuideModel.CheckStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private func statusColor(for status: WatchConnectionGuideModel.CheckStatus) -> Color {
        switch status {
        case .ok: return theme.success
        case .warning: return theme.warning
        case .error: return theme.heartAlertText
        }
    }

    private func guidanceIcon(for category: WatchConnectionGuideModel.GuidanceCategory) -> String {
        switch category {
        case .installWatchApp: return "arrow.down.app.fill"
        case .wakeWatchOrStartWorkout: return "applewatch.watchface"
        case .pairAppleWatch: return "applewatch"
        case .unsupportedDevice: return "iphone.slash"
        case .ready: return "checkmark.seal.fill"
        }
    }
}

// MARK: - Previews

#Preview("Watch Guide · Not Installed (Light)") {
    WatchConnectionGuideSheet(
        initialState: .notInstalled,
        initialDiagnostics: WatchConnectivityDiagnostics(
            isSupported: true,
            isPaired: true,
            isWatchAppInstalled: false,
            isReachable: false
        ),
        autoLoadOnAppear: false,
        actions: WatchConnectionActions(
            loadSnapshot: {
                WatchConnectionCheckSnapshot(state: .notInstalled, diagnostics: nil)
            },
            recheckAndWake: {
                WatchConnectionRefreshOutcome(
                    state: .notInstalled,
                    diagnostics: nil,
                    didWakeWatchApp: false
                )
            }
        )
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("Watch Guide · Unreachable (Dark)") {
    WatchConnectionGuideSheet(
        initialState: .unreachable,
        initialDiagnostics: WatchConnectivityDiagnostics(
            isSupported: true,
            isPaired: true,
            isWatchAppInstalled: true,
            isReachable: false
        ),
        autoLoadOnAppear: false,
        actions: WatchConnectionActions(
            loadSnapshot: {
                WatchConnectionCheckSnapshot(state: .unreachable, diagnostics: nil)
            },
            recheckAndWake: {
                WatchConnectionRefreshOutcome(
                    state: .reachable,
                    diagnostics: WatchConnectivityDiagnostics(
                        isSupported: true,
                        isPaired: true,
                        isWatchAppInstalled: true,
                        isReachable: true
                    ),
                    didWakeWatchApp: true
                )
            }
        )
    )
    .preferredColorScheme(.dark)
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}
