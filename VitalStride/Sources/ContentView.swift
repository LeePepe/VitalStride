// swiftlint:disable no_hardcoded_chinese
// MY-1269: Chinese string values are the xcstrings *source keys* that get
// resolved through Localizable.xcstrings via String(localized:) — that is the
// intended flow, not a hardcoded literal. Rule stays silenced at file scope
// until we migrate to ASCII key IDs (tracked in the follow-up i18n sub-issue).
import DesignKit
import HealthKitService
import SwiftData
import SwiftUI
import TelemetryKit
import VitalModels

enum AppTab: Hashable {
    // swiftlint:disable:next identifier_name
    case overview, workout, data, ai, settings
}

@Observable
final class AppNavigation {
    var selectedTab = AppTab.overview
    /// Set by `CrashRecoveryModifier` when the user chooses "恢复训练".
    /// `WorkoutListView` observes this, opens `ActiveWorkoutView` in resume
    /// mode, and clears it back to `nil`.
    var crashRecoveryResume: Workout?
    var showWorkoutLoadProgression = false
    var showStepsBodySettings = false

    init(selectedTab: AppTab = .overview) {
        self.selectedTab = selectedTab
    }
}

struct ContentView: View {
    static let visibleTabs: [AppTab] = [.overview, .workout, .settings]

    @State private var navigation: AppNavigation
    @State private var showingStartOptions = false
    @State private var showingActiveWorkout = false
    @State private var pendingSource: WorkoutStartSource?

    init(initialTab: AppTab = .overview) {
        self._navigation = State(initialValue: AppNavigation(selectedTab: initialTab))
    }

    private func bottomNavigationBar(selectedTab: Binding<AppTab>) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                bottomTabButton(
                    title: String(localized: "今日总结", comment: "Overview tab title"),
                    systemImage: "sparkles.rectangle.stack.fill",
                    tab: .overview,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "历史", comment: "History tab title"),
                    systemImage: "calendar.badge.clock",
                    tab: .workout,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "设置", comment: "Settings tab title"),
                    systemImage: "gearshape.fill",
                    tab: .settings,
                    selection: selectedTab
                )
            }
            .padding(5)
            .background(Color.clear.glassEffect(.regular, in: Capsule()))
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
            .accessibilityIdentifier("content_bottom_tab_bar")

            Spacer(minLength: 0)

            if selectedTab.wrappedValue == .overview || selectedTab.wrappedValue == .workout {
                Button {
                    showingStartOptions = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.bold))
                        .frame(width: 48, height: 48)
                        .foregroundStyle(Color.primary)
                        .background(Color.clear.glassEffect(.regular, in: Circle()))
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "开始训练", comment: "Start workout"))
                .accessibilityIdentifier("content_start_workout_orb")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.clear)
    }

    private func bottomTabButton(
        title: String,
        systemImage: String,
        tab: AppTab,
        selection: Binding<AppTab>
    ) -> some View {
        Button {
            selection.wrappedValue = tab
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .frame(minWidth: 76, minHeight: 40, maxHeight: 40)
                .foregroundStyle(selection.wrappedValue == tab ? Color.accentColor : Color.secondary)
                .background(
                    selection.wrappedValue == tab
                        ? Color.accentColor.opacity(0.12)
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selection.wrappedValue == tab
                            ? String(localized: "已选择", comment: "Selected tab")
                            : "")
    }

    var body: some View {
        @Bindable var nav = navigation
        TabView(selection: $nav.selectedTab) {
            Tab(String(localized: "今日总结", comment: "Overview tab title"), systemImage: "sparkles.rectangle.stack.fill", value: .overview) {
                OverviewView()
            }
            .accessibilityLabel(String(localized: "今日总结", comment: "Overview tab a11y label"))

            Tab(String(localized: "历史", comment: "History tab title"), systemImage: "calendar.badge.clock", value: .workout) {
                WorkoutListView()
            }
            .accessibilityLabel(String(localized: "历史", comment: "History tab a11y label"))

            Tab(String(localized: "设置", comment: "Settings tab title"), systemImage: "gearshape.fill", value: .settings) {
                SettingsView()
            }
            .accessibilityLabel(String(localized: "设置", comment: "Settings tab a11y label"))
        }
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomNavigationBar(selectedTab: $nav.selectedTab)
        }
        .environment(navigation)
        .detectsCrashRecovery(navigation: navigation)
        .onChange(of: nav.selectedTab) { _, newTab in
            TelemetryService.shared.trackNonisolated(
                .tabSwitched(tab: TelemetryHelpers.tabIdentifier(newTab))
            )
        }
        .sheet(isPresented: $showingStartOptions, onDismiss: {
            if pendingSource != nil { showingActiveWorkout = true }
        }) {
            StartWorkoutView { source in
                pendingSource = source
                showingStartOptions = false
            }
        }
        #if canImport(UIKit) && !os(macOS)
        .fullScreenCover(isPresented: $showingActiveWorkout, onDismiss: {
            pendingSource = nil
        }) {
            ActiveWorkoutView(source: pendingSource ?? .blank)
        }
        #else
        .sheet(isPresented: $showingActiveWorkout, onDismiss: {
            pendingSource = nil
        }) {
            ActiveWorkoutView(source: pendingSource ?? .blank)
        }
        #endif
    }
}

// MARK: - Unified Full-Flow Xcode Previews (1–6)

@MainActor
enum ContentViewPreviewFixtures {
    static let referenceDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01T00:00:00Z
    private static let benchPresetID = "550e8400-e29b-41d4-a716-446655440001"
    private static let latPulldownPresetID = "550e8400-e29b-41d4-a716-446655440015"
    private static let squatPresetID = "550e8400-e29b-41d4-a716-446655440030"
    private static let bandCurlPresetID = "bb6fc1a3-3e20-557f-99ff-60748b8e9e4e"
    private static let bandBenchPresetID = "85b5e236-656e-510d-9eb1-754f32a2e6b8"

    static let sampleHealthKitWorkouts: [HealthWorkoutRecord] = [
        HealthWorkoutRecord(
            id: UUID(),
            activityTypeRawValue: 37, // running
            duration: 45 * 60,
            totalEnergyBurned: 420,
            totalDistance: 8000,
            startDate: referenceDate.addingTimeInterval(-2 * 3600),
            endDate: referenceDate.addingTimeInterval(-2 * 3600 + 45 * 60),
            sourceName: "Apple Watch",
            averageHeartRate: 142,
            sourceDeviceKind: .appleWatch,
            isUserEntered: false
        ),
        HealthWorkoutRecord(
            id: UUID(),
            activityTypeRawValue: 52, // walking
            duration: 25 * 60,
            totalEnergyBurned: 90,
            totalDistance: 2200,
            startDate: referenceDate.addingTimeInterval(-6 * 3600),
            endDate: referenceDate.addingTimeInterval(-6 * 3600 + 25 * 60),
            sourceName: "iPhone",
            averageHeartRate: 108,
            sourceDeviceKind: .iPhone,
            isUserEntered: false
        ),
    ]

    static func seedPreviewCatalog(in context: ModelContext) {
        let suiteName = "com.vitalstride.preview.\(UUID().uuidString)"
        // swiftlint:disable:next force_unwrapping
        let previewDefaults = UserDefaults(suiteName: suiteName)!
        defer { previewDefaults.removePersistentDomain(forName: suiteName) }
        ExerciseSeeder.seedIfNeeded(context: context, userDefaults: previewDefaults)
    }

    private static func resolveOrInsertExercise(
        presetID: String,
        nameEn: String,
        nameZh: String,
        muscleGroup: MuscleGroup,
        equipment: Equipment,
        primaryMuscles: [String],
        in context: ModelContext
    ) -> Exercise {
        if let preset = ExerciseSeeder.findByPresetId(presetID, context: context) {
            return preset
        }
        let fallback = Exercise(
            nameEn: nameEn,
            nameZh: nameZh,
            muscleGroup: muscleGroup,
            equipment: equipment,
            primaryMuscles: primaryMuscles,
            presetId: presetID
        )
        context.insert(fallback)
        return fallback
    }

    private static func seedSampleCompletedWorkouts(in context: ModelContext) {
        let bench = resolveOrInsertExercise(
            presetID: benchPresetID,
            nameEn: "Barbell Bench Press",
            nameZh: "杠铃卧推",
            muscleGroup: .chest,
            equipment: .barbell,
            primaryMuscles: ["pectoralis major"],
            in: context
        )
        let latPulldown = resolveOrInsertExercise(
            presetID: latPulldownPresetID,
            nameEn: "Lat Pulldown",
            nameZh: "高位下拉",
            muscleGroup: .back,
            equipment: .cable,
            primaryMuscles: ["latissimus dorsi"],
            in: context
        )
        let squat = resolveOrInsertExercise(
            presetID: squatPresetID,
            nameEn: "Barbell Back Squat",
            nameZh: "杠铃深蹲",
            muscleGroup: .legs,
            equipment: .barbell,
            primaryMuscles: ["quadriceps"],
            in: context
        )
        let bandCurl = resolveOrInsertExercise(
            presetID: bandCurlPresetID,
            nameEn: "Band Alternating Biceps Curl",
            nameZh: "弹力带交替二头肌弯举",
            muscleGroup: .arms,
            equipment: .band,
            primaryMuscles: ["biceps brachii"],
            in: context
        )
        let bandBench = resolveOrInsertExercise(
            presetID: bandBenchPresetID,
            nameEn: "Band Bench Press",
            nameZh: "弹力带卧推",
            muscleGroup: .chest,
            equipment: .band,
            primaryMuscles: ["pectoralis major"],
            in: context
        )

        let sessionSpecs: [(offsetHours: TimeInterval, calories: Double, items: [(Exercise, Double, Int)])] = [
            (-72, 310, [(bench, 60, 10), (squat, 80, 8), (bandBench, 25, 12)]),
            (-36, 295, [(latPulldown, 50, 12), (bandBench, 25, 12)]),
            (-1, 340, [(bench, 65, 8), (latPulldown, 52.5, 10), (bandCurl, 15, 15)]),
        ]

        for spec in sessionSpecs {
            let start = referenceDate.addingTimeInterval(spec.offsetHours * 3600)
            let workout = Workout(
                type: .strength,
                startDate: start,
                endDate: start.addingTimeInterval(52 * 60),
                totalCalories: spec.calories,
                source: .recorded
            )
            context.insert(workout)

            for (order, item) in spec.items.enumerated() {
                let workoutExercise = WorkoutExercise(order: order, exercise: item.0)
                workoutExercise.workout = workout
                context.insert(workoutExercise)

                let workingSet = ExerciseSet(
                    order: 0,
                    weight: item.1,
                    reps: item.2,
                    setType: .working,
                    isCompleted: true
                )
                workingSet.workoutExercise = workoutExercise
                context.insert(workingSet)
            }
        }

        do {
            try context.save()
        } catch {
            assertionFailure("Preview container seed failed: \(error)")
        }
    }

    static func makeSeededAppContainer() -> ModelContainer {
        // swiftlint:disable:next force_try
        let container = try! ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext
        seedPreviewCatalog(in: context)
        seedSampleCompletedWorkouts(in: context)
        return container
    }

    static func makeSeededPickerContainer() -> ModelContainer {
        // swiftlint:disable:next force_try
        let container = try! ModelContainerConfiguration.makeTestContainer()
        let context = container.mainContext
        seedPreviewCatalog(in: context)
        seedSampleCompletedWorkouts(in: context)
        return container
    }
}

#Preview("1. VitalStride · 双 Tab 完整体验") {
    ContentView()
        .environment(\.workoutListSnapshotMode, .populated)
        .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}

#Preview("2a. Tab 1 训练列表 · 混合数据 (Light)") {
    WorkoutListPreviewFixture(scenario: .mixed)
        .designThemePreview()
}

#Preview("2b. Tab 1 训练列表 · 混合数据 (Dark)") {
    WorkoutListPreviewFixture(scenario: .mixed)
        .preferredColorScheme(.dark)
        .designThemePreview()
}

#Preview("3f-Empty-V01 · 极简居中提示") {
    ActiveWorkoutView(source: .blank, emptyStageVariant: .v01MinimalCenteredHint)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}

#Preview("3f-Empty-V02 · 单张虚线槽位") {
    ActiveWorkoutView(source: .blank, emptyStageVariant: .v02SingleDashedSlot)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}

#Preview("3f-Empty-V03 · 部位微胶囊") {
    ActiveWorkoutView(source: .blank, emptyStageVariant: .v03CompactMusclePills)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}

#Preview("3f-Empty-V04 · 沿用上次训练") {
    ActiveWorkoutView(source: .blank, emptyStageVariant: .v04RepeatLastSessionHint)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}

#Preview("3a. 训练页 Demo V01 · 双层独立悬浮底栏 (键盘收起 + 休息条)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: false
    )
}

#Preview("3a-Keyboard. 训练页 Demo V01 · 键盘上方双层独立悬浮 (0px 跳动)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: true
    )
}

#Preview("3b. 训练页 Demo V02 · Liquid Glass 灵动胶囊顶栏") {
    ActiveWorkoutPreview(largeMode: false, initialVariant: .v02GlassCockpit)
}

#Preview("3c. 训练页 Demo V03 · 大字计时顶栏 + 顶部休息胶囊") {
    ActiveWorkoutPreview(largeMode: false, initialVariant: .v03HeroChronoTopToast)
}

#Preview("3d. 训练页 Demo V04 · 行内内联休息条 (零底部弹窗)") {
    ActiveWorkoutPreview(largeMode: false, initialVariant: .v04InlineSetRest)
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

#Preview("4a. 动作选择 · Liquid Glass 底栏 + 悬浮索引 (Light)") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .designThemePreview()
}

#Preview("4b. 动作选择 · Liquid Glass 底栏 + 悬浮索引 (Dark)") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        layoutVariant: .v02TopUnifiedMenuContextualDock,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .preferredColorScheme(.dark)
    .designThemePreview()
}

#Preview("4c. 动作选择 · 纯净双层玻璃") {
    ExercisePickerView(
        initialSelectedPresetIDs: [],
        layoutVariant: .v03PureTranslucentDualGlass,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .designThemePreview()
}

#Preview("4d. 动作选择 · 窄轨分体圆钮") {
    ExercisePickerView(
        initialSelectedPresetIDs: [],
        layoutVariant: .v04SlimRailSplitBottomOrb,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .preferredColorScheme(.dark)
    .designThemePreview()
}

#if canImport(UIKit) && !os(macOS)
#Preview("5. 训练键盘 · 重量输入 (Working Set)") {
    VStack(spacing: 0) {
        Spacer()
        WorkoutNumericKeyboardContentView(
            field: .weight,
            setType: .working,
            exercise: nil,
            recentWeightKg: 40,
            suggestedWeightKg: 42.5,
            suggestedReps: 8,
            theme: Theme(seed: .teal, neutral: .slate, isDark: false),
            onKeyPress: { _ in },
            onLeftAction: { _ in },
            onPresetReps: { _, _ in },
            onDone: {}
        )
        .frame(height: 300)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
}
#endif

#Preview("6. Tab 2 · 设置页 (Settings)") {
    ContentView(initialTab: .settings)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}
