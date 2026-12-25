// Pre-existing hardcoded Chinese literals in this file (empty-state / headline
// copy) predate the `no_hardcoded_chinese` hook and are tracked under the shared
// i18n cleanup; re-skinning to DesignKit re-touched their lines but did not add
// new strings. Silenced at file scope until the i18n migration moves them to
// Localizable.xcstrings, matching DataView.swift's precedent (MY-1090).
// swiftlint:disable no_hardcoded_chinese
import AIService
import DesignKit
import HealthKitService
import OSLog
import SwiftData
import SwiftUI
import VitalModels
import VitalUI

struct OverviewView: View {
    @State private var snapshotState = HealthSnapshotState()
    @State private var dynamicState = OverviewDynamicState()
    @State private var holisticState = HolisticDashboardState()
    @State private var sleepOverviewState = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
    @State private var heartOverviewState = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
    @State private var trainingOverviewState = TrainingAnalyticsState(selectedWindow: .fourWeeks, isOverviewMode: true)
    @State private var fallbackHydrationState = HydrationAnalyticsState()
    @State private var fallbackBodyCompositionState = BodyCompositionAnalyticsState(selectedWindow: .thirtyDays)
    @State private var isShowingHydrationDetail = false
    @State private var revocationToken: HealthRevocationCoordinator.CleanupToken?
    @State private var willPurgeToken: HealthRevocationCoordinator.CleanupToken?
    @State private var authCheckRevision: UInt64 = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.modelContext) private var modelContext
    @Environment(AppNavigation.self) private var appNavigation
    @Environment(HydrationAnalyticsState.self) private var sharedHydrationState: HydrationAnalyticsState?
    @Environment(BodyCompositionAnalyticsState.self) private var sharedBodyCompositionState: BodyCompositionAnalyticsState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.routingSignalStore) private var signalStore
    @Environment(\.instinctLedgerStore) private var instinctLedgerStore

    @Query private var recentWorkouts: [Workout]

    private var hydrationOverviewState: HydrationAnalyticsState {
        sharedHydrationState ?? fallbackHydrationState
    }

    private var bodyCompositionOverviewState: BodyCompositionAnalyticsState {
        sharedBodyCompositionState ?? fallbackBodyCompositionState
    }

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
                VStack(spacing: 16) {
                    TrainingOverviewCard(state: trainingOverviewState, onRetry: retryTrainingOverview)

                    if isAnyLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 60)
                    } else if Self.shouldShowOverviewEmptyState(
                        isAuthorized: snapshotState.isAuthorized,
                        hasWorkoutData: hasWorkoutData,
                        sleepLoadState: sleepOverviewState.loadState,
                        heartLoadState: heartOverviewState.loadState
                    ) {
                        OverviewEmptyState()
                    } else {
                        if snapshotState.isAuthorized || sleepOverviewState.loadState == .error {
                            SleepOverviewCard(state: sleepOverviewState, onRetry: retrySleepOverview)
                        }
                        if snapshotState.isAuthorized || heartOverviewState.loadState == .error {
                            HeartOverviewCard(state: heartOverviewState, onRetry: retryHeartOverview)
                        }
                        if snapshotState.isAuthorized {
                            BodyCompositionOverviewCard(
                                state: bodyCompositionOverviewState,
                                onRetry: retryBodyCompositionOverview
                            )
                            HydrationOverviewCard(state: hydrationOverviewState) {
                                Task {
                                    await hydrationOverviewState.logWater(
                                        cache: healthDataCache,
                                        service: healthKitService,
                                        coordinator: revocationCoordinator
                                    )
                                }
                            }
                        }
                        dynamicContent
                    }
                }
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.3),
                    value: dynamicState.pendingHeadline != nil
                )
                .frame(maxWidth: Space.contentMaxWidth)
                .padding()
            }
            .navigationTitle(String(localized: "overview_title", defaultValue: "概览"))
            .navigationDestination(isPresented: $isShowingHydrationDetail) {
                HydrationDetailView(state: hydrationOverviewState)
            }
            .refreshable {
                let refreshAuthRevision = authCheckRevision
                let startEpoch = revocationCoordinator?.revocationEpoch
                let sleepRefreshOwnership = sleepOverviewState.captureRefreshOwnership(
                    coordinator: revocationCoordinator
                )
                let heartRefreshOwnership = heartOverviewState.captureRefreshOwnership(
                    coordinator: revocationCoordinator
                )
                await snapshotState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    forceRefresh: true
                )
                guard !Task.isCancelled, authCheckRevision == refreshAuthRevision else { return }
                if !snapshotState.isAuthorized {
                    if snapshotState.lastLoadDetectedRevocation {
                        dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                        if hasWorkoutData {
                            dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                        }
                        let stillUnauthorized = await Self.reconcileRevokedSleepOverview(
                            sleepState: sleepOverviewState,
                            cache: healthDataCache,
                            coordinator: revocationCoordinator,
                            ownership: sleepRefreshOwnership,
                            isStillUnauthorized: {
                                !Task.isCancelled
                                    && authCheckRevision == refreshAuthRevision
                                    && !snapshotState.isAuthorized
                            }
                        )
                        guard stillUnauthorized else { return }
                        let heartStillUnauthorized = await Self.reconcileRevokedHeartOverview(
                            heartState: heartOverviewState,
                            cache: healthDataCache,
                            coordinator: revocationCoordinator,
                            ownership: heartRefreshOwnership,
                            isStillUnauthorized: {
                                !Task.isCancelled
                                    && authCheckRevision == refreshAuthRevision
                                    && !snapshotState.isAuthorized
                            }
                        )
                        guard heartStillUnauthorized else { return }
                    } else {
                        dynamicState.resetInMemoryForIndeterminateAccess()
                        if sleepOverviewState.isStillOwnedByOuterRefresh(
                            sleepRefreshOwnership,
                            coordinator: revocationCoordinator
                        ) {
                            sleepOverviewState.hideStaleDataForIndeterminate(targetLoadState: .error)
                        }
                        if heartOverviewState.isStillOwnedByOuterRefresh(
                            heartRefreshOwnership,
                            coordinator: revocationCoordinator
                        ) {
                            heartOverviewState.hideStaleDataForIndeterminate(targetLoadState: .error)
                        }
                    }
                    trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    hydrationOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    bodyCompositionOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch ?? 0)
                    await trainingOverviewState.load(
                        container: modelContext.container,
                        service: nil,
                        cache: healthDataCache,
                        coordinator: revocationCoordinator,
                        window: .fourWeeks
                    )
                    guard !Task.isCancelled,
                          authCheckRevision == refreshAuthRevision,
                          !snapshotState.isAuthorized
                    else { return }
                    holisticState.markEmpty()
                    return
                } else {
                    await Self.runPostSnapshotPhases(
                        startEpoch: startEpoch,
                        currentEpoch: { revocationCoordinator?.revocationEpoch },
                        isAuthorized: { snapshotState.isAuthorized },
                        onBlockedByRevocation: {
                            if hasWorkoutData {
                                dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                            }
                        },
                        runSubLoads: {
                            await Self.runAuthorizedSleepOverviewSubLoad(
                                sleepState: sleepOverviewState,
                                coordinator: revocationCoordinator,
                                ownership: sleepRefreshOwnership
                            ) {
                                await sleepOverviewState.load(
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator,
                                    window: .sevenDays,
                                    forceRefresh: true
                                )
                            }
                            await Self.runAuthorizedHeartOverviewSubLoad(
                                heartState: heartOverviewState,
                                coordinator: revocationCoordinator,
                                ownership: heartRefreshOwnership
                            ) {
                                await heartOverviewState.load(
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator,
                                    window: .sevenDays,
                                    forceRefresh: true
                                )
                            }
                            await trainingOverviewState.load(
                                container: modelContext.container,
                                service: healthKitService,
                                cache: healthDataCache,
                                coordinator: revocationCoordinator,
                                window: .fourWeeks
                            )
                            await hydrationOverviewState.load(
                                cache: healthDataCache,
                                service: healthKitService,
                                coordinator: revocationCoordinator,
                                forceRefresh: true
                            )
                            _ = await bodyCompositionOverviewState.verifyAndLoad(
                                window: .thirtyDays,
                                cache: healthDataCache,
                                service: healthKitService,
                                coordinator: revocationCoordinator
                            )
                        },
                        loadInstinctSnapshot: {
                            await instinctLedgerStore?.loadSnapshot()
                        },
                        runHolistic: { instinctSnapshot in
                            await holisticState.load(
                                cache: healthDataCache,
                                workouts: recentWorkouts,
                                forceRefresh: true,
                                instinctSnapshot: instinctSnapshot
                            )
                        },
                        runDynamic: {
                            await dynamicState.refresh(
                                container: modelContext.container,
                                snapshot: snapshotState.snapshot,
                                workouts: recentWorkouts
                            )
                        }
                    )
                }
            }
            .task(id: authCheckRevision) {
                let startEpoch = revocationCoordinator?.revocationEpoch
                dynamicState.signalStore = signalStore
                if willPurgeToken == nil {
                    willPurgeToken = revocationCoordinator?.registerWillPurgeHandler { newEpoch in
                        sleepOverviewState.resetForAuthorizationRevoked(newEpoch: newEpoch)
                        heartOverviewState.resetForAuthorizationRevoked(newEpoch: newEpoch)
                        trainingOverviewState.handleHealthKitRevocation(newEpoch: newEpoch)
                    }
                }
                if revocationToken == nil {
                    revocationToken = revocationCoordinator?.registerHandler { persistencePurgeSucceeded in
                        snapshotState.resetForAuthorizationRevoked()
                        dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                        if hasWorkoutData {
                            dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                        }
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
                sleepOverviewState.onSilentRevocationPurged = {
                    guard !Task.isCancelled,
                          revocationCoordinator?.isPurgeInFlight != true,
                          !sleepOverviewState.isAccessVerified
                    else { return }
                    snapshotState.resetForAuthorizationRevoked()
                    dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                    if hasWorkoutData {
                        dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                    }
                    heartOverviewState.applyCompletedPurgeOutcome(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: revocationCoordinator != nil && revocationCoordinator?.lastPurgeSucceeded == true
                    )
                    trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    hydrationOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    holisticState.markEmpty()
                }
                heartOverviewState.onSilentRevocationPurged = {
                    guard !Task.isCancelled,
                          revocationCoordinator?.isPurgeInFlight != true,
                          !heartOverviewState.isAccessVerified
                    else { return }
                    snapshotState.resetForAuthorizationRevoked()
                    dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                    if hasWorkoutData {
                        dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                    }
                    sleepOverviewState.applyCompletedPurgeOutcome(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: revocationCoordinator != nil && revocationCoordinator?.lastPurgeSucceeded == true
                    )
                    trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    hydrationOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    holisticState.markEmpty()
                }
                hydrationOverviewState.onSilentRevocationPurged = {
                    guard !Task.isCancelled,
                          revocationCoordinator?.isPurgeInFlight != true
                    else { return }
                    snapshotState.resetForAuthorizationRevoked()
                    dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                    if hasWorkoutData {
                        dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                    }
                    sleepOverviewState.applyCompletedPurgeOutcome(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: revocationCoordinator != nil && revocationCoordinator?.lastPurgeSucceeded == true
                    )
                    heartOverviewState.applyCompletedPurgeOutcome(
                        newEpoch: revocationCoordinator?.revocationEpoch,
                        persistencePurgeSucceeded: revocationCoordinator != nil && revocationCoordinator?.lastPurgeSucceeded == true
                    )
                    trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    holisticState.markEmpty()
                }
                let taskAuthRevision = authCheckRevision
                let isForegroundRevalidation = taskAuthRevision > 0
                let sleepRefreshOwnership = sleepOverviewState.captureRefreshOwnership(
                    coordinator: revocationCoordinator
                )
                let heartRefreshOwnership = heartOverviewState.captureRefreshOwnership(
                    coordinator: revocationCoordinator
                )
                await trainingOverviewState.load(
                    container: modelContext.container,
                    service: nil,
                    cache: healthDataCache,
                    coordinator: revocationCoordinator,
                    window: .fourWeeks
                )
                guard !Task.isCancelled, authCheckRevision == taskAuthRevision else { return }
                await snapshotState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    forceRefresh: isForegroundRevalidation
                )
                guard !Task.isCancelled, authCheckRevision == taskAuthRevision else { return }
                if !snapshotState.isAuthorized {
                    if snapshotState.lastLoadDetectedRevocation {
                        dynamicState.resetForAuthorizationRevoked(container: modelContext.container)
                        if hasWorkoutData {
                            dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                        }
                        let stillUnauthorized = await Self.reconcileRevokedSleepOverview(
                            sleepState: sleepOverviewState,
                            cache: healthDataCache,
                            coordinator: revocationCoordinator,
                            ownership: sleepRefreshOwnership,
                            isStillUnauthorized: {
                                !Task.isCancelled
                                    && authCheckRevision == taskAuthRevision
                                    && !snapshotState.isAuthorized
                            }
                        )
                        guard stillUnauthorized else { return }
                        let heartStillUnauthorized = await Self.reconcileRevokedHeartOverview(
                            heartState: heartOverviewState,
                            cache: healthDataCache,
                            coordinator: revocationCoordinator,
                            ownership: heartRefreshOwnership,
                            isStillUnauthorized: {
                                !Task.isCancelled
                                    && authCheckRevision == taskAuthRevision
                                    && !snapshotState.isAuthorized
                            }
                        )
                        guard heartStillUnauthorized else { return }
                    } else {
                        dynamicState.resetInMemoryForIndeterminateAccess()
                        if sleepOverviewState.isStillOwnedByOuterRefresh(
                            sleepRefreshOwnership,
                            coordinator: revocationCoordinator
                        ) {
                            sleepOverviewState.hideStaleDataForIndeterminate(targetLoadState: .error)
                        }
                        if heartOverviewState.isStillOwnedByOuterRefresh(
                            heartRefreshOwnership,
                            coordinator: revocationCoordinator
                        ) {
                            heartOverviewState.hideStaleDataForIndeterminate(targetLoadState: .error)
                        }
                    }
                    trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    hydrationOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                    holisticState.markEmpty()
                    return
                } else {
                    await Self.runPostSnapshotPhases(
                        startEpoch: startEpoch,
                        currentEpoch: { revocationCoordinator?.revocationEpoch },
                        isAuthorized: { snapshotState.isAuthorized },
                        onBlockedByRevocation: {
                            if hasWorkoutData {
                                dynamicState.enterWorkoutOnlyFallback(workouts: recentWorkouts)
                            }
                        },
                        runSubLoads: {
                            if isForegroundRevalidation {
                                await Self.runAuthorizedSleepOverviewSubLoad(
                                    sleepState: sleepOverviewState,
                                    coordinator: revocationCoordinator,
                                    ownership: sleepRefreshOwnership
                                ) {
                                    await sleepOverviewState.revalidateOnForeground(
                                        cache: healthDataCache,
                                        service: healthKitService,
                                        coordinator: revocationCoordinator,
                                        window: .sevenDays
                                    )
                                }
                                await Self.runAuthorizedHeartOverviewSubLoad(
                                    heartState: heartOverviewState,
                                    coordinator: revocationCoordinator,
                                    ownership: heartRefreshOwnership
                                ) {
                                    await heartOverviewState.revalidateOnForeground(
                                        cache: healthDataCache,
                                        service: healthKitService,
                                        coordinator: revocationCoordinator,
                                        window: .sevenDays
                                    )
                                }
                                await trainingOverviewState.load(
                                    container: modelContext.container,
                                    service: healthKitService,
                                    cache: healthDataCache,
                                    coordinator: revocationCoordinator,
                                    window: .fourWeeks
                                )
                                await hydrationOverviewState.revalidateOnForeground(
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator
                                )
                                _ = await bodyCompositionOverviewState.verifyAndLoad(
                                    window: .thirtyDays,
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator
                                )
                            } else {
                                await Self.runAuthorizedSleepOverviewSubLoad(
                                    sleepState: sleepOverviewState,
                                    coordinator: revocationCoordinator,
                                    ownership: sleepRefreshOwnership
                                ) {
                                    await sleepOverviewState.load(
                                        cache: healthDataCache,
                                        service: healthKitService,
                                        coordinator: revocationCoordinator,
                                        window: .sevenDays
                                    )
                                }
                                await Self.runAuthorizedHeartOverviewSubLoad(
                                    heartState: heartOverviewState,
                                    coordinator: revocationCoordinator,
                                    ownership: heartRefreshOwnership
                                ) {
                                    await heartOverviewState.load(
                                        cache: healthDataCache,
                                        service: healthKitService,
                                        coordinator: revocationCoordinator,
                                        window: .sevenDays
                                    )
                                }
                                await trainingOverviewState.load(
                                    container: modelContext.container,
                                    service: healthKitService,
                                    cache: healthDataCache,
                                    coordinator: revocationCoordinator,
                                    window: .fourWeeks
                                )
                                await hydrationOverviewState.load(
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator,
                                    forceRefresh: false
                                )
                                _ = await bodyCompositionOverviewState.verifyAndLoad(
                                    window: .thirtyDays,
                                    cache: healthDataCache,
                                    service: healthKitService,
                                    coordinator: revocationCoordinator
                                )
                            }
                        },
                        loadInstinctSnapshot: {
                            await instinctLedgerStore?.loadSnapshot()
                        },
                        runHolistic: { instinctSnapshot in
                            await holisticState.load(
                                cache: healthDataCache,
                                workouts: recentWorkouts,
                                forceRefresh: isForegroundRevalidation,
                                instinctSnapshot: instinctSnapshot
                            )
                        },
                        runDynamic: {
                            await dynamicState.loadInitial(
                                container: modelContext.container,
                                snapshot: snapshotState.snapshot,
                                workouts: recentWorkouts
                            )
                        }
                    )
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthKitAuthorizationChanged)) { _ in
                trainingOverviewState.handleHealthKitRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                hydrationOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch)
                bodyCompositionOverviewState.resetForRevocation(newEpoch: revocationCoordinator?.revocationEpoch ?? 0)
                authCheckRevision &+= 1
            }
            .onChange(of: appNavigation.pendingHydrationDeepLink) { _, action in
                guard let action else { return }
                appNavigation.pendingHydrationDeepLink = nil
                Task {
                    await handleHydrationDeepLink(action)
                }
            }
            .onAppear {
                if let action = appNavigation.pendingHydrationDeepLink {
                    appNavigation.pendingHydrationDeepLink = nil
                    Task {
                        await handleHydrationDeepLink(action)
                    }
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    authCheckRevision &+= 1
                }
            }
            .onChange(of: recentWorkoutsRevisionToken) { _, _ in
                Task {
                    await trainingOverviewState.load(
                        container: modelContext.container,
                        service: snapshotState.isAuthorized ? healthKitService : nil,
                        cache: healthDataCache,
                        coordinator: revocationCoordinator,
                        window: .fourWeeks
                    )
                }
            }
            .onDisappear {
                if let token = revocationToken {
                    revocationCoordinator?.unregisterHandler(token)
                    revocationToken = nil
                }
                if let token = willPurgeToken {
                    revocationCoordinator?.unregisterHandler(token)
                    willPurgeToken = nil
                }
            }
            .snackbar(isPresented: $dynamicState.showRefreshError, edge: .top) {
                if dynamicState.refreshErrorType == "noApiKey"
                    || dynamicState.refreshErrorType == "missingAPIKey"
                {
                    Label(
                        String(localized: "overview_missing_api_key", comment: "Snackbar shown when AI refresh fails due to missing API key"),
                        systemImage: "key"
                    )
                    .font(.subheadline)
                } else {
                    Label(
                        String(localized: "overview_refresh_failed", comment: "Snackbar shown when overview refresh fails"),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.subheadline)
                }
            }
            .snackbar(
                isPresented: Binding(
                    get: { hydrationOverviewState.isDeepLinkFeedbackPresented },
                    set: { hydrationOverviewState.isDeepLinkFeedbackPresented = $0 }
                ),
                edge: .top
            ) {
                hydrationSnackbarContent
            }
        }
    }

    private func handleHydrationDeepLink(_ action: HydrationDeepLinkAction) async {
        switch action {
        case .openDetail(let suggestedMilliliters):
            if let suggestedMilliliters {
                hydrationOverviewState.applySuggestedStep(suggestedMilliliters)
            }
            isShowingHydrationDetail = true
        }
    }

    @ViewBuilder
    private var hydrationSnackbarContent: some View {
        switch hydrationOverviewState.deepLinkFeedback {
        case .logged(let milliliters):
            Label(
                String(
                    localized: "hydration_deeplink_logged_snackbar",
                    defaultValue: "Logged +\(HydrationFormatting.millilitersText(milliliters))",
                    comment: "Snackbar shown when water is logged via widget deep link"
                ),
                systemImage: "drop.fill"
            )
            .font(.subheadline)
        case .authorizationRequired:
            Label(
                String(
                    localized: "hydration_deeplink_auth_required_snackbar",
                    defaultValue: "Allow Water write access in Apple Health to log drinks.",
                    comment: "Snackbar shown when widget deep link requires HealthKit water write access"
                ),
                systemImage: "hand.raised.fill"
            )
            .font(.subheadline)
        case .failed, .none:
            Label(
                String(
                    localized: "hydration_deeplink_failed_snackbar",
                    defaultValue: "Could not save water intake to Apple Health.",
                    comment: "Snackbar shown when widget deep link water log fails"
                ),
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline)
        }
    }

    private var hasWorkoutData: Bool { !recentWorkouts.isEmpty }

    static func shouldShowOverviewEmptyState(
        isAuthorized: Bool,
        hasWorkoutData: Bool,
        sleepLoadState: SleepAnalyticsLoadState,
        heartLoadState: HeartAnalyticsLoadState
    ) -> Bool {
        !isAuthorized
            && !hasWorkoutData
            && sleepLoadState != .error
            && heartLoadState != .error
    }

    private var recentWorkoutsRevisionToken: Int {
        Self.workoutRevisionToken(for: recentWorkouts)
    }

    /// Lightweight fingerprint across recent workouts so in-place edits (set completion,
    /// weight/reps/endDate changes with unchanged workout count) trigger an overview refresh.
    static func workoutRevisionToken(for workouts: [Workout]) -> Int {
        var hasher = Hasher()
        hasher.combine(workouts.count)
        for workout in workouts {
            hasher.combine(workout.persistentModelID)
            hasher.combine(workout.startDate.timeIntervalSince1970)
            hasher.combine(workout.endDate?.timeIntervalSince1970 ?? -1)
            let exercises = workout.exercises ?? []
            hasher.combine(exercises.count)
            for workoutExercise in exercises {
                let sets = workoutExercise.sets ?? []
                hasher.combine(sets.count)
                var completedSetCount = 0
                var totalVolumeBits: UInt64 = 0
                let isAssisted = workoutExercise.exercise?.equipment == .assisted
                hasher.combine(isAssisted)
                for exerciseSet in sets {
                    hasher.combine(exerciseSet.setType.rawValue)
                    hasher.combine(exerciseSet.isCompleted)
                    hasher.combine(exerciseSet.isUnilateral)
                    hasher.combine(exerciseSet.rpe ?? -1)
                    hasher.combine(exerciseSet.reps)
                    hasher.combine(exerciseSet.weight.isFinite ? exerciseSet.weight.bitPattern : 0)
                    hasher.combine(exerciseSet.weightRight.map { $0.isFinite ? $0.bitPattern : 0 } ?? UInt64.max)
                    if exerciseSet.isCompleted {
                        completedSetCount += 1
                        let primary = exerciseSet.weight.isFinite ? exerciseSet.weight * Double(max(0, exerciseSet.reps)) : 0
                        let rightWeight = exerciseSet.weightRight ?? exerciseSet.weight
                        let secondary = (exerciseSet.isUnilateral && rightWeight.isFinite)
                            ? rightWeight * Double(max(0, exerciseSet.reps))
                            : 0
                        totalVolumeBits &+= (primary + secondary).bitPattern
                    }
                }
                hasher.combine(completedSetCount)
                hasher.combine(totalVolumeBits)
            }
        }
        return hasher.finalize()
    }

    private func retryHolisticDashboard() {
        guard !holisticState.isRefreshing else { return }
        Task {
            let instinctSnapshot = await instinctLedgerStore?.loadSnapshot()
            await holisticState.load(
                cache: healthDataCache,
                workouts: recentWorkouts,
                forceRefresh: true,
                instinctSnapshot: instinctSnapshot
            )
        }
    }

    private func retrySleepOverview() {
        guard !sleepOverviewState.isRefreshing else { return }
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

    private func retryHeartOverview() {
        guard !heartOverviewState.isRefreshing else { return }
        Task {
            let ownership = heartOverviewState.captureRefreshOwnership(coordinator: revocationCoordinator)
            await Self.runAuthorizedHeartOverviewSubLoad(
                heartState: heartOverviewState,
                coordinator: revocationCoordinator,
                ownership: ownership
            ) {
                await heartOverviewState.load(
                    cache: healthDataCache,
                    service: healthKitService,
                    coordinator: revocationCoordinator,
                    window: .sevenDays,
                    forceRefresh: true,
                    revalidatingAuthorization: !snapshotState.isAuthorized
                )
            }
        }
    }

    private func retryBodyCompositionOverview() {
        guard !bodyCompositionOverviewState.isRefreshing else { return }
        Task {
            _ = await bodyCompositionOverviewState.verifyAndLoad(
                window: .thirtyDays,
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator
            )
        }
    }

    private func retryTrainingOverview() {
        guard !trainingOverviewState.isRefreshing else { return }
        Task {
            await trainingOverviewState.load(
                container: modelContext.container,
                service: snapshotState.isAuthorized ? healthKitService : nil,
                cache: healthDataCache,
                coordinator: revocationCoordinator,
                window: .fourWeeks
            )
        }
    }

    /// Combined loading truth table: overview shows a single spinner while
    /// either the HealthKit snapshot or the dynamic insights phase is still
    /// loading. Normal content only reveals once both phases have finished.
    /// See MY-1276 (two spinners on same screen).
    var isAnyLoading: Bool {
        Self.isAnyLoading(
            snapshotIsLoading: snapshotState.isLoading && !snapshotState.hasCompletedInitialLoad,
            snapshotIsAuthorized: snapshotState.isAuthorized,
            hasWorkoutData: hasWorkoutData,
            dynamicLayoutState: dynamicState.layoutState
        )
    }

    /// Pure truth-table extraction for `isAnyLoading` so it can be exercised
    /// without spinning up a SwiftUI `@Query` context. See MY-1276.
    static func isAnyLoading(
        snapshotIsLoading: Bool,
        snapshotIsAuthorized: Bool,
        hasWorkoutData: Bool,
        dynamicLayoutState: OverviewLayoutState
    ) -> Bool {
        if snapshotIsLoading {
            return true
        }
        if case .loading = dynamicLayoutState {
            // Only gate on dynamic loading when we would have entered the
            // dynamic-content branch — i.e. the user is authorized OR has
            // local workout data. Otherwise the empty state renders and the
            // dynamic phase never starts.
            return snapshotIsAuthorized || hasWorkoutData
        }
        return false
    }

    /// Pure gate checked after child overview sub-loads (`sleepOverviewState` / `heartOverviewState`)
    /// and before entering `holisticState.load` or `dynamicState.loadInitial` / `refresh`.
    /// If revocation occurred mid-flight (advancing `revocationEpoch` or clearing `snapshotIsAuthorized`),
    /// overview must stay in workout-only `.fallback` and never re-read or regenerate AI insights.
    static func shouldProceedToHolisticAndDynamic(
        isCancelled: Bool,
        startEpoch: UInt64?,
        currentEpoch: UInt64?,
        snapshotIsAuthorized: Bool
    ) -> Bool {
        guard !isCancelled, snapshotIsAuthorized else { return false }
        if let startEpoch, let currentEpoch, currentEpoch != startEpoch {
            return false
        }
        return true
    }

    /// Shared production orchestration for post-snapshot overview phases used by both `.task` and `.refreshable`.
    /// - Cancellation (`Task.isCancelled`) returns immediately without mutating any shared state.
    /// - Revocation or loss of authorization invokes `onBlockedByRevocation` and skips `runHolistic` and `runDynamic`.
    @MainActor
    static func runPostSnapshotPhases<Snapshot: Sendable>(
        startEpoch: UInt64?,
        currentEpoch: @MainActor () -> UInt64?,
        isAuthorized: @MainActor () -> Bool,
        onBlockedByRevocation: @MainActor () -> Void,
        runSubLoads: @MainActor () async -> Void,
        loadInstinctSnapshot: @MainActor () async -> Snapshot,
        runHolistic: @MainActor (Snapshot) async -> Void,
        runDynamic: @MainActor () async -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard shouldProceedToHolisticAndDynamic(
            isCancelled: false,
            startEpoch: startEpoch,
            currentEpoch: currentEpoch(),
            snapshotIsAuthorized: isAuthorized()
        ) else {
            onBlockedByRevocation()
            return
        }
        await runSubLoads()
        guard !Task.isCancelled else { return }
        guard shouldProceedToHolisticAndDynamic(
            isCancelled: false,
            startEpoch: startEpoch,
            currentEpoch: currentEpoch(),
            snapshotIsAuthorized: isAuthorized()
        ) else {
            onBlockedByRevocation()
            return
        }
        let instinctSnapshot = await loadInstinctSnapshot()
        guard !Task.isCancelled else { return }
        guard shouldProceedToHolisticAndDynamic(
            isCancelled: false,
            startEpoch: startEpoch,
            currentEpoch: currentEpoch(),
            snapshotIsAuthorized: isAuthorized()
        ) else {
            onBlockedByRevocation()
            return
        }
        await runHolistic(instinctSnapshot)
        guard !Task.isCancelled else { return }
        guard shouldProceedToHolisticAndDynamic(
            isCancelled: false,
            startEpoch: startEpoch,
            currentEpoch: currentEpoch(),
            snapshotIsAuthorized: isAuthorized()
        ) else {
            onBlockedByRevocation()
            return
        }
        await runDynamic()
    }

    /// Guards authorized overview sleep sub-loads (`.refreshable`, foreground revalidation, and
    /// initial `.task`) with `!Task.isCancelled` and pre-snapshot `RefreshOwnership` so a stale
    /// outer snapshot task never overwrites or restarts a newer sleep load.
    @MainActor
    @discardableResult
    static func runAuthorizedSleepOverviewSubLoad(
        sleepState: SleepAnalyticsState,
        coordinator: HealthRevocationCoordinator?,
        ownership: SleepAnalyticsState.RefreshOwnership,
        operation: @MainActor () async -> Void
    ) async -> Bool {
        guard !Task.isCancelled,
              sleepState.isStillOwnedByOuterRefresh(ownership, coordinator: coordinator)
        else {
            return false
        }
        await operation()
        return true
    }

    /// Applies the post-revocation terminal state to `sleepState` across the async
    /// `cache.isPersistencePurgePending` check with generation, epoch, and cancellation fences
    /// so a stale unauthorized overview refresh never overwrites a newer authorized load.
    @MainActor
    @discardableResult
    static func reconcileRevokedSleepOverview(
        sleepState: SleepAnalyticsState,
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator?,
        ownership: SleepAnalyticsState.RefreshOwnership,
        isStillUnauthorized: @MainActor () -> Bool,
        onDidCheckPendingPurgeForTesting: (@MainActor () async -> Void)? = nil
    ) async -> Bool {
        guard !Task.isCancelled,
              isStillUnauthorized(),
              sleepState.isStillOwnedByOuterRefresh(ownership, coordinator: coordinator)
        else {
            return false
        }
        if !sleepState.isAccessVerified || coordinator == nil {
            sleepState.scrubInMemoryHealthValuesBeforePurge()
        }

        let preAwaitInvocationID = sleepState.loadInvocationID
        let preAwaitReadGen = sleepState.readGeneration
        let preAwaitVerifyGen = sleepState.verificationGeneration
        let preAwaitCommitGen = sleepState.commitGeneration
        let preAwaitStateEpoch = sleepState.revocationEpoch
        let preAwaitCoordinatorEpoch = coordinator?.revocationEpoch

        let isPurgePending = await cache.isPersistencePurgePending
        if let hook = onDidCheckPendingPurgeForTesting {
            await hook()
        }

        guard !Task.isCancelled,
              isStillUnauthorized(),
              !sleepState.isAccessVerified,
              sleepState.loadInvocationID == preAwaitInvocationID,
              sleepState.readGeneration == preAwaitReadGen,
              sleepState.verificationGeneration == preAwaitVerifyGen,
              sleepState.commitGeneration == preAwaitCommitGen,
              sleepState.revocationEpoch == preAwaitStateEpoch,
              coordinator?.isPurgeInFlight != true,
              coordinator?.revocationEpoch == preAwaitCoordinatorEpoch
        else {
            return false
        }

        let sleepPurgeCompleted = coordinator != nil
            && coordinator?.lastPurgeSucceeded == true
            && !isPurgePending
        sleepState.applyCompletedPurgeOutcome(
            newEpoch: coordinator?.revocationEpoch,
            persistencePurgeSucceeded: sleepPurgeCompleted
        )
        return true
    }

    /// Guards authorized overview heart sub-loads with `!Task.isCancelled` and pre-snapshot
    /// `RefreshOwnership` so a stale outer snapshot task never overwrites or restarts a newer heart load.
    @MainActor
    @discardableResult
    static func runAuthorizedHeartOverviewSubLoad(
        heartState: HeartAnalyticsState,
        coordinator: HealthRevocationCoordinator?,
        ownership: HeartAnalyticsState.RefreshOwnership,
        operation: @MainActor () async -> Void
    ) async -> Bool {
        guard !Task.isCancelled,
              heartState.isStillOwnedByOuterRefresh(ownership, coordinator: coordinator)
        else {
            return false
        }
        await operation()
        return true
    }

    /// Applies the post-revocation terminal state to `heartState` across the async
    /// `cache.isPersistencePurgePending` check with generation, epoch, and cancellation fences.
    @MainActor
    @discardableResult
    static func reconcileRevokedHeartOverview(
        heartState: HeartAnalyticsState,
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator?,
        ownership: HeartAnalyticsState.RefreshOwnership,
        isStillUnauthorized: @MainActor () -> Bool,
        onDidCheckPendingPurgeForTesting: (@MainActor () async -> Void)? = nil
    ) async -> Bool {
        guard !Task.isCancelled,
              isStillUnauthorized(),
              heartState.isStillOwnedByOuterRefresh(ownership, coordinator: coordinator)
        else {
            return false
        }
        if !heartState.isAccessVerified || coordinator == nil {
            heartState.scrubInMemoryHealthValuesBeforePurge()
        }

        let preAwaitInvocationID = heartState.loadInvocationID
        let preAwaitReadGen = heartState.readGeneration
        let preAwaitVerifyGen = heartState.verificationGeneration
        let preAwaitCommitGen = heartState.commitGeneration
        let preAwaitStateEpoch = heartState.revocationEpoch
        let preAwaitCoordinatorEpoch = coordinator?.revocationEpoch

        let isPurgePending = await cache.isPersistencePurgePending
        if let hook = onDidCheckPendingPurgeForTesting {
            await hook()
        }

        guard !Task.isCancelled,
              isStillUnauthorized(),
              !heartState.isAccessVerified,
              heartState.loadInvocationID == preAwaitInvocationID,
              heartState.readGeneration == preAwaitReadGen,
              heartState.verificationGeneration == preAwaitVerifyGen,
              heartState.commitGeneration == preAwaitCommitGen,
              heartState.revocationEpoch == preAwaitStateEpoch,
              coordinator?.isPurgeInFlight != true,
              coordinator?.revocationEpoch == preAwaitCoordinatorEpoch
        else {
            return false
        }

        let heartPurgeCompleted = coordinator != nil
            && coordinator?.lastPurgeSucceeded == true
            && !isPurgePending
        heartState.applyCompletedPurgeOutcome(
            newEpoch: coordinator?.revocationEpoch,
            persistencePurgeSucceeded: heartPurgeCompleted
        )
        return true
    }

    @ViewBuilder
    private var dynamicContent: some View {
        switch dynamicState.layoutState {
        case .loading:
            // Loading is rendered by the top-level unified spinner; emit
            // nothing here to keep exactly one ProgressView on-screen.
            EmptyView()

        case .dynamic(let insights, let lastUpdated):
            HolisticDashboardSection(state: holisticState, onRetry: retryHolisticDashboard)
            if let headline = dynamicState.pendingHeadline {
                HeadlineBar(headline: headline) {
                    HeadlineBarTelemetry.recordTapped()
                    dynamicState.acceptPendingInsights(container: modelContext.container)
                }
                .transition(
                    reduceMotion
                        ? .identity
                        : .move(edge: .top).combined(with: .opacity)
                )
            }
            AdaptiveCardGrid(insights: insights)
            if let lastUpdated {
                LastUpdatedLabel(date: lastUpdated)
            }

        case .fallback:
            HolisticDashboardSection(state: holisticState, onRetry: retryHolisticDashboard)
            if let report = holisticState.report {
                LastUpdatedLabel(date: report.generatedAt)
            }
            OverviewFallbackContent(
                snapshotState: snapshotState,
                hasWorkoutData: hasWorkoutData,
                workouts: recentWorkouts
            )
        }
    }
}

// MARK: - Last Updated Label

private struct LastUpdatedLabel: View {
    @Environment(\.theme) private var theme
    let date: Date

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    var body: some View {
        let relativeTime = Self.formatter.localizedString(for: date, relativeTo: Date())
        return Text(
            String(
                localized: "overview_last_updated",
                defaultValue: "上次更新于 \(relativeTime)"
            )
        )
        .font(TypeScale.meta)
        .foregroundStyle(theme.secondaryForeground)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - Headline Bar Telemetry

private enum HeadlineBarTelemetry {
    private static let logger = Logger(subsystem: "com.vitalstride", category: "OverviewCard")

    static func recordShown(headlineLength: Int) {
        logger.info("overview_headline_bar_shown headline_length=\(headlineLength)")
    }

    static func recordTapped() {
        logger.info("overview_headline_bar_tapped")
    }
}

// MARK: - Headline Bar

private struct HeadlineBar: View {
    @Environment(\.theme) private var theme
    let headline: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(theme.primary.primary)

                Text(headline)
                    .font(.callout)
                    .foregroundStyle(theme.neutrals.text1)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.neutrals.text3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(theme.neutrals.inner)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(theme.neutrals.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(
                "\(headline), \(String(localized: "headline_bar_a11y_hint", defaultValue: "Tap to view update"))"
            )
        )
        .accessibilityAddTraits(.isButton)
        .onAppear {
            HeadlineBarTelemetry.recordShown(headlineLength: headline.count)
        }
    }
}

// MARK: - Health Snapshot State

struct HealthSnapshotData: Sendable {
    let todaySteps: Int?
    let averageBPM: Int?
    let restingBPM: Int?
    let lastNightSleep: TimeInterval?
    let latestWeight: Double?

    init(
        todaySteps: Int?,
        averageBPM: Int?,
        restingBPM: Int? = nil,
        lastNightSleep: TimeInterval?,
        latestWeight: Double?
    ) {
        self.todaySteps = todaySteps
        self.averageBPM = averageBPM
        self.restingBPM = restingBPM
        self.lastNightSleep = lastNightSleep
        self.latestWeight = latestWeight
    }

    var hasAnyData: Bool {
        todaySteps != nil || averageBPM != nil || restingBPM != nil || lastNightSleep != nil || latestWeight != nil
    }
}

@Observable
@MainActor
final class HealthSnapshotState {
    var isLoading = true
    private(set) var hasCompletedInitialLoad = false
    private(set) var loadGeneration: UInt64 = 0
    private(set) var awaitingReadableDataAfterRevocation = false
    private(set) var lastLoadDetectedRevocation = false
    var isAuthorized = false
    var snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, restingBPM: nil, lastNightSleep: nil, latestWeight: nil)

    var hasAnyHealthData: Bool { snapshot.hasAnyData }

    func resetForAuthorizationRevoked() {
        loadGeneration &+= 1
        awaitingReadableDataAfterRevocation = true
        lastLoadDetectedRevocation = true
        isAuthorized = false
        snapshot = HealthSnapshotData(
            todaySteps: nil,
            averageBPM: nil,
            restingBPM: nil,
            lastNightSleep: nil,
            latestWeight: nil
        )
        isLoading = false
        hasCompletedInitialLoad = true
    }

    func load(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil,
        forceRefresh: Bool = false
    ) async {
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        var probeAuthorized = false
        var detectedRevocation = false
        do {
            let status = try await service.authorizationStatus()
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if status == .unnecessary {
                let probeOutcome = await service.probeReadAccessOutcome(for: HealthSampleType.overviewTypes)
                guard !Task.isCancelled, generation == loadGeneration else { return }
                switch probeOutcome {
                case .authorized:
                    probeAuthorized = true
                case .authorizationDenied:
                    detectedRevocation = true
                    if let coordinator {
                        _ = await coordinator.triggerRevocation(
                            cache: cache,
                            service: service,
                            reason: "overview_probe_auth_denied"
                        )
                    } else {
                        await cache.handleAuthorizationRevoked()
                        service.clearAllAnchors()
                    }
                    guard !Task.isCancelled, generation == loadGeneration else { return }
                case .indeterminate:
                    // Do not purge on transient HealthKit errors or cancellation; degrade safely.
                    break
                }
            } else {
                // `.shouldRequest` / `.unknown` indicate undetermined authorization, not confirmed
                // revocation. Hide unverified snapshot values without triggering a destructive purge.
                probeAuthorized = false
            }
        } catch {
            // Transient authorization-status errors or cancellations are indeterminate — never
            // purge persisted caches or infer revocation from an exception.
            guard !Task.isCancelled, generation == loadGeneration else { return }
        }

        guard probeAuthorized else {
            lastLoadDetectedRevocation = detectedRevocation
            isAuthorized = false
            snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, restingBPM: nil, lastNightSleep: nil, latestWeight: nil)
            isLoading = false
            hasCompletedInitialLoad = true
            return
        }

        let data = await Self.fetchAllHealthData(cache: cache, forceRefresh: forceRefresh)
        guard !Task.isCancelled, generation == loadGeneration else { return }
        if awaitingReadableDataAfterRevocation {
            if data.hasAnyData {
                awaitingReadableDataAfterRevocation = false
            } else {
                // After silent read revocation, Apple HealthKit probes still succeed with empty
                // results. Keep `isAuthorized = false` until at least one readable sample returns.
                lastLoadDetectedRevocation = true
                isAuthorized = false
                snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, restingBPM: nil, lastNightSleep: nil, latestWeight: nil)
                isLoading = false
                hasCompletedInitialLoad = true
                return
            }
        }
        lastLoadDetectedRevocation = false
        isAuthorized = true
        snapshot = data
        isLoading = false
        hasCompletedInitialLoad = true
    }

    private nonisolated static func fetchAllHealthData(cache: HealthDataCache, forceRefresh: Bool) async -> HealthSnapshotData {
        async let steps = fetchSteps(cache: cache, forceRefresh: forceRefresh)
        async let heart = fetchHeartRate(cache: cache, forceRefresh: forceRefresh)
        async let restingHeart = fetchRestingHeartRate(cache: cache, forceRefresh: forceRefresh)
        async let sleep = fetchSleep(cache: cache, forceRefresh: forceRefresh)
        async let weight = fetchWeight(cache: cache, forceRefresh: forceRefresh)
        return await HealthSnapshotData(
            todaySteps: steps,
            averageBPM: heart,
            restingBPM: restingHeart,
            lastNightSleep: sleep,
            latestWeight: weight
        )
    }

    private nonisolated static func fetchRestingHeartRate(cache: HealthDataCache, forceRefresh: Bool) async -> Int? {
        let interval = TimeRange.month.dateInterval()
        do {
            let dataPoints = forceRefresh
                ? try await cache.refresh(.restingHeartRate, in: interval)
                : try await cache.data(for: .restingHeartRate, in: interval)
            let filtered = HeartRateStats.filtered(dataPoints, in: interval)
            guard let latest = filtered.max(by: { $0.startDate < $1.startDate }) else {
                return nil
            }
            return Int(latest.value.rounded())
        } catch {
            return nil
        }
    }

    private nonisolated static func fetchSteps(cache: HealthDataCache, forceRefresh: Bool) async -> Int? {
        let interval = TimeRange.day.dateInterval()
        do {
            let dataPoints = forceRefresh
                ? try await cache.refresh(.stepCount, in: interval)
                : try await cache.data(for: .stepCount, in: interval)
            guard !dataPoints.isEmpty else { return nil }
            let aggregated = StepsAggregator.aggregateByDay(dataPoints: dataPoints, in: interval)
            return aggregated.last?.totalSteps
        } catch {
            return nil
        }
    }

    private nonisolated static func fetchHeartRate(cache: HealthDataCache, forceRefresh: Bool) async -> Int? {
        let interval = TimeRange.day.dateInterval()
        do {
            let dataPoints = forceRefresh
                ? try await cache.refresh(.heartRate, in: interval)
                : try await cache.data(for: .heartRate, in: interval)
            let filtered = HeartRateStats.filtered(dataPoints, in: interval)
            if let avg = HeartRateStats.average(of: filtered) {
                return Int(avg.rounded())
            }
            return nil
        } catch {
            return nil
        }
    }

    private nonisolated static func fetchSleep(cache: HealthDataCache, forceRefresh: Bool) async -> TimeInterval? {
        let interval = TimeRange.week.dateInterval()
        do {
            let dataPoints = forceRefresh
                ? try await cache.refresh(.sleepAnalysis, in: interval)
                : try await cache.data(for: .sleepAnalysis, in: interval)
            let nights = SleepAggregator.aggregateByNight(dataPoints: dataPoints, in: interval)
            return nights.last?.totalSleep
        } catch {
            return nil
        }
    }

    private nonisolated static func fetchWeight(cache: HealthDataCache, forceRefresh: Bool) async -> Double? {
        let interval = TimeRange.week.dateInterval()
        do {
            let dataPoints = forceRefresh
                ? try await cache.refresh(.bodyMass, in: interval)
                : try await cache.data(for: .bodyMass, in: interval)
            let points = WeightAnalyzer.extractWeightPoints(from: dataPoints, in: interval)
            return points.last?.weight
        } catch {
            return nil
        }
    }
}

// MARK: - Fallback Content (original fixed layout)

private struct OverviewFallbackContent: View {
    let snapshotState: HealthSnapshotState
    let hasWorkoutData: Bool
    let workouts: [Workout]

    var body: some View {
        if snapshotState.isAuthorized, snapshotState.hasAnyHealthData {
            OverviewHealthSnapshot(snapshot: snapshotState.snapshot)
            OverviewInsightsSection(snapshot: snapshotState.snapshot)
        }

        if hasWorkoutData {
            ActivitySummaryCard(
                summary: WorkoutAggregator.computeTodaySummary(from: workouts)
            )
            RecentWorkoutsSection(workouts: Array(workouts.prefix(5)))
            WorkoutTrendChart(workouts: workouts)
        }
    }
}

// MARK: - Health Snapshot Section

private struct OverviewHealthSnapshot: View {
    let snapshot: HealthSnapshotData

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(String(localized: "健康数据", comment: ""), icon: "heart.fill")

            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    StepsSummaryCard(preloaded: snapshot.todaySteps)
                }
            }
        }
    }
}

// MARK: - Workout Sections

// MARK: - Empty State

struct OverviewEmptyState: View {
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.theme) private var theme

    var body: some View {
        Card {
            VStack(spacing: 16) {
                Image(systemName: "heart.text.square")
                    .font(.system(size: 48))
                    .foregroundStyle(theme.primary.primary)

                Text(String(localized: "开始你的健康旅程", comment: ""))
                    .font(.title3.bold())
                    .foregroundStyle(theme.neutrals.text1)

                Text(String(localized: "授权 HealthKit 查看健康数据快照，或开始你的第一次训练。", comment: ""))
                    .font(.subheadline)
                    .foregroundStyle(theme.neutrals.text2)
                    .multilineTextAlignment(.center)

                VStack(spacing: 12) {
                    Button {
                        navigation?.selectedTab = .settings
                    } label: {
                        Label(String(localized: "前往「设置」授权 HealthKit", comment: ""), systemImage: "gearshape")
                            .font(.subheadline)
                    }
                    .accessibilityHint(String(localized: "切换到设置页面以授权 HealthKit", comment: "A11y hint"))

                    Button {
                        navigation?.selectedTab = .workout
                    } label: {
                        Label(String(localized: "前往「训练」开始第一次训练", comment: ""), systemImage: "figure.strengthtraining.traditional")
                            .font(.subheadline)
                    }
                    .accessibilityHint(String(localized: "切换到训练页面以开始训练", comment: "A11y hint"))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }
}

#Preview {
    if let container = try? ModelContainerConfiguration.makeTestContainer() {
        OverviewView()
            .modelContainer(container)
            .designThemePreview()
    } else {
        Text(String(localized: "overview_preview_unavailable", comment: "Overview preview fallback"))
    }
}
