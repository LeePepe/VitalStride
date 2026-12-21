import DesignKit
import HealthKit
import HealthKitService
import SwiftUI
import os

// MARK: - Watch Workout Auth Coordinating Seam
//
// Narrow, Sendable seam over HealthKit authorization + max-HR calibration
// so `WatchWorkoutLifecycleViewModel` can:
//   1. Skip blocking `requestAuthorization()` when workout/HR permissions
//      are already determined (`.unnecessary`) or workout write is already
//      `.sharingAuthorized` — avoiding deadlocks when woken automatically
//      by iPhone `startWatchApp(with:)`.
//   2. Request ONLY the narrow workout-critical types (`workout` write +
//      `heartRate` / `activeEnergyBurned` / `dateOfBirth` read) with a
//      bounded non-blocking timeout when companion-woken so non-critical
//      broad read types never stall `HKWorkoutSession` startup.
//   3. Resolve user `maxHeartRate` without ever logging or persisting age,
//      birth year, or derived max HR (§Constitution I).
protocol WatchWorkoutAuthCoordinating: Sendable {
    func needsAuthorizationPrompt() async -> Bool
    func requestWorkoutAuthorization() async throws
    func isWorkoutSharingDenied() -> Bool
    func resolveUserMaxHeartRate() -> Int
}

struct HealthKitWatchWorkoutAuthCoordinator: WatchWorkoutAuthCoordinating {
    private let service: HealthKitService
    private let healthStore: any HealthStoreProviding

    private static var workoutShareTypes: Set<HKSampleType> {
        [HKWorkoutType.workoutType()]
    }

    private static var workoutReadTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKWorkoutType.workoutType(),
        ]
        if let dob = HKObjectType.characteristicType(forIdentifier: .dateOfBirth) {
            types.insert(dob)
        }
        return types
    }

    init(
        service: HealthKitService,
        healthStore: any HealthStoreProviding = HKHealthStore()
    ) {
        self.service = service
        self.healthStore = healthStore
    }

    func needsAuthorizationPrompt() async -> Bool {
        guard type(of: healthStore).isHealthDataAvailable else { return false }
        let workoutWriteStatus = healthStore.authorizationStatus(for: HKWorkoutType.workoutType())
        if workoutWriteStatus == .sharingAuthorized {
            // Core workout write is already authorized; do not block session
            // startup on optional read types unless workout write itself is undetermined.
            return false
        }
        if workoutWriteStatus == .sharingDenied {
            return false
        }
        do {
            let status = try await healthStore.statusForAuthorizationRequest(
                toShare: Self.workoutShareTypes,
                read: Self.workoutReadTypes
            )
            return status == .shouldRequest
        } catch {
            return true
        }
    }

    func requestWorkoutAuthorization() async throws {
        guard type(of: healthStore).isHealthDataAvailable else {
            throw HealthKitServiceError.healthDataNotAvailable
        }
        try await healthStore.requestAuthorization(
            toShare: Self.workoutShareTypes,
            read: Self.workoutReadTypes
        )
    }

    func isWorkoutSharingDenied() -> Bool {
        guard type(of: healthStore).isHealthDataAvailable else { return false }
        return healthStore.authorizationStatus(for: HKWorkoutType.workoutType()) == .sharingDenied
    }

    func resolveUserMaxHeartRate() -> Int {
        service.resolveUserMaxHeartRate()
    }
}

struct NoopWatchWorkoutAuthCoordinator: WatchWorkoutAuthCoordinating {
    var maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR

    func needsAuthorizationPrompt() async -> Bool { false }
    func requestWorkoutAuthorization() async throws {}
    func isWorkoutSharingDenied() -> Bool { false }
    func resolveUserMaxHeartRate() -> Int { maxHeartRate }
}

// MARK: - Watch → Phone sender factory
//
// Production wiring for the in-workout screen's primary-action side
// effect (MY-1292 P0-1). The display view-model needs a
// `WatchSetCompletedSending` seam so complete/log/finish taps deliver
// a `SetCompletedEvent` to the paired iPhone. We reuse the
// `watchToPhoneSender` owned by `WorkoutSessionManaging` so the watch UI
// never instantiates a second `DefaultWatchToPhoneSender` that would
// clobber `WCSession.default.delegate` or lose `inboundReceiver`.
//
// Privacy §I: neither branch logs the event body or maxHeartRate.
enum WatchDisplaySenderFactory {
    @MainActor
    static func makeViewModel(
        manager: any WorkoutSessionManaging,
        maxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    ) -> WatchWorkoutViewModel {
        WatchWorkoutViewModel(
            manager: manager,
            toPhoneSender: manager.watchToPhoneSender,
            maxHeartRate: maxHeartRate
        )
    }
}

// MARK: - WatchWorkoutLifecycleViewModel
//
// Owns the watch-side workout lifecycle for the strength-training screen.
// Privacy §I: NEVER log HR values, age, birth year, or maxHeartRate.
// Concurrency §II: `@MainActor` isolation for UI-driving state.
@MainActor
final class WatchWorkoutLifecycleViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case requestingAuthorization
        case starting
        case active
        case ending
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var maxHeartRate: Int

    let manager: any WorkoutSessionManaging
    private let authCoordinator: any WatchWorkoutAuthCoordinating
    private let autoStartAuthTimeoutSeconds: TimeInterval
    private let logger = Logger(subsystem: "com.vitalstride", category: "WatchWorkoutVM")

    init(deviceIdentifier: String = WatchWorkoutLifecycleViewModel.defaultDeviceIdentifier) {
        let store = HKHealthStore()
        let service = HealthKitService(healthStore: store, deviceIdentifier: deviceIdentifier)
        let coordinator = HealthKitWatchWorkoutAuthCoordinator(service: service, healthStore: store)
        self.authCoordinator = coordinator
        self.manager = service.makeWorkoutSessionManager()
        self.maxHeartRate = coordinator.resolveUserMaxHeartRate()
        self.autoStartAuthTimeoutSeconds = 2.5
    }

    /// Test / preview seam — inject stubbed manager & auth coordinator without touching HealthKit.
    init(
        manager: any WorkoutSessionManaging,
        authCoordinator: any WatchWorkoutAuthCoordinating = NoopWatchWorkoutAuthCoordinator(),
        initialState: State = .idle,
        autoStartAuthTimeoutSeconds: TimeInterval = 2.5
    ) {
        self.manager = manager
        self.authCoordinator = authCoordinator
        self.state = initialState
        self.maxHeartRate = authCoordinator.resolveUserMaxHeartRate()
        self.autoStartAuthTimeoutSeconds = autoStartAuthTimeoutSeconds
    }

    static var defaultDeviceIdentifier: String {
        #if os(watchOS)
        return "watchOS-\(ProcessInfo.processInfo.hostName)"
        #else
        return "watchOS"
        #endif
    }

    /// Invoked on companion-woken automatic startup (`startWatchApp(with:)`).
    func startWorkoutIfNeeded() {
        guard state == .idle || isFailed(state) else { return }
        beginStartup(isAutoTriggered: true)
    }

    /// Invoked on explicit user tap ("Start workout" / "Retry").
    func startWorkoutTapped() {
        guard state == .idle || isFailed(state) else { return }
        beginStartup(isAutoTriggered: false)
    }

    private func beginStartup(isAutoTriggered: Bool) {
        let authCoordinator = self.authCoordinator
        let manager = self.manager
        let timeoutSeconds = self.autoStartAuthTimeoutSeconds

        state = .requestingAuthorization
        Task { [weak self] in
            guard let self else { return }

            let shouldPrompt = await authCoordinator.needsAuthorizationPrompt()
            if shouldPrompt {
                if isAutoTriggered {
                    // Non-blocking bounded wait when companion-woken so a
                    // backgrounded/unresponsive permission sheet never deadlocks
                    // automatic HKWorkoutSession startup.
                    let authOutcome = await Self.runWithTimeout(seconds: timeoutSeconds) {
                        try await authCoordinator.requestWorkoutAuthorization()
                    }
                    if case .failed(let error) = authOutcome {
                        self.logger.error(
                            "watch_auth_request_failed auto=true error=\(error.localizedDescription, privacy: .private)"
                        )
                        if authCoordinator.isWorkoutSharingDenied() {
                            self.state = .failed(Self.authFailedMessage)
                            return
                        }
                    }
                } else {
                    do {
                        try await authCoordinator.requestWorkoutAuthorization()
                    } catch {
                        self.logger.error(
                            "watch_auth_request_failed auto=false error=\(error.localizedDescription, privacy: .private)"
                        )
                        self.state = .failed(Self.authFailedMessage)
                        return
                    }
                }
            }

            if authCoordinator.isWorkoutSharingDenied() {
                self.logger.info("watch_workout_start_aborted reason=sharing_denied")
                self.state = .failed(Self.authFailedMessage)
                return
            }

            // Refresh maxHR after authorization finishes in case DOB read access was just granted.
            self.maxHeartRate = authCoordinator.resolveUserMaxHeartRate()
            self.state = .starting

            do {
                try await manager.startSession()
                self.state = .active
            } catch WorkoutSessionStartError.alreadyActive {
                self.state = .active
            } catch {
                self.logger.error(
                    "watch_workout_start_failed error=\(error.localizedDescription, privacy: .private)"
                )
                self.state = .failed(Self.startFailedMessage)
            }
        }
    }

    private enum TimedAuthOutcome: Sendable {
        case completed
        case timedOut
        case failed(any Error)
    }

    private nonisolated static func runWithTimeout(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> Void
    ) async -> TimedAuthOutcome {
        await withTaskGroup(of: TimedAuthOutcome.self) { group in
            group.addTask {
                do {
                    try await operation()
                    return .completed
                } catch {
                    return .failed(error)
                }
            }
            group.addTask {
                let ns = UInt64(max(0.05, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
    }

    func endWorkoutTapped(save: Bool = true) {
        guard state == .active else { return }
        state = .ending
        Task { [weak self] in
            guard let self else { return }
            _ = await manager.endSession(save: save)
            self.state = .idle
        }
    }

    /// Synchronize lifecycle back to `.idle` when the in-workout Controls page
    /// ends and saves the session directly through `WatchWorkoutViewModel`.
    func markSessionEnded() {
        state = .idle
    }

    private func isFailed(_ state: State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    var failureReason: String? {
        if case .failed(let reason) = state { return reason }
        return nil
    }

    private static var authFailedMessage: String {
        String(
            localized: "watch.lifecycle.authFailed",
            defaultValue: "HealthKit authorization failed",
            comment: "Watch workout: auth failure"
        )
    }

    private static var startFailedMessage: String {
        String(
            localized: "watch.lifecycle.startFailed",
            defaultValue: "Unable to start workout",
            comment: "Watch workout: session start failed"
        )
    }
}

// MARK: - WatchAutoWorkoutTrigger

/// Coordinates automatic workout start when watchOS wakes the app via
/// `WKApplicationDelegate.handle(_ workoutConfiguration:)` from iPhone's
/// `HKHealthStore.startWatchApp(with:)`.
@MainActor
final class WatchAutoWorkoutTrigger: ObservableObject {
    static let shared = WatchAutoWorkoutTrigger()

    @Published private(set) var requestID: Int = 0
    @Published private(set) var hasPendingAutoStart: Bool = false

    func requestAutoStart() {
        hasPendingAutoStart = true
        requestID &+= 1
    }

    func consumeAutoStartIfNeeded() -> Bool {
        guard hasPendingAutoStart else { return false }
        hasPendingAutoStart = false
        return true
    }
}

// MARK: - WatchContentView

struct WatchContentView: View {
    @Environment(\.theme) private var theme
    @StateObject private var viewModel = WatchWorkoutLifecycleViewModel()
    @ObservedObject private var autoStartTrigger = WatchAutoWorkoutTrigger.shared
    @State private var isShowingStrengthWorkout = false

    private static var startWorkoutTitle: String {
        String(
            localized: "watch.lifecycle.startWorkout",
            defaultValue: "Start workout",
            comment: "Watch home & lifecycle start workout button"
        )
    }

    private static var hydrationTitle: String {
        String(
            localized: "watch.hydration.title",
            defaultValue: "Hydration",
            comment: "Watch home hydration quick-log navigation link"
        )
    }

    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    StrengthWorkoutView(viewModel: viewModel)
                } label: {
                    Label(Self.startWorkoutTitle, systemImage: "dumbbell.fill")
                        .tint(theme.watchAccent)
                }
                .accessibilityLabel(Self.startWorkoutTitle)

                NavigationLink {
                    WatchHydrationView()
                } label: {
                    Label(Self.hydrationTitle, systemImage: "drop.fill")
                        .tint(theme.watchAccent)
                }
                .accessibilityLabel(Self.hydrationTitle)
            }
            .navigationTitle("VitalStride")
            .navigationDestination(isPresented: $isShowingStrengthWorkout) {
                StrengthWorkoutView(viewModel: viewModel)
            }
        }
        .onAppear {
            handleAutoStartIfNeeded()
        }
        .onChange(of: autoStartTrigger.requestID) { _, _ in
            handleAutoStartIfNeeded()
        }
    }

    private func handleAutoStartIfNeeded() {
        guard autoStartTrigger.consumeAutoStartIfNeeded() else { return }
        isShowingStrengthWorkout = true
        viewModel.startWorkoutIfNeeded()
    }
}

// MARK: - StrengthWorkoutView

/// Watch-side start / active / end UI for the strength-training session
/// (ADR-0010 narrow scope). When the session is `.active` this view
/// hands off to `WatchInWorkoutView` which renders the `v01` basalt bento
/// (or configured preset) from the merged display state.
struct StrengthWorkoutView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var viewModel: WatchWorkoutLifecycleViewModel
    @StateObject private var displayModel: WatchWorkoutViewModel

    init(viewModel: WatchWorkoutLifecycleViewModel) {
        self.viewModel = viewModel
        self._displayModel = StateObject(
            wrappedValue: WatchDisplaySenderFactory.makeViewModel(
                manager: viewModel.manager,
                maxHeartRate: viewModel.maxHeartRate
            )
        )
    }

    var body: some View {
        Group {
            if viewModel.state == .active {
                WatchInWorkoutView(
                    viewModel: displayModel,
                    onSessionEnded: { viewModel.markSessionEnded() }
                )
                .navigationBarBackButtonHidden(true)
            } else {
                VStack(spacing: 12) {
                    headerView
                    controlView
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.watchCanvas)
                .navigationTitle(
                    String(
                        localized: "watch.lifecycle.strengthTitle",
                        defaultValue: "Strength Training",
                        comment: "Watch strength workout title"
                    )
                )
            }
        }
        .onAppear {
            if viewModel.state == .active {
                displayModel.start()
            }
        }
        .onDisappear {
            if viewModel.state != .active {
                displayModel.stop()
            }
        }
        .onChange(of: viewModel.state) { _, new in
            switch new {
            case .active:
                displayModel.start()
            case .idle, .ending:
                displayModel.stop()
            case .failed, .requestingAuthorization, .starting:
                break
            }
        }
    }

    @ViewBuilder
    private var headerView: some View {
        switch viewModel.state {
        case .idle:
            Text(
                String(
                    localized: "watch.lifecycle.ready",
                    defaultValue: "Ready to start",
                    comment: "Watch workout: idle prompt"
                )
            )
            .font(.headline)
            .foregroundStyle(theme.watchText2)
        case .requestingAuthorization:
            ProgressView()
                .tint(theme.watchAccent)
            Text(
                String(
                    localized: "watch.lifecycle.requestingAuth",
                    defaultValue: "Requesting HealthKit access…",
                    comment: "Watch workout: requesting auth"
                )
            )
            .font(.footnote)
            .foregroundStyle(theme.watchText2)
        case .starting:
            ProgressView()
                .tint(theme.watchAccent)
            Text(
                String(
                    localized: "watch.lifecycle.starting",
                    defaultValue: "Starting…",
                    comment: "Watch workout: starting"
                )
            )
            .font(.footnote)
            .foregroundStyle(theme.watchText2)
        case .active:
            Text(
                String(
                    localized: "watch.lifecycle.inWorkout",
                    defaultValue: "In workout",
                    comment: "Watch workout: active"
                )
            )
            .font(.headline)
            .foregroundStyle(theme.watchAccent)
        case .ending:
            ProgressView()
                .tint(theme.watchAccent)
            Text(
                String(
                    localized: "watch.lifecycle.ending",
                    defaultValue: "Ending workout…",
                    comment: "Watch workout: ending"
                )
            )
            .font(.footnote)
            .foregroundStyle(theme.watchText2)
        case .failed:
            VStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.heartAlert)
                    .accessibilityHidden(true)
                Text(
                    viewModel.failureReason
                        ?? String(
                            localized: "watch.lifecycle.startFailed",
                            defaultValue: "Unable to start workout",
                            comment: "Watch workout: failed"
                        )
                )
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.watchText1)
            }
        }
    }

    @ViewBuilder
    private var controlView: some View {
        switch viewModel.state {
        case .idle:
            Button {
                viewModel.startWorkoutTapped()
            } label: {
                Label(
                    String(
                        localized: "watch.lifecycle.startWorkout",
                        defaultValue: "Start workout",
                        comment: "Watch workout: start button"
                    ),
                    systemImage: "play.fill"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.onInteractiveFill)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(theme.interactiveFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
            .accessibilityLabel(
                String(
                    localized: "watch.lifecycle.startWorkout",
                    defaultValue: "Start workout",
                    comment: "Watch workout: start button a11y"
                )
            )

        case .failed:
            Button {
                viewModel.startWorkoutTapped()
            } label: {
                Label(
                    String(
                        localized: "watch.lifecycle.retryStart",
                        defaultValue: "Retry workout",
                        comment: "Watch workout: retry start button"
                    ),
                    systemImage: "arrow.clockwise"
                )
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.onInteractiveFill)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(theme.interactiveFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
            .accessibilityLabel(
                String(
                    localized: "watch.lifecycle.retryStart",
                    defaultValue: "Retry workout",
                    comment: "Watch workout: retry start button a11y"
                )
            )

        case .active:
            Button(role: .destructive) {
                viewModel.endWorkoutTapped(save: true)
            } label: {
                Label(
                    String(
                        localized: "watch.controls.end",
                        defaultValue: "End workout",
                        comment: "Watch workout: end button"
                    ),
                    systemImage: "stop.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(
                String(
                    localized: "watch.controls.end",
                    defaultValue: "End workout",
                    comment: "Watch workout: end button a11y"
                )
            )

        case .requestingAuthorization, .starting, .ending:
            EmptyView()
        }
    }
}

#Preview("WatchContentView — idle") {
    WatchContentView()
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("StrengthWorkoutView — active") {
    NavigationStack {
        StrengthWorkoutView(
            viewModel: WatchWorkoutLifecycleViewModel(
                manager: NoopWorkoutSessionManager(),
                initialState: .active
            )
        )
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("StrengthWorkoutView — failed") {
    NavigationStack {
        StrengthWorkoutView(
            viewModel: WatchWorkoutLifecycleViewModel(
                manager: NoopWorkoutSessionManager(),
                initialState: .failed(
                    String(
                        localized: "watch.lifecycle.startFailed",
                        defaultValue: "Unable to start workout",
                        comment: "preview failure"
                    )
                )
            )
        )
    }
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}
