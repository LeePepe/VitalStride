// swiftlint:disable file_length type_body_length
import HealthKitService
import XCTest
import os

@testable import VitalStrideWatch_Watch_App

// MARK: - WatchWorkoutViewModelTests
//
// Focused unit tests for the MY-1290 `WatchWorkoutViewModel` reducers
// (HR + connection transitions, snapshot/config application) and the
// MY-1292 complete-set sender seam.
//
// Strict-concurrency design (§Constitution II — Swift 6):
//   * `FakeWorkoutSessionManager` is an `actor` — its mutable
//     continuation storage is protected by actor isolation, not
//     `@unchecked Sendable`. The protocol methods are already `async`
//     so an actor satisfies them naturally.
//   * `RecordingSender` uses `OSAllocatedUnfairLock<State>` (available
//     watchOS 10+) to satisfy `Sendable` without unchecked escapes.
//     `send(_:)` is a synchronous protocol requirement so an actor
//     cannot satisfy it directly.
//   * Setup does NOT sleep for a fixed budget. `manager` publishes
//     `awaitAllSubscribersReady()` — a `CheckedContinuation` that
//     resolves when the VM's four child tasks have each called their
//     `observe*` method, so subsequent `yieldX` calls are guaranteed
//     to have a live continuation. No slow-CI silent-miss window.
//   * "Wait for a value" is done via `vm.$display.values` async
//     iteration (deterministic — the loop wakes on every publish, not
//     on a wall-clock poll). A single racing sleep provides a hard
//     timeout so a mis-wired predicate still surfaces as a failure
//     instead of a hang.
//   * "Wait for the ABSENCE of an event" (e.g. implausible payloads
//     must be silently dropped) is proven by yielding a follow-up
//     valid event and asserting only the follow-up landed — no
//     fixed-time gamble.

@MainActor
final class WatchWorkoutViewModelTests: XCTestCase {
    // MARK: Fixtures

    private var manager: FakeWorkoutSessionManager!
    private var sender: RecordingSender!
    private var vm: WatchWorkoutViewModel!
    private var fixedClock: Date = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        try await super.setUp()
        manager = FakeWorkoutSessionManager()
        sender = RecordingSender()
        let capturedClock = fixedClock
        vm = WatchWorkoutViewModel(
            manager: manager,
            sender: sender,
            clock: { capturedClock }
        )
        vm.start()
        // Deterministic readiness: the actor signals when the VM's four
        // stream subscribers have attached, so subsequent yields are
        // guaranteed to be delivered. Bounded so a wiring regression
        // fails loudly (2s) instead of hanging.
        //
        // `awaitAllSubscribersReady()` is cancellation-aware — the
        // sibling deadline task in `withTimeout` cancels the enclosing
        // task group, and the readiness continuation throws
        // `CancellationError` so the group actually returns instead of
        // waiting forever on a stranded `CheckedContinuation`.
        try await withTimeout(seconds: 2.0) { [manager] in
            guard let manager else { return }
            try await manager.awaitAllSubscribersReady()
        }
    }

    override func tearDown() async throws {
        vm.stop()
        await manager.finishAll()
        vm = nil
        sender = nil
        manager = nil
        try await super.tearDown()
    }

    // MARK: HR state transitions (spec §6a)

    func test_connection_reachable_beforeHR_yieldsConnectedNoData() async throws {
        await manager.yieldConnection(.reachable)
        try await waitForDisplay { $0.hr == .connectedNoData }
        XCTAssertEqual(vm.display.hr, .connectedNoData)
    }

    func test_connection_unreachable_beforeLocalSample_yieldsNotConnected() async throws {
        await manager.yieldConnection(.reachable)
        try await waitForDisplay { $0.hr == .connectedNoData }

        await manager.yieldConnection(.unreachable)
        try await waitForDisplay { $0.hr == .notConnected }
        XCTAssertEqual(vm.display.hr, .notConnected)
    }

    func test_connection_unreachable_preservesLocalLiveHRAndZone() async throws {
        // Spec §4 & Design §7: once the Watch's own local sensor has
        // produced a live HR sample, companion phone `.unreachable`
        // (e.g. phone screen locked) MUST NOT clobber the watch's local
        // HR readout to `.notConnected`.
        // Default fallback maxHR = 190 → 130 / 190 = 68.4% → Zone 2.
        await manager.yieldLocalHR(makeHR(bpm: 130))
        try await waitForDisplay { $0.hr == .connected(bpm: 130, zone: 2) }

        await manager.yieldConnection(.unreachable)
        try await waitForDisplay { $0.connection == .unreachable }
        XCTAssertEqual(vm.display.hr, .connected(bpm: 130, zone: 2))
    }

    func test_connection_reachableAfterLiveSample_keepsLastGoodHR() async throws {
        // 128 / 190 = 67.3% → Zone 2.
        await manager.yieldLocalHR(makeHR(bpm: 128))
        try await waitForDisplay { $0.hr == .connected(bpm: 128, zone: 2) }

        await manager.yieldConnection(.reachable)
        try await waitForDisplay { $0.connection == .reachable }
        XCTAssertEqual(vm.display.hr, .connected(bpm: 128, zone: 2))
    }

    func test_localHR_recomputesRunningAvgPeak() async throws {
        // (80 + 100 + 120) / 3 = 100; peak = 120.
        await manager.yieldLocalHR(makeHR(bpm: 80))
        try await waitForDisplay { $0.averageBPM == 80 }
        await manager.yieldLocalHR(makeHR(bpm: 100))
        try await waitForDisplay { $0.averageBPM == 90 }
        await manager.yieldLocalHR(makeHR(bpm: 120))
        try await waitForDisplay { $0.averageBPM == 100 }
        XCTAssertEqual(vm.display.peakBPM, 120)
    }

    func test_localHR_rejectsImplausiblePayload() async throws {
        // isPhysiologicallyPlausible: 30 <= bpm <= 220.
        // 80 / 190 = 42.1% → Zone 1.
        await manager.yieldLocalHR(makeHR(bpm: 500))
        await manager.yieldLocalHR(makeHR(bpm: 80))
        try await waitForDisplay { $0.averageBPM == 80 }
        XCTAssertEqual(vm.display.averageBPM, 80)
        XCTAssertEqual(vm.display.peakBPM, 80)
        XCTAssertEqual(vm.display.hr, .connected(bpm: 80, zone: 1))
    }

    func test_localHR_mapsZ1ThroughZ5Boundaries_defaultMaxHR190() async throws {
        // Default fallback maxHR = 190:
        //   Z1 (<60%):   113 bpm (59.47%) → zone 1
        //   Z2 (60-69%): 114 bpm (60.00%) → zone 2
        //   Z3 (70-79%): 133 bpm (70.00%) → zone 3
        //   Z4 (80-89%): 152 bpm (80.00%) → zone 4
        //   Z5 (>=90%):  171 bpm (90.00%) → zone 5
        let cases: [(bpm: Double, expectedZone: Int)] = [
            (113, 1),
            (114, 2),
            (133, 3),
            (152, 4),
            (171, 5),
        ]
        for (bpm, expectedZone) in cases {
            await manager.yieldLocalHR(makeHR(bpm: bpm))
            let bpmInt = Int(bpm)
            try await waitForDisplay { $0.hr == .connected(bpm: bpmInt, zone: expectedZone) }
            XCTAssertEqual(vm.display.hr, .connected(bpm: bpmInt, zone: expectedZone))
        }
    }

    func test_localHR_usesInjectedCustomMaxHeartRate() async throws {
        let customManager = FakeWorkoutSessionManager()
        let customVM = WatchWorkoutViewModel(
            manager: customManager,
            sender: sender,
            maxHeartRate: 180,
            clock: { [fixedClock] in fixedClock }
        )
        customVM.start()
        defer { customVM.stop() }

        try await withTimeout(seconds: 2.0) {
            try await customManager.awaitAllSubscribersReady()
        }

        // At maxHR = 180:
        //   126 / 180 = 70.0% → Zone 3
        //   162 / 180 = 90.0% → Zone 5
        await customManager.yieldLocalHR(makeHR(bpm: 126))
        let deadline1 = Date().addingTimeInterval(2.0)
        while customVM.display.hr != .connected(bpm: 126, zone: 3) && Date() < deadline1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(customVM.display.hr, .connected(bpm: 126, zone: 3))

        await customManager.yieldLocalHR(makeHR(bpm: 162))
        let deadline2 = Date().addingTimeInterval(2.0)
        while customVM.display.hr != .connected(bpm: 162, zone: 5) && Date() < deadline2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(customVM.display.hr, .connected(bpm: 162, zone: 5))
        await customManager.finishAll()
    }

    // MARK: Config + snapshot reducers

    func test_configReducer_appliesLatestConfig() async throws {
        let cfg = WatchScreenConfig(
            preset: .hrFocus,
            enabledModules: [.heartRate, .primaryAction, .clock],
            updatedAt: fixedClock
        )
        await manager.yieldConfig(cfg)
        try await waitForDisplay { $0.config == cfg }
        XCTAssertEqual(vm.display.config, cfg)
    }

    func test_snapshotReducer_appliesSnapshotAndRecordsWorkoutID()
        async throws
    {
        let snapshot = makeSnapshot()
        await manager.yieldState(snapshot)
        try await waitForDisplay { $0.elapsedSeconds == snapshot.elapsedSeconds }
        XCTAssertEqual(vm.display.progress?.completedSetCount, 1)
        XCTAssertEqual(vm.display.progress?.totalSetCount, 3)
        XCTAssertEqual(vm.display.nextSet?.id, snapshot.sets[1].id)
    }

    // MARK: Complete-set sender seam (MY-1292 §5)

    func test_sendCompleteSet_guardsWhenNoWorkout() {
        // No snapshot pushed yet → currentWorkoutID is nil → sender
        // must not fire.
        vm.sendCompleteSet(actualReps: 8)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func test_sendCompleteSet_guardsWhenNoNextSet() async throws {
        // Snapshot with all sets completed → nextSet is nil → sender
        // must not fire.
        let completed = WorkoutStateSnapshot.PlannedSet(
            id: UUID(),
            index: 0,
            targetReps: 5,
            targetWeightKg: nil,
            isCompleted: true
        )
        let done = WorkoutStateSnapshot(
            workoutID: UUID(),
            currentExerciseID: UUID(),
            currentExerciseName: "Overhead Press",
            sets: [completed],
            elapsedSeconds: 60,
            progress: WorkoutStateSnapshot.Progress(completedSetCount: 1, totalSetCount: 1),
            updatedAt: fixedClock
        )
        await manager.yieldState(done)
        try await waitForDisplay { $0.elapsedSeconds != nil }

        vm.sendCompleteSet(actualReps: nil)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func test_sendCompleteSet_happyPath_sendsEventWithClockTimestamp() async throws {
        let snapshot = makeSnapshot()
        await manager.yieldState(snapshot)
        try await waitForDisplay { $0.nextSet?.id == snapshot.sets[1].id }

        vm.sendCompleteSet(actualReps: 9)

        XCTAssertEqual(sender.sent.count, 1)
        let event = try XCTUnwrap(sender.sent.first)
        XCTAssertEqual(event.workoutID, snapshot.workoutID)
        XCTAssertEqual(event.setID, snapshot.sets[1].id)
        XCTAssertEqual(event.actualReps, 9)
        XCTAssertEqual(event.completedAt, fixedClock)
    }

    func test_sendCompleteSet_swallowsSendError_noRethrow() async throws {
        sender.primeError(WatchConnectivityBridgeError.notReachable)
        let snapshot = makeSnapshot()
        await manager.yieldState(snapshot)
        try await waitForDisplay { $0.nextSet?.id == snapshot.sets[1].id }

        // Should NOT throw or crash; error is logged internally.
        vm.sendCompleteSet(actualReps: nil)

        // Sender was still attempted exactly once — sent count is 0
        // because the recording sender rethrows before recording.
        XCTAssertEqual(sender.attemptCount, 1)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    // MARK: Lifecycle

    func test_stopIsIdempotent_andStartIsIdempotent() {
        // Second stop should not throw or cancel again.
        vm.stop()
        vm.stop()
        // Second start after stop is allowed and re-attaches subscribers.
        vm.start()
        vm.start()
        // Just ensure no crash — real behaviour is covered by other tests.
    }

    func test_reset_returnsDisplayToInitial() async throws {
        await manager.yieldState(makeSnapshot())
        try await waitForDisplay { $0.elapsedSeconds != nil }
        vm.reset()
        XCTAssertEqual(vm.display, .initial)
    }

    func test_watchDisplaySenderFactory_reusesManagerSender() async throws {
        let customSender = RecordingWatchToPhoneSenderOnWatch()
        let customManager = FakeWorkoutSessionManager(sender: customSender)
        let factoryVM = WatchDisplaySenderFactory.makeViewModel(manager: customManager)
        factoryVM.start()
        defer { factoryVM.stop() }
        try await withTimeout(seconds: 2.0) {
            try await customManager.awaitAllSubscribersReady()
        }
        let snapshot = makeSnapshot()
        await customManager.yieldState(snapshot)
        let deadline = Date().addingTimeInterval(2.0)
        while factoryVM.display.nextSet == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        factoryVM.sendCompleteSet(actualReps: 10)
        XCTAssertEqual(customSender.sentMessages.count, 1)
    }

    // MARK: arm64_32 `%lld` formatting regression tests (TIA-1229)

    func test_formatters_arm64_32_int64Safety_neverCorruptZeroOrOrdinals() {
        let corruptedSentinel = "4294967297"

        // 1. Sets band: nil (0/0) and populated (2/4)
        let nilBand = WatchWorkoutFormatters.formatSetsBand(nil)
        XCTAssertEqual(nilBand, "0/0")
        XCTAssertFalse(nilBand.contains(corruptedSentinel))

        let activeBand = WatchWorkoutFormatters.formatSetsBand(
            WatchProgressDisplay(completedSetCount: 2, totalSetCount: 4)
        )
        XCTAssertEqual(activeBand, "2/4")
        XCTAssertFalse(activeBand.contains(corruptedSentinel))

        // 2. Set target: reps × weight
        let target = WatchWorkoutFormatters.formatSetTarget(reps: 12, weightKg: 15)
        XCTAssertTrue(target.contains("12"))
        XCTAssertTrue(target.contains("15"))
        XCTAssertFalse(target.contains(corruptedSentinel))

        // 3. v01 Bento set meta: planned load, bodyweight, weight-only, freeform
        let plannedSet = WatchNextSetDisplay(
            id: UUID(),
            index: 2,
            total: 4,
            exerciseName: "Lateral Raise",
            targetReps: 12,
            targetWeightKg: 15,
            isLastSetOfWorkout: false
        )
        let bentoMeta = WatchWorkoutFormatters.formatBentoSetMeta(plannedSet)
        XCTAssertTrue(bentoMeta.contains("2"))
        XCTAssertTrue(bentoMeta.contains("4"))
        XCTAssertTrue(bentoMeta.contains("15"))
        XCTAssertTrue(bentoMeta.contains("12"))
        XCTAssertFalse(bentoMeta.contains(corruptedSentinel))

        let bodyweightSet = WatchNextSetDisplay(
            id: UUID(),
            index: 1,
            total: 3,
            exerciseName: "Pull-Up",
            targetReps: 10,
            targetWeightKg: nil,
            isLastSetOfWorkout: false
        )
        let bwMeta = WatchWorkoutFormatters.formatBentoSetMeta(bodyweightSet)
        XCTAssertTrue(bwMeta.contains("1"))
        XCTAssertTrue(bwMeta.contains("3"))
        XCTAssertTrue(bwMeta.contains("10"))
        XCTAssertFalse(bwMeta.contains(corruptedSentinel))

        let freeformMeta = WatchWorkoutFormatters.formatBentoSetMeta(nil)
        XCTAssertFalse(freeformMeta.isEmpty)
        XCTAssertFalse(freeformMeta.contains("0/0"))
        XCTAssertFalse(freeformMeta.contains(corruptedSentinel))

        // 4. Zone & Avg/Peak & Next-set progress formatters
        for z in 1...5 {
            let shortZone = WatchWorkoutFormatters.formatZoneShort(z)
            let longZone = WatchWorkoutFormatters.formatZoneLong(z)
            let semanticZone = WatchWorkoutFormatters.formatZoneSemantic(z)
            XCTAssertTrue(shortZone.contains("\(z)"))
            XCTAssertTrue(longZone.contains("\(z)"))
            XCTAssertTrue(semanticZone.contains("Z\(z)"))
            XCTAssertFalse(shortZone.contains(corruptedSentinel))
            XCTAssertFalse(longZone.contains(corruptedSentinel))
            XCTAssertFalse(semanticZone.contains(corruptedSentinel))
        }

        let avgPeak = WatchWorkoutFormatters.formatAvgPeak(avg: 122, peak: 141)
        XCTAssertTrue(avgPeak.contains("122"))
        XCTAssertTrue(avgPeak.contains("141"))
        XCTAssertFalse(avgPeak.contains(corruptedSentinel))

        let progress = WatchWorkoutFormatters.formatNextSetProgress(index: 2, total: 4)
        XCTAssertTrue(progress.contains("2"))
        XCTAssertTrue(progress.contains("4"))
        XCTAssertFalse(progress.contains(corruptedSentinel))

        // 5. Primary CTA copy: indexed set, final set, freeform
        let ctaIndexed = WatchWorkoutFormatters.formatPrimaryActionLabel(for: plannedSet)
        XCTAssertTrue(ctaIndexed.contains("2"))
        XCTAssertFalse(ctaIndexed.contains(corruptedSentinel))

        let finalSet = WatchNextSetDisplay(
            id: UUID(),
            index: 4,
            total: 4,
            exerciseName: "Lateral Raise",
            targetReps: 12,
            targetWeightKg: 15,
            isLastSetOfWorkout: true
        )
        let ctaFinish = WatchWorkoutFormatters.formatPrimaryActionLabel(for: finalSet)
        XCTAssertNotEqual(ctaFinish, ctaIndexed)
        XCTAssertFalse(ctaFinish.contains(corruptedSentinel))

        let ctaFreeform = WatchWorkoutFormatters.formatPrimaryActionLabel(for: nil)
        XCTAssertNotEqual(ctaFreeform, ctaIndexed)
        XCTAssertFalse(ctaFreeform.contains(corruptedSentinel))
    }

    // MARK: Lifecycle non-blocking auth & maxHeartRate propagation tests

    func test_lifecycleVM_skipsAuthPromptWhenAlreadyAuthorized_andPropagatesMaxHR() async throws {
        let authStub = StubWatchWorkoutAuthCoordinator(
            needsPrompt: false,
            maxHeartRate: 182
        )
        let sessionStub = CountingSessionManager()
        let lifecycleVM = WatchWorkoutLifecycleViewModel(
            manager: sessionStub,
            authCoordinator: authStub
        )

        XCTAssertEqual(lifecycleVM.maxHeartRate, 182)
        lifecycleVM.startWorkoutIfNeeded()

        let deadline = Date().addingTimeInterval(2.0)
        while lifecycleVM.state != .active && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(lifecycleVM.state, .active)
        let requestCalls = authStub.requestCallCount
        let startCalls = await sessionStub.startCount
        XCTAssertEqual(requestCalls, 0, "Should not invoke requestAuthorization when already determined")
        XCTAssertEqual(startCalls, 1)
    }

    func test_lifecycleVM_autoStartDoesNotDeadlockOnHangingAuthPrompt() async throws {
        let hangingAuth = StubWatchWorkoutAuthCoordinator(
            needsPrompt: true,
            hangDurationSeconds: 10.0,
            maxHeartRate: 185
        )
        let sessionStub = CountingSessionManager()
        let lifecycleVM = WatchWorkoutLifecycleViewModel(
            manager: sessionStub,
            authCoordinator: hangingAuth,
            autoStartAuthTimeoutSeconds: 0.08
        )

        lifecycleVM.startWorkoutIfNeeded()

        let deadline = Date().addingTimeInterval(1.5)
        while lifecycleVM.state != .active && Date() < deadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        XCTAssertEqual(
            lifecycleVM.state,
            .active,
            "Companion-woken auto-start must proceed to startSession after bounded auth timeout"
        )
        let startCalls = await sessionStub.startCount
        XCTAssertEqual(startCalls, 1)
    }

    func test_lifecycleVM_surfacesFailedStateWhenWorkoutSharingDenied_andRecoversOnRetry() async throws {
        let authStub = StubWatchWorkoutAuthCoordinator(
            needsPrompt: false,
            sharingDenied: true,
            maxHeartRate: 190
        )
        let sessionStub = CountingSessionManager()
        let lifecycleVM = WatchWorkoutLifecycleViewModel(
            manager: sessionStub,
            authCoordinator: authStub
        )

        lifecycleVM.startWorkoutTapped()
        let deadline1 = Date().addingTimeInterval(1.5)
        while lifecycleVM.failureReason == nil && Date() < deadline1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(lifecycleVM.failureReason)
        let startCalls1 = await sessionStub.startCount
        XCTAssertEqual(startCalls1, 0)

        // User grants permission in Settings and taps Retry
        authStub.setSharingDenied(false)
        lifecycleVM.startWorkoutTapped()
        let deadline2 = Date().addingTimeInterval(1.5)
        while lifecycleVM.state != .active && Date() < deadline2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(lifecycleVM.state, .active)
        let startCalls2 = await sessionStub.startCount
        XCTAssertEqual(startCalls2, 1)
    }

    // MARK: Readiness-timeout regression (MY-1300)

    /// Regression: before MY-1300 `awaitAllSubscribersReady()` awaited a
    /// non-cancellation-aware `CheckedContinuation`, so cancelling the
    /// caller (as `withTimeout`'s sibling deadline branch does via
    /// `group.cancelAll()`) left the continuation stranded and hung the
    /// enclosing task group forever. This test cancels the caller task
    /// directly and asserts that (a) the wait DOES return (bounded
    /// elapsed time proves cancellation escapes), and (b) it surfaces
    /// as `CancellationError` from the throwing continuation — i.e. the
    /// cancel path resumed the continuation exactly once with the
    /// expected error type.
    func test_awaitAllSubscribersReady_isCancellationAware() async throws {
        let orphan = FakeWorkoutSessionManager()
        let start = Date()
        let task = Task { try await orphan.awaitAllSubscribersReady() }
        // Small delay so the task actually suspends inside the checked
        // continuation before we cancel — otherwise we'd only be
        // exercising the pre-suspension re-check path.
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do {
            try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // expected
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0, "cancellation did not propagate through the continuation")
    }

    /// Regression: even under an ATTACH-then-CANCEL race the checked
    /// continuation must be resumed exactly once. We prime a manager
    /// with all four subscribers already attached BEFORE the waiter
    /// suspends — the re-check inside `awaitAllSubscribersReady()`
    /// resumes synchronously, and a subsequent cancel must be a no-op
    /// rather than a second resume (which would trap the checked
    /// runtime). Running many iterations amplifies any latent race.
    func test_awaitAllSubscribersReady_singleShotUnderRace() async throws {
        for _ in 0..<64 {
            let m = FakeWorkoutSessionManager()
            _ = await m.observeInboundWorkoutState()
            _ = await m.observeInboundWatchScreenConfig()
            _ = await m.observeLocalHeartRate()
            _ = await m.observeConnectionState()
            _ = await m.observeLocalActiveEnergyKcal()
            _ = await m.observeSessionPaused()

            let task = Task { try await m.awaitAllSubscribersReady() }
            task.cancel()
            do {
                try await task.value
            } catch is CancellationError {
                // acceptable — cancel may have beaten the fast-path
            }
        }
    }

    // MARK: Vertical paging — active kcal, pause/resume, end & save, rest & up-next

    func test_activeEnergyStream_updatesDisplayAndRejectsNegative() async throws {
        await manager.yieldActiveEnergyKcal(-12)
        await manager.yieldActiveEnergyKcal(245.6)
        try await waitForDisplay { $0.activeEnergyKcal == 246 }
        XCTAssertEqual(vm.display.activeEnergyKcal, 246)
    }

    func test_togglePauseResume_invokesManagerAndTracksPausedState() async throws {
        XCTAssertFalse(vm.display.isPaused)

        vm.togglePauseResume()
        XCTAssertTrue(vm.display.isPaused)
        let pauseDeadline = Date().addingTimeInterval(1.5)
        while await manager.pauseCallCount < 1 && Date() < pauseDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let pauses = await manager.pauseCallCount
        XCTAssertEqual(pauses, 1)

        vm.togglePauseResume()
        XCTAssertFalse(vm.display.isPaused)
        let resumeDeadline = Date().addingTimeInterval(1.5)
        while await manager.resumeCallCount < 1 && Date() < resumeDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let resumes = await manager.resumeCallCount
        XCTAssertEqual(resumes, 1)

        // Stream-driven external pause (e.g. hardware buttons) also updates display
        await manager.yieldSessionPaused(true)
        try await waitForDisplay { $0.isPaused == true }
        XCTAssertTrue(vm.display.isPaused)
    }

    func test_endAndSaveWorkout_transitionsSavingToFinishedAndCallsManager() async throws {
        var didInvokeCallback = false
        vm.endAndSaveWorkout {
            didInvokeCallback = true
        }
        XCTAssertEqual(vm.display.saving, .saving)
        try await waitForDisplay { $0.saving == .finished }
        let savedCalls = await manager.endSaveCalls
        XCTAssertEqual(savedCalls, [true])
        XCTAssertTrue(didInvokeCallback)
    }

    func test_snapshotReducer_mapsRestEndsAtAndUpNextFields() async throws {
        let restEnd = fixedClock.addingTimeInterval(72)
        let extended = WorkoutStateSnapshot(
            workoutID: UUID(),
            currentExerciseID: UUID(),
            currentExerciseName: "Back Squat",
            sets: [
                .init(id: UUID(), index: 0, targetReps: 8, targetWeightKg: 80, isCompleted: false),
            ],
            elapsedSeconds: 900,
            progress: .init(completedSetCount: 9, totalSetCount: 16),
            updatedAt: fixedClock,
            nextExerciseName: "Incline Dumbbell Press",
            nextExerciseSummary: "4 sets · 24 kg × 10",
            restEndsAt: restEnd
        )
        await manager.yieldState(extended)
        try await waitForDisplay { $0.restEndsAt == restEnd }
        XCTAssertEqual(vm.display.nextExerciseName, "Incline Dumbbell Press")
        XCTAssertEqual(vm.display.nextExerciseSummary, "4 sets · 24 kg × 10")
        XCTAssertEqual(vm.display.restEndsAt, restEnd)
    }

    func test_pagingFormatters_arm64_32_safe_andHandlesRestProgressAvgPeakKcal() {
        let corruptedSentinel = "4294967297"
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // Rest countdown
        XCTAssertNil(WatchPagingFormatters.formatRestRemaining(until: nil, now: now))
        XCTAssertNil(WatchPagingFormatters.formatRestRemaining(until: now.addingTimeInterval(-1), now: now))
        XCTAssertEqual(
            WatchPagingFormatters.formatRestRemaining(until: now.addingTimeInterval(72), now: now),
            "01:12"
        )

        // Avg/Peak & Active kcal
        XCTAssertEqual(
            WatchPagingFormatters.formatAvgPeakCompact(averageBPM: nil, peakBPM: nil),
            "-- / --"
        )
        let avgPeak = WatchPagingFormatters.formatAvgPeakCompact(averageBPM: 132, peakBPM: 158)
        XCTAssertEqual(avgPeak, "132 / 158")
        XCTAssertFalse(avgPeak.contains(corruptedSentinel))

        XCTAssertEqual(WatchPagingFormatters.formatActiveEnergyValue(nil), "--")
        let kcal = WatchPagingFormatters.formatActiveEnergyValue(246)
        XCTAssertEqual(kcal, "246")
        XCTAssertFalse(kcal.contains(corruptedSentinel))

        // Progress ring & percentage
        let planned = WatchProgressDisplay(completedSetCount: 9, totalSetCount: 16)
        XCTAssertEqual(WatchPagingFormatters.progressFraction(planned), 9.0 / 16.0, accuracy: 0.0001)
        let doneLabel = WatchPagingFormatters.formatProgressCompleted(planned)
        XCTAssertTrue(doneLabel.contains("9"))
        XCTAssertTrue(doneLabel.contains("16"))
        XCTAssertFalse(doneLabel.contains(corruptedSentinel))

        let pctLabel = WatchPagingFormatters.formatProgressPercent(planned)
        XCTAssertTrue(pctLabel.contains("56"))
        XCTAssertFalse(pctLabel.contains(corruptedSentinel))

        let freeform = WatchProgressDisplay(completedSetCount: 5, totalSetCount: 0)
        XCTAssertEqual(WatchPagingFormatters.progressFraction(freeform), 0)
        let freeformLabel = WatchPagingFormatters.formatProgressCompleted(freeform)
        XCTAssertTrue(freeformLabel.contains("5"))
        XCTAssertFalse(freeformLabel.contains(corruptedSentinel))
    }

    // MARK: - Helpers

    private func makeHR(bpm: Double) -> LiveHeartRatePayload {
        LiveHeartRatePayload(
            sampleType: .heartRate,
            bpm: bpm,
            timestamp: fixedClock,
            sourceName: nil
        )
    }

    private func makeSnapshot() -> WorkoutStateSnapshot {
        let setA = WorkoutStateSnapshot.PlannedSet(
            id: UUID(),
            index: 0,
            targetReps: 8,
            targetWeightKg: 60,
            isCompleted: true
        )
        let setB = WorkoutStateSnapshot.PlannedSet(
            id: UUID(),
            index: 1,
            targetReps: 8,
            targetWeightKg: 60,
            isCompleted: false
        )
        let setC = WorkoutStateSnapshot.PlannedSet(
            id: UUID(),
            index: 2,
            targetReps: 8,
            targetWeightKg: 60,
            isCompleted: false
        )
        return WorkoutStateSnapshot(
            workoutID: UUID(),
            currentExerciseID: UUID(),
            currentExerciseName: "Back Squat",
            sets: [setA, setB, setC],
            elapsedSeconds: 42,
            progress: WorkoutStateSnapshot.Progress(
                completedSetCount: 1,
                totalSetCount: 3
            ),
            updatedAt: fixedClock
        )
    }

    /// Deterministic wait: iterate `@Published`'s async publisher until
    /// the predicate holds. No wall-clock polling; the loop wakes on
    /// each real publish. A hard-timeout task cancels the observing
    /// task so a broken predicate surfaces as `XCTFail`, not a hang.
    ///
    /// Uses a `Task` + `Task.sleep` deadline instead of a mixed-
    /// isolation task group — the latter tripped a Swift 6 region-based
    /// isolation checker bug ("pattern that the region-based isolation
    /// checker does not understand how to check") when a `@MainActor`
    /// child was combined with a non-isolated deadline child.
    private func waitForDisplay(
        timeout: TimeInterval = 2.0,
        _ predicate: @escaping @MainActor (WatchWorkoutDisplayState) -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        if predicate(vm.display) { return }
        let currentVM = try XCTUnwrap(vm, file: file, line: line)
        let observer = Task { @MainActor in
            var matched = false
            for await display in currentVM.$display.values {
                if Task.isCancelled { break }
                if predicate(display) { matched = true; break }
            }
            return matched
        }
        let deadline = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            observer.cancel()
        }
        let matched = await observer.value
        deadline.cancel()
        if !matched {
            XCTFail(
                "waitForDisplay timed out after \(timeout)s",
                file: file,
                line: line
            )
        }
    }

    /// Race `operation` against a hard deadline. Used only for actor
    /// awaits in setup so a wiring regression cannot hang the suite.
    ///
    /// `operation` must itself honour cancellation — if it awaits a
    /// bare `CheckedContinuation`, the deadline branch will win the
    /// race but the operation branch will remain suspended forever,
    /// hanging the task group. See
    /// `FakeWorkoutSessionManager.awaitAllSubscribersReady()` for the
    /// cancellation-aware pattern used here (throwing continuation
    /// resumed on `withTaskCancellationHandler`'s cancel branch).
    private func withTimeout(
        seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let ok: Bool = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await operation()
                    return true
                } catch {
                    // Cancellation (or any thrown error) is treated as
                    // "did not complete on its own", but critically the
                    // task RETURNS so the group can make progress.
                    return false
                }
            }
            group.addTask {
                (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) ?? ()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !ok {
            XCTFail(
                "withTimeout: operation exceeded \(seconds)s",
                file: file,
                line: line
            )
        }
    }
}

// MARK: - Fake collaborators

/// Actor-isolated fake `WorkoutSessionManaging`. All mutable stream
/// state lives inside the actor; test drivers yield through `yieldX`
/// methods that hop into the actor's serial executor, so there is no
/// data race and no need for `@unchecked Sendable`.
///
/// Test drivers must `await manager.awaitAllSubscribersReady()` before
/// any `yieldX` — the actor tracks how many of the VM's four `observe*`
/// child tasks have attached and resumes the waiter once all four are
/// live. This replaces the previous fixed-time setup sleep with a real
/// happens-before signal.
final actor FakeWorkoutSessionManager: WorkoutSessionManaging {
    nonisolated let watchToPhoneSender: any WatchToPhoneSending

    init(sender: any WatchToPhoneSending = NoopWatchToPhoneSender()) {
        self.watchToPhoneSender = sender
    }

    private var stateCont: AsyncStream<WorkoutStateSnapshot>.Continuation?
    private var configCont: AsyncStream<WatchScreenConfig>.Continuation?
    private var localHRCont: AsyncStream<LiveHeartRatePayload>.Continuation?
    private var connectionCont: AsyncStream<WatchConnectionState>.Continuation?
    private var activeEnergyCont: AsyncStream<Double>.Continuation?
    private var pausedCont: AsyncStream<Bool>.Continuation?

    private(set) var pauseCallCount = 0
    private(set) var resumeCallCount = 0
    private(set) var endSaveCalls: [Bool] = []

    private static let expectedSubscribers = 6
    private var attachedCount = 0
    /// Holds the throwing continuation for exactly one waiter. Setting
    /// this back to `nil` is the single-shot guard: both the ready
    /// branch (`markSubscriberAttached`) and the cancel branch
    /// (installed by `withTaskCancellationHandler`) atomically clear it
    /// on the actor's serial executor before calling `resume`, so a
    /// `CheckedContinuation` can never be resumed twice — even if
    /// cancellation and the final subscriber attach race.
    private var readyContinuation: CheckedContinuation<Void, any Error>?

    // MARK: Test-driver API

    /// Suspend until the VM has attached all four stream subscribers.
    /// Idempotent: returns immediately if the fan-out is already live.
    ///
    /// Cancellation-aware: if the caller's task is cancelled (e.g.
    /// because a sibling deadline task in `withTimeout` won the race
    /// and cancelled the enclosing task group), the continuation is
    /// resumed with `CancellationError` so the group can actually
    /// return instead of stranding a suspended waiter. Single-shot by
    /// construction — both the success and cancel paths clear
    /// `readyContinuation` before resuming, so the checked continuation
    /// runtime cannot observe a double-resume even if the final
    /// subscriber attaches at the same instant cancellation fires.
    func awaitAllSubscribersReady() async throws {
        if attachedCount >= Self.expectedSubscribers { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Re-check on the actor after suspension: a rapid
                // attach that beat us here would otherwise leave the
                // continuation stranded until the next attach.
                if attachedCount >= Self.expectedSubscribers {
                    continuation.resume()
                    return
                }
                // Assert single-waiter contract; overwriting a live
                // continuation would leak it (never resumed) and trap
                // the checked-continuation runtime later.
                assert(readyContinuation == nil, "awaitAllSubscribersReady is single-waiter")
                readyContinuation = continuation
            }
        } onCancel: {
            // Hop back onto the actor so the take-and-resume is a
            // single serial step relative to `markSubscriberAttached`.
            Task { await self.cancelReadyWait() }
        }
    }

    private func cancelReadyWait() {
        guard let cont = readyContinuation else { return }
        readyContinuation = nil
        cont.resume(throwing: CancellationError())
    }

    func yieldState(_ snapshot: WorkoutStateSnapshot) {
        guard let stateCont else {
            preconditionFailure("yieldState called before state subscriber attached")
        }
        stateCont.yield(snapshot)
    }

    func yieldConfig(_ config: WatchScreenConfig) {
        guard let configCont else {
            preconditionFailure("yieldConfig called before config subscriber attached")
        }
        configCont.yield(config)
    }

    func yieldLocalHR(_ payload: LiveHeartRatePayload) {
        guard let localHRCont else {
            preconditionFailure("yieldLocalHR called before localHR subscriber attached")
        }
        localHRCont.yield(payload)
    }

    func yieldConnection(_ state: WatchConnectionState) {
        guard let connectionCont else {
            preconditionFailure("yieldConnection called before connection subscriber attached")
        }
        connectionCont.yield(state)
    }

    func yieldActiveEnergyKcal(_ kcal: Double) {
        guard let activeEnergyCont else {
            preconditionFailure("yieldActiveEnergyKcal called before activeEnergy subscriber attached")
        }
        activeEnergyCont.yield(kcal)
    }

    func yieldSessionPaused(_ paused: Bool) {
        guard let pausedCont else {
            preconditionFailure("yieldSessionPaused called before paused subscriber attached")
        }
        pausedCont.yield(paused)
    }

    func finishAll() {
        stateCont?.finish()
        configCont?.finish()
        localHRCont?.finish()
        connectionCont?.finish()
        activeEnergyCont?.finish()
        pausedCont?.finish()
    }

    // MARK: WorkoutSessionManaging

    func startSession() async throws {}

    @discardableResult
    func endSession(save: Bool) async -> String? {
        endSaveCalls.append(save)
        return save ? "FAKE-SAVED-UUID" : nil
    }

    func pauseSession() async {
        pauseCallCount += 1
        pausedCont?.yield(true)
    }

    func resumeSession() async {
        resumeCallCount += 1
        pausedCont?.yield(false)
    }

    func observeInboundWorkoutState() async -> AsyncStream<WorkoutStateSnapshot> {
        let (stream, continuation) = AsyncStream<WorkoutStateSnapshot>.makeStream()
        stateCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeInboundWatchScreenConfig() async -> AsyncStream<WatchScreenConfig> {
        let (stream, continuation) = AsyncStream<WatchScreenConfig>.makeStream()
        configCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeLocalHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
        let (stream, continuation) = AsyncStream<LiveHeartRatePayload>.makeStream()
        localHRCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeConnectionState() async -> AsyncStream<WatchConnectionState> {
        let (stream, continuation) = AsyncStream<WatchConnectionState>.makeStream()
        connectionCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeLocalActiveEnergyKcal() async -> AsyncStream<Double> {
        let (stream, continuation) = AsyncStream<Double>.makeStream()
        activeEnergyCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeSessionPaused() async -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        pausedCont = continuation
        markSubscriberAttached()
        return stream
    }

    func observeLiveWorkoutHeartRate() async -> AsyncStream<LiveHeartRatePayload> {
        AsyncStream { $0.finish() }
    }

    func observeSetCompleted() async -> AsyncStream<SetCompletedEvent> {
        AsyncStream { $0.finish() }
    }

    func updateWorkoutState(_: WorkoutStateSnapshot) async {}
    func updateWatchScreenConfig(_: WatchScreenConfig) async {}

    // MARK: Internals

    private func markSubscriberAttached() {
        attachedCount += 1
        guard attachedCount >= Self.expectedSubscribers,
              let cont = readyContinuation else { return }
        // Single-shot: clear BEFORE resume so a concurrent cancel path
        // can't observe a live continuation and try to resume it again.
        readyContinuation = nil
        cont.resume()
    }
}

/// Records every `send(_:)` call. Set an error via `primeError(_:)`
/// before invoking to simulate a transport failure — the recorder
/// rethrows immediately and leaves `sent` unchanged so tests can
/// distinguish "attempted" from "delivered" (see `attemptCount`).
///
/// State is protected by `OSAllocatedUnfairLock<State>` (watchOS 10+)
/// so the class is `Sendable` without `@unchecked`. `send(_:)` is a
/// synchronous protocol requirement, so an actor cannot satisfy it —
/// the lock is the strict-concurrency-safe alternative.
final class RecordingSender: WatchSetCompletedSending {
    private struct State: Sendable {
        var sent: [SetCompletedEvent] = []
        var attemptCount: Int = 0
        var errorToThrow: (any Error & Sendable)?
    }

    private let storage = OSAllocatedUnfairLock<State>(initialState: State())

    var sent: [SetCompletedEvent] {
        storage.withLock { $0.sent }
    }

    var attemptCount: Int {
        storage.withLock { $0.attemptCount }
    }

    func primeError(_ error: (any Error & Sendable)?) {
        storage.withLock { $0.errorToThrow = error }
    }

    func send(_ event: SetCompletedEvent) throws {
        let error: (any Error & Sendable)? = storage.withLock { state in
            state.attemptCount += 1
            let err = state.errorToThrow
            if err == nil {
                state.sent.append(event)
            }
            return err
        }
        if let error {
            throw error
        }
    }
}

final class RecordingWatchToPhoneSenderOnWatch: WatchToPhoneSending {
    private let storage = OSAllocatedUnfairLock<[WatchConnectivityMessage]>(initialState: [])

    var isReachable: Bool { true }

    var sentMessages: [WatchConnectivityMessage] {
        storage.withLock { $0 }
    }

    func send(_ message: WatchConnectivityMessage) throws {
        storage.withLock { $0.append(message) }
    }
}

final class StubWatchWorkoutAuthCoordinator: WatchWorkoutAuthCoordinating {
    private struct State: Sendable {
        var needsPrompt: Bool
        var sharingDenied: Bool
        var hangDurationSeconds: TimeInterval
        var maxHeartRate: Int
        var requestCallCount: Int = 0
    }

    private let storage: OSAllocatedUnfairLock<State>

    init(
        needsPrompt: Bool,
        sharingDenied: Bool = false,
        hangDurationSeconds: TimeInterval = 0,
        maxHeartRate: Int = 190
    ) {
        self.storage = OSAllocatedUnfairLock(
            initialState: State(
                needsPrompt: needsPrompt,
                sharingDenied: sharingDenied,
                hangDurationSeconds: hangDurationSeconds,
                maxHeartRate: maxHeartRate
            )
        )
    }

    var requestCallCount: Int {
        storage.withLock { $0.requestCallCount }
    }

    func setSharingDenied(_ denied: Bool) {
        storage.withLock { $0.sharingDenied = denied }
    }

    func needsAuthorizationPrompt() async -> Bool {
        storage.withLock { $0.needsPrompt }
    }

    func requestWorkoutAuthorization() async throws {
        let hang = storage.withLock { state -> TimeInterval in
            state.requestCallCount += 1
            return state.hangDurationSeconds
        }
        if hang > 0 {
            try await Task.sleep(nanoseconds: UInt64(hang * 1_000_000_000))
        }
    }

    func isWorkoutSharingDenied() -> Bool {
        storage.withLock { $0.sharingDenied }
    }

    func resolveUserMaxHeartRate() -> Int {
        storage.withLock { $0.maxHeartRate }
    }
}

final actor CountingSessionManager: WorkoutSessionManaging {
    private(set) var startCount = 0
    private(set) var endCount = 0

    func startSession() async throws {
        startCount += 1
    }

    @discardableResult
    func endSession(save _: Bool) async -> String? {
        endCount += 1
        return nil
    }
}
