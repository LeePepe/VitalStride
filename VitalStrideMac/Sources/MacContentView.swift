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
    case heart = "heart"
    case bodyComposition = "bodyComposition"
    case workout = "workout"
    case data = "data"
    case ai = "ai"
    case settings = "settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: "chart.bar.fill"
        case .sleep: "moon.fill"
        case .heart: "heart.fill"
        case .bodyComposition: "scalemass.fill"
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
        case .heart: String(localized: "heart_card_title", defaultValue: "Heart & Recovery", comment: "Sidebar section: Heart & Recovery")
        case .bodyComposition: String(localized: "body_comp_card_title", defaultValue: "Body Composition", comment: "Sidebar section: Body Composition")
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
        case .heart: NavigationStack { HeartDetailView() }
        case .bodyComposition: NavigationStack { BodyCompositionDetailView() }
        case .workout: NavigationStack { TrainingPerformanceDetailView() }
        case .data: DataView()
        case .ai: AIView()
        case .settings: MacSettingsPlaceholder()
        }
    }
}

private struct MacHolisticOverview: View {
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(BodyCompositionAnalyticsState.self) private var sharedBodyCompositionState: BodyCompositionAnalyticsState?
    @State private var holisticState = HolisticDashboardState()
    @State private var sleepOverviewState = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
    @State private var heartOverviewState = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
    @State private var trainingOverviewState = TrainingAnalyticsState(selectedWindow: .fourWeeks, isOverviewMode: true)
    @State private var fallbackBodyCompositionState = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var authCheckRevision: UInt64 = 0
    @Query private var recentWorkouts: [Workout]
    @Query private var trainingLookbackWorkouts: [Workout]

    private var bodyCompositionOverviewState: BodyCompositionAnalyticsState {
        sharedBodyCompositionState ?? fallbackBodyCompositionState
    }

    private var recentWorkoutsRevisionToken: Int {
        TrainingAnalyticsState.workoutRevisionToken(for: recentWorkouts)
    }

    private var trainingLookbackRevisionToken: Int {
        TrainingAnalyticsState.workoutRevisionToken(for: trainingLookbackWorkouts)
    }

    init() {
        let todayStart = Calendar.current.startOfDay(for: Date())
        let thirtyDaysAgo = Calendar.current.date(
            byAdding: .day,
            value: -30,
            to: todayStart
        ) ?? Date()
        let trainingLookbackStart = TrainingAnalyticsState.queryInterval(
            for: .fourWeeks,
            asOf: Date(),
            calendar: Calendar.current
        ).start
        _recentWorkouts = Query(
            filter: #Predicate<Workout> { workout in
                workout.startDate >= thirtyDaysAgo && workout.endDate != nil
            },
            sort: \Workout.startDate,
            order: .reverse
        )
        _trainingLookbackWorkouts = Query(
            filter: #Predicate<Workout> { workout in
                workout.startDate >= trainingLookbackStart && workout.endDate != nil
            },
            sort: \Workout.startDate,
            order: .reverse
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    TrainingOverviewCard(state: trainingOverviewState, onRetry: retryTrainingLoad)
                    SleepOverviewCard(state: sleepOverviewState, onRetry: retrySleepLoad)
                    HeartOverviewCard(state: heartOverviewState, onRetry: retryHeartLoad)
                    BodyCompositionOverviewCard(
                        state: bodyCompositionOverviewState,
                        onRetry: retryBodyCompositionLoad
                    )
                    HolisticDashboardSection(state: holisticState, onRetry: retryLoad)
                }
                .padding(Space.lg)
                .frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
            }
            .navigationTitle(String(localized: "概览", comment: "macOS overview title"))
            .task {
                if willPurgeToken == nil {
                    willPurgeToken = revocationCoordinator?.registerWillPurgeHandler { newEpoch in
                        sleepOverviewState.resetForAuthorizationRevoked(newEpoch: newEpoch)
                        heartOverviewState.resetForAuthorizationRevoked(newEpoch: newEpoch)
                        trainingOverviewState.handleHealthKitRevocation(newEpoch: newEpoch)
                        holisticState.markEmpty()
                    }
                }
                if revocationToken == nil {
                    revocationToken = revocationCoordinator?.registerHandler { persistencePurgeSucceeded in
                        sleepOverviewState.applyCompletedPurgeOutcome(
                            newEpoch: revocationCoordinator?.revocationEpoch,
                            persistencePurgeSucceeded: revocationCoordinator != nil && persistencePurgeSucceeded
                        )
                        heartOverviewState.applyCompletedPurgeOutcome(
                            newEpoch: revocationCoordinator?.revocationEpoch,
                            persistencePurgeSucceeded: revocationCoordinator != nil && persistencePurgeSucceeded
                        )
                        trainingOverviewState.handleHealthKitRevocation(
                            newEpoch: revocationCoordinator?.revocationEpoch
                        )
                        holisticState.markEmpty()
                    }
                }
                await sleepOverviewState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: .sevenDays
                )
                await heartOverviewState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: .sevenDays
                )
                _ = await bodyCompositionOverviewState.verifyAndLoad(
                    window: .thirtyDays,
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator
                )
            }
            .task(id: recentWorkoutsRevisionToken) {
                await holisticState.load(cache: healthDataCache, workouts: recentWorkouts)
            }
            .task(id: trainingLookbackRevisionToken) {
                await trainingOverviewState.load(
                    container: modelContext.container,
                    service: healthKitService,
                    cache: healthDataCache,
                    coordinator: revocationCoordinator,
                    window: .fourWeeks
                )
            }
            .task(id: authCheckRevision) {
                guard authCheckRevision > 0 else { return }
                await trainingOverviewState.load(
                    container: modelContext.container,
                    service: healthKitService,
                    cache: healthDataCache,
                    coordinator: revocationCoordinator,
                    window: .fourWeeks
                )
                await sleepOverviewState.revalidateOnForeground(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: .sevenDays
                )
                await heartOverviewState.revalidateOnForeground(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: .sevenDays
                )
                _ = await bodyCompositionOverviewState.verifyAndLoad(
                    window: .thirtyDays,
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator
                )
                await holisticState.load(cache: healthDataCache, workouts: recentWorkouts, forceRefresh: true)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    authCheckRevision &+= 1
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
                sleepOverviewState.hideStaleDataForIndeterminate(targetLoadState: .loading)
                heartOverviewState.hideStaleDataForIndeterminate(targetLoadState: .loading)
                trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                bodyCompositionOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch ?? 0)
                authCheckRevision &+= 1
            }
            .onDisappear {
                if let token = willPurgeToken {
                    revocationCoordinator?.unregisterHandler(token)
                    willPurgeToken = nil
                }
                if let token = revocationToken {
                    revocationCoordinator?.unregisterHandler(token)
                    revocationToken = nil
                }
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
                coordinator: revocationCoordinator,
                window: .sevenDays,
                forceRefresh: true
            )
        }
    }

    private func retryHeartLoad() {
        Task {
            await heartOverviewState.load(
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                window: .sevenDays,
                forceRefresh: true
            )
        }
    }

    private func retryTrainingLoad() {
        Task {
            await trainingOverviewState.load(
                container: modelContext.container,
                service: healthKitService,
                cache: healthDataCache,
                coordinator: revocationCoordinator,
                window: .fourWeeks
            )
        }
    }

    private func retryBodyCompositionLoad() {
        Task {
            _ = await bodyCompositionOverviewState.verifyAndLoad(
                window: .thirtyDays,
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator
            )
        }
    }
}

struct MacContentView: View {
    @Environment(\.theme) private var theme
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @State private var selectedSection: SidebarSection? = .overview
    @State private var navigation = AppNavigation(selectedTab: .overview)
    @State private var bodyCompositionState = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
    @State private var bodyCompWillPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var bodyCompDidPurgeToken: HealthRevocationCoordinator.CleanupToken?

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
        .environment(bodyCompositionState)
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        .onAppear {
            guard bodyCompWillPurgeToken == nil, bodyCompDidPurgeToken == nil, let revocationCoordinator else { return }
            bodyCompWillPurgeToken = revocationCoordinator.registerWillPurgeHandler { newEpoch in
                bodyCompositionState.resetForRevocation(newEpoch: newEpoch)
            }
            bodyCompDidPurgeToken = revocationCoordinator.registerHandler { _ in
                bodyCompositionState.resetForRevocation(newEpoch: revocationCoordinator.revocationEpoch)
            }
        }
        .onDisappear {
            if let token = bodyCompWillPurgeToken {
                revocationCoordinator?.unregisterHandler(token)
                bodyCompWillPurgeToken = nil
            }
            if let token = bodyCompDidPurgeToken {
                revocationCoordinator?.unregisterHandler(token)
                bodyCompDidPurgeToken = nil
            }
        }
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
