// swiftlint:disable no_hardcoded_chinese
// MY-1269: Chinese string values are the xcstrings *source keys* that get
// resolved through Localizable.xcstrings via String(localized:) — that is the
// intended flow, not a hardcoded literal. Rule stays silenced at file scope
// until we migrate to ASCII key IDs (tracked in the follow-up i18n sub-issue).
import DesignKit
import HealthKitService
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels

enum AppTab: Hashable {
    // swiftlint:disable:next identifier_name
    case overview, workout, data, ai, settings
}

@Observable
final class AppNavigation {
    var selectedTab = AppTab.overview
    /// Set by `CrashRecoveryModifier` when the user chooses "恢复训练".
    /// `WorkoutListView` / `ContentView` observes this, opens `ActiveWorkoutView`
    /// in resume mode, and clears it back to `nil`.
    var crashRecoveryResume: Workout?
    var showWorkoutLoadProgression = false
    var showStepsBodySettings = false
    var pendingHydrationDeepLink: HydrationDeepLinkAction?

    init(selectedTab: AppTab = .overview) {
        self.selectedTab = selectedTab
    }

    func handleIncomingURL(_ url: URL) {
        guard let action = HydrationPreferences.parseDeepLink(url) else { return }
        selectedTab = .overview
        pendingHydrationDeepLink = action
    }
}

struct ContentView: View {
    static let visibleTabs: [AppTab] = [.overview, .workout, .settings]

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    #endif
    @State private var navigation: AppNavigation
    @State private var workoutCoordinator: ActiveWorkoutCoordinator
    @State private var pendingStartSheetSource: WorkoutStartSource?
    @State private var hydrationState = HydrationAnalyticsState()
    @State private var bodyCompositionState = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
    @State private var isDrainingQuickLogQueue = false
    #if !os(macOS)
    @State private var hydrationWillPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var hydrationDidPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var bodyCompWillPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var bodyCompDidPurgeToken: HealthRevocationCoordinator.CleanupToken?
    #endif

    init(
        initialTab: AppTab = .overview,
        workoutCoordinator: ActiveWorkoutCoordinator? = nil
    ) {
        self._navigation = State(initialValue: AppNavigation(selectedTab: initialTab))
        let resolvedCoordinator = workoutCoordinator ?? ActiveWorkoutCoordinator()
        resolvedCoordinator.isRootManaged = true
        self._workoutCoordinator = State(initialValue: resolvedCoordinator)
    }

    private func bottomNavigationBar(selectedTab: Binding<AppTab>) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                bottomTabButton(
                    title: String(localized: "今日总结", comment: "Overview tab title"),
                    systemImage: "sparkles.rectangle.stack.fill",
                    tab: .overview,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "历史", comment: "History tab title"),
                    systemImage: "calendar.badge.clock",
                    tab: .workout,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "设置", comment: "Settings tab title"),
                    systemImage: "gearshape.fill",
                    tab: .settings,
                    selection: selectedTab
                )
            }
            .padding(5)
            .background(Color.clear.glassEffect(.regular, in: Capsule()))
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
            .accessibilityIdentifier("content_bottom_tab_bar")

            Spacer(minLength: 0)

            if selectedTab.wrappedValue == .overview || selectedTab.wrappedValue == .workout {
                Button {
                    workoutCoordinator.requestStartWorkoutTrigger()
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.bold))
                        .frame(width: 48, height: 48)
                        .foregroundStyle(Color.primary)
                        .background(Color.clear.glassEffect(.regular, in: Circle()))
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "开始训练", comment: "Start workout"))
                .accessibilityIdentifier("content_start_workout_orb")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.clear)
    }

    private func bottomTabButton(
        title: String,
        systemImage: String,
        tab: AppTab,
        selection: Binding<AppTab>
    ) -> some View {
        Button {
            selection.wrappedValue = tab
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .frame(minWidth: 76, minHeight: 40, maxHeight: 40)
                .foregroundStyle(selection.wrappedValue == tab ? Color.accentColor : Color.secondary)
                .background(
                    selection.wrappedValue == tab
                        ? Color.accentColor.opacity(0.12)
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selection.wrappedValue == tab
                            ? String(localized: "已选择", comment: "Selected tab")
                            : "")
    }

    var body: some View {
        @Bindable var nav = navigation
        @Bindable var coordinator = workoutCoordinator
        Group {
            switch nav.selectedTab {
            case .overview:
                OverviewView()
            case .workout, .data, .ai:
                WorkoutListView()
            case .settings:
                SettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if coordinator.hasMinimizedWorkout {
                    MiniWorkoutBar(coordinator: coordinator) {
                        coordinator.expand()
                    }
                    .padding(.horizontal, 16)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
                }
                bottomNavigationBar(selectedTab: $nav.selectedTab)
            }
            .animation(
                reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84),
                value: coordinator.hasMinimizedWorkout
            )
        }
        .environment(navigation)
        .environment(workoutCoordinator)
        .environment(hydrationState)
        .environment(bodyCompositionState)
        .detectsCrashRecovery(navigation: navigation, workoutCoordinator: workoutCoordinator)
        .task(id: workoutCoordinator.restTimer.restEndDate) {
            await workoutCoordinator.restTimer.handleTimerTask()
        }
        .onChange(of: workoutCoordinator.restTimer.phase) { _, phase in
            let storedMode = UserDefaults.standard.string(forKey: "activeWorkoutDisplayMode")
            let isFocus = storedMode == WorkoutDisplayMode.focus.rawValue
            workoutCoordinator.handleRestPhaseChange(phase, isFocusMode: isFocus)
            #if !os(macOS)
            workoutCoordinator.pushWatchWorkoutStateIfNeeded()
            #endif
        }
        #if !os(macOS)
        .onChange(of: workoutCoordinator.restTimer.restEndDate) { _, _ in
            workoutCoordinator.pushWatchWorkoutStateIfNeeded()
        }
        #endif
        #if !os(macOS)
        .task(id: workoutCoordinator.workout?.persistentModelID) {
            await workoutCoordinator.runWatchWorkoutObservers(healthKitService: healthKitService)
        }
        #endif
        .onChange(of: nav.selectedTab) { _, newTab in
            TelemetryService.shared.trackNonisolated(
                .tabSwitched(tab: TelemetryHelpers.tabIdentifier(newTab))
            )
        }
        .onOpenURL { url in
            navigation.handleIncomingURL(url)
        }
        #if !os(macOS)
        .onAppear {
            registerHydrationRevocationHandlersIfNeeded()
            registerBodyCompositionRevocationHandlersIfNeeded()
            Task { @MainActor in
                await drainPendingHydrationQuickLogsIfNeeded()
            }
        }
        .onDisappear {
            unregisterHydrationRevocationHandlers()
            unregisterBodyCompositionRevocationHandlers()
        }
        .onChange(of: revocationCoordinator?.isPurgeInFlight ?? false) { wasPurging, isPurging in
            Task { @MainActor in
                await Self.handlePurgeInFlightTransition(wasPurging: wasPurging, isPurging: isPurging) {
                    await drainPendingHydrationQuickLogsIfNeeded()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vitalStrideQuickLogHydrationRequested)) { _ in
            Task { @MainActor in
                await drainPendingHydrationQuickLogsIfNeeded()
            }
        }
        #endif
        .sheet(isPresented: $coordinator.showingStartOptions, onDismiss: {
            guard let source = pendingStartSheetSource else { return }
            pendingStartSheetSource = nil
            workoutCoordinator.start(source: source, using: modelContext)
        }) {
            StartWorkoutView(
                onReload: { context in
                    try StartWorkoutReloadResult.fetchFromContext(context)
                },
                onStart: { source in
                    pendingStartSheetSource = source
                    workoutCoordinator.showingStartOptions = false
                }
            )
        }
        .alert(
            String(
                localized: "duplicate_workout_guard.title",
                defaultValue: "Workout in Progress",
                comment: "Alert title when starting a workout while another is active"
            ),
            isPresented: $coordinator.showingDuplicateSessionAlert
        ) {
            Button(
                String(
                    localized: "duplicate_workout_guard.resume_current",
                    defaultValue: "Resume Current Workout",
                    comment: "Resume the currently active workout"
                )
            ) {
                workoutCoordinator.confirmResumeExistingWorkout()
            }
            Button(
                String(
                    localized: "duplicate_workout_guard.discard_and_start_new",
                    defaultValue: "Discard & Start New",
                    comment: "Discard the currently active workout and start a new one"
                ),
                role: .destructive
            ) {
                workoutCoordinator.discardCurrentAndStartNew(using: modelContext)
            }
            Button(String(localized: "取消", comment: "Cancel"), role: .cancel) {
                workoutCoordinator.cancelDuplicateStartConfirmation()
            }
        } message: {
            Text(
                String(
                    localized: "duplicate_workout_guard.message",
                    defaultValue: "You already have an active workout. Resume it or discard it to start a new session?",
                    comment: "Alert body when starting a workout while another is active"
                )
            )
        }
        #if canImport(UIKit) && !os(macOS)
        .fullScreenCover(isPresented: $coordinator.isPresentedFullScreen) {
            ActiveWorkoutView(coordinator: workoutCoordinator)
                .environment(navigation)
                .environment(workoutCoordinator)
        }
        #else
        .sheet(isPresented: $coordinator.isPresentedFullScreen) {
            ActiveWorkoutView(coordinator: workoutCoordinator)
                .environment(navigation)
                .environment(workoutCoordinator)
        }
        #endif
    }

    #if !os(macOS)
    @MainActor
    static func registerHydrationRevocationHandlers(
        for hydrationState: HydrationAnalyticsState,
        on coordinator: HealthRevocationCoordinator?
    ) -> (willPurge: HealthRevocationCoordinator.CleanupToken, didPurge: HealthRevocationCoordinator.CleanupToken)? {
        guard let coordinator else { return nil }
        let willPurge = coordinator.registerWillPurgeHandler { newEpoch in
            hydrationState.resetForRevocation(newEpoch: newEpoch)
        }
        let didPurge = coordinator.registerHandler { _ in
            hydrationState.resetForRevocation(newEpoch: coordinator.revocationEpoch)
        }
        return (willPurge, didPurge)
    }

    @MainActor
    static func unregisterHydrationRevocationHandlers(
        willPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        didPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        from coordinator: HealthRevocationCoordinator?
    ) {
        if let token = willPurgeToken {
            coordinator?.unregisterHandler(token)
        }
        if let token = didPurgeToken {
            coordinator?.unregisterHandler(token)
        }
    }

    private func registerHydrationRevocationHandlersIfNeeded() {
        guard hydrationWillPurgeToken == nil, hydrationDidPurgeToken == nil else { return }
        if let tokens = Self.registerHydrationRevocationHandlers(
            for: hydrationState,
            on: revocationCoordinator
        ) {
            hydrationWillPurgeToken = tokens.willPurge
            hydrationDidPurgeToken = tokens.didPurge
        }
    }

    private func unregisterHydrationRevocationHandlers() {
        Self.unregisterHydrationRevocationHandlers(
            willPurgeToken: hydrationWillPurgeToken,
            didPurgeToken: hydrationDidPurgeToken,
            from: revocationCoordinator
        )
        hydrationWillPurgeToken = nil
        hydrationDidPurgeToken = nil
    }

    @MainActor
    static func registerBodyCompositionRevocationHandlers(
        for bodyCompositionState: BodyCompositionAnalyticsState,
        on coordinator: HealthRevocationCoordinator?
    ) -> (willPurge: HealthRevocationCoordinator.CleanupToken, didPurge: HealthRevocationCoordinator.CleanupToken)? {
        guard let coordinator else { return nil }
        let willPurge = coordinator.registerWillPurgeHandler { newEpoch in
            bodyCompositionState.resetForRevocation(newEpoch: newEpoch)
        }
        let didPurge = coordinator.registerHandler { _ in
            bodyCompositionState.resetForRevocation(newEpoch: coordinator.revocationEpoch)
        }
        return (willPurge, didPurge)
    }

    @MainActor
    static func unregisterBodyCompositionRevocationHandlers(
        willPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        didPurgeToken: HealthRevocationCoordinator.CleanupToken?,
        from coordinator: HealthRevocationCoordinator?
    ) {
        if let token = willPurgeToken {
            coordinator?.unregisterHandler(token)
        }
        if let token = didPurgeToken {
            coordinator?.unregisterHandler(token)
        }
    }

    private func registerBodyCompositionRevocationHandlersIfNeeded() {
        guard bodyCompWillPurgeToken == nil, bodyCompDidPurgeToken == nil else { return }
        if let tokens = Self.registerBodyCompositionRevocationHandlers(
            for: bodyCompositionState,
            on: revocationCoordinator
        ) {
            bodyCompWillPurgeToken = tokens.willPurge
            bodyCompDidPurgeToken = tokens.didPurge
        }
    }

    private func unregisterBodyCompositionRevocationHandlers() {
        Self.unregisterBodyCompositionRevocationHandlers(
            willPurgeToken: bodyCompWillPurgeToken,
            didPurgeToken: bodyCompDidPurgeToken,
            from: revocationCoordinator
        )
        bodyCompWillPurgeToken = nil
        bodyCompDidPurgeToken = nil
    }

    @MainActor
    static func handlePurgeInFlightTransition(
        wasPurging: Bool,
        isPurging: Bool,
        drain: @MainActor () async -> Void
    ) async {
        guard wasPurging && !isPurging else { return }
        await drain()
    }

    @MainActor
    static func drainPendingHydrationQuickLogs(
        hydrationState: HydrationAnalyticsState,
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?,
        bridge: HydrationQuickLogBridge = .shared
    ) async {
        while coordinator?.isPurgeInFlight != true,
              let command = bridge.dequeueNextCommand()
        {
            _ = await hydrationState.handleTrustedQuickLog(
                command,
                cache: cache,
                service: service,
                coordinator: coordinator
            )
        }
    }

    private func drainPendingHydrationQuickLogsIfNeeded() async {
        guard !isDrainingQuickLogQueue else { return }
        guard revocationCoordinator?.isPurgeInFlight != true else { return }
        guard !HydrationQuickLogBridge.shared.pendingCommands.isEmpty else { return }
        isDrainingQuickLogQueue = true
        defer { isDrainingQuickLogQueue = false }
        navigation.selectedTab = .overview
        await Self.drainPendingHydrationQuickLogs(
            hydrationState: hydrationState,
            cache: healthDataCache,
            service: healthKitService,
            coordinator: revocationCoordinator
        )
    }
    #endif
}

#Preview("VitalStride · 三 Tab 完整体验") {
    ContentView()
        .environment(\.workoutListSnapshotMode, .populated)
        .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}
