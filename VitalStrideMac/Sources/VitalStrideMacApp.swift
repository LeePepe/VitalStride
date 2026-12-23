import AptabaseAdapter
import DesignKit
import HealthKitService
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels
import VitalUI

@main
struct VitalStrideMacApp: App {
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false

    @State private var container: ModelContainer?
    @State private var containerError: String?
    @State private var healthDataCache: HealthDataCache
    @State private var healthRevocationCoordinator: HealthRevocationCoordinator
    @State private var routingSignalStore: RoutingSignalStore?
    @State private var instinctLedgerStore: InstinctLedgerStore?
    private let healthKitService: HealthKitService

    init() {
        let service = HealthKitService(deviceIdentifier: "mac-display")
        healthKitService = service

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

        let coordinator = HealthRevocationCoordinator(initiallyVerified: false)
        _healthRevocationCoordinator = State(initialValue: coordinator)
        let loaded = Self.loadRuntime(service: service, coordinator: coordinator)
        _container = State(initialValue: loaded.container)
        _containerError = State(initialValue: loaded.errorMessage)
        _routingSignalStore = State(initialValue: loaded.routingSignalStore)
        _instinctLedgerStore = State(initialValue: loaded.instinctLedgerStore)
        _healthDataCache = State(initialValue: loaded.healthDataCache)
    }

    private static func loadRuntime(
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator
    ) -> (
        container: ModelContainer?,
        errorMessage: String?,
        routingSignalStore: RoutingSignalStore?,
        instinctLedgerStore: InstinctLedgerStore?,
        healthDataCache: HealthDataCache
    ) {
        do {
            let modelContainer = try ModelContainerConfiguration.makeContainer()
            let persistence = SwiftDataCachePersistence(modelContainer: modelContainer)
            let store = RoutingSignalStore(container: modelContainer)
            let instinctStore = InstinctLedgerStore(modelContainer: modelContainer)
            let aiCacheRevocation = AICacheRevocationHandler(container: modelContainer)
            let cache = HealthDataCache(
                dataProvider: service,
                persistence: persistence,
                typesProber: service,
                revocationHandlers: [store, aiCacheRevocation],
                stateDefaults: .standard,
                requireHydrationVerification: true
            )
            Task {
                ExerciseSeeder.seedIfNeeded(context: modelContainer.mainContext)
                _ = await coordinator.verifyAndHydrateOnLaunch(
                    cache: cache,
                    service: service,
                    hydrateTypes: HealthSampleType.overviewTypes
                )
            }
            return (modelContainer, nil, store, instinctStore, cache)
        } catch {
            let fallbackCache = HealthDataCache(
                dataProvider: service,
                typesProber: service,
                stateDefaults: .standard,
                requireHydrationVerification: true
            )
            return (nil, error.localizedDescription, nil, nil, fallbackCache)
        }
    }

    private func retryLoadContainer() {
        let loaded = Self.loadRuntime(service: healthKitService, coordinator: healthRevocationCoordinator)
        container = loaded.container
        containerError = loaded.errorMessage
        routingSignalStore = loaded.routingSignalStore
        instinctLedgerStore = loaded.instinctLedgerStore
        healthDataCache = loaded.healthDataCache
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container {
                    if hasCompletedOnboarding {
                        MacContentView()
                            .modelContainer(container)
                            .environment(\.healthDataCache, healthDataCache)
                            .environment(\.healthKitService, healthKitService)
                            .environment(\.healthRevocationCoordinator, healthRevocationCoordinator)
                            .environment(\.routingSignalStore, routingSignalStore)
                            .environment(\.instinctLedgerStore, instinctLedgerStore)
                    } else {
                        OnboardingView(hasCompletedOnboarding: $hasCompletedOnboarding)
                    }
                } else {
                    VStack(spacing: Space.sm) {
                        DataStoreErrorView(errorMessage: containerError ?? "Unknown error")
                        DesignButton(
                            String(localized: "holistic_retry_action", defaultValue: "Retry"),
                            variant: .secondary,
                            action: retryLoadContainer
                        )
                    }
                    .padding(Space.lg)
                }
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        }
    }
}
