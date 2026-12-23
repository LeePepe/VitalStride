import AIService
import DesignKit
import FlightKit
import HealthKitService
import MicroRSIKit
import SwiftData
import SwiftUI
import AptabaseAdapter
import TelemetryKit
import VitalModels
import VitalUI

@main
struct VitalStrideApp: App {
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @Environment(\.scenePhase) private var scenePhase

    private let container: ModelContainer?
    private let containerError: String?
    private let healthKitService: HealthKitService
    private let healthDataCache: HealthDataCache
    private let healthRevocationCoordinator: HealthRevocationCoordinator
    private let flightStore: FlightStore
    private let blobTelemetryProvider: BlobTelemetryProvider?
    // Spec 019 Stage 3c (T017/T018): shared sink for `RoutingSignal` emitted
    // by every `AIRouter.execute`. `nil` when the SwiftData container failed
    // to build — the environment key resolves to `nil` and every AI call
    // site falls back to the router's `NoOpRoutingSignalSink`.
    private let routingSignalStore: RoutingSignalStore?
    private let instinctLedgerStore: InstinctLedgerStore?
    private let jevArenaCoordinator: JevArenaCoordinator
    #if canImport(MetricKit) && !os(watchOS)
    // Retained for the app's lifetime so it keeps receiving MetricKit
    // diagnostic payloads (crash + hang) delivered on subsequent launches.
    private let diagnosticCollector = MetricKitDiagnosticCollector()
    #endif

    init() {
        // spec 015-glitchtip-crash-reporting (MY-1311/T002): wire sentry-cocoa
        // as early as possible so any subsequent init crash is captured. DEBUG
        // + missing-DSN paths are fail-safe no-ops (see `CrashReporting`).
        CrashReporting.start()

        let service = HealthKitService(deviceIdentifier: "ios-display")
        healthKitService = service
        let revocationCoordinator = HealthRevocationCoordinator(initiallyVerified: false)
        healthRevocationCoordinator = revocationCoordinator
        let resolvedFlightStore = FlightStore()
        flightStore = resolvedFlightStore
        jevArenaCoordinator = JevArenaCoordinator(
            mlxTinyBackend: MLXTinyJevBackend(
                isFlightEnabled: {
                    let defaults = UserDefaults(suiteName: FlightStore.defaultSuiteName) ?? .standard
                    let overrides = defaults.dictionary(forKey: "flightkit.overrides") as? [String: String]
                    if let raw = overrides?[JevArenaFlight.mlxTinyContender.key] {
                        return raw == FlightOverrideState.forceOn.rawValue
                    }
                    return JevArenaFlight.mlxTinyContender.defaultValue
                }
            ),
            shadowSampler: AlwaysShadowSampler(),
            isShadowRacingEnabled: {
                let defaults = UserDefaults(suiteName: FlightStore.defaultSuiteName) ?? .standard
                let overrides = defaults.dictionary(forKey: "flightkit.overrides") as? [String: String]
                if let raw = overrides?[JevArenaFlight.shadowRacing.key] {
                    return raw == FlightOverrideState.forceOn.rawValue
                }
                return JevArenaFlight.shadowRacing.defaultValue
            }
        )

        let blobProvider = AppTelemetryBootstrap.makeProvider(
            infoDictionary: Bundle.main.infoDictionary ?? [:],
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            isDebugBuild: {
                #if DEBUG
                true
                #else
                false
                #endif
            }()
        )
        blobTelemetryProvider = blobProvider
        if let blobProvider {
            Task { await TelemetryService.shared.register(blobProvider) }
        }

        #if DEBUG
        Task {
            await TelemetryService.shared.register(ConsoleTelemetryProvider())
        }
        #else
        if let appKey = Bundle.main.object(forInfoDictionaryKey: "AptabaseAppKey") as? String,
           !appKey.isEmpty,
           let host = Bundle.main.object(forInfoDictionaryKey: "AptabaseHost") as? String,
           !host.isEmpty {
            let provider = AptabaseAdapter.makeProvider(appKey: appKey, host: host)
            Task { await TelemetryService.shared.register(provider) }
        }
        #endif

        #if canImport(MetricKit) && !os(watchOS)
        // ADR-0012: begin collecting MetricKit crash/hang diagnostics. In DEBUG
        // the collector logs locally and does not transport (§Decision.4).
        diagnosticCollector.start()
        #endif

        #if DEBUG
        let isExercisePickerUITest = ProcessInfo.processInfo.arguments.contains(
            "-ExercisePickerTestMode"
        )
        #else
        let isExercisePickerUITest = false
        #endif

        do {
            // The focus harness must not depend on the production persistent
            // CloudKit store being available on a freshly booted CI
            // simulator. Use the same in-memory container for app startup,
            // the harness seed, and ExercisePickerView's @Query.
            let modelContainer = if isExercisePickerUITest {
                try ModelContainerConfiguration.makeTestContainer()
            } else {
                try ModelContainerConfiguration.makeContainer()
            }
            container = modelContainer
            containerError = nil

            let persistence = SwiftDataCachePersistence(modelContainer: modelContainer)
            let store = RoutingSignalStore(container: modelContainer)
            let instinctStore = InstinctLedgerStore(modelContainer: modelContainer)
            let aiCacheRevocation = AICacheRevocationHandler(container: modelContainer)
            routingSignalStore = store
            instinctLedgerStore = instinctStore
            healthDataCache = HealthDataCache(
                dataProvider: service,
                workoutProvider: service,
                persistence: persistence,
                typesProber: service,
                revocationHandlers: [store, aiCacheRevocation],
                stateDefaults: .standard,
                requireHydrationVerification: true
            )

            let cache = healthDataCache
            let context = modelContainer.mainContext

            Task {
                if !isExercisePickerUITest {
                    ExerciseSeeder.seedIfNeeded(context: context)
                }
                _ = await revocationCoordinator.verifyAndHydrateOnLaunch(
                    cache: cache,
                    service: service,
                    hydrateTypes: HealthSampleType.overviewTypes
                )
            }
        } catch {
            container = nil
            containerError = error.localizedDescription
            routingSignalStore = nil
            instinctLedgerStore = nil
            healthDataCache = HealthDataCache(
                dataProvider: service,
                workoutProvider: service,
                typesProber: service,
                stateDefaults: .standard,
                requireHydrationVerification: true
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container {
                    if hasCompletedOnboarding {
                        ContentView()
                            .modelContainer(container)
                            .environment(\.healthDataCache, healthDataCache)
                            .environment(\.healthKitService, healthKitService)
                            .environment(\.healthRevocationCoordinator, healthRevocationCoordinator)
                            .environment(\.routingSignalStore, routingSignalStore)
                            .environment(\.instinctLedgerStore, instinctLedgerStore)
                            .environment(\.jevArenaCoordinator, jevArenaCoordinator)
                    } else {
                        OnboardingView(hasCompletedOnboarding: $hasCompletedOnboarding)
                    }
                } else {
                    DataStoreErrorView(errorMessage: containerError ?? "Unknown error")
                }
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
            .environment(\.flightStore, flightStore)
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .background, let blobTelemetryProvider else { return }
                Task {
                    try? await blobTelemetryProvider.flush()
                }
            }
            #if DEBUG
            // spec 020 (MY-1370): XCUITest entry point for ExercisePicker
            // search focus regression. Guarded by `-ExercisePickerTestMode`
            // launch argument so it never affects normal debug or release
            // runs. Presents ExercisePickerView as a modal sheet, and (with
            // `-ExercisePickerTestSeedTrigger 1`) mounts a hittable seed
            // button that inserts a deterministic Exercise into SwiftData
            // to drive the @Query refresh test (T4).
            .modifier(ExercisePickerTestHarnessModifier(container: container))
            .modifier(MicroRSIScreenshotHarnessModifier(flightStore: flightStore))
            .modifier(SleepScreenshotHarnessModifier())
            #endif
        }

    }
}

enum AppTelemetryBootstrap {
    static func makeProvider(
        infoDictionary: [String: Any],
        version: String,
        build: String,
        isDebugBuild: Bool
    ) -> BlobTelemetryProvider? {
        guard let configuration = BlobTelemetryConfiguration.resolve(from: infoDictionary) else {
            return nil
        }
        return BlobTelemetryProvider(
            configuration: configuration,
            appName: "vitalstride",
            version: version,
            build: build,
            isDebugBuild: isDebugBuild
        )
    }
}

#if DEBUG
private struct ExercisePickerTestHarnessModifier: ViewModifier {
    let container: ModelContainer?
    @State private var testMode: ExercisePickerTestMode? = ExercisePickerTestMode.fromLaunchArguments()
    @State private var showsPicker: Bool = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard testMode != nil, let container else { return }
                seedMinimalCatalogIfNeeded(in: container)
                showsPicker = true
            }
            .sheet(isPresented: $showsPicker) {
                if let container {
                    ExercisePickerTestHost(mode: testMode ?? .single)
                        .modelContainer(container)
                }
            }
    }

    /// The focus suite needs one known populated result ("bench") plus the
    /// ability to cross into the empty state. It does not need the production
    /// catalog migration, which is covered by `ExerciseSeederTests`.
    private func seedMinimalCatalogIfNeeded(in isolatedContainer: ModelContainer) {
        let context = isolatedContainer.mainContext
        let descriptor = FetchDescriptor<Exercise>(
            predicate: #Predicate { $0.nameEn == "Bench Press" }
        )
        guard let matches = try? context.fetch(descriptor), matches.isEmpty else { return }

        context.insert(
            Exercise(
                nameEn: "Bench Press",
                nameZh: "Bench Press",
                muscleGroup: .chest,
                equipment: .barbell
            )
        )
        do {
            try context.save()
        } catch {
            print("[ExercisePickerTestHarness] baseline seed failed: \(error)")
        }
    }
}

private enum ExercisePickerTestMode: String {
    case single
    case multiple

    static func fromLaunchArguments() -> ExercisePickerTestMode? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-ExercisePickerTestMode"),
              idx + 1 < args.count else { return nil }
        switch args[idx + 1] {
        case "single": return .single
        case "multi", "multiple": return .multiple
        default: return nil
        }
    }
}

private struct ExercisePickerTestHost: View {
    let mode: ExercisePickerTestMode
    @Environment(\.modelContext) private var modelContext
    @State private var didSeed = false

    private var seedTriggerEnabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-ExercisePickerTestSeedTrigger"),
              idx + 1 < args.count else { return false }
        return args[idx + 1] == "1"
    }

    var body: some View {
        ZStack(alignment: .top) {
            picker
            if seedTriggerEnabled {
                // round-4 R2: needs a hittable button (not
                // `.accessibilityAction`) because XCUITest calls
                // `app.buttons["ExercisePickerTestSeedTrigger"].tap()`.
                // 44x44 hit target (Constitution §H), placed at the very
                // top-left with 0.02 opacity — visible enough for the
                // accessibility engine to consider hittable, invisible to
                // the naked eye, and doesn't overlap the picker's
                // navigation-bar cancel button which sits below the
                // safe-area top inset.
                Button(action: seedNow) {
                    Color.clear
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(0.02)
                .accessibilityIdentifier("ExercisePickerTestSeedTrigger")
                .accessibilityLabel("Seed test exercise")
                .zIndex(9999)
            }
        }
    }

    @ViewBuilder
    private var picker: some View {
        switch mode {
        case .single:
            ExercisePickerView(onSelect: { _ in })
        case .multiple:
            ExercisePickerView(onConfirm: { _ in })
        }
    }

    private func seedNow() {
        guard !didSeed else { return }
        didSeed = true
        // round-5/6 R1/R2: deterministic name + real Exercise init labels,
        // real enum cases (`MuscleGroup.legs`, `Equipment.barbell`). nameZh
        // == nameEn so `localizedName` returns the same string regardless
        // of simulator locale — XCUITest asserts
        // `staticTexts["TestSeedExercise"]`.
        let seed = Exercise(
            nameEn: "TestSeedExercise",
            nameZh: "TestSeedExercise",
            muscleGroup: .legs,
            equipment: .barbell
        )
        modelContext.insert(seed)
        do {
            try modelContext.save()
        } catch {
            // #if DEBUG test harness only — surface via signpost, never
            // silently swallow. XCUITest asserts on the resulting row
            // appearing in the grid, so a save failure will fail the test
            // loudly regardless.
            print("[ExercisePickerTestHarness] seed save failed: \(error)")
        }
    }
}

private enum MicroRSIScreenshotScene: String {
    case instinctDrawer = "instinct-drawer"
    case attributionCard = "attribution-card"
    case flightArena = "flight-arena"

    static func fromLaunchArguments() -> MicroRSIScreenshotScene? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-MicroRSIScreenshotScene"),
              idx + 1 < args.count else { return nil }
        return MicroRSIScreenshotScene(rawValue: args[idx + 1])
    }
}

private struct MicroRSIScreenshotHarnessModifier: ViewModifier {
    let flightStore: FlightStore
    @State private var scene: MicroRSIScreenshotScene? = MicroRSIScreenshotScene.fromLaunchArguments()
    @State private var isPresented = false

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onAppear {
                guard scene != nil else { return }
                isPresented = true
            }
            .fullScreenCover(isPresented: $isPresented) {
                if let scene {
                    NavigationStack {
                        screenshotView(for: scene)
                    }
                }
            }
        #else
        content
        #endif
    }

    @ViewBuilder
    private func screenshotView(for scene: MicroRSIScreenshotScene) -> some View {
        let now = Date()
        switch scene {
        case .instinctDrawer:
            InstinctPreferencesDrawerView(
                previewRecords: [
                    InstinctRecord(
                        id: "explicit.shoulder-guard",
                        conflictKey: "injury.shoulder",
                        statement: "Avoid heavy overhead press during recovery",
                        source: .userExplicit,
                        status: .active,
                        confidence: 1.0,
                        createdAt: now.addingTimeInterval(-86_400 * 3),
                        updatedAt: now.addingTimeInterval(-3_600),
                        expiresAt: now.addingTimeInterval(86_400 * 14)
                    ),
                    InstinctRecord(
                        id: "swap.barbell-bench.to.dumbbell-bench",
                        conflictKey: "swap.barbell-bench",
                        statement: "Prefer dumbbell bench over barbell bench",
                        source: .implicitObserved,
                        status: .active,
                        confidence: 0.75,
                        createdAt: now.addingTimeInterval(-86_400 * 9),
                        updatedAt: now.addingTimeInterval(-7_200)
                    ),
                    InstinctRecord(
                        id: "swap.barbell-squat.to.leg-press",
                        conflictKey: "swap.barbell-squat",
                        statement: "Prefer leg press on high-fatigue leg days",
                        source: .implicitObserved,
                        status: .active,
                        confidence: 0.80,
                        createdAt: now.addingTimeInterval(-86_400 * 12),
                        updatedAt: now.addingTimeInterval(-14_400)
                    ),
                ]
            )

        case .attributionCard:
            ScrollView {
                AITrainingAdviceCard(
                    state: .loaded(
                        TrainingRecommendation(
                            title: "Upper Body Push — Shoulder Friendly",
                            muscleGroups: ["chest", "arms"],
                            exercises: ["Incline Dumbbell Press", "Cable Fly", "Triceps Pushdown"],
                            reasoning: "Prioritizes joint-friendly pressing angles while preserving target chest volume.",
                            appliedRuleIDs: ["explicit.shoulder-guard", "swap.barbell-bench.to.dumbbell-bench"]
                        ),
                        source: .fresh
                    ),
                    isExpanded: true,
                    onToggleExpand: {},
                    onRefresh: {},
                    attributionPills: [
                        AttributionPill(
                            id: "explicit.shoulder-guard",
                            label: "Avoid heavy overhead press during recovery",
                            source: .userExplicit
                        ),
                        AttributionPill(
                            id: "swap.barbell-bench.to.dumbbell-bench",
                            label: "Prefer dumbbell bench over barbell bench",
                            source: .implicitObserved
                        ),
                    ]
                )
                .padding()
            }
            .navigationTitle(
                String(
                    localized: "instinct.attribution.section_title",
                    defaultValue: "Applied Preferences",
                    comment: "Header above AttributionPill chips in AITrainingAdviceCard"
                )
            )

        case .flightArena:
            FlightDebugView(
                store: flightStore,
                descriptors: WorkoutFlight.all + JevArenaFlight.all
            ) {
                JevArenaDebugSectionView(
                    previewSnapshot: JevArenaDashboardSnapshot(
                        primaryBackendID: "rule",
                        referenceBackendID: "falcon_jev",
                        totalEvaluations: 12,
                        contenders: [
                            JevArenaContenderSummary(
                                backendID: "rule",
                                totalRuns: 12,
                                successCount: 12,
                                errorCount: 0,
                                agreementCount: 11,
                                agreementRate: 11.0 / 12.0,
                                averageLatencyMs: 0.2,
                                referenceBackendID: "falcon_jev",
                                isPrimary: true
                            ),
                            JevArenaContenderSummary(
                                backendID: "coreml",
                                totalRuns: 12,
                                successCount: 12,
                                errorCount: 0,
                                agreementCount: 11,
                                agreementRate: 11.0 / 12.0,
                                averageLatencyMs: 3.8,
                                referenceBackendID: "falcon_jev",
                                isPrimary: false
                            ),
                            JevArenaContenderSummary(
                                backendID: "apple_fm",
                                totalRuns: 12,
                                successCount: 12,
                                errorCount: 0,
                                agreementCount: 12,
                                agreementRate: 1.0,
                                averageLatencyMs: 142.5,
                                referenceBackendID: "falcon_jev",
                                isPrimary: false
                            ),
                            JevArenaContenderSummary(
                                backendID: "falcon_jev",
                                totalRuns: 12,
                                successCount: 12,
                                errorCount: 0,
                                agreementCount: 12,
                                agreementRate: 1.0,
                                averageLatencyMs: 286.0,
                                referenceBackendID: "falcon_jev",
                                isPrimary: false
                            ),
                            JevArenaContenderSummary(
                                backendID: "mlx_tiny",
                                totalRuns: 12,
                                successCount: 0,
                                errorCount: 12,
                                agreementCount: 0,
                                agreementRate: nil,
                                averageLatencyMs: 0.1,
                                referenceBackendID: "falcon_jev",
                                isPrimary: false
                            ),
                        ]
                    )
                )
            }
        }
    }
}

private enum SleepScreenshotScene: String {
    case overview = "overview"
    case detail = "detail"
    case sheetStages = "sheet-stages"
    case sheetTrend = "sheet-trend"
    case sheetPhysio = "sheet-physio"
    case sheetConsistency = "sheet-consistency"

    static func fromLaunchArguments() -> SleepScreenshotScene? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-SleepScreenshotScene"),
              idx + 1 < args.count else { return nil }
        return SleepScreenshotScene(rawValue: args[idx + 1])
    }
}

private struct SleepScreenshotHarnessModifier: ViewModifier {
    @State private var scene: SleepScreenshotScene? = SleepScreenshotScene.fromLaunchArguments()
    @State private var detailState: SleepAnalyticsState?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let scene {
            NavigationStack {
                screenshotView(for: scene)
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        } else {
            content
        }
        #else
        content
        #endif
    }

    @ViewBuilder
    private func screenshotView(for scene: SleepScreenshotScene) -> some View {
        switch scene {
        case .overview:
            ScrollView {
                VStack(spacing: Space.md) {
                    SleepOverviewCard(state: .previewPopulated(includeMissingGap: false), onRetry: {})
                    SleepOverviewCard(state: .previewPopulated(includeMissingGap: true), onRetry: {})
                }
                .padding(Space.md)
            }
            .navigationTitle(String(localized: "overview_title", defaultValue: "Overview"))

        case .detail:
            SleepDetailView(state: resolvedState(includeMissingGap: false), autoLoadOnAppear: false)

        case .sheetStages:
            sheetHostView(targetSheet: .stages, includeMissingGap: false)

        case .sheetTrend:
            sheetHostView(targetSheet: .trendAndDebt, includeMissingGap: true)

        case .sheetPhysio:
            sheetHostView(targetSheet: .physiology, includeMissingGap: false)

        case .sheetConsistency:
            sheetHostView(targetSheet: .consistency, includeMissingGap: false)
        }
    }

    private func resolvedState(includeMissingGap: Bool) -> SleepAnalyticsState {
        if let detailState {
            return detailState
        }
        return SleepAnalyticsState.previewPopulated(includeMissingGap: includeMissingGap)
    }

    private func sheetHostView(targetSheet: SleepDetailSheet, includeMissingGap: Bool) -> some View {
        let hostState = detailState ?? SleepAnalyticsState.previewPopulated(includeMissingGap: includeMissingGap)
        return SleepDetailView(state: hostState, autoLoadOnAppear: false)
            .task {
                if detailState == nil {
                    detailState = hostState
                }
                try? await Task.sleep(for: .milliseconds(350))
                hostState.activeSheet = targetSheet
            }
    }
}

#endif
