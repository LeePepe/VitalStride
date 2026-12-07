// swiftlint:disable no_hardcoded_chinese
import AIService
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
    case v01CleanStream
    case v02GlassCockpit
    case v03HeroChronoTopToast
    case v04InlineSetRest

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01CleanStream: "V01"
        case .v02GlassCockpit: "V02"
        case .v03HeroChronoTopToast: "V03"
        case .v04InlineSetRest: "V04"
        }
    }

    var usesBottomFeedbackDock: Bool {
        self == .v01CleanStream || self == .v02GlassCockpit
    }

    var usesTopToastFeedback: Bool {
        self == .v03HeroChronoTopToast
    }

    var usesInlineRestFeedback: Bool {
        self == .v04InlineSetRest
    }

    var hidesSystemNavigationBarInTiledMode: Bool {
        self == .v02GlassCockpit || self == .v04InlineSetRest
    }
}

enum WorkoutDockToggleVariant: String, CaseIterable, Identifiable, Sendable {
    case v01SingleIconOrbToggle
    case v02DualIconSlidingPill
    case v03HeaderRightTogglePureDock
    case v04DetachedGlassOrbs

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01SingleIconOrbToggle: "V01"
        case .v02DualIconSlidingPill: "V02"
        case .v03HeaderRightTogglePureDock: "V03"
        case .v04DetachedGlassOrbs: "V04"
        }
    }
}

enum EmptyWorkoutStageVariant: String, CaseIterable, Identifiable, Sendable {
    case v01MinimalCenteredHint
    case v02SingleDashedSlot
    case v03CompactMusclePills
    case v04RepeatLastSessionHint

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .v01MinimalCenteredHint: "V01"
        case .v02SingleDashedSlot: "V02"
        case .v03CompactMusclePills: "V03"
        case .v04RepeatLastSessionHint: "V04"
        }
    }
}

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

private struct NoOpRestNotificationScheduler: RestNotificationScheduling {
    func scheduleRestComplete(afterSeconds seconds: TimeInterval) async {}
    func cancelPendingRestNotification() {}
}

private struct NoOpRestLiveActivityManager: RestLiveActivityManaging {
    func startActivity(totalDuration: TimeInterval, endDate: Date) async {}
    func updateActivity(endDate: Date, totalDuration: TimeInterval) async {}
    func endActivity(reason: RestLiveActivityEndReason) async {}
}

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
    // Spec 019 Stage 3c (T017/T018): sink for the substitute request's
    // `RoutingSignal`, and the retro-write target for `accepted` after the
    // user applies or cancels a suggestion.
    @Environment(\.routingSignalStore) private var signalStore
    @Environment(\.flightStore) private var flightStore
    @State private var workout: Workout?
    @State private var showingExercisePicker = false
    @State private var pickerInitialMuscleGroup: MuscleGroup?
    @State private var selectedExerciseID: PersistentIdentifier?
    @State private var isSidebarReordering = false
    @State private var draggedSidebarExerciseID: PersistentIdentifier?
    @State private var showingFinishAlert = false
    @State private var showingDiscardAlert = false
    @State private var isFinishingWorkout = false
    @State private var exerciseToReplace: WorkoutExercise?
    @State private var exerciseToSubstitute: WorkoutExercise?
    @State private var substituteManualFallback: WorkoutExercise?
    @State private var substituteSheetState: ExerciseSubstituteSheet.ViewState = .loading
    @State private var substituteLoadTask: Task<Void, Never>?
    @State private var restTimer = Self.isRunningUnderXCTest
        ? RestTimerController(
            notificationScheduler: NoOpRestNotificationScheduler(),
            liveActivityManager: NoOpRestLiveActivityManager()
        )
        : RestTimerController()
    /// MY-1420: owns the 5s undo window for set deletion. Held at view level
    /// (not per section) so one delete anywhere in the workout replaces any
    /// other pending undo — undos never stack — and so a single bottom
    /// snackbar can arbitrate against the rest timer.
    @State private var undoController = SetDeletionUndoController()
    // MY-1283: three-state HR model (T003). `hrConnectionState` reflects the
    // WatchConnectivity link driven by T001 (unpaired/unreachable → not
    // connected); `hrLastValue` + `heartRateReceivedAt` gate the `awaiting`
    // vs `value` UI transitions. When the connection state is not `.reachable`
    // we always render the disconnected state regardless of the last value.
    @State private var currentHeartRate: Double?
    @State private var heartRateReceivedAt: Date?
    @State private var hrConnectionState: WatchConnectionState = .unsupported
    // MY-1245 / TIA-1136: track custom-numeric-keyboard visibility & real-time bottom overlap
    // (`UIResponder.keyboardWillChangeFrameNotification` / `keyboardWillHideNotification`)
    // so both independent bottom `.overlay(alignment: .bottom)` layers float directly
    // above the custom numeric keyboard without squeezing ScrollView safe-area insets.
    @State private var isKeyboardVisible = false
    @State private var keyboardBottomOverlap: CGFloat = 0
    // MY-1446: VoiceOver focus moves to snackbar when it appears (replicates
    // the old SnackbarModifier's @AccessibilityFocusState behavior).
    @AccessibilityFocusState private var isBottomSnackbarFocused: Bool
    @AccessibilityFocusState private var isTopSnackbarFocused: Bool
    // MY-1446 P0-1: buffered rest-completed presentation. Extracted to a
    // testable presenter so lifecycle (buffer capture, controller clear survival,
    // undo interruption, fresh 2s countdown) can be verified deterministically.
    @State private var restCompletedPresenter = RestCompletedPresenter()
    #if !os(macOS)
    @State private var sessionManager: (any WorkoutSessionManaging)?
    @State private var watchBridgeState = ActiveWorkoutWatchBridgeState()
    @State private var receivedHRSampleCount = 0
    @State private var userMaxHeartRate: Int = HeartRateZoneCalculator.defaultFallbackMaxHR
    @State private var showingWatchConnectionGuide: Bool = WatchConnectionGuideModel.initialPresentationState
    #endif
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @Query(sort: \Exercise.nameEn) private var exerciseCatalog: [Exercise]
    @State private var displayMode: WorkoutDisplayMode = .tiled
    @State private var focusedSetID: PersistentIdentifier?
    @State private var inlineRestExerciseID: PersistentIdentifier?
    @State private var simulatedUndoActive = false

    private var legacyLayoutLarge: Bool { displayMode == .focus }
    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    @State private var startTime = Date()
    let source: WorkoutStartSource
    let layoutVariant: ActiveWorkoutLayoutDemoVariant
    let dockToggleVariant: WorkoutDockToggleVariant
    let focusStageVariant: FocusStageLayoutVariant
    let emptyStageVariant: EmptyWorkoutStageVariant
    let simulationCommand: ActiveWorkoutPreviewSimulationCommand
    let simulatedKeyboardVisible: Bool
    let keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy

    init(
        source: WorkoutStartSource = .blank,
        layoutVariant: ActiveWorkoutLayoutDemoVariant = .v02GlassCockpit,
        dockToggleVariant: WorkoutDockToggleVariant = .v01SingleIconOrbToggle,
        focusStageVariant: FocusStageLayoutVariant = .v01MinimalGiantChrono,
        emptyStageVariant: EmptyWorkoutStageVariant = .v01MinimalCenteredHint,
        simulationCommand: ActiveWorkoutPreviewSimulationCommand = ActiveWorkoutPreviewSimulationCommand(),
        simulatedKeyboardVisible: Bool = false,
        keyboardBottomCornerStrategy: KeyboardBottomCornerStrategy = .safeAreaYielded
    ) {
        self.source = source
        self.layoutVariant = layoutVariant
        self.dockToggleVariant = dockToggleVariant
        self.focusStageVariant = focusStageVariant
        self.emptyStageVariant = emptyStageVariant
        self.simulationCommand = simulationCommand
        self.simulatedKeyboardVisible = simulatedKeyboardVisible
        self.keyboardBottomCornerStrategy = keyboardBottomCornerStrategy
    }

    private var effectiveKeyboardBottomOverlap: CGFloat {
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
    }

    private func requestFinish() {
        guard !isFinishingWorkout else { return }
        showingFinishAlert = true
    }

    private var hasActiveUndo: Bool {
        undoController.pending != nil || simulatedUndoActive
    }

    private var hasTiledRest: Bool {
        displayMode != .focus && (restTimer.phase == .resting || restCompletedPresenter.isBuffered)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if displayMode != .focus || dockToggleVariant == .v03HeaderRightTogglePureDock {
                    workoutTopChrome
                }
                workoutContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .overlay(alignment: .bottom) {
                simulatedNumericKeyboardPreviewOverlay
            }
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
            .sheet(isPresented: $showingExercisePicker, onDismiss: {
                pickerInitialMuscleGroup = nil
            }) {
                if let pickerInitialMuscleGroup {
                    ExercisePickerView(initialMuscleGroup: pickerInitialMuscleGroup) { exercise in
                        addExercise(exercise)
                        showingExercisePicker = false
                    }
                } else {
                    ExercisePickerView { exercises in exercises.forEach(addExercise) }
                }
            }
            .sheet(isPresented: $isSidebarReordering) { outlineSheet }
            .sheet(item: $exerciseToReplace) { target in
                ExercisePickerView { replacement in
                    target.exercise = replacement
                    pushWatchWorkoutStateIfNeeded()
                }
            }
            .sheet(item: $substituteManualFallback) { target in
                ExercisePickerView(initialMuscleGroup: target.exercise?.muscleGroup) { replacement in
                    target.exercise = replacement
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
            .onAppear {
                displayMode = WorkoutDisplayMode.resolveInitialMode(
                    storedRawValue: UserDefaults.standard.string(forKey: "activeWorkoutDisplayMode"),
                    flightFocusDefault: flightStore?.effectiveValue(for: WorkoutFlight.focusModeDefault) ?? false
                )
                setupWorkout()
                if simulationCommand.action != .none {
                    applySimulationCommand(simulationCommand.action)
                }
            }
            .onChange(of: displayMode) { _, mode in
                UserDefaults.standard.set(mode.rawValue, forKey: "activeWorkoutDisplayMode")
            }
            .task(id: restTimer.restEndDate) { await restTimer.handleTimerTask() }
            .onChange(of: restTimer.phase) { _, phase in
                if phase == .completed {
                    HapticManager.trigger(.restCompleted)
                    restCompletedPresenter.captureCompleted()
                    if displayMode == .focus, let workout {
                        focusedSetID = WorkoutDualModeEngine.nextIncompleteStep(after: focusedSetID, in: workout)?.set.persistentModelID
                    }
                } else if phase == .resting, restCompletedPresenter.isBuffered {
                    restCompletedPresenter.dismiss()
                }
                pushWatchWorkoutStateIfNeeded()
            }
            .onChange(of: restTimer.restEndDate) { _, _ in
                pushWatchWorkoutStateIfNeeded()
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
            .onChange(of: simulationCommand) { _, command in
                applySimulationCommand(command.action)
            }
            #if !os(macOS)
            .task(id: workout?.persistentModelID) {
                await runWatchWorkoutObservers()
            }
            .task { await monitorHeartRateStaleness() }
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
                focusedSetID: $focusedSetID,
                selectedExerciseID: $selectedExerciseID,
                restTimer: restTimer,
                weightUnit: weightUnit,
                heartRateText: focusHeartRateText,
                liveHeartRateZone: liveHeartRateZone,
                maxHeartRate: focusMaxHeartRate,
                canPresentWatchGuide: canPresentWatchConnectionGuide,
                onTapHeartRateGuide: { showingWatchConnectionGuide = true },
                layoutVariant: focusStageVariant,
                onAddExercise: { showingExercisePicker = true },
                onAddSet: addFocusedSet,
                onSubstitute: { exerciseToReplace = selectedWorkoutExercise },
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
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82)) {
                                            inlineRestExerciseID = workoutExercise.persistentModelID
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
                                    onSubstitute: { exerciseToReplace = workoutExercise },
                                    onDelete: { deleteExercise(workoutExercise) },
                                    undoController: undoController
                                )
                                .id(workoutExercise.persistentModelID)

                                if layoutVariant.usesInlineRestFeedback,
                                   shouldShowInlineFeedback(for: workoutExercise, in: exercises) {
                                    inlineSetFeedbackBar
                                        .padding(.horizontal, 14)
                                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                                }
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
            emptyVariantSupplement
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, ActiveWorkoutSnackbarLayout.floatingScrollBottomClearance + effectiveKeyboardBottomOverlap)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .accessibilityIdentifier("workout_empty_structured_content")
    }

    @ViewBuilder
    private var emptyVariantSupplement: some View {
        switch emptyStageVariant {
        case .v01MinimalCenteredHint:
            EmptyView()
        case .v02SingleDashedSlot:
            Button { showingExercisePicker = true } label: {
                Label(String(localized: "添加动作", comment: "Add exercise"), systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                            .foregroundStyle(.secondary.opacity(0.55))
                    }
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
        case .v03CompactMusclePills:
            HStack(spacing: 6) {
                ForEach(MuscleGroup.allCases.prefix(6), id: \.self) { group in
                    Button(group.localizedName) {
                        pickerInitialMuscleGroup = group
                        showingExercisePicker = true
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 32)
                    .background(Color.clear.glassEffect(.regular, in: Capsule()))
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 18)
        case .v04RepeatLastSessionHint:
            Button {
                showingExercisePicker = true
            } label: {
                Label(String(localized: "沿用上次训练动作", comment: "Repeat last workout action"), systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(Color.clear.glassEffect(.regular, in: Capsule()))
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
        }
    }

    private var emptyReadinessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(
                String(localized: "active_workout.empty.ready_title", defaultValue: "开始第一个动作", comment: "Empty workout readiness card title"),
                systemImage: "figure.strengthtraining.traditional"
            )
            .font(.headline.weight(.semibold))

            Text(String(localized: "active_workout.empty.ready_subtitle", defaultValue: "选择动作后即可记录第一组训练", comment: "Empty workout readiness card subtitle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                emptySetSkeletonRow(title: String(localized: "active_workout.empty.set_one", defaultValue: "1  — kg × — reps", comment: "First empty set placeholder"))
                emptySetSkeletonRow(title: String(localized: "active_workout.empty.set_two", defaultValue: "2  — kg × — reps", comment: "Second empty set placeholder"))
            }

            Button {
                pickerInitialMuscleGroup = nil
                showingExercisePicker = true
            } label: {
                Label(
                    String(localized: "active_workout.empty.choose_library", defaultValue: "从动作库选择动作", comment: "Empty workout exercise picker CTA"),
                    systemImage: "plus"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func emptySetSkeletonRow(title: String) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .frame(width: 34, height: 28)
                .overlay {
                    Text("SET")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            Text(title)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptyMuscleQuickStartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "active_workout.empty.muscle_title", defaultValue: "按目标部位快速开始", comment: "Empty workout muscle quick start title"))
                .font(.headline.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(MuscleGroup.allCases, id: \.self) { group in
                    Button {
                        pickerInitialMuscleGroup = group
                        showingExercisePicker = true
                    } label: {
                        Text(group.localizedName)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var emptyCoreExercisesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "active_workout.empty.core_title", defaultValue: "常练核心动作一键直加", comment: "Empty workout core exercise title"))
                .font(.headline.weight(.semibold))
            if coreExercises.isEmpty {
                Text(String(localized: "active_workout.empty.core_empty", defaultValue: "动作库准备好后，可在这里快速添加常练动作", comment: "Empty workout core exercise fallback"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(coreExercises) { exercise in
                    Button {
                        addExercise(exercise)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(exercise.localizedName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 4) {
                                    Text(exercise.muscleGroup.localizedName)
                                    Text("·")
                                    Text(exercise.equipment.localizedName)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 44, height: 44)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var coreExercises: [Exercise] {
        let preferredNames = [
            "Barbell Bench Press", "Lat Pulldown", "Barbell Back Squat", "Dumbbell Shoulder Press", "Shoulder Press"
        ]
        var candidates = preferredNames.compactMap { name in exerciseCatalog.first { $0.nameEn == name } }
        candidates.append(contentsOf: exerciseCatalog)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.nameEn).inserted }.prefix(5).map { $0 }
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

    /// Preview-only custom numeric keyboard rendered at the bottom when `simulatedKeyboardVisible` is enabled.
    @ViewBuilder
    private var simulatedNumericKeyboardPreviewOverlay: some View {
        #if canImport(UIKit) && !os(macOS)
        if simulatedKeyboardVisible {
            WorkoutNumericKeyboardContentView(
                field: .weight,
                setType: .working,
                exercise: selectedWorkoutExercise?.exercise,
                recentWeightKg: 60,
                suggestedWeightKg: 65,
                suggestedReps: 8,
                theme: theme,
                cornerStrategy: keyboardBottomCornerStrategy,
                onKeyPress: { _ in },
                onLeftAction: { _ in },
                onPresetReps: { _, _ in },
                onDone: {}
            )
            .frame(height: WorkoutNumericKeyboard.intrinsicContentHeight)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("workout_simulated_keyboard_overlay")
        }
        #endif
    }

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
        HStack(spacing: dockToggleVariant == .v04DetachedGlassOrbs ? 8 : 12) {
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
        switch dockToggleVariant {
        case .v01SingleIconOrbToggle, .v02DualIconSlidingPill:
            dockGlassGroup {
                finishWorkoutButton
                modeToggleControl
                workoutOptionsMenuButton
            }
        case .v03HeaderRightTogglePureDock:
            dockGlassGroup {
                finishWorkoutButton
                workoutOptionsMenuButton
            }
        case .v04DetachedGlassOrbs:
            detachedFinishWorkoutButton
            detachedModeToggleOrb
            detachedOptionsMenuOrb
        }
    }

    @ViewBuilder
    private var detachedCircleGlassBackground: some View {
        if reduceTransparency {
            Color(uiColor: .secondarySystemGroupedBackground).clipShape(Circle())
        } else if !Self.isRunningUnderXCTest {
            Color.clear.glassEffect(.regular, in: Circle())
        } else {
            Color.clear.background(.ultraThinMaterial, in: Circle())
        }
    }

    private var detachedFinishWorkoutButton: some View {
        Button(action: requestFinish) {
            Text(String(localized: "完成", comment: "Finish workout"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 14)
                .frame(minWidth: 52, minHeight: 36)
                .background(Color.accentColor, in: Capsule())
                .padding(4)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            if reduceTransparency {
                Color(uiColor: .secondarySystemGroupedBackground).clipShape(Capsule())
            } else if !Self.isRunningUnderXCTest {
                Color.clear.glassEffect(.regular, in: Capsule())
            } else {
                Color.clear.background(.ultraThinMaterial, in: Capsule())
            }
        }
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75) }
        .disabled(isFinishingWorkout)
        .accessibilityIdentifier("workout_bottom_cockpit_left_group")
    }

    private var detachedModeToggleOrb: some View {
        Button(action: toggleDisplayMode) {
            Image(systemName: displayMode == .focus ? "square.grid.2x2" : "viewfinder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(displayMode == .focus ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 44)
                .background(
                    displayMode == .focus ? Color.accentColor.opacity(0.18) : Color.clear,
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background { detachedCircleGlassBackground }
        .overlay {
            Circle().strokeBorder(
                displayMode == .focus ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.06),
                lineWidth: 0.75
            )
        }
        .accessibilityIdentifier("workout_bottom_mode_toggle")
        .accessibilityLabel(String(localized: "切换训练模式", comment: "Toggle workout display mode"))
        .accessibilityValue(
            Text(displayMode == .focus
                ? String(localized: "专注", comment: "Focus workout mode")
                : String(localized: "平铺", comment: "Tiled workout mode"))
        )
        .sensoryFeedback(.selection, trigger: displayMode)
    }

    private var detachedOptionsMenuOrb: some View {
        Menu {
            workoutOptionsMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .background { detachedCircleGlassBackground }
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75) }
        .disabled(isFinishingWorkout)
        .accessibilityLabel(String(localized: "训练选项", comment: "Workout options"))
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
        let bottomPadding = displayMode == .focus
            ? ActiveWorkoutSnackbarLayout.addExerciseBottomPadding(
                effectiveKeyboardBottomOverlap: effectiveKeyboardBottomOverlap
            )
            : ActiveWorkoutSnackbarLayout.snackbarBottomPadding(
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
                if undoController.pending != nil {
                    undoController.undo(using: modelContext)
                    pushWatchWorkoutStateIfNeeded()
                }
                simulatedUndoActive = false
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

    private func shouldShowInlineFeedback(
        for workoutExercise: WorkoutExercise,
        in exercises: [WorkoutExercise]
    ) -> Bool {
        guard hasActiveUndo || hasTiledRest else { return false }
        let targetID = inlineRestExerciseID
            ?? selectedExerciseID
            ?? exercises.first?.persistentModelID
        return workoutExercise.persistentModelID == targetID
    }

    private var inlineSetFeedbackBar: some View {
        Group {
            if hasActiveUndo {
                undoFeedbackCapsuleContent
            } else if restTimer.phase == .resting {
                restSnackbarContent
            } else {
                restCompletedCapsuleContent
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
        }
        .accessibilityIdentifier("workout_inline_rest_bar")
    }

    private func skipRestWithAnimation() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
            restTimer.skipRest()
        }
    }

    private func applySimulationCommand(_ action: ActiveWorkoutPreviewSimulationAction) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82)) {
            switch action {
            case .none:
                break
            case .rest60s:
                simulatedUndoActive = false
                undoController.clear()
                inlineRestExerciseID = selectedExerciseID ?? sortedExercises.first?.persistentModelID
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
        switch dockToggleVariant {
        case .v01SingleIconOrbToggle, .v03HeaderRightTogglePureDock, .v04DetachedGlassOrbs:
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
        case .v02DualIconSlidingPill:
            Button(action: toggleDisplayMode) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Circle()
                        .fill(displayMode == .focus ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.9))
                        .frame(width: 32, height: 32)
                        .padding(.leading, displayMode == .focus ? 32 : 2)
                        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.78), value: displayMode)
                    HStack(spacing: 0) {
                        Image(systemName: "square.grid.2x2")
                            .foregroundStyle(displayMode == .tiled ? Color.primary : Color.secondary)
                        Spacer()
                        Image(systemName: "viewfinder")
                            .foregroundStyle(displayMode == .focus ? Color.accentColor : Color.secondary)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                }
                .frame(width: 68, height: 36)
                .padding(.vertical, 4)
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

    private var workoutTelemetryHeader: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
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
                if dockToggleVariant == .v03HeaderRightTogglePureDock {
                    modeToggleControl
                }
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
        .padding(.top, 6)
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

    // MARK: - Envelope content for ZStack-based stable height (MY-1446 P0-1)

    /// Delegates to `ActiveWorkoutSnackbarLayout.undoEnvelope` — the production
    /// helper exercised by tests. Both message text and sizing reference share
    /// `.lineLimit(2)`, so the envelope height is deterministic at any Dynamic
    /// Type size.
    @ViewBuilder
    private var undoSnackbarEnvelope: some View {
        let overrideMessage: String? = nil
        ActiveWorkoutSnackbarLayout.undoEnvelope(
            message: undoController.pending?.message ?? overrideMessage,
            undoTitle: String(
                localized: "active_workout.set_delete.undo_action",
                defaultValue: "Undo",
                comment: "Undo a set deletion snackbar action"
            ),
            messageColor: Color.primary,
            undoColor: Color.accentColor,
            theme: theme,
            undoAccessibilityLabel: String(
                localized: "active_workout.set_delete.undo_action_a11y",
                defaultValue: "Undo deletion",
                comment: "Undo set deletion a11y label"
            ),
            restEndDate: restTimer.phase == .resting ? restTimer.restEndDate : nil,
            largeMode: legacyLayoutLarge,
            onUndo: {
                undoController.undo(using: modelContext)
            }
        )
    }

    /// Always renders the rest layout structure regardless of rest timer state.
    /// Delegates to `ActiveWorkoutSnackbarLayout.restEnvelope` (the production
    /// helper exercised by tests) so the hidden sizing reference guarantees
    /// stable height across completed/resting variants.
    @ViewBuilder
    private var restSnackbarEnvelope: some View {
        ActiveWorkoutSnackbarLayout.restEnvelope(
            skipTitle: String(localized: "跳过", comment: "Skip rest button visible title"),
            neutralBackground: workoutTertiaryFill,
            skipBackground: theme.interactiveAccent,
            theme: theme,
            largeMode: legacyLayoutLarge
        ) {
            restSnackbarContent
        }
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
        guard let target = selectedWorkoutExercise else { return }
        _ = ActiveExerciseSection.insertAppendedMainSet(in: target, using: modelContext)
        pushWatchWorkoutStateIfNeeded()
    }

    private func moveSidebarExercise(
        source: Int,
        destination: Int,
        exercises: [WorkoutExercise],
        selectExercise: @escaping (WorkoutExercise) -> Void
    ) {
        guard exercises.indices.contains(source) else { return }
        let movedExercise = exercises[source]
        withAnimation(
            reduceMotion
                ? .easeInOut(duration: 0.15)
                : .spring(response: 0.28, dampingFraction: 0.82)
        ) {
            moveExercises(from: IndexSet(integer: source), to: destination)
        }
        HapticManager.trigger(.setCompleted)
        selectExercise(movedExercise)
    }

    private func moveExerciseUp(at index: Int) {
        guard index > 0 else { return }
        moveSidebarExercise(
            source: index,
            destination: index - 1,
            exercises: sortedExercises,
            selectExercise: { _ in }
        )
    }

    private func moveExerciseDown(at index: Int) {
        guard index < sortedExercises.count - 1 else { return }
        moveSidebarExercise(
            source: index,
            destination: index + 2,
            exercises: sortedExercises,
            selectExercise: { _ in }
        )
    }

    private var totalVolumeKg: Double {
        (workout?.exercises ?? []).reduce(0.0) { $0 + $1.workingVolume }
    }

    // MARK: - Actions

    #if !os(macOS)
    /// MY-1283: derive the three-state display via the pure
    /// `HeartRateStateResolver`. Kept as a thin adapter so the view code
    /// reads naturally and the resolver stays unit-testable in isolation.
    private var heartRateDisplayState: HeartRateDisplayState {
        HeartRateStateResolver.resolve(
            connection: hrConnectionState,
            lastValue: currentHeartRate,
            lastTimestamp: heartRateReceivedAt,
            now: Date(),
            freshnessLimit: HeartRateStateResolver.defaultFreshnessLimit
        )
    }

    /// Consume the realtime Watch → iPhone HR stream exposed by T001
    /// (`PhoneWorkoutSessionManager.observeLiveWorkoutHeartRate()`) instead
    /// of passively polling the local HealthKit store. Falls back to the
    /// pre-existing local anchored query for platforms / managers that
    /// don't implement the live stream (default protocol impl returns a
    /// finished stream — the `for await` loop simply exits then, and the
    /// legacy passive read below fills in).
    ///
    /// Freshness is stamped from the payload's own `timestamp`, NOT from
    /// receipt-time (`Date()`): a payload that was queued while the phone
    /// was asleep must not render as "just now" the instant it arrives.
    /// The resolver's freshness window is compared against this sample-time
    /// stamp, so an old payload immediately resolves to `.awaiting`.
    /// Coordinate the session lifecycle and all three Watch streams
    /// (`observeConnectionState`, `observeLiveWorkoutHeartRate`,
    /// `observeSetCompleted`) in a single `.task(id: workout?.persistentModelID)`
    /// scope so `sessionManager` is guaranteed to exist and be started before
    /// any stream subscribes. Eliminates the race where `.task` fired before
    /// `.onAppear { setupWorkout() }` and exited immediately with `sessionManager == nil`.
    private func runWatchWorkoutObservers() async {
        guard workout != nil, !Self.isRunningUnderXCTest else { return }
        let manager: any WorkoutSessionManaging
        if let existing = sessionManager {
            manager = existing
        } else {
            let created = healthKitService.makeWorkoutSessionManager()
            sessionManager = created
            manager = created
        }

        try? await healthKitService.requestAuthorization()
        userMaxHeartRate = healthKitService.resolveUserMaxHeartRate()
        try? await manager.startSession()
        TelemetryService.shared.trackNonisolated(
            .watchHeartRateStreamEvent(event: "session_started", sampleCount: 0)
        )
        if let diag = await manager.watchConnectivityDiagnosticsSummary(),
           let id = TelemetryIdentifier(validating: diag) {
            TelemetryService.shared.trackNonisolated(.watchConnectionChanged(state: id))
        }
        Task {
            let started = await healthKitService.startWatchAppForStrengthWorkout()
            TelemetryService.shared.trackNonisolated(
                .watchHeartRateStreamEvent(
                    event: started ? "hk_start_watch_app_success" : "hk_start_watch_app_failed",
                    sampleCount: 0
                )
            )
        }
        pushWatchWorkoutStateIfNeeded()

        async let connectionTask: Void = observeHeartRateConnection(using: manager)
        async let heartRateTask: Void = observeHeartRate(using: manager)
        async let setCompletedTask: Void = observeWatchSetCompleted(using: manager)
        _ = await (connectionTask, heartRateTask, setCompletedTask)
    }

    private func observeHeartRate(using manager: (any WorkoutSessionManaging)? = nil) async {
        let activeManager = manager ?? sessionManager
        async let liveTask: Void = observeLiveWatchHeartRate(using: activeManager)
        async let passiveTask: Void = observePassiveHealthKitHeartRate()
        _ = await (liveTask, passiveTask)
    }

    private func observeLiveWatchHeartRate(using activeManager: (any WorkoutSessionManaging)?) async {
        guard let activeManager else { return }
        let stream = await activeManager.observeLiveWorkoutHeartRate()
        await HeartRateStreamAdapter.consumeLiveHeartRate(
            stream,
            setValue: { newValue in
                currentHeartRate = newValue
                if newValue != nil {
                    receivedHRSampleCount += 1
                    if receivedHRSampleCount == 1 {
                        TelemetryService.shared.trackNonisolated(
                            .watchHeartRateStreamEvent(event: "first_sample", sampleCount: 1)
                        )
                    }
                }
            },
            setTimestamp: { heartRateReceivedAt = $0 }
        )
    }

    private func observePassiveHealthKitHeartRate() async {
        for await dataPoint in healthKitService.observeHeartRate() {
            let age = Date().timeIntervalSince(dataPoint.startDate)
            guard age <= HeartRateStateResolver.defaultFreshnessLimit else { continue }
            guard dataPoint.value.isFinite, dataPoint.value > 0, dataPoint.value <= 300 else { continue }
            currentHeartRate = dataPoint.value
            heartRateReceivedAt = dataPoint.startDate
            receivedHRSampleCount += 1
            if receivedHRSampleCount == 1 {
                TelemetryService.shared.trackNonisolated(
                    .watchHeartRateStreamEvent(event: "passive_hk_first_sample", sampleCount: 1)
                )
            }
        }
    }

    /// Track the T001 WatchConnectivity connection-state stream so the UI
    /// can drop to the honest "not connected" state when no Watch is paired
    /// or installed, while preserving fresh passive HealthKit samples across
    /// transient `.unreachable` wrist-sleep transitions.
    private func observeHeartRateConnection(using manager: (any WorkoutSessionManaging)? = nil) async {
        guard let activeManager = manager ?? sessionManager else { return }
        let stream = await activeManager.observeConnectionState()
        await HeartRateStreamAdapter.consumeConnectionState(
            stream,
            setConnection: { newState in
                let changed = hrConnectionState != newState
                hrConnectionState = newState
                if changed {
                    TelemetryService.shared.trackNonisolated(
                        .watchConnectionChanged(state: TelemetryHelpers.watchConnectionStateIdentifier(newState))
                    )
                    Task {
                        if let diag = await activeManager.watchConnectivityDiagnosticsSummary(),
                           let id = TelemetryIdentifier(validating: diag) {
                            TelemetryService.shared.trackNonisolated(.watchConnectionChanged(state: id))
                        }
                    }
                }
            },
            setValue: { currentHeartRate = $0 },
            setTimestamp: { heartRateReceivedAt = $0 }
        )
    }

    private func observeWatchSetCompleted(using manager: (any WorkoutSessionManaging)? = nil) async {
        guard let activeManager = manager ?? sessionManager else { return }
        let stream = await activeManager.observeSetCompleted()
        for await event in stream {
            handleWatchSetCompleted(event)
        }
    }

    private func handleWatchSetCompleted(_ event: SetCompletedEvent) {
        guard let workout else { return }
        if let applied = watchBridgeState.applyWatchSetCompleted(
            event,
            in: workout,
            selectedExerciseID: selectedExerciseID
        ) {
            HapticManager.trigger(.setCompleted)
            restTimer.startRest(
                duration: applied.completedSet.restDuration ?? applied.completedSet.setType.defaultRestDuration
            )
            selectedExerciseID = WorkoutDualModeEngine.activeExerciseIDAfterSetCompletion(
                in: applied.exercise,
                workout: workout
            )
            TelemetryService.shared.trackNonisolated(
                .setCompleted(exerciseName: TelemetryHelpers.exerciseIdentifier(applied.exercise.exercise))
            )
            TelemetryService.shared.trackNonisolated(
                .watchSetCompletedReceived(status: "applied")
            )
            pushWatchWorkoutStateIfNeeded()
        } else {
            TelemetryService.shared.trackNonisolated(
                .watchSetCompletedReceived(status: "ignored_not_found")
            )
        }
    }

    private func pushWatchWorkoutStateIfNeeded() {
        #if !os(macOS)
        guard let workout, let manager = sessionManager else { return }
        let activeRestEndDate: Date? = restTimer.phase == .resting ? restTimer.restEndDate : nil
        let snapshot = watchBridgeState.makeSnapshot(
            for: workout,
            selectedExerciseID: selectedExerciseID,
            startTime: startTime,
            now: Date(),
            restEndsAt: activeRestEndDate
        )
        Task {
            await manager.updateWorkoutState(snapshot)
        }
        #endif
    }

    private func monitorHeartRateStaleness() async {
        // Realtime stream should surface staleness faster than the historic
        // 120 s window. `heartRateDisplayState` already down-grades to
        // `.awaiting` after the resolver's freshness window; here we just
        // clear the held value+timestamp so stale numbers can't linger in
        // memory across a long silence. Preserves ADR-0010: no fabricated
        // values. Compared against the sample-time timestamp (not receipt
        // time) so a stalled stream can't hide behind a fresh receipt clock.
        let freshnessLimit = HeartRateStateResolver.defaultFreshnessLimit
        let checkInterval: Duration = .seconds(5)
        while !Task.isCancelled {
            try? await Task.sleep(for: checkInterval)
            if let receivedAt = heartRateReceivedAt,
               Date().timeIntervalSince(receivedAt) > freshnessLimit {
                currentHeartRate = nil
                heartRateReceivedAt = nil
                TelemetryService.shared.trackNonisolated(
                    .watchHeartRateStreamEvent(
                        event: "stale_timeout",
                        sampleCount: receivedHRSampleCount
                    )
                )
            }
        }
    }
    #endif

    private func setupWorkout() {
        guard workout == nil else { return }

        let result = WorkoutResolver.resolve(
            source: source,
            startTime: startTime,
            using: modelContext
        )
        workout = result.workout
        let ordered = (result.workout.exercises ?? []).sorted { $0.order < $1.order }
        selectedExerciseID = ordered.first(where: { ($0.sets ?? []).contains(where: { !$0.isCompleted }) })?.persistentModelID
            ?? ordered.last?.persistentModelID
        startTime = result.startTime

        if case .resume = source {
            let exerciseCount = result.workout.exercises?.count ?? 0
            let setCount = result.workout.exercises?
                .reduce(0) { $0 + ($1.sets?.count ?? 0) } ?? 0
            logger.info("Workout resumed: exerciseCount=\(exerciseCount), setCount=\(setCount)")
        }

        TelemetryService.shared.trackNonisolated(
            .workoutStarted(source: TelemetryHelpers.sourceIdentifier(source))
        )

        #if !os(macOS)
        userMaxHeartRate = healthKitService.resolveUserMaxHeartRate()
        if !Self.isRunningUnderXCTest {
            let manager = healthKitService.makeWorkoutSessionManager()
            sessionManager = manager
            pushWatchWorkoutStateIfNeeded()
        }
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

    // MARK: - Substitute flow (T013)

    private func beginSubstituteFlow(for workoutExercise: WorkoutExercise) {
        substituteLoadTask?.cancel()
        guard let exercise = workoutExercise.exercise else {
            substituteSheetState = .error(
                message: String(
                    localized: "active_workout.substitute.error_no_candidates",
                    defaultValue: "No matching alternatives found.",
                    comment: "Substitute sheet: no usable AI candidates fallback message"
                )
            )
            exerciseToSubstitute = workoutExercise
            return
        }

        let request = SubstituteRequest(
            name: exercise.localizedName,
            muscleGroup: exercise.muscleGroup,
            equipment: exercise.equipment
        )
        let currentPresetId = exercise.presetId
        let expectedMuscleGroup = exercise.muscleGroup
        let muscleGroupDisplay = exercise.muscleGroup.localizedName

        substituteSheetState = .loading
        exerciseToSubstitute = workoutExercise

        let container = modelContext.container
        substituteLoadTask = Task {
            let outcome = await loadSubstitutes(
                request: request,
                excludingPresetId: currentPresetId,
                expectedMuscleGroup: expectedMuscleGroup,
                muscleGroupDisplay: muscleGroupDisplay,
                container: container
            )
            guard !Task.isCancelled else { return }
            substituteSheetState = outcome
        }
    }

    private func applySubstitute(
        _ recommendation: ExerciseSubstituteSheet.Recommendation,
        to workoutExercise: WorkoutExercise
    ) {
        substituteLoadTask?.cancel()
        substituteLoadTask = nil
        guard let replacement = ExerciseSeeder.findByPresetId(
            recommendation.id,
            context: modelContext
        ) else {
            logger.info("substitute apply skipped: reason=missingLocalExercise")
            // Missing local exercise still means the user tried to apply the AI
            // suggestion — mark accepted=true so the signal reflects intent, not
            // whether the seeder found the row.
            signalStore?.updateLatestAccepted(kind: AICallSite.substitute.kind, accepted: true)
            exerciseToSubstitute = nil
            return
        }
        workoutExercise.exercise = replacement
        HapticManager.trigger(.exerciseAdded)
        signalStore?.updateLatestAccepted(kind: AICallSite.substitute.kind, accepted: true)
        exerciseToSubstitute = nil
        pushWatchWorkoutStateIfNeeded()
    }

    private func loadSubstitutes(
        request: SubstituteRequest,
        excludingPresetId: String?,
        expectedMuscleGroup: MuscleGroup,
        muscleGroupDisplay: String,
        container: ModelContainer
    ) async -> ExerciseSubstituteSheet.ViewState {
        let messages = SubstitutePromptBuilder.build(for: request)
        let apiKey = AIModelSettingsStore.loadSecretCached(for: AISettingsSection.apiKeyKeychainService)
        let router = AIRouterFactory.makeDefault(zhipuAPIKey: apiKey, signalSink: signalStore)

        let response: ChatResponse
        do {
            let selectedModel = UserDefaults.standard.string(forKey: "aiModel")
            response = try await router.execute(kind: AICallSite.substitute.kind, messages: messages, model: selectedModel)
        } catch {
            logger.info("substitute AI request failed: category=\(Self.errorCategory(error))")
            return .error(
                message: String(
                    localized: "active_workout.substitute.error_generic",
                    defaultValue: "Couldn't get smart suggestions right now.",
                    comment: "Substitute sheet: generic AI/network error fallback message"
                )
            )
        }

        let suggestions: [SubstituteSuggestion]
        do {
            suggestions = try SubstituteSuggestion.parse(
                from: response.content,
                excluding: excludingPresetId
            )
        } catch {
            logger.info("substitute parse failed: category=invalidJSON")
            return .error(
                message: String(
                    localized: "active_workout.substitute.error_generic",
                    defaultValue: "Couldn't get smart suggestions right now.",
                    comment: "Substitute sheet: generic AI/network error fallback message"
                )
            )
        }

        let recommendations = await resolveRecommendations(
            suggestions: suggestions,
            expectedMuscleGroup: expectedMuscleGroup,
            muscleGroupDisplay: muscleGroupDisplay,
            container: container
        )
        logger.info("substitute resolved: candidates=\(recommendations.count)")

        guard !recommendations.isEmpty else {
            return .error(
                message: String(
                    localized: "active_workout.substitute.error_no_candidates",
                    defaultValue: "No matching alternatives found.",
                    comment: "Substitute sheet: no usable AI candidates fallback message"
                )
            )
        }
        return .results(recommendations)
    }

    private func resolveRecommendations(
        suggestions: [SubstituteSuggestion],
        expectedMuscleGroup: MuscleGroup,
        muscleGroupDisplay: String,
        container: ModelContainer
    ) async -> [ExerciseSubstituteSheet.Recommendation] {
        await Task.detached { @Sendable in
            let context = ModelContext(container)
            var results: [ExerciseSubstituteSheet.Recommendation] = []
            var seenIds: Set<String> = []
            for suggestion in suggestions {
                guard !seenIds.contains(suggestion.exerciseId) else { continue }
                guard let exercise = ExerciseSeeder.findByPresetId(
                    suggestion.exerciseId,
                    context: context
                ) else { continue }
                guard SubstituteRecommendationFilter.acceptsSameMuscleGroup(
                    exerciseMuscleGroup: exercise.muscleGroup,
                    expected: expectedMuscleGroup
                ) else {
                    logger.info(
                        "substitute rejected: reason=muscleGroupMismatch presetId=\(suggestion.exerciseId, privacy: .public)"
                    )
                    continue
                }
                seenIds.insert(suggestion.exerciseId)
                results.append(
                    ExerciseSubstituteSheet.Recommendation(
                        id: suggestion.exerciseId,
                        name: exercise.localizedName,
                        muscleGroup: muscleGroupDisplay,
                        reason: suggestion.reason
                    )
                )
            }
            return results
        }.value
    }

    private static func errorCategory(_ error: Error) -> String {
        if let aiError = error as? AIServiceError {
            switch aiError {
            case .noProviderAvailable: return "noProviderAvailable"
            case .networkError: return "networkError"
            case .httpError(let statusCode): return "httpError(\(statusCode))"
            case .missingAPIKey: return "missingAPIKey"
            case .responseParsingFailed: return "responseParsingFailed"
            case .streamingInterrupted: return "streamingInterrupted"
            }
        }
        if error is SubstituteParseError { return "invalidJSON" }
        return "unknown"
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
        restTimer.cancelRestForWorkoutEnd()
        // MY-1420: an undo pending at finish would try to reinsert into a
        // workout that is already closed out — close the window instead.
        undoController.clear()
        let finishDate = Date()
        workout.finish(at: finishDate)
        HapticManager.trigger(.workoutFinished)
        // MY-1088: pre-existing behavior, tracked separately from this issue.
        // swiftlint:disable:next silent_model_save
        try? modelContext.save()

        let exerciseCount = workout.exercises?.count ?? 0
        let setCount = workout.exercises?.reduce(0) { $0 + ($1.sets?.count ?? 0) } ?? 0
        let durationSeconds = Int(finishDate.timeIntervalSince(startTime))
        TelemetryService.shared.trackNonisolated(.workoutCompleted(
            durationSeconds: max(0, durationSeconds),
            exerciseCount: exerciseCount,
            setCount: setCount
        ))

        #if !os(macOS)
        pushWatchWorkoutStateIfNeeded()
        if workout.healthKitUUID != nil {
            dismiss()
            return
        }
        let manager = sessionManager
        let service = healthKitService
        let workoutStartDate = startTime
        let workoutEndDate = workout.endDate ?? finishDate
        let sampleCount = receivedHRSampleCount
        Task { @MainActor in
            if workout.healthKitUUID != nil {
                dismiss()
                return
            }
            TelemetryService.shared.trackNonisolated(
                .watchHeartRateStreamEvent(event: "session_ended", sampleCount: sampleCount)
            )
            let sessionUUID = await manager?.endSession(save: true)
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
            dismiss()
        }
        return
        #else
        dismiss()
        #endif
    }

    private func discardWorkout() {
        guard !isFinishingWorkout else { return }
        restTimer.cancelRestForWorkoutEnd()
        // MY-1420: same reasoning as `finishWorkout` — the workout the
        // snapshot belongs to is about to be deleted.
        undoController.clear()
        #if !os(macOS)
        if let manager = sessionManager {
            Task { await manager.endSession(save: false) }
        }
        #endif
        if let workout {
            modelContext.delete(workout)
            // MY-1088: pre-existing behavior, tracked separately.
            // swiftlint:disable:next silent_model_save
            try? modelContext.save()
        }
        TelemetryService.shared.trackNonisolated(.workoutDiscarded)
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
        restEndsAt: Date? = nil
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
            restEndsAt: restEndsAt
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

private struct FABButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.9 : 1.0))
            .animation(
                reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.6),
                value: configuration.isPressed
            )
    }
}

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
        // swiftlint:disable:next force_try
        let previewContainer = try! ModelContainerConfiguration.makeTestContainer()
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
            Picker(
                String(localized: "训练页布局方案", comment: "Active workout layout variant picker"),
                selection: $selectedVariant
            ) {
                ForEach(ActiveWorkoutLayoutDemoVariant.allCases) { variant in
                    Text(variant.shortCode).tag(variant)
                }
            }
            .pickerStyle(.segmented)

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
        initialVariant: .v01CleanStream,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: false
    )
}

#Preview("3b-Dock-V02. 底栏 V02 · 双图标滑动微胶囊") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v02GlassCockpit,
        dockToggleVariant: .v02DualIconSlidingPill
    )
}

#Preview("3c-Dock-V03. 底栏 V03 · 顶栏模式切换 + 底栏极简双键") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v03HeroChronoTopToast,
        dockToggleVariant: .v03HeaderRightTogglePureDock
    )
}

#Preview("3d-Dock-V04. 底栏 V04 · 分离式独立玻璃圆钮群") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v04InlineSetRest,
        dockToggleVariant: .v04DetachedGlassOrbs
    )
}

#Preview("3e-V01. 专注模式 · 极简巨字中轴台") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v01MinimalGiantChrono)
}

#Preview("3e-V02. 专注模式 · 双层 Liquid Glass 驾驶舱") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v02DualGlassCockpit)
}

#Preview("3e-V03. 专注模式 · 动态圆环 + 双栏触控台") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v03KineticRingSplit)
}

#Preview("3e-V04. 专注模式 · 瑞士网格全屏表盘") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v04SwissEditorialDial)
}