// swiftlint:disable no_hardcoded_chinese
import DesignKit
import FlightKit
import HealthKitService
import os
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels
import VitalUI

private let logger = Logger(subsystem: "com.vitalstride", category: "ActiveWorkout")

#if canImport(UIKit)
import UIKit
#endif

enum ActiveWorkoutLayoutDemoVariant: String, CaseIterable, Identifiable, Sendable {
    case v02GlassCockpit

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v02GlassCockpit: "V02"
        }
    }

    var usesBottomFeedbackDock: Bool { true }

    var hidesSystemNavigationBarInTiledMode: Bool { true }
}

enum WorkoutDockToggleVariant: String, CaseIterable, Identifiable, Sendable {
    case v01SingleIconOrbToggle

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01SingleIconOrbToggle: "V01"
        }
    }
}

enum EmptyWorkoutStageVariant: String, CaseIterable, Identifiable, Sendable {
    case v01MinimalCenteredHint

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01MinimalCenteredHint: "V01"
        }
    }
}

#if DEBUG
enum ActiveWorkoutPreviewSimulationAction: Equatable, Sendable {
    case none
    case rest60s
    case undoBanner
    case clearFeedback
}

struct ActiveWorkoutPreviewSimulationCommand: Equatable, Sendable {
    var sequence: Int = 0
    var action: ActiveWorkoutPreviewSimulationAction = .none
}
#endif

struct ActiveWorkoutView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #if !os(macOS)
    @Environment(\.healthKitService) private var healthKitService
    #endif
    @Environment(\.instinctLedgerStore) private var instinctLedgerStore
    @Environment(\.flightStore) private var flightStore
    @Environment(ActiveWorkoutCoordinator.self) private var environmentCoordinator: ActiveWorkoutCoordinator?
    @State private var fallbackCoordinator = ActiveWorkoutCoordinator()
    @State private var showingExercisePicker = false
    @State private var isSidebarReordering = false
    @State private var showingFinishAlert = false
    @State private var showingDiscardAlert = false
    @State private var showingFinishErrorAlert = false
    @State private var showingPersistenceError = false
    @State private var isFinishingWorkout = false
    @State private var exerciseToReplace: WorkoutExercise?
    // MY-1245 / TIA-1136: track custom-numeric-keyboard visibility & real-time bottom overlap
    // (`UIResponder.keyboardWillChangeFrameNotification` / `keyboardWillHideNotification`)
    // so both independent bottom `.overlay(alignment: .bottom)` layers float directly
    // above the custom numeric keyboard without squeezing ScrollView safe-area insets.
    @State private var isKeyboardVisible = false
    @State private var keyboardBottomOverlap: CGFloat = 0
    #if !os(macOS)
    @State private var showingWatchConnectionGuide: Bool = WatchConnectionGuideModel.initialPresentationState
    #endif
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @State private var displayMode: WorkoutDisplayMode = .tiled
    #if DEBUG
    @State private var simulatedUndoActive = false
    #endif

    private let explicitCoordinator: ActiveWorkoutCoordinator?

    private var coordinator: ActiveWorkoutCoordinator {
        explicitCoordinator ?? environmentCoordinator ?? fallbackCoordinator
    }

    private var workout: Workout? { coordinator.workout }
    private var startTime: Date { coordinator.startTime }
    private var restTimer: RestTimerController { coordinator.restTimer }
    private var undoController: SetDeletionUndoController { coordinator.undoController }
    private var restCompletedPresenter: RestCompletedPresenter { coordinator.restCompletedPresenter }

    private var selectedExerciseID: PersistentIdentifier? {
        get { coordinator.selectedExerciseID }
        nonmutating set { coordinator.selectedExerciseID = newValue }
    }

    private var selectedExerciseIDBinding: Binding<PersistentIdentifier?> {
        Binding(
            get: { coordinator.selectedExerciseID },
            set: { coordinator.selectedExerciseID = $0 }
        )
    }

    private var focusedSetID: PersistentIdentifier? {
        get { coordinator.focusedSetID }
        nonmutating set { coordinator.focusedSetID = newValue }
    }

    private var focusedSetIDBinding: Binding<PersistentIdentifier?> {
        Binding(
            get: { coordinator.focusedSetID },
            set: { coordinator.focusedSetID = $0 }
        )
    }

    #if !os(macOS)
    private var sessionManager: (any WorkoutSessionManaging)? { coordinator.sessionManager }
    private var hrConnectionState: WatchConnectionState {
        get { coordinator.hrConnectionState }
        nonmutating set { coordinator.hrConnectionState = newValue }
    }
    private var receivedHRSampleCount: Int { coordinator.receivedHRSampleCount }
    private var userMaxHeartRate: Int { coordinator.userMaxHeartRate }
    #endif

    private var legacyLayoutLarge: Bool { displayMode == .focus }
    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    let source: WorkoutStartSource
    let layoutVariant: ActiveWorkoutLayoutDemoVariant
    let dockToggleVariant: WorkoutDockToggleVariant
    let focusStageVariant: FocusStageLayoutVariant
    let emptyStageVariant: EmptyWorkoutStageVariant
    #if DEBUG
    let simulationCommand: ActiveWorkoutPreviewSimulationCommand
    let simulatedKeyboardVisible: Bool
    #endif
    let keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy

    init(
        coordinator: ActiveWorkoutCoordinator? = nil,
        source: WorkoutStartSource = .blank,
        layoutVariant: ActiveWorkoutLayoutDemoVariant = .v02GlassCockpit,
        dockToggleVariant: WorkoutDockToggleVariant = .v01SingleIconOrbToggle,
        focusStageVariant: FocusStageLayoutVariant = .v01MinimalGiantChrono,
        emptyStageVariant: EmptyWorkoutStageVariant = .v01MinimalCenteredHint,
        keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy = .safeAreaYielded
    ) {
        self.explicitCoordinator = coordinator
        self.source = source
        self.layoutVariant = layoutVariant
        self.dockToggleVariant = dockToggleVariant
        self.focusStageVariant = focusStageVariant
        self.emptyStageVariant = emptyStageVariant
        #if DEBUG
        self.simulationCommand = ActiveWorkoutPreviewSimulationCommand()
        self.simulatedKeyboardVisible = false
        #endif
        self.keyboardBottomCornerStrategy = keyboardBottomCornerStrategy
    }

    #if DEBUG
    init(
        coordinator: ActiveWorkoutCoordinator? = nil,
        source: WorkoutStartSource = .blank,
        layoutVariant: ActiveWorkoutLayoutDemoVariant = .v02GlassCockpit,
        dockToggleVariant: WorkoutDockToggleVariant = .v01SingleIconOrbToggle,
        focusStageVariant: FocusStageLayoutVariant = .v01MinimalGiantChrono,
        emptyStageVariant: EmptyWorkoutStageVariant = .v01MinimalCenteredHint,
        simulationCommand: ActiveWorkoutPreviewSimulationCommand,
        simulatedKeyboardVisible: Bool = false,
        keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy = .safeAreaYielded
    ) {
        self.explicitCoordinator = coordinator
        self.source = source
        self.layoutVariant = layoutVariant
        self.dockToggleVariant = dockToggleVariant
        self.focusStageVariant = focusStageVariant
        self.emptyStageVariant = emptyStageVariant
        self.simulationCommand = simulationCommand
        self.simulatedKeyboardVisible = simulatedKeyboardVisible
        self.keyboardBottomCornerStrategy = keyboardBottomCornerStrategy
    }
    #endif

    private var effectiveKeyboardBottomOverlap: CGFloat {
        #if DEBUG
        #if canImport(UIKit) && !os(macOS)
        let simulatedHeight = WorkoutNumericKeyboard.intrinsicContentHeight
        #else
        let simulatedHeight: CGFloat = 242
        #endif
        return ActiveWorkoutSnackbarLayout.resolveEffectiveKeyboardBottomOverlap(
            measuredKeyboardOverlap: keyboardBottomOverlap,
            simulatedKeyboardVisible: simulatedKeyboardVisible,
            simulatedKeyboardHeight: simulatedHeight
        )
        #else
        return max(0, keyboardBottomOverlap)
        #endif
    }

    private func requestFinish() {
        guard !isFinishingWorkout else { return }
        showingFinishAlert = true
    }

    private var hasActiveUndo: Bool {
        #if DEBUG
        undoController.pending != nil || simulatedUndoActive
        #else
        undoController.pending != nil
        #endif
    }

    private var hasTiledRest: Bool {
        displayMode != .focus && (restTimer.phase == .resting || restCompletedPresenter.isBuffered)
    }

    var body: some View {
        if let summarySnapshot = coordinator.completedSummarySnapshot {
            WorkoutSummaryView(
                snapshot: summarySnapshot,
                workout: workout,
                activeCaloriesKcal: coordinator.completedSummaryActiveCaloriesKcal,
                onDone: {
                    coordinator.clearCompletedOrDiscardedSession()
                    dismiss()
                }
            )
        } else {
            activeLoggingContainer
                .allowsHitTesting(!isFinishingWorkout && !coordinator.isFinishingWorkout)
        }
    }

    private var activeLoggingContainer: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if displayMode != .focus || sortedExercises.isEmpty {
                    workoutTopChrome
                }
                workoutContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            #if DEBUG
            .overlay(alignment: .bottom) {
                simulatedNumericKeyboardPreviewOverlay
            }
            #endif
            .overlay(alignment: .bottom) {
                floatingAddExerciseOverlay
            }
            .overlay(alignment: .bottom) {
                floatingSnackbarOverlay
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .navigationTitle(String(localized: "训练中", comment: "Active workout navigation title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(
                displayMode == .focus || layoutVariant.hidesSystemNavigationBarInTiledMode
                    ? .hidden
                    : .visible,
                for: .navigationBar
            )
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    minimizeHeaderButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    workoutOptionsMenuButton
                        .disabled(isFinishingWorkout)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "完成", comment: "Finish workout"), action: requestFinish)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(isFinishingWorkout)
                }
            }
            .sheet(isPresented: $showingExercisePicker) {
                ExercisePickerView { exercises in exercises.forEach(addExercise) }
            }
            .sheet(isPresented: $isSidebarReordering) { outlineSheet }
            .sheet(item: $exerciseToReplace) { target in
                ExercisePickerView { replacement in
                    let previous = target.exercise
                    target.exercise = replacement
                    recordManualExerciseSwap(from: previous, to: replacement)
                    pushWatchWorkoutStateIfNeeded()
                }
            }
            #if !os(macOS)
            .sheet(isPresented: $showingWatchConnectionGuide) {
                WatchConnectionGuideSheet(
                    initialState: hrConnectionState,
                    actions: WatchConnectionActions.live(
                        healthKitService: healthKitService,
                        sessionManager: sessionManager
                    ),
                    onStateUpdated: { updatedState in
                        hrConnectionState = updatedState
                    }
                )
                .presentationDetents([.medium, .large])
            }
            #endif
            .alert(String(localized: "完成训练？", comment: "Finish workout alert title"), isPresented: $showingFinishAlert) {
                Button(String(localized: "完成", comment: "Confirm finish")) { finishWorkout() }
                    .disabled(isFinishingWorkout)
                Button(String(localized: "取消", comment: "Cancel"), role: .cancel) {}
            } message: { Text(String(localized: "未完成的组将标记为完成并保存训练。", comment: "Finish workout message")) }
            .alert(String(localized: "放弃训练？", comment: "Discard workout alert title"), isPresented: $showingDiscardAlert) {
                Button(String(localized: "放弃", comment: "Confirm discard"), role: .destructive) { discardWorkout() }
                    .disabled(isFinishingWorkout)
                Button(String(localized: "继续训练", comment: "Continue workout"), role: .cancel) {}
            } message: { Text(String(localized: "训练数据将不会保存。", comment: "Discard workout message")) }
            .alert(
                String(
                    localized: "workout_summary.finish_error.title",
                    table: "WorkoutSummary",
                    comment: "Alert title when saving a finished workout fails"
                ),
                isPresented: $showingFinishErrorAlert
            ) {
                Button(String(localized: "好", comment: "OK"), role: .cancel) {}
            } message: {
                Text(
                    String(
                        localized: "workout_summary.finish_error.message",
                        table: "WorkoutSummary",
                        comment: "Alert message when saving a finished workout fails"
                    )
                )
            }
            .alert(
                String(
                    localized: "active_workout.persistence_error.title",
                    defaultValue: "Unable to Save Set",
                    comment: "Alert title when saving a workout set mutation fails"
                ),
                isPresented: $showingPersistenceError
            ) {
                Button(String(localized: "好", comment: "OK"), role: .cancel) {}
            } message: {
                Text(
                    String(
                        localized: "active_workout.persistence_error.message",
                        defaultValue: "Please try again.",
                        comment: "Alert message when saving a workout set mutation fails"
                    )
                )
            }
            .onAppear {
                displayMode = WorkoutDisplayMode.resolveInitialMode(
                    storedRawValue: UserDefaults.standard.string(forKey: "activeWorkoutDisplayMode"),
                    flightFocusDefault: flightStore?.effectiveValue(for: WorkoutFlight.focusModeDefault) ?? false
                )
                setupWorkout()
                #if DEBUG
                if simulationCommand.action != .none {
                    applySimulationCommand(simulationCommand.action)
                }
                #endif
            }
            .onChange(of: displayMode) { _, mode in
                UserDefaults.standard.set(mode.rawValue, forKey: "activeWorkoutDisplayMode")
            }
            .task(id: restTimer.restEndDate) {
                guard !coordinator.isRootManaged else { return }
                await restTimer.handleTimerTask()
            }
            .onChange(of: restTimer.phase) { _, phase in
                if !coordinator.isRootManaged {
                    coordinator.handleRestPhaseChange(phase, isFocusMode: displayMode == .focus)
                    #if !os(macOS)
                    pushWatchWorkoutStateIfNeeded()
                    #endif
                }
            }
            .onChange(of: restTimer.restEndDate) { _, _ in
                if !coordinator.isRootManaged {
                    #if !os(macOS)
                    pushWatchWorkoutStateIfNeeded()
                    #endif
                }
            }
            .onChange(of: bottomSnackbarSlot) { _, newSlot in
                if newSlot == .rest {
                    restCompletedPresenter.markVisible()
                } else {
                    restCompletedPresenter.markOccluded()
                }
            }
            .onAppear {
                restCompletedPresenter.onDismiss = { [restTimer] in
                    restTimer.dismissCompleted()
                }
                if bottomSnackbarSlot == .rest {
                    restCompletedPresenter.markVisible()
                }
                restCompletedPresenter.resume()
            }
            .onDisappear {
                restCompletedPresenter.cancel()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .background else { return }
                // swiftlint:disable:next silent_model_save
                try? modelContext.save()
            }
            #if DEBUG
            .onChange(of: simulationCommand) { _, command in
                applySimulationCommand(command.action)
            }
            #endif
            #if !os(macOS)
            .task(id: workout?.persistentModelID) {
                guard !coordinator.isRootManaged else { return }
                await coordinator.runWatchWorkoutObservers(healthKitService: healthKitService)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
                handleKeyboardFrameChange(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                    isKeyboardVisible = false
                    keyboardBottomOverlap = 0
                }
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    @ViewBuilder
    private var workoutContent: some View {
        let exercises = sortedExercises
        if exercises.isEmpty {
            emptyWorkoutContent
        } else if displayMode == .focus, let workout {
            ActiveWorkoutFocusStageView(
                workout: workout,
                focusedSetID: focusedSetIDBinding,
                selectedExerciseID: selectedExerciseIDBinding,
                restTimer: restTimer,
                weightUnit: weightUnit,
                heartRateText: focusHeartRateText,
                liveHeartRateZone: liveHeartRateZone,
                maxHeartRate: focusMaxHeartRate,
                canPresentWatchGuide: canPresentWatchConnectionGuide,
                onTapHeartRateGuide: { showingWatchConnectionGuide = true },
                onMinimize: minimizeWorkout,
                layoutVariant: focusStageVariant,
                undoController: undoController,
                onAddExercise: { showingExercisePicker = true },
                onAddSet: addFocusedSet,
                onSetDeleted: {
                    TelemetryService.shared.trackNonisolated(.setDeleted)
                    pushWatchWorkoutStateIfNeeded()
                },
                onStateChanged: {
                    pushWatchWorkoutStateIfNeeded()
                },
                onReplace: { exerciseToReplace = selectedWorkoutExercise },
                onOutline: { isSidebarReordering = true },
                onFinish: requestFinish
            )
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(exercises) { workoutExercise in
                            VStack(spacing: 8) {
                                ActiveExerciseSection(
                                    workoutExercise: workoutExercise,
                                    isActive: selectedExerciseID == workoutExercise.persistentModelID || selectedExerciseID == nil,
                                    onActivate: {
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
                                            selectedExerciseID = workoutExercise.persistentModelID
                                        }
                                    },
                                    onSetCompleted: { completedSet in
                                        guard !isFinishingWorkout, !coordinator.isFinishingWorkout else { return }
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82)) {
                                            restTimer.startRest(duration: completedSet.restDuration ?? completedSet.setType.defaultRestDuration)
                                            if let workout {
                                                selectedExerciseID = WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(
                                                    in: workoutExercise,
                                                    workout: workout
                                                )
                                            }
                                        }
                                        TelemetryService.shared.trackNonisolated(.setCompleted(exerciseName: TelemetryHelpers.exerciseIdentifier(workoutExercise.exercise)))
                                        pushWatchWorkoutStateIfNeeded()
                                    },
                                    onSetDeleted: {
                                        TelemetryService.shared.trackNonisolated(.setDeleted)
                                        pushWatchWorkoutStateIfNeeded()
                                    },
                                    onStateChanged: {
                                        pushWatchWorkoutStateIfNeeded()
                                    },
                                    onReplace: { exerciseToReplace = workoutExercise },
                                    onDelete: { deleteExercise(workoutExercise) },
                                    undoController: undoController
                                )
                                .id(workoutExercise.persistentModelID)
                            }
                        }
                    }
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: restTimer.phase)
                    .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: hasActiveUndo)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentMargins(
                    .bottom,
                    ActiveWorkoutSnackbarLayout.floatingScrollBottomClearance + effectiveKeyboardBottomOverlap,
                    for: .scrollContent
                )
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .accessibilityIdentifier("workout_exercise_list")
                .onChange(of: selectedExerciseID) { _, id in
                    if let id {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
                            proxy.scrollTo(id, anchor: .top)
                        }
                    }
                    pushWatchWorkoutStateIfNeeded()
                }
            }
        }
    }

    private var emptyWorkoutContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Image(systemName: "dumbbell.fill")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(String(localized: "尚未添加训练动作", comment: "Empty workout title"))
                    .font(.headline.weight(.semibold))
                Text(String(localized: "点击右下角 + 添加第一个动作", comment: "Empty workout hint"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, ActiveWorkoutSnackbarLayout.floatingScrollBottomClearance + effectiveKeyboardBottomOverlap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .accessibilityIdentifier("workout_empty_structured_content")
    }

    #if !os(macOS)
    private func handleKeyboardFrameChange(_ notification: Notification) {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let keyWindow = activeScene?.windows.first { $0.isKeyWindow } ?? activeScene?.windows.first
        let screenBounds = keyWindow?.screen.bounds ?? activeScene?.screen.bounds ?? endFrame
        let safeBottomInset = keyWindow?.safeAreaInsets.bottom ?? 0
        let overlap = ActiveWorkoutSnackbarLayout.computeKeyboardBottomOverlap(
            keyboardEndFrameInScreen: endFrame,
            screenBounds: screenBounds,
            safeAreaBottomInset: safeBottomInset
        )
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
            keyboardBottomOverlap = overlap
            isKeyboardVisible = overlap > 0
        }
    }
    #endif

    #if DEBUG
    /// Preview-only custom numeric keyboard rendered at the bottom when `simulatedKeyboardVisible` is enabled.
    @ViewBuilder
    private var simulatedNumericKeyboardPreviewOverlay: some View {
        #if canImport(UIKit) && !os(macOS)
        if simulatedKeyboardVisible {
            WorkoutNumericKeyboardContentView(
                field: .weight,
                setType: .working,
                exercise: selectedWorkoutExercise?.exercise,
                suggestedWeightKg: 65,
                suggestedReps: 8,
                theme: theme,
                cornerStrategy: keyboardBottomCornerStrategy,
                onKeyPress: { _ in },
                onLeftAction: { _ in },
                onDone: {}
            )
            .frame(height: WorkoutNumericKeyboard.intrinsicContentHeight)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("workout_simulated_keyboard_overlay")
        }
        #endif
    }
    #endif

    /// Independent Bottom Overlay Layer 1: V02 Bottom-First cockpit.
    /// Its frame depends only on keyboard overlap, so Layer 2 feedback never shifts it.
    @ViewBuilder
    private var floatingAddExerciseOverlay: some View {
        floatingAddExerciseBar
            .padding(.horizontal, ActiveWorkoutSnackbarLayout.floatingHorizontalInset)
            .padding(
                .bottom,
                ActiveWorkoutSnackbarLayout.addExerciseBottomPadding(
                    effectiveKeyboardBottomOverlap: effectiveKeyboardBottomOverlap
                )
            )
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: effectiveKeyboardBottomOverlap)
    }

    private var floatingAddExerciseBar: some View {
        HStack(spacing: 12) {
            dockLeadingControls

            Spacer(minLength: 12)

            Button {
                showingExercisePicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background {
                if reduceTransparency {
                    Color.primary.opacity(0.07).clipShape(Circle())
                } else if !Self.isRunningUnderXCTest {
                    Color.clear.glassEffect(.regular, in: Circle())
                } else {
                    Color.clear.background(.ultraThinMaterial, in: Circle())
                }
            }
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75) }
            .accessibilityIdentifier("workout_add_exercise_overlay_button")
            .accessibilityLabel(String(localized: "添加动作", comment: "Add exercise"))
        }
        .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
        .accessibilityIdentifier("workout_bottom_cockpit_layer1")
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
    }

    @ViewBuilder
    private var dockLeadingControls: some View {
        dockGlassGroup {
            finishWorkoutButton
            modeToggleControl
            workoutOptionsMenuButton
        }
    }

    private func dockGlassGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
        }
            .padding(.horizontal, 6)
            .frame(minHeight: 48)
            .background {
                if reduceTransparency {
                    Color.primary.opacity(0.07).clipShape(Capsule())
                } else if !Self.isRunningUnderXCTest {
                    Color.clear.glassEffect(.regular, in: Capsule())
                } else {
                    Color.clear.background(.ultraThinMaterial, in: Capsule())
                }
            }
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75) }
            .accessibilityIdentifier("workout_bottom_cockpit_left_group")
    }

    private var finishWorkoutButton: some View {
        Button(action: requestFinish) {
            Text(String(localized: "完成", comment: "Finish workout"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 36)
                .background(Color.accentColor, in: Capsule())
                .padding(.vertical, 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isFinishingWorkout)
    }

    /// Independent Bottom Overlay Layer 2: Rest / Undo Snackbar.
    /// Floats directly above `floatingAddExerciseOverlay` (`effectiveKeyboardBottomOverlap + 8 + 48 + 8`)
    /// in its own independent `.overlay(alignment: .bottom)` layer — never inside an `HStack` or shared `VStack`!
    @ViewBuilder
    private var floatingSnackbarOverlay: some View {
        let showBottomFeedback = !sortedExercises.isEmpty && (displayMode == .focus
            ? hasActiveUndo
            : (layoutVariant.usesBottomFeedbackDock && (hasActiveUndo || hasTiledRest)))
        let bottomPadding = ActiveWorkoutSnackbarLayout.snackbarBottomPadding(
            displayMode: displayMode,
            effectiveKeyboardBottomOverlap: effectiveKeyboardBottomOverlap
        )

        ZStack(alignment: .bottom) {
            if showBottomFeedback {
                floatingFeedbackCapsule
                    .padding(.horizontal, ActiveWorkoutSnackbarLayout.floatingHorizontalInset)
                    .padding(.bottom, bottomPadding)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .bottom)
                            .combined(with: .scale(scale: 0.92, anchor: .bottom))
                            .combined(with: .opacity),
                        removal: .scale(scale: 0.94, anchor: .bottom).combined(with: .opacity)
                    ))
                    .accessibilityIdentifier("workout_snackbar_overlay")
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: showBottomFeedback)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84), value: restTimer.phase)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84), value: hasActiveUndo)
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: effectiveKeyboardBottomOverlap)
    }

    @ViewBuilder
    private var floatingFeedbackCapsule: some View {
        let capsuleContent = Group {
            if hasActiveUndo {
                undoFeedbackCapsuleContent
            } else if restTimer.phase == .resting {
                restSnackbarContent
            } else {
                restCompletedCapsuleContent
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 48)

        if reduceTransparency {
            capsuleContent
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
        } else if !Self.isRunningUnderXCTest {
            capsuleContent
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
        } else {
            capsuleContent
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
        }
    }

    private var undoFeedbackCapsuleContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(undoController.pending?.message ?? String(localized: "已删除组 · 撤销", comment: "Undo deletion"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                handleUndoTap()
            } label: {
                Text(String(
                    localized: "active_workout.set_delete.undo_action",
                    defaultValue: "Undo",
                    comment: "Undo a set deletion snackbar action"
                ))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("workout_undo_action_button")
        }
    }

    private func handleUndoTap() {
        _ = Self.handleUndoDeletion(
            undoController: undoController,
            using: modelContext,
            onRestored: {
                #if !os(macOS)
                pushWatchWorkoutStateIfNeeded()
                #endif
                #if DEBUG
                simulatedUndoActive = false
                #endif
            },
            onSaveFailed: {
                showingPersistenceError = true
            },
            onClearedWithoutRestore: {
                #if DEBUG
                simulatedUndoActive = false
                #endif
            }
        )
    }

    @discardableResult
    static func handleUndoDeletion(
        undoController: SetDeletionUndoController,
        using modelContext: ModelContext,
        save: ((ModelContext) throws -> Void)? = nil,
        onRestored: () -> Void = {},
        onSaveFailed: () -> Void = {},
        onClearedWithoutRestore: () -> Void = {}
    ) -> SetDeletionUndoOutcome {
        let outcome = undoController.undo(using: modelContext, save: save)
        switch outcome {
        case .restored:
            onRestored()
        case .saveFailed:
            onSaveFailed()
        case .nothingPending, .parentUnavailable:
            onClearedWithoutRestore()
        }
        return outcome
    }

    private var restCompletedCapsuleContent: some View {
        Button {
            restCompletedPresenter.dismiss()
            restTimer.dismissCompleted()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
                    .accessibilityHidden(true)
                Text(String(localized: "休息结束", comment: "Rest complete"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func skipRestWithAnimation() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
            restTimer.skipRest()
        }
    }

    #if DEBUG
    private func applySimulationCommand(_ action: ActiveWorkoutPreviewSimulationAction) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82)) {
            switch action {
            case .none:
                break
            case .rest60s:
                simulatedUndoActive = false
                undoController.clear()
                restTimer.startRest(duration: 60)
            case .undoBanner:
                simulatedUndoActive = true
            case .clearFeedback:
                simulatedUndoActive = false
                undoController.clear()
                restCompletedPresenter.dismiss()
                restTimer.skipRest()
            }
        }
    }
    #endif

    struct OutlineExerciseSummary: Equatable {
        let badgeNumber: Int
        let title: String
        let subtitle: String?
        let completedSets: Int
        let totalSets: Int
        let isAllCompleted: Bool
        let isActive: Bool
        let badgeIdentifier: String
    }

    static func outlineExerciseSummary(
        for workoutExercise: WorkoutExercise,
        selectedExerciseID: PersistentIdentifier?
    ) -> OutlineExerciseSummary {
        let sets = workoutExercise.sets ?? []
        let completed = sets.filter(\.isCompleted).count
        let total = sets.count
        let subtitleValues = [
            workoutExercise.exercise?.muscleGroup.localizedName,
            workoutExercise.exercise?.equipment.localizedName
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        let theme = FocusAtmosphereTheme.resolve(
            muscleGroup: workoutExercise.exercise?.muscleGroup,
            stageMode: .activeSet
        )
        return OutlineExerciseSummary(
            badgeNumber: workoutExercise.order + 1,
            title: workoutExercise.exercise?.localizedName ?? String(localized: "动作", comment: "Exercise"),
            subtitle: subtitleValues.isEmpty ? nil : subtitleValues.joined(separator: " · "),
            completedSets: completed,
            totalSets: total,
            isAllCompleted: total > 0 && completed == total,
            isActive: workoutExercise.persistentModelID == selectedExerciseID,
            badgeIdentifier: theme.badgeIdentifier
        )
    }

    private var outlineSheet: some View {
        NavigationStack {
            List {
                let allSets = sortedExercises.flatMap { $0.sets ?? [] }
                let completedSets = allSets.filter(\.isCompleted).count
                let totalSets = allSets.count
                let progress = totalSets == 0 ? 0.0 : min(1, max(0, Double(completedSets) / Double(totalSets)))
                let displayVol = Int(WorkoutDualModeEngine.displayWeight(totalVolumeKg, unit: weightUnit)).formatted()
                Section {
                    HStack(alignment: .center, spacing: 12) {
                        HStack(alignment: .center, spacing: 8) {
                            ZStack {
                                Circle()
                                    .stroke(workoutSeparator, lineWidth: 2.5)
                                Circle()
                                    .trim(from: 0, to: progress)
                                    .stroke(
                                        Color.accentColor,
                                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 18, height: 18)
                            .accessibilityHidden(true)

                            Text(String(localized: "已完成 \(completedSets) / \(totalSets) 组", comment: "Session set progress a11y value"))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.primary)
                        }
                        Spacer(minLength: 8)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(String(localized: "总容量", comment: "Session total volume a11y label"))
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Text("\(displayVol) \(weightUnit.rawValue)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.primary)
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                }
                Section {
                    ForEach(sortedExercises) { exercise in
                        let summary = Self.outlineExerciseSummary(
                            for: exercise,
                            selectedExerciseID: selectedExerciseID
                        )
                        let accentColor = FocusAtmosphereTheme.resolve(
                            muscleGroup: exercise.exercise?.muscleGroup,
                            stageMode: .activeSet
                        ).primaryTint
                        Button {
                            selectedExerciseID = exercise.persistentModelID
                            isSidebarReordering = false
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(summary.isAllCompleted ? Color.green.opacity(0.16) : accentColor.opacity(0.16))
                                        .frame(width: 34, height: 34)
                                    if summary.isAllCompleted {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color.green)
                                    } else {
                                        Text("\(summary.badgeNumber)")
                                            .font(.subheadline.monospacedDigit().weight(.bold))
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(alignment: .center, spacing: 6) {
                                        Text(summary.title)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        if summary.isActive {
                                            Circle()
                                                .fill(accentColor)
                                                .frame(width: 7, height: 7)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    if let subtitle = summary.subtitle {
                                        Text(subtitle)
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(String(localized: "\(summary.completedSets)/\(summary.totalSets) 组", comment: "Exercise set completion badge"))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(summary.isAllCompleted ? Color.green : Color.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                    .onMove(perform: moveExercises)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(String(localized: "动作大纲", comment: "Exercise outline"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成", comment: "Dismiss outline sheet")) {
                        isSidebarReordering = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        isSidebarReordering = false
                        showingExercisePicker = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                            Text(String(localized: "添加动作", comment: "Add exercise"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(minHeight: 38)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "添加动作", comment: "Add exercise"))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }
        }
        .presentationDetents([.medium, .large])
    }



    @ViewBuilder
    private var modeToggleControl: some View {
        Button(action: toggleDisplayMode) {
            Image(systemName: displayMode == .focus ? "square.grid.2x2" : "viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(displayMode == .focus ? Color.accentColor : Color.primary)
                .frame(width: 36, height: 36)
                .background(
                    displayMode == .focus
                        ? Color.accentColor.opacity(0.18)
                        : Color.primary.opacity(0.07),
                    in: Circle()
                )
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workout_bottom_mode_toggle")
        .accessibilityLabel(String(localized: "切换训练模式", comment: "Toggle workout display mode"))
        .accessibilityValue(
            Text(displayMode == .focus
                ? String(localized: "专注", comment: "Focus workout mode")
                : String(localized: "平铺", comment: "Tiled workout mode"))
        )
        .sensoryFeedback(.selection, trigger: displayMode)
    }

    private func toggleDisplayMode() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.78)) {
            displayMode = displayMode == .tiled ? .focus : .tiled
        }
    }

    @ViewBuilder
    private var workoutOptionsMenuItems: some View {
        Picker(String(localized: "重量单位", comment: "Weight unit"), selection: $weightUnit) {
            Text("kg").tag(WeightUnit.kg)
            Text("lb").tag(WeightUnit.lb)
        }
        Button(
            String(
                localized: "active_workout.outline_and_order",
                defaultValue: "Exercise outline and order",
                comment: "Exercise outline and ordering"
            ),
            systemImage: "list.bullet"
        ) {
            isSidebarReordering = true
        }
        Divider()
        Button(String(localized: "放弃训练", comment: "Discard workout"), role: .destructive) {
            guard !isFinishingWorkout else { return }
            showingDiscardAlert = true
        }
        .disabled(isFinishingWorkout)
    }

    private var workoutOptionsMenuButton: some View {
        Menu {
            workoutOptionsMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.primary)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.07), in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75) }
                .padding(4)
                .contentShape(Rectangle())
        }
        .disabled(isFinishingWorkout)
        .accessibilityLabel(String(localized: "训练选项", comment: "Workout options"))
    }

    // MARK: - Unified Workout Top Headers (V01..V04)

    @ViewBuilder
    private var workoutTopChrome: some View {
        workoutTelemetryHeader
    }

    private var minimizeHeaderButton: some View {
        Button(action: minimizeWorkout) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                Text(
                    String(
                        localized: "active_workout.minimize",
                        defaultValue: "Minimize",
                        comment: "Minimize active workout into floating mini bar"
                    )
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(theme.foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.surfaceSubtle, in: Capsule())
            .overlay {
                Capsule().strokeBorder(theme.border, lineWidth: 0.75)
            }
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFinishingWorkout)
        .accessibilityLabel(
            String(
                localized: "active_workout.minimize.a11y",
                defaultValue: "Minimize workout",
                comment: "VoiceOver label for top-left minimize workout button"
            )
        )
        .accessibilityHint(
            String(
                localized: "active_workout.minimize.a11y_hint",
                defaultValue: "Collapses workout into the floating bar while keeping timers active",
                comment: "VoiceOver hint for top-left minimize workout button"
            )
        )
        .accessibilityIdentifier("activeWorkout.minimizeButton")
    }

    private func minimizeWorkout() {
        guard !isFinishingWorkout else { return }
        HapticManager.trigger(.setCompleted)
        coordinator.minimize()
        if !coordinator.isRootManaged {
            dismiss()
        }
    }

    private var workoutTelemetryHeader: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if layoutVariant.hidesSystemNavigationBarInTiledMode {
                    minimizeHeaderButton
                }
                compactDurationItem
                #if !os(macOS)
                compactHeartRateItem
                #endif
                Spacer(minLength: 0)
                compactSetsItem
                Text("·")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                compactVolumeItem(volumeText: formattedVolumeText, unit: weightUnit.rawValue)
            }
            .padding(.horizontal, 14)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(uiColor: .tertiarySystemFill))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(0, proxy.size.width * sessionProgressRatio))
                }
            }
            .frame(height: 3)
            .padding(.horizontal, 14)
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("workout_telemetry_header")
    }

    private var sessionProgressRatio: Double {
        guard totalSetCount > 0 else { return 0 }
        return min(1, max(0, Double(completedSetCount) / Double(totalSetCount)))
    }

    private var formattedVolumeText: String {
        let displayVolume = weightUnit == .lb ? totalVolumeKg * 2.20462 : totalVolumeKg
        return Int(displayVolume).formatted()
    }

    private var compactDurationItem: some View {
        TimelineView(.periodic(from: startTime, by: 1)) { context in
            let elapsed = context.date.timeIntervalSince(startTime)
            let totalSeconds = max(0, Int(elapsed))
            let hours = totalSeconds / 3600
            let minutes = (totalSeconds % 3600) / 60
            let seconds = totalSeconds % 60
            let timeString = String(format: "%d:%02d:%02d", hours, minutes, seconds)
            HStack(alignment: .center, spacing: 4) {
                Image(systemName: "timer")
                    .font(legacyLayoutLarge ? .body : .subheadline)
                    .foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
                Text(timeString)
                    .font(Font.system(legacyLayoutLarge ? .title3 : .subheadline, design: .default).monospacedDigit())
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.vertical, 2)
                    .layoutPriority(1)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.trailing, 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "训练时长", comment: "Workout duration a11y label"))
            .accessibilityValue(Text(timeString))
            .frame(minHeight: 28, alignment: .center)
        }
    }

    #if !os(macOS)
    @ViewBuilder
    private var compactHeartRateItem: some View {
        let state = heartRateDisplayState
        let bpmText = HeartRateFormatter.displayText(state)
        let isDisconnected = state == .disconnected
        let liveZone = HeartRateZoneDisplay.resolveZone(
            from: state,
            maxHeartRate: userMaxHeartRate
        )
        let canOpenGuide = WatchConnectionGuideModel.shouldAllowTapToPresentGuide(for: state)
        let capsulePill = HStack(alignment: .center, spacing: 4) {
            Image(systemName: "heart.fill")
                .font(.caption)
                .foregroundStyle(isDisconnected ? Color.secondary : theme.heartAlert)
                .accessibilityHidden(true)
            Text(bpmText)
                .font(Font.system(.caption, design: .default).weight(.medium).monospacedDigit())
                .foregroundStyle(isDisconnected ? Color.secondary : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            if let liveZone {
                HeartRateZoneBadge(zone: liveZone, isCompact: true)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(workoutTertiaryFill, in: Capsule())

        if canOpenGuide {
            Button {
                showingWatchConnectionGuide = true
            } label: {
                capsulePill
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "心率", comment: "Heart rate a11y label"))
            .accessibilityValue(HeartRateFormatter.accessibilityText(state))
            .accessibilityHint(
                String(
                    localized: "watch_guide.a11y.open_hint",
                    defaultValue: "Double-tap to view Apple Watch connection and install guide",
                    comment: "VoiceOver hint on disconnected/awaiting heart rate capsule"
                )
            )
            .accessibilityIdentifier("workout_heart_rate_guide_trigger")
        } else {
            let valueSummary: String = if let liveZone {
                "\(HeartRateFormatter.accessibilityText(state)), \(HeartRateZoneDisplay.fullLabel(for: liveZone))"
            } else {
                HeartRateFormatter.accessibilityText(state)
            }
            capsulePill
                .accessibilityElement(children: .combine)
                .accessibilityLabel(String(localized: "心率", comment: "Heart rate a11y label"))
                .accessibilityValue(valueSummary)
                .frame(minHeight: 28, alignment: .center)
        }
    }
    #endif

    private var compactSetsItem: some View {
        let progress = totalSetCount == 0
            ? 0.0
            : Double(completedSetCount) / Double(totalSetCount)
        let clamped = min(1, max(0, progress))
        return HStack(alignment: .center, spacing: 6) {
            ZStack {
                Circle()
                    .stroke(workoutSeparator, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        Color.accentColor,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
            Text("\(completedSetCount)/\(totalSetCount)")
                .font(Font.system(legacyLayoutLarge ? .title3 : .subheadline, design: .default).monospacedDigit())
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(
                    reduceMotion ? .opacity : .numericText(countsDown: false)
                )
                .animation(
                    reduceMotion ? nil : .snappy(duration: 0.22),
                    value: completedSetCount
                )
                .layoutPriority(1)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "组数进度", comment: "Session set progress a11y label"))
        .accessibilityValue(String(
            localized: "已完成 \(completedSetCount) / \(totalSetCount) 组",
            comment: "Session set progress a11y value"
        ))
        .frame(minHeight: 24, alignment: .center)
    }

    private func compactVolumeItem(volumeText: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(volumeText)
                .font(Font.system(legacyLayoutLarge ? .title3 : .subheadline, design: .default).monospacedDigit())
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .animation(
                    reduceMotion ? nil : .snappy(duration: 0.22),
                    value: volumeText
                )
                .layoutPriority(1)
            Text(unit)
                .font(legacyLayoutLarge ? .subheadline : .caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "总容量", comment: "Session total volume a11y label"))
        .accessibilityValue(Text("\(volumeText) \(unit)"))
        .frame(minHeight: 24, alignment: .center)
    }

    // MARK: - Subviews

    private var totalSetCount: Int {
        (workout?.exercises ?? []).reduce(0) { $0 + ($1.sets?.count ?? 0) }
    }

    private var completedSetCount: Int {
        (workout?.exercises ?? []).reduce(0) { partial, exercise in
            partial + (exercise.sets ?? []).filter(\.isCompleted).count
        }
    }

    // MARK: - Bottom snackbar arbitration (MY-1420)

    /// Which of the two competing bottom snackbars is showing right now.
    /// MY-1446 P0-1: uses the presenter's buffer so that even after the
    /// controller independently resets phase→.idle, the slot still resolves
    /// to `.rest` while the presentation is pending.
    private var bottomSnackbarSlot: BottomSnackbarSlot {
        let effectivePhase: RestPhase = restCompletedPresenter.isBuffered ? .completed : restTimer.phase
        return undoController.slot(restPhase: effectivePhase)
    }

    @ViewBuilder
    private var restSnackbarContent: some View {
        if restCompletedPresenter.isBuffered {
            Button {
                restCompletedPresenter.dismiss()
                restTimer.dismissCompleted()
            } label: {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                    Text(String(localized: "休息结束", comment: "Rest completed banner text"))
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "休息结束", comment: "Rest completed a11y label"))
            .accessibilityHint(String(localized: "点击关闭", comment: "Dismiss rest completed banner a11y hint"))
        } else if restTimer.phase == .resting, let restEnd = restTimer.restEndDate {
            let totalDuration = restTimer.restTotalDuration ?? (0)
            let totalSeconds = max(1, Int(totalDuration))
            TimelineView(.periodic(from: startTime, by: 1)) { context in
                let remaining = max(0, Int(restEnd.timeIntervalSince(context.date)))
                HStack(spacing: 8) {
                    ActiveWorkoutRestStatus(
                        remaining: remaining, totalSeconds: totalSeconds, theme: theme
                    )
                    Spacer(minLength: 0)
                    restAdjustButtons
                }
            }
        }
    }

    // MY-1446 P0-2: production now calls the same helper exercised by tests.
    private var restAdjustButtons: some View {
        ActiveWorkoutSnackbarLayout.restTimerButtons(
            skipTitle: String(localized: "跳过", comment: "Skip rest button visible title"),
            neutralBackground: workoutTertiaryFill,
            skipBackground: theme.interactiveAccent,
            theme: theme,
            minus10AccessibilityLabel: String(localized: "缩短十秒", comment: "Subtract 10 seconds a11y label"),
            plus10AccessibilityLabel: String(localized: "延长十秒", comment: "Add 10 seconds a11y label"),
            skipAccessibilityLabel: String(localized: "跳过休息", comment: "Skip rest a11y label"),
            onMinus10: { restTimer.adjustRest(by: -10) },
            onPlus10: { restTimer.adjustRest(by: 10) },
            onSkip: { skipRestWithAnimation() }
        )
    }



    private var sortedExercises: [WorkoutExercise] {
        (workout?.exercises ?? []).sorted { $0.order < $1.order }
    }

    private var selectedWorkoutExercise: WorkoutExercise? {
        sortedExercises.first { $0.persistentModelID == selectedExerciseID } ?? sortedExercises.first
    }

    private var focusHeartRateText: String {
        #if !os(macOS)
        return HeartRateFormatter.displayText(heartRateDisplayState)
        #else
        return String(localized: "等待采样", comment: "Heart rate unavailable on macOS")
        #endif
    }

    private var liveHeartRateZone: WorkoutHeartRateZone? {
        #if !os(macOS)
        return HeartRateZoneDisplay.resolveZone(
            from: heartRateDisplayState,
            maxHeartRate: userMaxHeartRate
        )
        #else
        return nil
        #endif
    }

    private var focusMaxHeartRate: Int {
        #if !os(macOS)
        return userMaxHeartRate
        #else
        return HeartRateZoneCalculator.defaultFallbackMaxHR
        #endif
    }

    private var canPresentWatchConnectionGuide: Bool {
        #if !os(macOS)
        return WatchConnectionGuideModel.shouldAllowTapToPresentGuide(for: heartRateDisplayState)
        #else
        return false
        #endif
    }

    private func addFocusedSet() {
        _ = Self.performFocusAddMainSet(
            in: workout,
            fallbackExercise: selectedWorkoutExercise,
            focusedSetID: focusedSetID,
            selectedExerciseID: selectedExerciseIDBinding,
            using: modelContext,
            onStateChanged: {
                #if !os(macOS)
                pushWatchWorkoutStateIfNeeded()
                #endif
            },
            onPersistenceError: {
                showingPersistenceError = true
            }
        )
    }

    @discardableResult
    static func performFocusAddMainSet(
        in workout: Workout?,
        fallbackExercise: WorkoutExercise? = nil,
        focusedSetID: PersistentIdentifier?,
        selectedExerciseID: Binding<PersistentIdentifier?>,
        using modelContext: ModelContext,
        save: ((ModelContext) throws -> Void)? = nil,
        onStateChanged: () -> Void = {},
        onPersistenceError: () -> Void = {}
    ) -> ExerciseSet? {
        let resolvedTarget: WorkoutExercise?
        if let workout,
           let cursor = WorkoutDualModeEngine.syncCursor(
               selectedExerciseID: selectedExerciseID.wrappedValue,
               selectedSetID: focusedSetID,
               in: workout
           ) {
            resolvedTarget = cursor.exercise
        } else {
            resolvedTarget = fallbackExercise
        }
        guard let target = resolvedTarget else { return nil }
        let inserted = FocusStageSetActions.addMainSet(
            in: target,
            selectedExerciseID: selectedExerciseID,
            using: modelContext,
            save: save,
            onStateChanged: onStateChanged
        )
        if inserted == nil {
            onPersistenceError()
        }
        return inserted
    }

    private var totalVolumeKg: Double {
        (workout?.exercises ?? []).reduce(0.0) { $0 + $1.workingVolume }
    }

    // MARK: - Actions

    #if !os(macOS)
    /// MY-1283: derive the three-state display via the pure
    /// `HeartRateStateResolver` hoisted inside `ActiveWorkoutCoordinator`.
    private var heartRateDisplayState: HeartRateDisplayState {
        coordinator.heartRateDisplayState
    }

    private func pushWatchWorkoutStateIfNeeded() {
        coordinator.pushWatchWorkoutStateIfNeeded()
    }
    #endif

    private func setupWorkout() {
        coordinator.ensureWorkoutResolved(source: source, using: modelContext)
        #if !os(macOS)
        coordinator.prepareWatchSessionIfNeeded(healthKitService: healthKitService)
        #endif
    }

    private func addExercise(_ exercise: Exercise) {
        guard let workout else { return }
        let order = workout.exercises?.count ?? 0
        let workoutExercise = WorkoutExercise(order: order, exercise: exercise)
        workoutExercise.workout = workout
        modelContext.insert(workoutExercise)

        Self.prefillHistory(in: workoutExercise, workout: workout, using: modelContext)
        selectedExerciseID = workoutExercise.persistentModelID

        TelemetryService.shared.trackNonisolated(
            .exerciseAdded(name: TelemetryHelpers.exerciseIdentifier(exercise))
        )
        pushWatchWorkoutStateIfNeeded()
    }

    /// Copy values into fresh, incomplete rows; historical model identities stay untouched.
    @discardableResult
    static func prefillHistory(
        in workoutExercise: WorkoutExercise,
        workout: Workout,
        using context: ModelContext
    ) -> [ExerciseSet] {
        guard let first = PreviousSetLookup.previousMainSet(
            currentWorkout: workout, exercise: workoutExercise.exercise, mainSetIndex: 0, in: context
        ) else {
            let set = ExerciseSet(order: 0, weight: 0, reps: 0)
            set.workoutExercise = workoutExercise
            context.insert(set)
            return [set]
        }
        // The lookup identifies the latest session. Copy its complete ordered set tree,
        // including drop sets, rather than repeatedly fetching once per row.
        let previous = (first.workoutExercise?.sets ?? [first]).sorted { $0.order < $1.order }
        return previous.enumerated().map { index, prior in
            let set = ExerciseSet(
                order: index, weight: prior.weight, reps: prior.reps, setType: prior.setType,
                restDuration: prior.restDuration, isUnilateral: prior.isUnilateral,
                weightRight: prior.weightRight
            )
            set.workoutExercise = workoutExercise
            context.insert(set)
            return set
        }
    }

    private func recordManualExerciseSwap(from previous: Exercise?, to replacement: Exercise) {
        guard let previous else { return }
        let fromKey = previous.presetId ?? previous.nameEn
        let toKey = replacement.presetId ?? replacement.nameEn
        let statement = String(
            localized: "instinct.swap.statement",
            defaultValue: "Prefer \(replacement.localizedName) over \(previous.localizedName)",
            comment: "Implicit observation statement when user repeatedly swaps an exercise"
        )
        let store = instinctLedgerStore ?? InstinctLedgerStore(modelContainer: modelContext.container)
        Task {
            _ = await RPEVolumeAdapter.recordExerciseSwap(
                store: store,
                fromExerciseKey: fromKey,
                toExerciseKey: toKey,
                statement: statement
            )
        }
    }

    private func moveExercises(from source: IndexSet, to destination: Int) {
        var exercises = (workout?.exercises ?? []).sorted { $0.order < $1.order }
        guard !source.isEmpty, source.allSatisfy({ exercises.indices.contains($0) }),
              (0...exercises.count).contains(destination) else { return }
        exercises.move(fromOffsets: source, toOffset: destination)
        for (index, exercise) in exercises.enumerated() {
            exercise.order = index
        }
        pushWatchWorkoutStateIfNeeded()
    }

    private func deleteExercise(_ workoutExercise: WorkoutExercise) {
        // MY-1420: a set-delete undo pending against *this* exercise must go
        // with it. Otherwise "delete a set → delete the whole exercise inside
        // the 5s window → tap 撤销" would reinsert `ExerciseSet` rows against a
        // deleted `WorkoutExercise`. `SetDeletionUndoController.undo` also
        // refuses a dead parent, but clearing here is what makes the snackbar
        // disappear along with the rows it refers to.
        undoController.clearIfPending(for: workoutExercise)
        modelContext.delete(workoutExercise)
        let remaining = (workout?.exercises ?? [])
            .filter { $0.persistentModelID != workoutExercise.persistentModelID }
            .sorted { $0.order < $1.order }
        for (index, exercise) in remaining.enumerated() {
            exercise.order = index
        }
        pushWatchWorkoutStateIfNeeded()
    }

    private func finishWorkout() {
        guard !isFinishingWorkout, let workout else { return }
        isFinishingWorkout = true
        coordinator.isFinishingWorkout = true
        restTimer.beginFinishingSuppression()
        // MY-1420: an undo pending at finish would try to reinsert into a
        // workout that is already closed out — close the window instead.
        undoController.clear()
        let finishDate = Date()
        guard ActiveWorkoutCoordinator.commitWorkoutFinish(
            workout: workout,
            at: finishDate,
            in: modelContext
        ) else {
            restTimer.resetWorkoutEndSuppression()
            isFinishingWorkout = false
            coordinator.isFinishingWorkout = false
            showingFinishErrorAlert = true
            return
        }
        HapticManager.trigger(.workoutFinished)

        let exerciseCount = workout.exercises?.count ?? 0
        let setCount = workout.exercises?.reduce(0) { $0 + ($1.sets?.count ?? 0) } ?? 0
        let durationSeconds = Int(finishDate.timeIntervalSince(startTime))
        TelemetryService.shared.trackNonisolated(.workoutCompleted(
            durationSeconds: max(0, durationSeconds),
            exerciseCount: exerciseCount,
            setCount: setCount
        ))

        let workoutID = workout.persistentModelID
        let workoutInput = WorkoutSummaryCalculator.makeInput(from: workout)
        let container = modelContext.container
        #if !os(macOS)
        let workoutStartDate = startTime
        let workoutEndDate = workout.endDate ?? finishDate
        let validInterval = ActiveWorkoutCoordinator.validatedWorkoutInterval(
            startDate: workoutStartDate,
            endDate: workoutEndDate
        )
        let capturedLiveHRStats = validInterval != nil
            ? coordinator.capturedSessionHeartRateStats()
            : nil
        let terminalWatchSnapshot = coordinator.watchBridgeState.makeSnapshot(
            for: workout,
            selectedExerciseID: selectedExerciseID,
            startTime: startTime,
            now: finishDate,
            restEndsAt: nil,
            isEnded: true,
            shouldWatchSaveHealthKit: false
        )
        let manager = sessionManager
        let service = healthKitService
        let sampleCount = receivedHRSampleCount
        let alreadyMirroredToHealthKit = workout.healthKitUUID != nil
        let baseSnapshot = WorkoutSummaryCalculator.compute(
            workout: workoutInput,
            priorCompletedWorkouts: [],
            heartRateStats: capturedLiveHRStats
        )
        let sessionToken = coordinator.presentCompletedSummary(
            baseSnapshot,
            for: workoutID
        )
        let enrichmentTask = Task { @MainActor in
            await restTimer.cancelRestForWorkoutEndAndAwait()
            guard !Task.isCancelled else { return }

            let historyEnrichmentTask = Task { @MainActor in
                let priorInputs = await Task.detached(priority: .userInitiated) {
                    let historyReader = WorkoutSummaryHistoryReader(modelContainer: container)
                    return await historyReader.fetchPriorCompletedWorkoutInputs(
                        excluding: workoutID,
                        before: workoutInput.startDate
                    )
                }.value
                guard !Task.isCancelled else { return priorInputs }
                let historySnapshot = WorkoutSummaryCalculator.compute(
                    workout: workoutInput,
                    priorCompletedWorkouts: priorInputs,
                    heartRateStats: capturedLiveHRStats
                )
                coordinator.applyEnrichedSummaryIfActive(
                    historySnapshot,
                    expectedWorkoutID: workoutID,
                    expectedSessionToken: sessionToken
                )
                return priorInputs
            }
            defer { historyEnrichmentTask.cancel() }

            TelemetryService.shared.trackNonisolated(
                .watchHeartRateStreamEvent(event: "session_ended", sampleCount: sampleCount)
            )
            let sessionUUID = await coordinator.endWatchSessionIdempotently(
                for: workoutID,
                save: false,
                terminalSnapshot: terminalWatchSnapshot,
                manager: manager
            )

            var resolvedHealthKitUUID = workout.healthKitUUID
            if workout.healthKitUUID != nil {
                // Already mirrored — skip duplicate HealthKit write while still enriching summary.
            } else if !alreadyMirroredToHealthKit {
                let resolvedUUID: String?
                let saveSource: TelemetryIdentifier
                if let sessionUUID {
                    resolvedUUID = sessionUUID
                    saveSource = "watch_session"
                } else {
                    resolvedUUID = await service.saveStrengthWorkout(
                        startDate: workoutStartDate,
                        endDate: workoutEndDate
                    )
                    saveSource = "phone_builder"
                }
                if let resolvedUUID {
                    workout.healthKitUUID = resolvedUUID
                    resolvedHealthKitUUID = resolvedUUID
                    // MY-1088: pre-existing behavior, tracked separately.
                    // swiftlint:disable:next silent_model_save
                    try? modelContext.save()
                    TelemetryService.shared.trackNonisolated(
                        .healthKitWorkoutSaved(source: saveSource, status: "success")
                    )
                } else {
                    let authStatus = (try? await service.authorizationStatus())
                    let statusIdentifier: TelemetryIdentifier = authStatus == .shouldRequest
                        ? "skipped_unauthorized"
                        : "failed"
                    TelemetryService.shared.trackNonisolated(
                        .healthKitWorkoutSaved(source: saveSource, status: statusIdentifier)
                    )
                }
            }

            guard !Task.isCancelled else { return }
            let priorInputs = await historyEnrichmentTask.value
            guard !Task.isCancelled else { return }

            async let loadedHRTask: WorkoutHeartRateStats? = {
                guard let validInterval else { return nil }
                return await WorkoutHeartRateStats.load(
                    startDate: validInterval.start,
                    endDate: validInterval.end
                ) { dateRange in
                    try await service.fetchData(for: .heartRate, dateRange: dateRange).dataPoints
                }
            }()
            let workoutUUIDForEnergy = resolvedHealthKitUUID
            async let activeCaloriesTask: Int? = {
                guard validInterval != nil else { return nil }
                return await service.fetchWorkoutActiveEnergyKcal(workoutUUID: workoutUUIDForEnergy)
            }()

            let (loadedHRStats, activeCaloriesKcal) = await (
                loadedHRTask,
                activeCaloriesTask
            )
            guard !Task.isCancelled else { return }
            let resolvedHRStats = validInterval != nil ? (loadedHRStats ?? capturedLiveHRStats) : nil
            let enrichedSnapshot = WorkoutSummaryCalculator.compute(
                workout: workoutInput,
                priorCompletedWorkouts: priorInputs,
                heartRateStats: resolvedHRStats
            )
            coordinator.applyEnrichedSummaryIfActive(
                enrichedSnapshot,
                activeCaloriesKcal: activeCaloriesKcal,
                expectedWorkoutID: workoutID,
                expectedSessionToken: sessionToken
            )
        }
        coordinator.registerSummaryEnrichmentTask(enrichmentTask)
        return
        #else
        let baseSnapshot = WorkoutSummaryCalculator.compute(
            workout: workoutInput,
            priorCompletedWorkouts: [],
            heartRateStats: nil
        )
        let sessionToken = coordinator.presentCompletedSummary(
            baseSnapshot,
            for: workoutID
        )
        let enrichmentTask = Task { @MainActor in
            await restTimer.cancelRestForWorkoutEndAndAwait()
            guard !Task.isCancelled else { return }
            let priorInputs = await Task.detached(priority: .userInitiated) {
                let historyReader = WorkoutSummaryHistoryReader(modelContainer: container)
                return await historyReader.fetchPriorCompletedWorkoutInputs(
                    excluding: workoutID,
                    before: workoutInput.startDate
                )
            }.value
            guard !Task.isCancelled else { return }
            let enrichedSnapshot = WorkoutSummaryCalculator.compute(
                workout: workoutInput,
                priorCompletedWorkouts: priorInputs,
                heartRateStats: nil
            )
            coordinator.applyEnrichedSummaryIfActive(
                enrichedSnapshot,
                expectedWorkoutID: workoutID,
                expectedSessionToken: sessionToken
            )
        }
        coordinator.registerSummaryEnrichmentTask(enrichmentTask)
        #endif
    }

    private func discardWorkout() {
        guard !isFinishingWorkout else { return }
        coordinator.discardActiveWorkout(using: modelContext)
        dismiss()
    }
}

// MARK: - ActiveWorkoutWatchBridgeState

/// Maintains stable UUID mappings for SwiftData `Workout` / `WorkoutExercise` /
/// `ExerciseSet` instances across a live workout session so `WorkoutStateSnapshot`
/// pushed to Apple Watch and `SetCompletedEvent` returned from Apple Watch
/// reconcile deterministically.
@MainActor
final class ActiveWorkoutWatchBridgeState {
    struct AppliedSetCompletion {
        let exercise: WorkoutExercise
        let completedSet: ExerciseSet
    }

    private var workoutUUIDs: [PersistentIdentifier: UUID] = [:]
    private var exerciseUUIDs: [PersistentIdentifier: UUID] = [:]
    private var setUUIDs: [PersistentIdentifier: UUID] = [:]
    private var setIDToPersistentID: [UUID: PersistentIdentifier] = [:]

    func workoutUUID(for workout: Workout) -> UUID {
        let key = workout.persistentModelID
        if let existing = workoutUUIDs[key] { return existing }
        let created = UUID()
        workoutUUIDs[key] = created
        return created
    }

    func exerciseUUID(for exercise: WorkoutExercise) -> UUID {
        let key = exercise.persistentModelID
        if let existing = exerciseUUIDs[key] { return existing }
        let created = UUID()
        exerciseUUIDs[key] = created
        return created
    }

    func setUUID(for set: ExerciseSet) -> UUID {
        let key = set.persistentModelID
        if let existing = setUUIDs[key] { return existing }
        let created = UUID()
        setUUIDs[key] = created
        setIDToPersistentID[created] = key
        return created
    }

    func makeSnapshot(
        for workout: Workout,
        selectedExerciseID: PersistentIdentifier?,
        startTime: Date,
        now: Date = Date(),
        restEndsAt: Date? = nil,
        isEnded: Bool = false,
        shouldWatchSaveHealthKit: Bool = false
    ) -> WorkoutStateSnapshot {
        let orderedExercises = (workout.exercises ?? []).sorted { $0.order < $1.order }
        let currentExercise: WorkoutExercise? =
            orderedExercises.first(where: { $0.persistentModelID == selectedExerciseID })
            ?? orderedExercises.first(where: { ($0.sets ?? []).contains(where: { !$0.isCompleted }) })
            ?? orderedExercises.first

        let orderedSets = (currentExercise?.sets ?? []).sorted { $0.order < $1.order }
        let plannedSets: [WorkoutStateSnapshot.PlannedSet] = orderedSets.enumerated().map { idx, set in
            WorkoutStateSnapshot.PlannedSet(
                id: setUUID(for: set),
                index: idx,
                targetReps: max(0, set.reps),
                targetWeightKg: max(0, set.weight),
                isCompleted: set.isCompleted
            )
        }

        let nextExercise: WorkoutExercise? = {
            guard let currentExercise,
                  let currentIndex = orderedExercises.firstIndex(where: {
                      $0.persistentModelID == currentExercise.persistentModelID
                  })
            else {
                return nil
            }
            let trailing = orderedExercises.dropFirst(currentIndex + 1)
            return trailing.first(where: { ($0.sets ?? []).contains(where: { !$0.isCompleted }) })
                ?? trailing.first
        }()

        let nextExerciseName = nextExercise?.exercise?.localizedName
        let nextExerciseSummary = nextExercise.flatMap(Self.formatNextExerciseSummary)

        let allSets = orderedExercises.flatMap { $0.sets ?? [] }
        let totalCount = allSets.count
        let completedCount = min(totalCount, allSets.filter(\.isCompleted).count)
        let elapsed = max(0, now.timeIntervalSince(startTime))

        return WorkoutStateSnapshot(
            workoutID: workoutUUID(for: workout),
            currentExerciseID: currentExercise.map { exerciseUUID(for: $0) },
            currentExerciseName: currentExercise?.exercise?.localizedName,
            sets: plannedSets,
            elapsedSeconds: elapsed,
            progress: WorkoutStateSnapshot.Progress(
                completedSetCount: completedCount,
                totalSetCount: totalCount
            ),
            updatedAt: now,
            nextExerciseName: nextExerciseName,
            nextExerciseSummary: nextExerciseSummary,
            restEndsAt: restEndsAt,
            isEnded: isEnded,
            shouldWatchSaveHealthKit: shouldWatchSaveHealthKit
        )
    }

    private static func formatNextExerciseSummary(_ workoutExercise: WorkoutExercise) -> String? {
        let orderedSets = (workoutExercise.sets ?? []).sorted { $0.order < $1.order }
        guard !orderedSets.isEmpty else { return nil }
        let setCount = Int64(orderedSets.count)
        let firstSet = orderedSets[0]
        if firstSet.weight > 0, firstSet.reps > 0 {
            let weightString: String = firstSet.weight == firstSet.weight.rounded()
                ? "\(Int64(firstSet.weight.rounded())) kg"
                : String(format: "%.1f kg", firstSet.weight)
            return String(
                format: String(
                    localized: "watch.upNext.summaryFull",
                    defaultValue: "%lld sets · %@ × %lld",
                    comment: "Compact Up Next exercise summary with sets, weight, and reps"
                ),
                setCount,
                weightString,
                Int64(firstSet.reps)
            )
        }
        if firstSet.reps > 0 {
            return String(
                format: String(
                    localized: "watch.upNext.summaryReps",
                    defaultValue: "%lld sets · %lld reps",
                    comment: "Compact Up Next exercise summary with sets and reps"
                ),
                setCount,
                Int64(firstSet.reps)
            )
        }
        return String(
            format: String(
                localized: "watch.upNext.summarySetsOnly",
                defaultValue: "%lld sets",
                comment: "Compact Up Next exercise summary with set count only"
            ),
            setCount
        )
    }

    /// Reconcile a `SetCompletedEvent` from Apple Watch against the active
    /// `Workout`. Matches the exact `setID` when present and incomplete;
    /// otherwise falls back to the first incomplete set in the active/ordered
    /// exercise list.
    func applyWatchSetCompleted(
        _ event: SetCompletedEvent,
        in workout: Workout,
        selectedExerciseID: PersistentIdentifier?
    ) -> AppliedSetCompletion? {
        let orderedExercises = (workout.exercises ?? []).sorted { $0.order < $1.order }
        guard !orderedExercises.isEmpty else { return nil }

        // 1. Exact UUID match
        if let targetPersistentID = setIDToPersistentID[event.setID] {
            for exercise in orderedExercises {
                let sets = (exercise.sets ?? []).sorted { $0.order < $1.order }
                if let match = sets.first(where: { $0.persistentModelID == targetPersistentID }) {
                    guard !match.isCompleted else { return nil }
                    if let actualReps = event.actualReps, actualReps >= 0 {
                        match.reps = actualReps
                    }
                    match.isCompleted = true
                    return AppliedSetCompletion(exercise: exercise, completedSet: match)
                }
            }
        }

        // 2. Fallback: first incomplete set in the currently selected exercise,
        // or the first exercise with an incomplete set.
        let prioritizedExercises: [WorkoutExercise] = {
            if let selectedID = selectedExerciseID,
               let selected = orderedExercises.first(where: { $0.persistentModelID == selectedID }) {
                return [selected] + orderedExercises.filter { $0.persistentModelID != selectedID }
            }
            return orderedExercises
        }()

        for exercise in prioritizedExercises {
            let sets = (exercise.sets ?? []).sorted { $0.order < $1.order }
            if let nextIncomplete = sets.first(where: { !$0.isCompleted }) {
                _ = setUUID(for: nextIncomplete)
                if let actualReps = event.actualReps, actualReps >= 0 {
                    nextIncomplete.reps = actualReps
                }
                nextIncomplete.isCompleted = true
                return AppliedSetCompletion(exercise: exercise, completedSet: nextIncomplete)
            }
        }

        return nil
    }
}

// MARK: - Heart Rate Display State (MY-1283)

/// Three-state model for the active-workout heart-rate display. Replaces the
/// ambiguous single "nil → --" placeholder (ADR-0010 Consequences: users
/// without an Apple Watch must not see a value or imply one).
///
/// - `disconnected`: No paired / reachable Watch. UI shows an explicit
///   "not connected" prompt; never renders a numeric value or the raw `--`.
/// - `awaiting`: Watch session is active but no HR sample has arrived yet.
///   UI shows a neutral waiting glyph so the user can tell we're online but
///   haven't received data.
/// - `value(bpm)`: Live BPM from the Watch's `HKLiveWorkoutBuilder` stream.
enum HeartRateDisplayState: Equatable {
    case disconnected
    case awaiting
    case value(Double)
}

// MARK: - Heart Rate State Resolver (MY-1283 / TIA-1168)

/// Pure resolver that maps (connection, last sample) → three-state display.
///
/// Extracted from `ActiveWorkoutView` so both invariants can be exercised
/// under unit tests without spinning up SwiftUI @State:
///
/// - **Paired + installed Watch enters `.awaiting`**: when no fresh sample
///   is available, `.reachable` and `.unreachable` (Watch paired + companion
///   app installed, e.g. wrist down or waking) resolve to `.awaiting`,
///   whereas `.unsupported`, `.notPaired`, and `.notInstalled` resolve to
///   `.disconnected`.
/// - **Freshness stamped from payload time, not receipt time**: callers
///   pass the payload's own `timestamp` as `lastTimestamp` (never
///   `Date()`) so a delayed sample can't inherit a fresh clock. The
///   resolver compares `now - lastTimestamp` against `freshnessLimit`;
///   any sample older than the window resolves to `.awaiting` or `.disconnected`.
enum HeartRateStateResolver {
    /// Freshness window used by the live-workout HR display (90 s), wide
    /// enough to tolerate Apple Watch passive HealthKit Bluetooth batch
    /// sync latency (15-60 s) as well as live WatchConnectivity streaming.
    static let defaultFreshnessLimit: TimeInterval = 90

    /// - Parameters:
    ///   - connection: current `WatchConnectivity` link state.
    ///   - lastValue: last received BPM (nil if none received or cleared
    ///     by a link-drop).
    ///   - lastTimestamp: sample time reported by the payload (NOT the
    ///     receipt clock). Nil mirrors `lastValue == nil`.
    ///   - now: current wall clock; injected for testability.
    ///   - freshnessLimit: max age (seconds) a value may still render as
    ///     `.value`. Older or absent samples fall through to connection state.
    static func resolve(
        connection: WatchConnectionState,
        lastValue: Double?,
        lastTimestamp: Date?,
        now: Date,
        freshnessLimit: TimeInterval = defaultFreshnessLimit
    ) -> HeartRateDisplayState {
        if let value = lastValue,
           let timestamp = lastTimestamp,
           now.timeIntervalSince(timestamp) <= freshnessLimit {
            return .value(value.rounded())
        }
        switch connection {
        case .reachable, .unreachable:
            return .awaiting
        case .unsupported, .notPaired, .notInstalled:
            return .disconnected
        }
    }
}

// MARK: - Heart Rate Stream Adapter (MY-1283)

/// Testable adapter that owns the *production* per-item logic used by
/// `ActiveWorkoutView.observeHeartRate()` and
/// `ActiveWorkoutView.observeHeartRateConnection()`. Both view methods
/// delegate to the two static consumers below — so any regression in the
/// production write behavior (e.g. re-introducing receipt-time `Date()`
/// stamping, or forgetting to clear the held value on disconnect) breaks
/// the tests that drive these consumers with real `AsyncStream`s.
///
/// The adapter deliberately has NO reference to SwiftUI: mutations are
/// applied via `@MainActor` closures so the view can plug in `@State`
/// setters, and tests can plug in a tiny in-memory holder. This keeps
/// the adapter Sendable-safe under Swift 6 strict concurrency while
/// exercising the same per-item statements the view runs in production.
///
/// Privacy: consumers never log the bpm value (§I). Only stream lifetime
/// / transition events would be loggable, and none are added here.
@MainActor
enum HeartRateStreamAdapter {

    /// Per-payload mutation used by `observeHeartRate`.
    ///
    /// Freshness MUST be stamped from `payload.timestamp` (the sample time
    /// reported by the Watch). Never `Date()` — a delayed payload must not
    /// inherit a fresh receipt clock. Regression guard: if a future edit
    /// switches this back to receipt-time, the corresponding test fails
    /// deterministically.
    static func applyLivePayload(
        _ payload: LiveHeartRatePayload,
        setValue: (Double?) -> Void,
        setTimestamp: (Date?) -> Void
    ) {
        setValue(payload.bpm)
        setTimestamp(payload.timestamp)
    }

    /// Drives a `LiveHeartRatePayload` stream to completion, applying each
    /// payload via `applyLivePayload`. Called from `observeHeartRate()`
    /// with the view's `@State` setters; called from tests with a small
    /// captured-state holder.
    static func consumeLiveHeartRate(
        _ stream: AsyncStream<LiveHeartRatePayload>,
        setValue: @MainActor @escaping (Double?) -> Void,
        setTimestamp: @MainActor @escaping (Date?) -> Void
    ) async {
        for await payload in stream {
            applyLivePayload(payload, setValue: setValue, setTimestamp: setTimestamp)
        }
    }

    /// Per-state mutation used by `observeHeartRateConnection`.
    ///
    /// On `.notPaired`, `.notInstalled`, or `.unsupported`, clear the held BPM
    /// and timestamp. On `.unreachable`, preserve the held sample so passive
    /// HealthKit heart-rate updates or samples received just before Watch
    /// wrist-sleep remain visible until `freshnessLimit` (20s) expires.
    static func applyConnectionState(
        _ state: WatchConnectionState,
        setConnection: (WatchConnectionState) -> Void,
        setValue: (Double?) -> Void,
        setTimestamp: (Date?) -> Void
    ) {
        setConnection(state)
        switch state {
        case .notPaired, .notInstalled, .unsupported:
            setValue(nil)
            setTimestamp(nil)
        case .reachable, .unreachable:
            break
        }
    }

    /// Drives a `WatchConnectionState` stream to completion, applying each
    /// state via `applyConnectionState`.
    static func consumeConnectionState(
        _ stream: AsyncStream<WatchConnectionState>,
        setConnection: @MainActor @escaping (WatchConnectionState) -> Void,
        setValue: @MainActor @escaping (Double?) -> Void,
        setTimestamp: @MainActor @escaping (Date?) -> Void
    ) async {
        for await state in stream {
            applyConnectionState(
                state,
                setConnection: setConnection,
                setValue: setValue,
                setTimestamp: setTimestamp
            )
        }
    }
}

enum HeartRateFormatter {
    /// Compact numeric / status text for the info-band and header.
    static func displayText(_ state: HeartRateDisplayState) -> String {
        switch state {
        case .disconnected:
            return String(
                localized: "active_workout.heart_rate.disconnected",
                defaultValue: "No Watch",
                comment: "Active workout HR compact display when Watch not connected"
            )
        case .awaiting:
            return String(
                localized: "active_workout.heart_rate.awaiting",
                defaultValue: "…",
                comment: "Active workout HR compact display waiting for first sample"
            )
        case .value(let bpm):
            return "\(Int(bpm))"
        }
    }

    /// VoiceOver value string. Uses the existing "N 次每分钟" a11y phrasing for
    /// the value case (unchanged) and dedicated localized prompts for the
    /// disconnected / awaiting states so screen-reader users get the same
    /// honest three-state signal as sighted users.
    static func accessibilityText(_ state: HeartRateDisplayState) -> String {
        switch state {
        case .disconnected:
            return String(
                localized: "active_workout.heart_rate.disconnected_a11y",
                defaultValue: "Apple Watch not connected",
                comment: "VoiceOver: no Apple Watch connected during workout"
            )
        case .awaiting:
            return String(
                localized: "active_workout.heart_rate.awaiting_a11y",
                defaultValue: "Waiting for heart rate",
                comment: "VoiceOver: connected but no HR sample yet"
            )
        case .value(let bpm):
            let intBPM = Int(bpm)
            return String(
                localized: "\(intBPM) 次每分钟",
                comment: "Heart rate a11y value with full unit"
            )
        }
    }
}

#if DEBUG
// MY-1088: preview wrapper. Seeds the `activeWorkoutLargeMode` @AppStorage
// key BEFORE `ActiveWorkoutView` initializes, so its own @AppStorage read
// picks up the seeded value and the Large Mode preview drives the same
// toolbar/render path as production instead of a synthetic environment.
struct ActiveWorkoutPreview: View {
    private static let benchPresetID = "550e8400-e29b-41d4-a716-446655440001"
    private static let rowPresetID = "550e8400-e29b-41d4-a716-446655440016"

    private let container: ModelContainer
    private let seededWorkout: Workout?
    private let largeMode: Bool
    private let dockToggleVariant: WorkoutDockToggleVariant
    private let initialFocusVariant: FocusStageLayoutVariant
    private let keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy
    @State private var selectedVariant: ActiveWorkoutLayoutDemoVariant
    @State private var simulationCommand: ActiveWorkoutPreviewSimulationCommand
    @State private var simulatedKeyboardVisible: Bool

    init(
        largeMode: Bool = false,
        initialVariant: ActiveWorkoutLayoutDemoVariant = .v02GlassCockpit,
        dockToggleVariant: WorkoutDockToggleVariant = .v01SingleIconOrbToggle,
        initialFocusVariant: FocusStageLayoutVariant = .v01MinimalGiantChrono,
        initialSimulationAction: ActiveWorkoutPreviewSimulationAction = .none,
        initialKeyboardVisible: Bool = false,
        keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy = .safeAreaYielded
    ) {
        self.largeMode = largeMode
        self.dockToggleVariant = dockToggleVariant
        self.initialFocusVariant = initialFocusVariant
        self.keyboardBottomCornerStrategy = keyboardBottomCornerStrategy
        self._selectedVariant = State(initialValue: initialVariant)
        self._simulationCommand = State(
            initialValue: ActiveWorkoutPreviewSimulationCommand(
                sequence: initialSimulationAction == .none ? 0 : 1,
                action: initialSimulationAction
            )
        )
        self._simulatedKeyboardVisible = State(initialValue: initialKeyboardVisible)
        UserDefaults.standard.set(largeMode ? WorkoutDisplayMode.focus.rawValue : WorkoutDisplayMode.tiled.rawValue, forKey: "activeWorkoutDisplayMode")
        let previewContainer: ModelContainer
        do {
            previewContainer = try ModelContainerConfiguration.makeTestContainer()
        } catch {
            fatalError("Preview container unavailable: \(error)")
        }
        let context = previewContainer.mainContext
        ContentViewPreviewFixtures.seedPreviewCatalog(in: context)

        let bench: Exercise = if let preset = ExerciseSeeder.findByPresetId(Self.benchPresetID, context: context) {
            preset
        } else {
            {
                let fallback = Exercise(
                    nameEn: "Barbell Bench Press",
                    nameZh: "杠铃卧推",
                    muscleGroup: .chest,
                    equipment: .barbell,
                    primaryMuscles: ["pectoralis major"],
                    defaultWeightLow: 40,
                    defaultWeightMid: 60,
                    defaultWeightHigh: 80
                )
                context.insert(fallback)
                return fallback
            }()
        }
        let row: Exercise = if let preset = ExerciseSeeder.findByPresetId(Self.rowPresetID, context: context) {
            preset
        } else {
            {
                let fallback = Exercise(
                    nameEn: "Seated Cable Row",
                    nameZh: "坐姿绳索划船",
                    muscleGroup: .back,
                    equipment: .cable,
                    primaryMuscles: ["latissimus dorsi"],
                    defaultWeightLow: 35,
                    defaultWeightMid: 50,
                    defaultWeightHigh: 65
                )
                context.insert(fallback)
                return fallback
            }()
        }

        let workout = Workout(type: .strength, startDate: Date().addingTimeInterval(-18 * 60))
        context.insert(workout)

        let we1 = WorkoutExercise(order: 0, exercise: bench)
        we1.workout = workout
        context.insert(we1)

        let s1 = ExerciseSet(order: 0, weight: 40, reps: 12, setType: .warmup, isCompleted: true)
        s1.workoutExercise = we1
        let s2 = ExerciseSet(order: 1, weight: 60, reps: 10, setType: .working, isCompleted: true, rpe: 7)
        s2.workoutExercise = we1
        let s3 = ExerciseSet(order: 2, weight: 65, reps: 8, setType: .working, isCompleted: false)
        s3.workoutExercise = we1
        for set in [s1, s2, s3] { context.insert(set) }

        let we2 = WorkoutExercise(order: 1, exercise: row)
        we2.workout = workout
        context.insert(we2)

        let r1 = ExerciseSet(order: 0, weight: 50, reps: 10, setType: .working, isCompleted: false)
        r1.workoutExercise = we2
        let r2 = ExerciseSet(order: 1, weight: 55, reps: 10, setType: .working, isCompleted: false)
        r2.workoutExercise = we2
        for set in [r1, r2] { context.insert(set) }

        do {
            try context.save()
        } catch {
            logger.error("Preview fixture save failed")
        }

        self.container = previewContainer
        self.seededWorkout = workout
    }

    var body: some View {
        VStack(spacing: 0) {
            if !largeMode {
                previewDemoControlBar
            }
            ActiveWorkoutView(
                source: seededWorkout.map { .resume($0) } ?? .blank,
                layoutVariant: selectedVariant,
                dockToggleVariant: dockToggleVariant,
                focusStageVariant: initialFocusVariant,
                simulationCommand: simulationCommand,
                simulatedKeyboardVisible: simulatedKeyboardVisible,
                keyboardBottomCornerStrategy: keyboardBottomCornerStrategy
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .modelContainer(container)
        .designThemePreview()
    }

    private var previewDemoControlBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy(duration: 0.24)) {
                        simulatedKeyboardVisible.toggle()
                    }
                } label: {
                    Label(
                        String(
                            localized: "active_workout.preview.simulate_keyboard",
                            defaultValue: "键盘弹出",
                            comment: "Toggle simulated workout numeric keyboard in preview"
                        ),
                        systemImage: simulatedKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(simulatedKeyboardVisible ? Color.white : Color.primary)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 44, minHeight: 30)
                    .background(
                        simulatedKeyboardVisible ? Color.accentColor : Color(uiColor: .tertiarySystemFill),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                Button {
                    triggerSimulation(.rest60s)
                } label: {
                    Label(
                        String(localized: "模拟休息 60s", comment: "Simulate 60s rest timer in preview"),
                        systemImage: "timer"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 44, minHeight: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    triggerSimulation(.undoBanner)
                } label: {
                    Label(
                        String(localized: "模拟撤销提示", comment: "Simulate undo snackbar in preview"),
                        systemImage: "arrow.uturn.backward"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 44, minHeight: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button {
                    triggerSimulation(.clearFeedback)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                        .frame(width: 36, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "取消", comment: "Clear simulated feedback"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.25)
        }
    }

    private func triggerSimulation(_ action: ActiveWorkoutPreviewSimulationAction) {
        simulationCommand = ActiveWorkoutPreviewSimulationCommand(
            sequence: simulationCommand.sequence &+ 1,
            action: action
        )
    }
}

#Preview("3a-Dock-V01. 底栏 V01 · 单点图标 Toggle 圆钮 (默认)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v02GlassCockpit,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: false
    )
}

#Preview("3e-V01. 专注模式 · 极简巨字中轴台") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v01MinimalGiantChrono)
}
#endif
