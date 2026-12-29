import Foundation
import HealthKit
import os

// MARK: - Protocol

public protocol WorkoutSessionManaging: Sendable {
    /// Start a workout session. Throws when the underlying platform session
    /// (`HKWorkoutSession` on watchOS) cannot be constructed / activated —
    /// callers MUST surface the failure to the UI so users see an error state
    /// instead of a stuck-in-idle UI or a false `.active` transition.
    func startSession() async throws
    @discardableResult
    func endSession(save: Bool) async -> String?
    /// Optional workout-keyed start so shared phone-side session managers can
    /// track which workout currently owns HR forwarding.
    func startSession(workoutID: UUID?) async throws
    /// Optional workout-keyed end so a delayed termination from an older workout
    /// never deactivates a newer workout's session on a shared manager actor.
    @discardableResult
    func endSession(workoutID: UUID?, save: Bool) async -> String?

    /// Realtime HR samples pushed by the paired Watch during an active workout.
    /// On the watchOS-side manager this is a finished stream (Watch produces HR
    /// via `HKLiveWorkoutBuilder` and pushes to phone, not to itself).
    /// On iPhone this drives UI. HR values MUST NOT be logged (§I).
    ///
    /// `async` because the iPhone-side implementation is actor-isolated.
    func observeLiveWorkoutHeartRate() async -> AsyncStream<LiveHeartRatePayload>

    /// Connection-state signal so UI can render three states
    /// (unpaired / unreachable / reachable) without silently stalling.
    func observeConnectionState() async -> AsyncStream<WatchConnectionState>

    /// Latest workout state (iPhone → watch, latest-wins).
    func updateWorkoutState(_ snapshot: WorkoutStateSnapshot) async

    /// Latest screen config (iPhone → watch, low-frequency).
    func updateWatchScreenConfig(_ config: WatchScreenConfig) async

    /// SetCompleted events pushed from the watch.
    func observeSetCompleted() async -> AsyncStream<SetCompletedEvent>

    /// Latest `WorkoutStateSnapshot` decoded from the inbound WC
    /// application-context channel. Watch-side manager routes iPhone-pushed
    /// state here; phone-side manager returns a finished stream (phone is
    /// the SENDER of this payload). Latest-wins buffering — a subscriber
    /// that falls behind sees only the newest snapshot.
    func observeInboundWorkoutState() async -> AsyncStream<WorkoutStateSnapshot>

    /// Latest `WatchScreenConfig` decoded from the inbound WC
    /// application-context channel. Watch-side manager emits the deterministic
    /// `WatchScreenConfig.defaultConfig()` as the first value so the watch
    /// UI can render immediately — even before iPhone has pushed a config or
    /// during a WC handshake — then replaces it as real config arrives.
    /// Phone-side manager returns a finished stream.
    func observeInboundWatchScreenConfig() async -> AsyncStream<WatchScreenConfig>

    /// Live HR samples collected LOCALLY on the watch via HKLiveWorkoutBuilder,
    /// exposed to watch UI. Distinct from `observeLiveWorkoutHeartRate`
    /// (which is the iPhone-side receive stream). On non-watchOS this
    /// returns a finished stream. Latest-wins buffering — HR is
    /// display-only, we prefer the newest bpm to a queued stale one.
    /// HR values MUST NOT be logged (§I).
    func observeLocalHeartRate() async -> AsyncStream<LiveHeartRatePayload>

    /// Pause the active workout session (watchOS `HKWorkoutSession.pause()`).
    func pauseSession() async

    /// Resume a paused workout session (watchOS `HKWorkoutSession.resume()`).
    func resumeSession() async

    /// Observe whether the active workout session is currently paused.
    /// Watch-side manager emits `true` on `.paused` and `false` on `.running`.
    /// Non-watchOS / default returns a finished stream.
    func observeSessionPaused() async -> AsyncStream<Bool>

    /// Cumulative active energy burned (in kilocalories) collected locally on
    /// the watch via `HKLiveWorkoutBuilder` (`HKQuantityType(.activeEnergyBurned)`).
    /// Strictly display-only; values MUST NOT be logged (§I).
    func observeLocalActiveEnergyKcal() async -> AsyncStream<Double>

    /// Outbound watch → iPhone transport owned by the session manager.
    /// Watch UI reuses this instance to send `SetCompletedEvent` without
    /// instantiating a second `DefaultWatchToPhoneSender` that would clobber
    /// `WCSession.default.delegate`.
    var watchToPhoneSender: any WatchToPhoneSending { get }

    /// Actively re-evaluate the underlying WatchConnectivity session state
    /// (activating if needed), broadcast any change to active
    /// `observeConnectionState()` subscribers, and return the latest state.
    func refreshWatchConnectionState() async -> WatchConnectionState
}

extension WorkoutSessionManaging {
    public func startSession(workoutID: UUID?) async throws {
        try await startSession()
    }

    @discardableResult
    public func endSession(workoutID: UUID?, save: Bool) async -> String? {
        await endSession(save: save)
    }

    public var watchToPhoneSender: any WatchToPhoneSending {
        NoopWatchToPhoneSender()
    }

    public func refreshWatchConnectionState() async -> WatchConnectionState {
        .unsupported
    }

    public func observeInboundWorkoutState() async -> AsyncStream<WorkoutStateSnapshot> {
        AsyncStream { $0.finish() }
    }

    public func observeInboundWatchScreenConfig() async -> AsyncStream<WatchScreenConfig> {
        AsyncStream { $0.finish() }
    }

    public func observeLocalHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
        AsyncStream { $0.finish() }
    }

    public func pauseSession() async {}

    public func resumeSession() async {}

    public func observeSessionPaused() async -> AsyncStream<Bool> {
        AsyncStream { $0.finish() }
    }

    public func observeLocalActiveEnergyKcal() async -> AsyncStream<Double> {
        AsyncStream { $0.finish() }
    }
}

extension WorkoutSessionManaging {
    public func observeLiveWorkoutHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
        AsyncStream { $0.finish() }
    }

    public func observeConnectionState() async -> AsyncStream<WatchConnectionState> {
        AsyncStream { $0.finish() }
    }

    public func updateWorkoutState(_ snapshot: WorkoutStateSnapshot) async {}
    public func updateWatchScreenConfig(_ config: WatchScreenConfig) async {}
    public func observeSetCompleted() async -> AsyncStream<SetCompletedEvent> {
        AsyncStream { $0.finish() }
    }
}

// MARK: - Connection State

public enum WatchConnectionState: Sendable, Equatable {
    /// `WCSession.isSupported()` is false (e.g. macOS or unsupported device).
    case unsupported
    /// Paired Watch not detected.
    case notPaired
    /// Watch app not installed on the paired device.
    case notInstalled
    /// Paired + installed but session not currently reachable (Watch asleep,
    /// out of range, etc.). Streams keep flowing whatever we can deliver.
    case unreachable
    /// Session active + reachable.
    case reachable
}

// MARK: - NoopWorkoutSessionManager

public struct NoopWorkoutSessionManager: WorkoutSessionManaging {
    public init() {}
    public func startSession() async throws {}
    public func endSession(save: Bool) async -> String? { nil }
    // observe*/update* inherit default no-op impls from the protocol extension.
}

// MARK: - Callback gating helper
//
// Extracted so the lifecycle gate (session ended? callback for a stale
// builder?) is unit-testable without constructing an `HKLiveWorkoutBuilder`
// (which requires a real `HKHealthStore` + workout session). The delegate
// method just forwards to this pure function.

enum WorkoutBuilderGate {
    /// Whether an HR-collection callback should be honored right now.
    /// - `sessionActive`: `session != nil` in the manager.
    /// - `activeBuilderID`: identity of the currently-owned builder, if any.
    /// - `callbackBuilderID`: identity of the builder that invoked the callback.
    static func shouldProcess(
        sessionActive: Bool,
        activeBuilderID: ObjectIdentifier?,
        callbackBuilderID: ObjectIdentifier
    ) -> Bool {
        guard sessionActive, let active = activeBuilderID else { return false }
        return active == callbackBuilderID
    }
}

// MARK: - WatchWorkoutInboundStore
//
// Actor-isolated fan-out for iPhone → watch payloads decoded from the WC
// application-context (or messages) channel. Platform-neutral so it can be
// unit-tested without any watchOS build. On watch, it's plugged into
// `WorkoutSessionManager` via `WatchInboundReceiving`; the WC shim decodes
// synchronously off the delegate queue (see `WatchToPhoneSender.swift`) and
// hops into this actor with a Sendable message.
//
// Semantics:
//   * `observeInboundWorkoutState()` — bounded newest-value (buffer 1). Emits
//     nothing until a first state arrives; latest-wins.
//   * `observeInboundWatchScreenConfig()` — bounded newest-value (buffer 1).
//     Emits `WatchScreenConfig.defaultConfig()` synchronously on subscribe
//     so watch UI is never blank (spec §7 "Watch fallback"). Subsequent
//     values from `apply(...)` replace it.
//   * `observeLocalHeartRate()` — bounded newest-value (buffer 1). HR is
//     display-only, we prefer the newest bpm.
//   * Malformed payloads → dropped with a privacy-safe log.
//   * Reverse-direction / wrong-channel payloads → dropped with a
//     privacy-safe log (contract enforcement, see PhoneWorkoutSessionManager).

public actor WatchWorkoutInboundStore: WatchInboundReceiving {
    private nonisolated let logger: Logger

    private var latestState: WorkoutStateSnapshot?
    private var latestConfig: WatchScreenConfig?
    private var latestActiveEnergyKcal: Double?
    private var latestSessionPaused: Bool = false
    private var stateContinuations: [UUID: AsyncStream<WorkoutStateSnapshot>.Continuation] = [:]
    private var configContinuations: [UUID: AsyncStream<WatchScreenConfig>.Continuation] = [:]
    private var hrContinuations: [UUID: AsyncStream<LiveHeartRatePayload>.Continuation] = [:]
    private var activeEnergyContinuations: [UUID: AsyncStream<Double>.Continuation] = [:]
    private var pausedContinuations: [UUID: AsyncStream<Bool>.Continuation] = [:]

    public init() {
        self.logger = Logger(subsystem: "com.vitalstride", category: "WatchInboundStore")
    }

    // MARK: Read side (streams)

    public func observeInboundWorkoutState() -> AsyncStream<WorkoutStateSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<WorkoutStateSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        stateContinuations[id] = continuation
        if let latestState {
            continuation.yield(latestState)
        }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeStateContinuation(id) }
        }
        return stream
    }

    public func observeInboundWatchScreenConfig() -> AsyncStream<WatchScreenConfig> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<WatchScreenConfig>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        configContinuations[id] = continuation
        // Spec §7 "Watch fallback": watch UI must never render blank. Emit the
        // deterministic default first, then replace as real config arrives.
        continuation.yield(latestConfig ?? WatchScreenConfig.defaultConfig())
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeConfigContinuation(id) }
        }
        return stream
    }

    public func observeLocalHeartRate() -> AsyncStream<LiveHeartRatePayload> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<LiveHeartRatePayload>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        hrContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeHRContinuation(id) }
        }
        return stream
    }

    public func observeLocalActiveEnergyKcal() -> AsyncStream<Double> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Double>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        activeEnergyContinuations[id] = continuation
        if let latestActiveEnergyKcal {
            continuation.yield(latestActiveEnergyKcal)
        }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeActiveEnergyContinuation(id) }
        }
        return stream
    }

    public func observeSessionPaused() -> AsyncStream<Bool> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Bool>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        pausedContinuations[id] = continuation
        continuation.yield(latestSessionPaused)
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removePausedContinuation(id) }
        }
        return stream
    }

    // MARK: Write side (inbound + local HR)

    /// Ingest a decoded inbound message. Only iPhone→watch payloads are
    /// honored; watch→iPhone payloads on this side are reverse-direction
    /// (dropped and logged).
    public func apply(_ message: WatchConnectivityMessage) {
        switch message {
        case .workoutState(let snapshot):
            latestState = snapshot
            for continuation in stateContinuations.values {
                continuation.yield(snapshot)
            }
            // Privacy §I: log setCount + progress counters only, never reps/weight values.
            logger.info(
                "watch_inbound_state_applied setCount=\(snapshot.sets.count, privacy: .public) progress=\(snapshot.progress.completedSetCount, privacy: .public)/\(snapshot.progress.totalSetCount, privacy: .public)"
            )
        case .watchScreenConfig(let config):
            latestConfig = config
            for continuation in configContinuations.values {
                continuation.yield(config)
            }
            logger.info(
                "watch_inbound_config_applied preset=\(config.preset.rawValue, privacy: .public) modules=\(config.enabledModules.count, privacy: .public)"
            )
        case .liveHeartRate:
            // Reverse direction on the watch — watch is the SENDER of HR.
            logger.info("watch_inbound_ignored_reverse_payload kind=liveHeartRate")
        case .setCompleted:
            logger.info("watch_inbound_ignored_reverse_payload kind=setCompleted")
        }
    }

    /// Broadcast a locally-collected HR sample to watch-UI subscribers of
    /// `observeLocalHeartRate()`. Values MUST NOT be logged (§I).
    public func broadcastLocalHR(_ payload: LiveHeartRatePayload) {
        guard payload.isPhysiologicallyPlausible else {
            // Never log bpm; log rejection reason only.
            logger.info("watch_local_hr_rejected reason=out_of_range")
            return
        }
        for continuation in hrContinuations.values {
            continuation.yield(payload)
        }
        // Privacy §I: log sampleType + count only.
        logger.info("watch_local_hr_broadcast sampleType=heartRate count=1")
    }

    /// Broadcast cumulative active energy burned (in kcal) to watch-UI
    /// subscribers of `observeLocalActiveEnergyKcal()`. Values MUST NOT be
    /// logged (§I).
    public func broadcastLocalActiveEnergyKcal(_ kcal: Double) {
        guard kcal.isFinite, kcal >= 0 else {
            logger.info("watch_local_energy_rejected reason=out_of_range")
            return
        }
        latestActiveEnergyKcal = kcal
        for continuation in activeEnergyContinuations.values {
            continuation.yield(kcal)
        }
        // Privacy §I: log sampleType + count only; NEVER log the kcal value.
        logger.info("watch_local_energy_broadcast sampleType=activeEnergyBurned count=1")
    }

    /// Broadcast workout session pause/resume state to watch-UI subscribers of
    /// `observeSessionPaused()`.
    public func broadcastSessionPaused(_ isPaused: Bool) {
        latestSessionPaused = isPaused
        for continuation in pausedContinuations.values {
            continuation.yield(isPaused)
        }
        logger.info("watch_session_paused_broadcast paused=\(isPaused, privacy: .public)")
    }

    /// Reset transient per-session metrics (active energy + paused state) when
    /// a session starts or ends so stale readings never bleed into a new workout.
    public func resetSessionMetrics() {
        latestActiveEnergyKcal = nil
        latestSessionPaused = false
        for continuation in pausedContinuations.values {
            continuation.yield(false)
        }
    }

    /// Terminate all outstanding streams. Called on session end or store
    /// tear-down so subscribers observe stream termination deterministically.
    public func finishAllStreams() {
        for continuation in stateContinuations.values { continuation.finish() }
        for continuation in configContinuations.values { continuation.finish() }
        for continuation in hrContinuations.values { continuation.finish() }
        for continuation in activeEnergyContinuations.values { continuation.finish() }
        for continuation in pausedContinuations.values { continuation.finish() }
        stateContinuations.removeAll()
        configContinuations.removeAll()
        hrContinuations.removeAll()
        activeEnergyContinuations.removeAll()
        pausedContinuations.removeAll()
    }

    // MARK: Internal cleanup

    private func removeStateContinuation(_ id: UUID) {
        stateContinuations[id] = nil
    }

    private func removeConfigContinuation(_ id: UUID) {
        configContinuations[id] = nil
    }

    private func removeHRContinuation(_ id: UUID) {
        hrContinuations[id] = nil
    }

    private func removeActiveEnergyContinuation(_ id: UUID) {
        activeEnergyContinuations[id] = nil
    }

    private func removePausedContinuation(_ id: UUID) {
        pausedContinuations[id] = nil
    }

    // MARK: WatchInboundReceiving (nonisolated bridge)
    //
    // Same pattern as PhoneWorkoutSessionManager — decode `[String: Any]`
    // synchronously in the nonisolated method (the Sendable
    // `WatchConnectivityMessage` crosses safely), then hop into the actor.

    public nonisolated func inboundDidReceiveApplicationContext(_ dictionary: [String: Any]) {
        let decoded: WatchConnectivityMessage
        do {
            decoded = try WatchConnectivityCodec.decodeDictionary(dictionary)
        } catch {
            // Never crash on malformed input; log kind of failure only.
            logger.info(
                "watch_inbound_decode_failed source=applicationContext reason=\(String(describing: error), privacy: .public)"
            )
            return
        }
        Task { await self.apply(decoded) }
    }

    public nonisolated func inboundDidReceiveMessage(_ dictionary: [String: Any]) {
        let decoded: WatchConnectivityMessage
        do {
            decoded = try WatchConnectivityCodec.decodeDictionary(dictionary)
        } catch {
            logger.info(
                "watch_inbound_decode_failed source=message reason=\(String(describing: error), privacy: .public)"
            )
            return
        }
        // iPhone → watch state/config normally arrive via applicationContext;
        // if a producer routes them via sendMessage we still accept them
        // (contract flexibility). Reverse-direction payloads are handled in
        // `apply` and dropped with a log.
        Task { await self.apply(decoded) }
    }
}



/// Error thrown by `WorkoutSessionManager.startSession()` on watchOS so
/// callers can drive a `.failed` UI state instead of a silent stuck-idle.
public enum WorkoutSessionStartError: Error, Sendable, Equatable {
    /// `HKWorkoutSession` construction failed (unavailable, mis-configured).
    case sessionUnavailable(String)
    /// `HKLiveWorkoutBuilder.beginCollection(at:)` failed after the session
    /// started; the session was rolled back before this is thrown.
    case beginCollectionFailed(String)
    /// Attempted to start while another session was already active.
    case alreadyActive
}

// MARK: - WorkoutSessionManager

#if os(watchOS)

@available(watchOS 5.0, *)
public final class WorkoutSessionManager: NSObject, WorkoutSessionManaging, @unchecked Sendable {
    private let healthStore: HKHealthStore
    private let sender: any WatchToPhoneSending
    private let inboundStore: WatchWorkoutInboundStore
    private let logger: Logger
    private let lock = NSLock()

    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var activeBuilderID: ObjectIdentifier?
    private var isMirroringToCompanion = false
    private var pushedHRSampleCount = 0

    public init(
        healthStore: HKHealthStore,
        sender: any WatchToPhoneSending = NoopWatchToPhoneSender(),
        inboundStore: WatchWorkoutInboundStore = WatchWorkoutInboundStore()
    ) {
        self.healthStore = healthStore
        self.sender = sender
        self.inboundStore = inboundStore
        self.logger = Logger(subsystem: "com.vitalstride", category: "WorkoutSession")
        super.init()
    }

    /// Exposes the inbound store for callers that want to hand it to
    /// `DefaultWatchToPhoneSender.setInboundReceiver(_:)` (or set it as the
    /// initial receiver at sender-construction time).
    public var inboundReceiver: any WatchInboundReceiving { inboundStore }

    public var watchToPhoneSender: any WatchToPhoneSending { sender }

    public func observeInboundWorkoutState() async -> AsyncStream<WorkoutStateSnapshot> {
        await inboundStore.observeInboundWorkoutState()
    }

    public func observeInboundWatchScreenConfig() async -> AsyncStream<WatchScreenConfig> {
        await inboundStore.observeInboundWatchScreenConfig()
    }

    public func observeLocalHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
        await inboundStore.observeLocalHeartRate()
    }

    public func observeLocalActiveEnergyKcal() async -> AsyncStream<Double> {
        await inboundStore.observeLocalActiveEnergyKcal()
    }

    public func observeSessionPaused() async -> AsyncStream<Bool> {
        await inboundStore.observeSessionPaused()
    }

    public func pauseSession() async {
        let currentSession = lock.withLock { session }
        guard let currentSession else { return }
        currentSession.pause()
        await inboundStore.broadcastSessionPaused(true)
        logger.info("workout_session_pause_requested")
    }

    public func resumeSession() async {
        let currentSession = lock.withLock { session }
        guard let currentSession else { return }
        currentSession.resume()
        await inboundStore.broadcastSessionPaused(false)
        logger.info("workout_session_resume_requested")
    }

    public func startSession() async throws {
        guard lock.withLock({ session == nil }) else {
            logger.info("workout_session_start_skipped reason=already_active")
            throw WorkoutSessionStartError.alreadyActive
        }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining

        let newSession: HKWorkoutSession
        do {
            newSession = try HKWorkoutSession(
                healthStore: healthStore,
                configuration: configuration
            )
        } catch {
            logger.error(
                "workout_session_start_failed stage=create error=\(error.localizedDescription, privacy: .private)"
            )
            throw WorkoutSessionStartError.sessionUnavailable(error.localizedDescription)
        }
        newSession.delegate = self

        let newBuilder = newSession.associatedWorkoutBuilder()
        newBuilder.dataSource = HKLiveWorkoutDataSource(
            healthStore: healthStore,
            workoutConfiguration: configuration
        )
        newBuilder.delegate = self

        let startDate = Date()
        newSession.startActivity(with: startDate)

        do {
            try await newBuilder.beginCollection(at: startDate)
        } catch {
            // Roll back so the manager stays in a clean idle state and the
            // caller sees the failure.
            newSession.end()
            logger.error(
                "workout_session_start_failed stage=beginCollection error=\(error.localizedDescription, privacy: .private)"
            )
            throw WorkoutSessionStartError.beginCollectionFailed(error.localizedDescription)
        }

        lock.withLock {
            self.session = newSession
            self.builder = newBuilder
            self.activeBuilderID = ObjectIdentifier(newBuilder)
            self.isMirroringToCompanion = false
            self.pushedHRSampleCount = 0
        }
        await inboundStore.resetSessionMetrics()

        // Best-effort companion mirroring (watchOS 10+): keeps a low-latency
        // HealthKit remote workout channel alive while the wrist is lowered.
        // Failure on simulator or unpaired devices MUST NOT roll back the
        // local workout session and MUST NOT log any health values (§I).
        if #available(watchOS 10.0, *) {
            do {
                try await newSession.startMirroringToCompanionDevice()
                lock.withLock {
                    if self.session === newSession {
                        self.isMirroringToCompanion = true
                    }
                }
                logger.info("workout_session_mirroring status=started")
            } catch {
                logger.info("workout_session_mirroring status=unavailable")
            }
        }

        logger.info("workout_session_started activityType=traditionalStrengthTraining")
    }

    public func endSession(save: Bool) async -> String? {
        let (currentSession, currentBuilder, hrCount) = lock.withLock {
            let result = (session, builder, pushedHRSampleCount)
            session = nil
            builder = nil
            activeBuilderID = nil
            isMirroringToCompanion = false
            pushedHRSampleCount = 0
            return result
        }

        guard let currentSession, let currentBuilder else {
            return nil
        }

        await inboundStore.resetSessionMetrics()
        let endDate = Date()

        currentSession.end()

        do {
            try await currentBuilder.endCollection(at: endDate)

            if save {
                let hkWorkout = try await currentBuilder.finishWorkout()
                logger.info("workout_session_ended saved=true hrPushed=\(hrCount, privacy: .public)")
                return hkWorkout?.uuid.uuidString
            } else {
                currentBuilder.discardWorkout()
                logger.info("workout_session_ended saved=false hrPushed=\(hrCount, privacy: .public)")
                return nil
            }
        } catch {
            logger.error(
                "workout_session_end_failed error=\(error.localizedDescription, privacy: .private)"
            )
            return nil
        }
    }

    // MARK: HR push helper

    /// Extract HR quantity samples from a builder statistics update and push
    /// each via `sender`. Privacy §I: NEVER log the bpm value; count only.
    ///
    /// Callers MUST have already confirmed via `WorkoutBuilderGate` that this
    /// callback belongs to the currently-active builder — HKLiveWorkoutBuilder
    /// occasionally delivers a trailing callback after the session ends, and
    /// pushing HR from that stale callback would leak samples that don't
    /// belong to any live workout.
    private func pushHRSamplesIfAvailable(
        collectedTypes: Set<HKSampleType>,
        from builder: HKLiveWorkoutBuilder
    ) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType) else { return }
        guard let stats = builder.statistics(for: hrType) else { return }
        guard let mostRecent = stats.mostRecentQuantity() else { return }
        guard let dateInterval = stats.mostRecentQuantityDateInterval() else { return }

        let bpm = mostRecent.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        let payload = LiveHeartRatePayload(
            bpm: bpm,
            timestamp: dateInterval.end,
            sourceName: "Apple Watch"
        )
        guard payload.isPhysiologicallyPlausible else {
            // Never log bpm; log rejection reason only.
            logger.info("workout_hr_rejected reason=out_of_range")
            return
        }
        // Broadcast to local watch-UI subscribers via the inbound store.
        // Fire-and-forget: we're inside a synchronous HK delegate callback
        // and the actor-hop is the standard Swift 6 pattern here. The store
        // is Sendable and holds only the watch-UI HR fan-out — it does not
        // log the bpm value.
        let localPayload = payload
        Task { [inboundStore] in
            await inboundStore.broadcastLocalHR(localPayload)
        }
        do {
            try sender.send(.liveHeartRate(payload))
            lock.withLock { pushedHRSampleCount += 1 }
            logger.info("workout_hr_pushed sampleType=heartRate count=1")
        } catch WatchConnectivityBridgeError.notReachable {
            // Do not log the value. `.notReachable` is expected when phone is
            // asleep or wrist is down — best-effort fallback through the
            // mirrored HKWorkoutSession channel if active.
            logger.info("workout_hr_push_failed reason=notReachable")
            if #available(watchOS 10.0, *) {
                let (currentSession, mirroringActive) = lock.withLock {
                    (self.session, self.isMirroringToCompanion)
                }
                if mirroringActive,
                   let currentSession,
                   let data = try? WatchConnectivityCodec.encode(.liveHeartRate(payload))
                {
                    let logger = self.logger
                    Task {
                        do {
                            try await currentSession.sendToRemoteWorkoutSession(data: data)
                            logger.info("workout_hr_mirror_pushed sampleType=heartRate count=1")
                        } catch {
                            logger.info("workout_hr_mirror_push_failed sampleType=heartRate")
                        }
                    }
                }
            }
        } catch {
            // Do not log the value — record kind only.
            logger.info("workout_hr_push_failed reason=\(String(describing: error), privacy: .public)")
        }
    }

    /// Extract cumulative active energy burned (kcal) from a builder statistics
    /// update and broadcast locally for Watch Page 2 UI. Privacy §I: NEVER log
    /// the numeric kcal value; log sampleType/count only inside `inboundStore`.
    private func broadcastActiveEnergyIfAvailable(
        collectedTypes: Set<HKSampleType>,
        from builder: HKLiveWorkoutBuilder
    ) {
        let energyType = HKQuantityType(.activeEnergyBurned)
        guard collectedTypes.contains(energyType) else { return }
        guard let stats = builder.statistics(for: energyType) else { return }
        guard let sumQuantity = stats.sumQuantity() else { return }

        let kcal = sumQuantity.doubleValue(for: .kilocalorie())
        guard kcal.isFinite, kcal >= 0 else {
            logger.info("workout_energy_rejected reason=out_of_range")
            return
        }
        Task { [inboundStore] in
            await inboundStore.broadcastLocalActiveEnergyKcal(kcal)
        }
    }
}

// MARK: - HKWorkoutSessionDelegate

@available(watchOS 5.0, *)
extension WorkoutSessionManager: HKWorkoutSessionDelegate {
    public func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        logger.info(
            "workout_session_state from=\(fromState.rawValue) to=\(toState.rawValue)"
        )
        switch toState {
        case .paused:
            Task { [inboundStore] in
                await inboundStore.broadcastSessionPaused(true)
            }
        case .running:
            Task { [inboundStore] in
                await inboundStore.broadcastSessionPaused(false)
            }
        default:
            break
        }
    }

    public func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didFailWithError error: any Error
    ) {
        logger.error(
            "workout_session_error error=\(error.localizedDescription, privacy: .private)"
        )
        lock.withLock {
            session = nil
            builder = nil
            activeBuilderID = nil
            isMirroringToCompanion = false
        }
    }
}

// MARK: - HKLiveWorkoutBuilderDelegate

@available(watchOS 5.0, *)
extension WorkoutSessionManager: HKLiveWorkoutBuilderDelegate {
    public func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        // Lifecycle gate — reject callbacks that belong to a builder we no
        // longer own (session ended, session was replaced, or session failed
        // with `didFailWithError`). This prevents HKLiveWorkoutBuilder's
        // trailing callbacks from pushing stray HR after end/failure.
        let (sessionActive, activeID) = lock.withLock {
            (self.session != nil, self.activeBuilderID)
        }
        let callbackID = ObjectIdentifier(workoutBuilder)
        guard WorkoutBuilderGate.shouldProcess(
            sessionActive: sessionActive,
            activeBuilderID: activeID,
            callbackBuilderID: callbackID
        ) else {
            logger.info("workout_builder_callback_ignored reason=stale_or_inactive")
            return
        }
        pushHRSamplesIfAvailable(collectedTypes: collectedTypes, from: workoutBuilder)
        broadcastActiveEnergyIfAvailable(collectedTypes: collectedTypes, from: workoutBuilder)
    }

    public func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // No HR value — nothing to forward here. Kept to satisfy protocol.
    }
}

#endif // os(watchOS)
