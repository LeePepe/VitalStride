import AptabaseAdapter
import DesignKit
import HealthKit
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels
import VitalUI
#if os(watchOS)
import WatchKit

final class VitalStrideWatchAppDelegate: NSObject, WKApplicationDelegate {
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { @MainActor in
            WatchAutoWorkoutTrigger.shared.requestAutoStart()
        }
    }
}
#endif

@main
struct VitalStrideWatchApp: App {
    #if os(watchOS)
    @WKApplicationDelegateAdaptor(VitalStrideWatchAppDelegate.self) private var appDelegate
    #endif
    @State private var container: ModelContainer?
    @State private var containerError: String?

    init() {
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

        let loaded = Self.loadContainer()
        _container = State(initialValue: loaded.container)
        _containerError = State(initialValue: loaded.errorMessage)
    }

    private static func loadContainer() -> (container: ModelContainer?, errorMessage: String?) {
        do {
            let modelContainer = try ModelContainerConfiguration.makeContainer()
            Task {
                ExerciseSeeder.seedIfNeeded(context: modelContainer.mainContext)
            }
            return (modelContainer, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func retryLoadContainer() {
        let loaded = Self.loadContainer()
        container = loaded.container
        containerError = loaded.errorMessage
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container {
                    WatchContentView()
                        .modelContainer(container)
                } else {
                    VStack(spacing: 8) {
                        DataStoreErrorView(
                            errorMessage: containerError
                                ?? String(
                                    localized: "watch.error.unknown",
                                    defaultValue: "Unknown error",
                                    comment: "Watch fallback data store error"
                                )
                        )
                        Button(
                            String(
                                localized: "watch.common.retry",
                                defaultValue: "Retry",
                                comment: "Retry loading watch data store"
                            ),
                            action: retryLoadContainer
                        )
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        }
    }
}
