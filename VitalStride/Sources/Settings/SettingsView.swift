// swiftlint:disable no_hardcoded_chinese
// MY-1269: Chinese string values are xcstrings source keys resolved via
// String(localized:). Rule silenced at file scope pending ASCII-key migration.
import DesignKit
import FlightKit
import HealthKitService
import SwiftUI

struct SettingsView: View {
    @Environment(\.theme) private var theme
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.flightStore) private var flightStore
    @Environment(\.jevArenaCoordinator) private var jevArenaCoordinator

    var body: some View {
        NavigationStack {
            Form {
                HealthKitPermissionSection()
                UnitPreferencesSection()
                trainingSection
                DataImportExportSection()
                aboutSection
                flightSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(String(localized: "设置", comment: "Nav title"))
        }
    }

    private var trainingSection: some View {
        Section(String(localized: "训练", comment: "Settings section: training")) {
            NavigationLink {
                WatchScreenSettingsView(pusher: makeWatchScreenConfigPusher())
            } label: {
                Label(
                    String(
                        localized: "settings.watchScreen.title",
                        comment: "Settings entry: iOS Settings → Training → Watch in-workout screen"
                    ),
                    systemImage: "applewatch"
                )
                .tint(theme.primary.primary)
            }

            NavigationLink {
                InstinctPreferencesDrawerView()
            } label: {
                Label(
                    String(
                        localized: "settings.instinct_preferences.title",
                        defaultValue: "AI Remembered Preferences",
                        comment: "Settings entry: iOS Settings → Training → AI Remembered Preferences"
                    ),
                    systemImage: "sparkles"
                )
                .tint(theme.primary.primary)
            }
            .accessibilityIdentifier("settings_instinct_preferences_link")
        }
    }

    /// Wire the environment `HealthKitService` into a
    /// `WatchScreenConfigPusher` so the settings view only depends on the
    /// injectable seam. The manager is created lazily inside the closure
    /// so we don't pay for `WCSession` setup unless the user actually
    /// changes a toggle.
    private func makeWatchScreenConfigPusher() -> WatchScreenConfigPusher {
        let service = healthKitService
        return { config in
            let manager = service.makeWorkoutSessionManager()
            await manager.updateWatchScreenConfig(config)
        }
    }

    private var aboutSection: some View {
        Section(String(localized: "关于", comment: "")) {
            HStack {
                Label(String(localized: "版本", comment: ""), systemImage: "info.circle")
                    .tint(theme.primary.primary)
                Spacer()
                Text(appVersion)
                    .font(TypeScale.num)
                    .monospacedDigit()
                    .foregroundStyle(theme.secondaryForeground)
            }

            NavigationLink {
                AcknowledgementsView()
            } label: {
                Label(String(localized: "开源协议与致谢", comment: ""), systemImage: "doc.text")
                    .tint(theme.primary.primary)
            }
        }
    }

    private var flightSection: some View {
        Section {
            NavigationLink {
                FlightDebugView(
                    store: flightStore ?? FlightStore(),
                    descriptors: WorkoutFlight.all + JevArenaFlight.all
                ) {
                    JevArenaDebugSectionView(coordinator: jevArenaCoordinator)
                }
            } label: {
                Label(
                    String(localized: "settings.flightDebug.title", comment: "Settings entry for FlightKit debug flags"),
                    systemImage: "hammer"
                )
                .tint(theme.primary.primary)
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

struct AcknowledgementsView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            Section {
                Text(String(localized: "VitalStride 使用了以下开源技术和框架：", comment: ""))
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryForeground)
            }

            Section("Apple Frameworks") {
                acknowledgementRow("SwiftUI", description: String(localized: "用户界面框架", comment: ""))
                acknowledgementRow("SwiftData", description: String(localized: "数据持久化", comment: ""))
                acknowledgementRow("HealthKit", description: String(localized: "健康数据访问", comment: ""))
                acknowledgementRow("Swift Charts", description: String(localized: "数据可视化", comment: ""))
                acknowledgementRow("CloudKit", description: String(localized: "跨设备同步", comment: ""))
            }

            Section(String(localized: "settings.acknowledgements.media.section", defaultValue: "动作数据与插图", comment: "Acknowledgements section for exercise dataset and illustrations")) {
                acknowledgementRow(
                    "hasaneyldrm/exercises-dataset (MIT)",
                    description: String(
                        localized: "settings.acknowledgements.dataset.description",
                        defaultValue: "动作元数据与分类结构（MIT 许可）",
                        comment: "Description for exercises-dataset metadata attribution"
                    )
                )
                acknowledgementRow(
                    "© Gym visual — https://gymvisual.com/",
                    description: String(
                        localized: "settings.acknowledgements.gymvisual.description",
                        defaultValue: "动作缩略图插画版权归 Gym visual 所有（当前仅用于内部测试阶段）",
                        comment: "Description for Gym visual illustration attribution"
                    )
                )
            }

            #if os(iOS)
            Section(
                String(
                    localized: "workout_summary.licenses.section",
                    table: "WorkoutSummary",
                    comment: "Acknowledgements section for third-party open source licenses"
                )
            ) {
                NavigationLink {
                    BundledLicenseDetailView(
                        title: "gossamr/swift-body-highlighter",
                        resourceName: "swift-body-highlighter-MIT"
                    )
                } label: {
                    acknowledgementRow(
                        "gossamr/swift-body-highlighter (v0.2.1 · MIT)",
                        description: String(
                            localized: "workout_summary.licenses.body_highlighter.description",
                            table: "WorkoutSummary",
                            comment: "Description for swift-body-highlighter MIT license attribution"
                        )
                    )
                }
            }
            #endif
        }
        .navigationTitle(String(localized: "致谢", comment: "Nav title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func acknowledgementRow(_ name: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.body)
            Text(description)
                .font(.caption)
                .foregroundStyle(theme.secondaryForeground)
        }
    }
}

#if os(iOS)
struct BundledLicenseDetailView: View {
    @Environment(\.theme) private var theme

    let title: String
    let resourceName: String

    static func loadLicenseText(
        resourceName: String,
        bundle: Bundle = .main
    ) -> String? {
        let url = bundle.url(forResource: resourceName, withExtension: "txt", subdirectory: "Licenses")
            ?? bundle.url(forResource: resourceName, withExtension: "txt")
        guard let url else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    var body: some View {
        ScrollView {
            Text(
                Self.loadLicenseText(resourceName: resourceName)
                    ?? "MIT License — Copyright (c) 2025 gossamr"
            )
            .font(.footnote.monospaced())
            .foregroundStyle(theme.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .textSelection(.enabled)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

#Preview {
    SettingsView()
        .designThemePreview()
}

#Preview("Acknowledgements · Light") {
    NavigationStack {
        AcknowledgementsView()
    }
    .designThemePreview()
    .preferredColorScheme(.light)
}

#Preview("Acknowledgements · Dark") {
    NavigationStack {
        AcknowledgementsView()
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}

#if os(iOS)
#Preview("MIT License Detail · Light") {
    NavigationStack {
        BundledLicenseDetailView(
            title: "gossamr/swift-body-highlighter",
            resourceName: "swift-body-highlighter-MIT"
        )
    }
    .designThemePreview()
    .preferredColorScheme(.light)
}

#Preview("MIT License Detail · Dark") {
    NavigationStack {
        BundledLicenseDetailView(
            title: "gossamr/swift-body-highlighter",
            resourceName: "swift-body-highlighter-MIT"
        )
    }
    .designThemePreview()
    .preferredColorScheme(.dark)
}
#endif
