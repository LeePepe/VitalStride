import AIService
import Foundation
import HealthKitService
import Testing
import VitalModels
@testable import VitalStride

@Suite("Holistic dashboard logic")
struct HolisticDashboardTests {
    @Test("readiness gate thresholds are exclusive and ordered")
    func readinessGateThresholds() {
        #expect(HolisticDashboardLogic.gate(for: 75) == .prime)
        #expect(HolisticDashboardLogic.gate(for: 50) == .moderate)
        #expect(HolisticDashboardLogic.gate(for: 49) == .recovery)
    }

    @Test("intensity cap is clamped and formatted without truncation")
    func intensityCapFormatting() {
        #expect(HolisticDashboardLogic.intensityPercent(0.855) == 86)
        #expect(HolisticDashboardLogic.intensityPercent(-1) == 0)
        #expect(HolisticDashboardLogic.intensityPercent(2) == 100)
    }

    @Test("provider provenance maps every pluggable provider")
    func providerMapping() {
        #expect(HolisticDashboardLogic.providerLabel(.foundationModels) == "On-device AI")
        #expect(HolisticDashboardLogic.providerLabel(.customOpenAICompatible) == "Custom API")
        #expect(HolisticDashboardLogic.providerLabel(.jevGateway) == "Jev Gateway")
        #expect(HolisticDashboardLogic.providerLabel(.deterministicFallback) == "Deterministic fallback")
    }

    @Test("preview state is populated without fabricated UI loading")
    @MainActor
    func previewState() {
        let state = HolisticDashboardState.preview()
        #expect(state.loadState == .populated)
        #expect(state.report?.l3.readinessScore == 82)
        #expect(state.report?.l4.prioritizedActions.count == 3)
    }

    @Test("overview keeps one spinner truth table")
    func singleSpinnerTruthTable() {
        #expect(OverviewView.isAnyLoading(snapshotIsLoading: true, snapshotIsAuthorized: true, hasWorkoutData: true, dynamicLayoutState: .fallback))
        #expect(OverviewView.isAnyLoading(snapshotIsLoading: false, snapshotIsAuthorized: true, hasWorkoutData: false, dynamicLayoutState: .loading))
        #expect(!OverviewView.isAnyLoading(snapshotIsLoading: false, snapshotIsAuthorized: false, hasWorkoutData: false, dynamicLayoutState: .loading))
    }

    @Test("all mesocycle phases have readable labels")
    func mesocyclePhaseLabels() {
        #expect(L4Copy.phase(.accumulation).contains("Accumulation"))
        #expect(L4Copy.phase(.intensification).contains("Intensification"))
        #expect(L4Copy.phase(.realization).contains("Realization"))
        #expect(L4Copy.phase(.deload).contains("Deload"))
    }

    @Test("load maps empty cache to empty and workout-only input to populated")
    @MainActor
    func loadGracefullyDegradesAcrossAvailableDomains() async {
        let generatedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let emptyCache = HealthDataCache(dataProvider: StubHealthProvider(points: []))
        let emptyState = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))
        await emptyState.load(cache: emptyCache, workouts: [], generatedAt: generatedAt)
        #expect(emptyState.loadState == .empty)

        let workout = Workout(
            type: .strength,
            startDate: generatedAt.addingTimeInterval(-3600),
            endDate: generatedAt.addingTimeInterval(-1800)
        )
        let exercise = WorkoutExercise(order: 0, sets: [ExerciseSet(weight: 40, reps: 8, isCompleted: true)])
        exercise.workout = workout
        workout.exercises = [exercise]
        let workoutCache = HealthDataCache(dataProvider: StubHealthProvider(points: []))
        let workoutState = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))
        await workoutState.load(cache: workoutCache, workouts: [workout], generatedAt: generatedAt)
        #expect(workoutState.loadState == .populated)
        #expect(workoutState.report?.l3.readinessScore != nil)
    }

    @Test("dashboard state exposes deterministic visual transitions")
    @MainActor
    func stateTransitions() {
        let state = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))
        state.markEmpty()
        #expect(state.loadState == .empty)
        state.markLoading()
        #expect(state.loadState == .loading)
        state.markError()
        #expect(state.loadState == .error)
        let preview = HolisticDashboardState.preview()
        #expect(preview.loadState == .populated)
        #expect(preview.report?.l4.prioritizedActions.count == 3)
    }

    @Test("stored provider configuration is resolved without a deterministic lock")
    @MainActor
    func storedProviderConfiguration() throws {
        guard let defaults = UserDefaults(suiteName: "holistic-dashboard-tests") else {
            Issue.record("Unable to create isolated test defaults")
            return
        }
        defaults.removePersistentDomain(forName: "holistic-dashboard-tests")
        let stored = UserAIModelConfiguration(provider: .jevGateway, modelID: "test-model", allowsUnauthenticatedGateway: true)
        defaults.set(try JSONEncoder().encode(stored), forKey: "userAIModelConfiguration")
        #expect(HolisticDashboardState.resolveConfiguration(defaults: defaults).provider == .jevGateway)
        defaults.removePersistentDomain(forName: "holistic-dashboard-tests")
    }

    @Test("Dashboard large metrics use adaptive scaling")
    func adaptiveMetricScaling() throws {
        let source = try String(contentsOfFile: holisticDashboardSourcePath(), encoding: .utf8)
        #expect(source.components(separatedBy: ".minimumScaleFactor(0.75)").count - 1 == 5)
        #expect(source.components(separatedBy: ".allowsTightening(true)").count - 1 == 5)
    }

    @Test("quick drill-down destinations push detail views without mutating selectedTab")
    @MainActor
    func quickDrillDownDestinations() throws {
        let source = try String(contentsOfFile: holisticDashboardSourcePath(), encoding: .utf8)
        #expect(source.contains("HeartSleepCouplingDetailView()"))
        #expect(source.contains("WorkoutLoadProgressionView()"))
        #expect(source.contains("StepsBodyRecoveryView()"))
        #expect(source.contains("NavigationLink(destination: destination)"))
        #expect(!source.contains("navigation.selectedTab = .data"))
        #expect(!source.contains("navigation.showWorkoutLoadProgression = true"))
        #expect(!source.contains("navigation.showStepsBodySettings = true"))
    }

    @Test("canonicalQueryInterval aligns to natural day boundaries and shares cache across overview and detail states")
    @MainActor
    func canonicalQueryIntervalDayAlignmentSharesCache() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        let morning = Date(timeIntervalSince1970: 1_700_010_123.456)
        let afternoon = morning.addingTimeInterval(3_723.789)

        let firstInterval = HolisticDashboardState.canonicalQueryInterval(for: morning, calendar: calendar)
        let secondInterval = HolisticDashboardState.canonicalQueryInterval(for: afternoon, calendar: calendar)
        #expect(firstInterval == secondInterval)
        #expect(firstInterval.start == calendar.date(byAdding: .day, value: -59, to: calendar.startOfDay(for: morning)))
        #expect(firstInterval.end == calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: morning)))

        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: morning.addingTimeInterval(-600),
            endDate: morning.addingTimeInterval(-540),
            value: 54,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Test"
        )
        let cache = HealthDataCache(dataProvider: StubHealthProvider(points: [point]))
        let overviewState = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))
        await overviewState.load(cache: cache, workouts: [], generatedAt: morning)

        let heartDetailState = HeartSleepCouplingState()
        await heartDetailState.load(cache: cache, workouts: [], generatedAt: afternoon)

        let telemetry = await cache.telemetry(for: .restingHeartRate)
        #expect(telemetry.misses == 1)
        #expect(telemetry.hits >= 1)
    }

    @Test("newer overlapping load supersedes an in-flight load instead of dropping")
    @MainActor
    func overlappingLoadSupersedesInFlightGeneration() async {
        let generatedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let gate = HolisticLoadGate()
        let gatedProvider = GatedHealthProvider(gate: gate)
        let gatedCache = HealthDataCache(dataProvider: gatedProvider)
        let fastCache = HealthDataCache(dataProvider: StubHealthProvider(points: []))
        let state = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))

        let staleTask = Task { @MainActor in
            await state.load(cache: gatedCache, workouts: [], generatedAt: generatedAt)
        }
        await gate.waitUntilEntered()
        #expect(state.isRefreshing)

        let workout = Workout(
            type: .strength,
            startDate: generatedAt.addingTimeInterval(-3600),
            endDate: generatedAt.addingTimeInterval(-1800)
        )
        let exercise = WorkoutExercise(order: 0, sets: [ExerciseSet(weight: 60, reps: 8, isCompleted: true)])
        exercise.workout = workout
        workout.exercises = [exercise]

        await state.load(cache: fastCache, workouts: [workout], generatedAt: generatedAt)
        #expect(state.loadState == .populated)
        #expect(!state.isRefreshing)

        await gate.release()
        await staleTask.value

        #expect(state.loadState == .populated)
        #expect(!state.isRefreshing)
    }

    @Test("pre-cancelled contender does not steal loadGeneration from an active load")
    @MainActor
    func preCancelledLoadDoesNotStealGenerationFromActiveLoad() async {
        let generatedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let gate = HolisticLoadGate()
        let gatedCache = HealthDataCache(dataProvider: GatedHealthProvider(gate: gate))
        let fastCache = HealthDataCache(dataProvider: StubHealthProvider(points: []))
        let state = HolisticDashboardState(configuration: UserAIModelConfiguration(provider: .deterministicFallback))

        let workout = Workout(
            type: .strength,
            startDate: generatedAt.addingTimeInterval(-3600),
            endDate: generatedAt.addingTimeInterval(-1800)
        )
        let exercise = WorkoutExercise(order: 0, sets: [ExerciseSet(weight: 70, reps: 8, isCompleted: true)])
        exercise.workout = workout
        workout.exercises = [exercise]

        let activeTask = Task { @MainActor in
            await state.load(cache: gatedCache, workouts: [workout], generatedAt: generatedAt)
        }
        await gate.waitUntilEntered()
        #expect(state.isRefreshing)

        let cancelledContender = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await state.load(cache: fastCache, workouts: [], generatedAt: generatedAt)
        }
        await cancelledContender.value

        #expect(state.isRefreshing)

        await gate.release()
        await activeTask.value

        #expect(state.loadState == .populated)
        #expect(state.report != nil)
        #expect(!state.isRefreshing)
    }

    @Test("rendered dashboard copy and hierarchy keep negative assertions")
    func negativeAssertions() throws {
        let source = try String(contentsOfFile: holisticDashboardSourcePath(), encoding: .utf8)
        #expect(!L4Copy.emptyMessage.contains("点击"))
        #expect(!L4Copy.actions.contains("执行步骤树"))
        #expect(!L4Copy.drillDown.contains("操作/展示一体"))
        #expect(!L4Copy.northStar.contains("holistic_"))
        #expect(!L4Copy.percent(0.86).contains("…"))
        #expect(source.contains("onRetry"))
        #expect(source.contains("FourLayerSummaryDashboard("))
        #expect(source.contains("snapshot: state.snapshot"))
        #expect(source.contains("fixedSize(horizontal: false, vertical: true)"))
        #expect(source.components(separatedBy: "Button(").count <= 2)

        let summarySource = try String(contentsOfFile: fourLayerSummarySourcePath(), encoding: .utf8)
        #expect(summarySource.contains("L4NorthStarDirectiveCard"))
        #expect(summarySource.contains("L3ReadinessPeriodizationCard"))
        #expect(summarySource.contains("L2CrossDomainCouplingSection"))
        #expect(summarySource.contains("L1AtomicDomainSummarySection"))
        #expect(summarySource.contains("PlatformHealthDetailActionButton"))
        #expect(summarySource.contains("Compact7DayTrendPopover"))
        #expect(!summarySource.contains("displayLimit = 200"))
    }

    private func holisticDashboardSourcePath() -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("VitalStride/Sources/Overview/HolisticDashboardSection.swift").path
    }

    private func fourLayerSummarySourcePath() -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("VitalStride/Sources/Overview/FourLayerSummaryComponents.swift").path
    }
}

private struct StubHealthProvider: HealthDataProviding {
    let points: [HealthDataPoint]

    func fetchData(for _: HealthSampleType, dateRange _: DateInterval?) async throws -> HealthFetchResult {
        HealthFetchResult(dataPoints: points, deletedObjectIDs: [])
    }
}

private actor HolisticLoadGate {
    private var hasEntered = false
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var isReleased = false
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        if !hasEntered {
            hasEntered = true
            enteredContinuation?.resume()
            enteredContinuation = nil
        }
        if isReleased { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if hasEntered { return }
        await withCheckedContinuation { continuation in
            enteredContinuation = continuation
        }
    }

    func release() {
        isReleased = true
        let pending = releaseContinuations
        releaseContinuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

private struct GatedHealthProvider: HealthDataProviding {
    let gate: HolisticLoadGate

    func fetchData(for _: HealthSampleType, dateRange _: DateInterval?) async throws -> HealthFetchResult {
        await gate.enterAndWait()
        return HealthFetchResult(dataPoints: [], deletedObjectIDs: [])
    }
}
