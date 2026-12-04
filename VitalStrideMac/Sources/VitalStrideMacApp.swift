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
    @State private var routingSignalStore: RoutingSignalStore?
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

        let loaded = Self.loadRuntime(service: service)
        _container = State(initialValue: loaded.container)
        _containerError = State(initialValue: loaded.errorMessage)
        _routingSignalStore = State(initialValue: loaded.routingSignalStore)
        _healthDataCache = State(initialValue: loaded.healthDataCache)
    }

    private static func loadRuntime(service: HealthKitService) -> (
        container: ModelContainer?,
        errorMessage: String?,
        routingSignalStore: RoutingSignalStore?,
        healthDataCache: HealthDataCache
    ) {
        do {
            let modelContainer = try ModelContainerConfiguration.makeContainer()
            let persistence = SwiftDataCachePersistence(modelContainer: modelContainer)
            let store = RoutingSignalStore(container: modelContainer)
            let aiCacheRevocation = AICacheRevocationHandler(container: modelContainer)
            let cache = HealthDataCache(
                dataProvider: service,
                persistence: persistence,
                typesProber: service,
                revocationHandlers: [store, aiCacheRevocation]
            )
            Task {
                ExerciseSeeder.seedIfNeeded(context: modelContainer.mainContext)
                let status = try? await service.authorizationStatus()
                if status == .unnecessary {
                    await cache.hydrate(types: HealthSampleType.overviewTypes)
                } else {
                    await cache.handleAuthorizationRevoked()
                    service.clearAllAnchors()
                }
            }
            return (modelContainer, nil, store, cache)
        } catch {
            let fallbackCache = HealthDataCache(dataProvider: service, typesProber: service)
            return (nil, error.localizedDescription, nil, fallbackCache)
        }
    }

    private func retryLoadContainer() {
        let loaded = Self.loadRuntime(service: healthKitService)
        container = loaded.container
        containerError = loaded.errorMessage
        routingSignalStore = loaded.routingSignalStore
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
                            .environment(\.routingSignalStore, routingSignalStore)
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
        }
    }
}
