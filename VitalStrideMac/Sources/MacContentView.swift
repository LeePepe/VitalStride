// swiftlint:disable no_hardcoded_chinese
// Rationale: All CJK literals in this file are wrapped in String(localized:) for i18n;
// the regex-based rule can't distinguish that from a raw literal (MY-1269).
import AIService
import DesignKit
import HealthKitService
import Observation
import SwiftData
import SwiftUI
import VitalModels

enum AppTab: Hashable {
    // swiftlint:disable:next identifier_name
    case overview, workout, data, ai, settings
}

@Observable
final class AppNavigation {
    var selectedTab = AppTab.workout
    var crashRecoveryResume: Workout?
    var showWorkoutLoadProgression = false
    var showStepsBodySettings = false

    init(selectedTab: AppTab = .workout) {
        self.selectedTab = selectedTab
    }
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview = "overview"
    case sleep = "sleep"
    case workout = "workout"
    case data = "data"
    case ai = "ai"
    case settings = "settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: "chart.bar.fill"
        case .sleep: "moon.fill"
        case .workout: "dumbbell.fill"
        case .data: "heart.text.square.fill"
        case .ai: "brain"
        case .settings: "gearshape.fill"
        }
    }

    /// Localized display name shown in the sidebar list and used as the a11y label.
    var displayName: String {
        switch self {
        case .overview: String(localized: "概览", comment: "Sidebar section: Overview")
        case .sleep: String(localized: "sleep_card_title", defaultValue: "Sleep", comment: "Sidebar section: Sleep")
        case .workout: String(localized: "训练", comment: "Sidebar section: Workouts")
        case .data: String(localized: "数据", comment: "Sidebar section: Data")
        case .ai: String(localized: "AI 助手", comment: "Sidebar section: AI assistant")
        case .settings: String(localized: "设置", comment: "Sidebar section: Settings")
        }
    }

    var accessibilityName: String { displayName }

    @MainActor
    @ViewBuilder
    var detailView: some View {
        switch self {
        case .overview: MacHolisticOverview()
        case .sleep: NavigationStack { SleepDetailView() }
        case .workout: MacWorkoutPlaceholder()
        case .data: DataView()
        case .ai: AIView()
        case .settings: MacSettingsPlaceholder()
        }
    }
}

private struct MacHolisticOverview: View {
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.scenePhase) private var scenePhase
    @State private var holisticState = HolisticDashboardState()
    @State private var sleepOverviewState = SleepAnalyticsState(selectedWindow: .sevenDays)
    @State private var authCheckRevision: UInt64 = 0
    @Query private var recentWorkouts: [Workout]

    init() {
        let thirtyDaysAgo = Calendar.current.date(
            byAdding: .day,
            value: -30,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        _recentWorkouts = Query(
            filter: #Predicate<Workout> { workout in
                workout.startDate >= thirtyDaysAgo && workout.endDate != nil
            },
            sort: \Workout.startDate,
            order: .reverse
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    SleepOverviewCard(state: sleepOverviewState, onRetry: retrySleepLoad)
                    HolisticDashboardSection(state: holisticState, onRetry: retryLoad)
                }
                .padding(Space.lg)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
            }
            .navigationTitle(String(localized: "概览", comment: "macOS overview title"))
            .task(id: recentWorkouts.count) {
                await sleepOverviewState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    window: .sevenDays
                )
                await holisticState.load(cache: healthDataCache, workouts: recentWorkouts)
            }
            .task(id: authCheckRevision) {
                guard authCheckRevision > 0 else { return }
                await sleepOverviewState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    window: .sevenDays,
                    forceRefresh: true
                )
                await holisticState.load(cache: healthDataCache, workouts: recentWorkouts, forceRefresh: true)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    authCheckRevision &+= 1
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
                sleepOverviewState.resetForAuthorizationRevoked()
                authCheckRevision &+= 1
            }
        }
    }

    private func retryLoad() {
        Task {
            await holisticState.load(cache: healthDataCache, workouts: recentWorkouts, forceRefresh: true)
        }
    }

    private func retrySleepLoad() {
        Task {
            await sleepOverviewState.load(
                cache: healthDataCache,
                service: healthKitService,
                window: .sevenDays,
                forceRefresh: true
            )
        }
    }
}

struct MacContentView: View {
    @Environment(\.theme) private var theme
    @State private var selectedSection: SidebarSection? = .overview
    @State private var navigation = AppNavigation(selectedTab: .overview)

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $selectedSection) { section in
                Label(section.displayName, systemImage: section.icon)
                    .tag(section)
                    .accessibilityLabel(section.accessibilityName)
            }
            .tint(theme.primary.primary)
            .navigationTitle("VitalStride")
        } detail: {
            if let section = selectedSection {
                section.detailView
            } else {
                Text(String(localized: "请选择一个功能区域", comment: ""))
                    .font(TypeScale.title)
                    .foregroundStyle(theme.neutrals.text2)
            }
        }
        .environment(navigation)
        .onChange(of: navigation.selectedTab) { _, newTab in
            let mapped: SidebarSection = switch newTab {
            case .overview: .overview
            case .workout: .workout
            case .data: .data
            case .ai: .ai
            case .settings: .settings
            }
            if selectedSection != mapped {
                selectedSection = mapped
            }
        }
    }
}

#Preview {
    MacContentView()
        .designThemePreview()
}
