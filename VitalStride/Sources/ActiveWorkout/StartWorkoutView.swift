// MY-1090 precedent: pre-existing `no_hardcoded_chinese` literals (row
// labels, section headers) predate the `--strict` SwiftLint hook and stay
// silenced at file scope until the shared i18n cleanup. No semantic change.
// swiftlint:disable no_hardcoded_chinese
import DesignKit
import os
import SwiftData
import SwiftUI
import VitalModels

private let startWorkoutLogger = Logger(subsystem: "com.vitalstride", category: "StartWorkout")

enum WorkoutStartSource {
    case blank
    case fromWorkout(Workout)
    case fromTemplate(WorkoutTemplate)
    case resume(Workout)
}

@MainActor
struct StartWorkoutReloadResult {
    let recentWorkouts: [Workout]
    let templates: [WorkoutTemplate]

    static let recentWorkoutFetchLimit = 5

    static func fetchFromContext(_ modelContext: ModelContext) throws -> StartWorkoutReloadResult {
        modelContext.processPendingChanges()
        var workoutDescriptor = FetchDescriptor<Workout>(
            predicate: #Predicate<Workout> { $0.endDate != nil },
            sortBy: [SortDescriptor(\.startDate, order: .reverse)]
        )
        workoutDescriptor.fetchLimit = recentWorkoutFetchLimit

        let templateDescriptor = FetchDescriptor<WorkoutTemplate>(
            sortBy: [SortDescriptor(\.name)]
        )
        let workouts = try modelContext.fetch(workoutDescriptor)
        let templates = try modelContext.fetch(templateDescriptor)
        return StartWorkoutReloadResult(recentWorkouts: workouts, templates: templates)
    }
}

@MainActor
struct StartWorkoutRetryState {
    private(set) var retryCount: Int = 0
    private(set) var hasRecoveredFromError: Bool = false
    private(set) var reloadFailed: Bool = false
    private(set) var reloadedResult: StartWorkoutReloadResult?

    func effectiveMode(
        environmentMode: WorkoutListSnapshotMode,
        hasLiveQueryError: Bool = false
    ) -> WorkoutListSnapshotMode {
        if environmentMode == .loading {
            return .loading
        }
        if reloadFailed {
            return .error
        }
        if environmentMode == .error || hasLiveQueryError {
            return hasRecoveredFromError ? .live : .error
        }
        return environmentMode
    }

    func shouldUseReloadedFallback(
        environmentMode: WorkoutListSnapshotMode,
        hasLiveQueryError: Bool = false
    ) -> Bool {
        !reloadFailed
            && hasRecoveredFromError
            && (environmentMode == .error || hasLiveQueryError)
    }

    func resolvedWorkouts(
        liveWorkouts: [Workout],
        environmentMode: WorkoutListSnapshotMode,
        hasLiveQueryError: Bool = false
    ) -> [Workout] {
        if shouldUseReloadedFallback(
            environmentMode: environmentMode,
            hasLiveQueryError: hasLiveQueryError
        ), let reloadedResult {
            return reloadedResult.recentWorkouts
        }
        return Array(liveWorkouts.prefix(StartWorkoutReloadResult.recentWorkoutFetchLimit))
    }

    func resolvedTemplates(
        liveTemplates: [WorkoutTemplate],
        environmentMode: WorkoutListSnapshotMode,
        hasLiveQueryError: Bool = false
    ) -> [WorkoutTemplate] {
        if shouldUseReloadedFallback(
            environmentMode: environmentMode,
            hasLiveQueryError: hasLiveQueryError
        ), let reloadedResult {
            return reloadedResult.templates
        }
        return liveTemplates
    }

    @discardableResult
    mutating func performReload(
        using modelContext: ModelContext,
        loader: @MainActor (ModelContext) throws -> StartWorkoutReloadResult = StartWorkoutReloadResult.fetchFromContext
    ) -> Bool {
        retryCount &+= 1
        do {
            let fetched = try loader(modelContext)
            reloadedResult = fetched
            reloadFailed = false
            hasRecoveredFromError = true
            return true
        } catch {
            startWorkoutLogger.error(
                "Failed to reload start-workout options: \(error.localizedDescription, privacy: .private)"
            )
            reloadFailed = true
            hasRecoveredFromError = false
            reloadedResult = nil
            return false
        }
    }

    mutating func syncEnvironmentMode(
        _ environmentMode: WorkoutListSnapshotMode,
        hasLiveQueryError: Bool = false
    ) {
        if environmentMode != .error && !hasLiveQueryError {
            hasRecoveredFromError = false
            if !reloadFailed {
                reloadedResult = nil
            }
        }
    }
}

struct StartWorkoutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.theme) private var theme
    @Environment(\.workoutListSnapshotMode) private var snapshotMode
    @Query(
        filter: #Predicate<Workout> { $0.endDate != nil },
        sort: \Workout.startDate,
        order: .reverse
    ) private var recentWorkouts: [Workout]
    @Query(sort: \WorkoutTemplate.name) private var templates: [WorkoutTemplate]
    @State private var retryState = StartWorkoutRetryState()
    let injectedQueryError: (any Error)?
    let onReload: @MainActor (ModelContext) throws -> StartWorkoutReloadResult
    let onStart: (WorkoutStartSource) -> Void

    init(
        injectedQueryError: (any Error)? = nil,
        onReload: @escaping @MainActor (ModelContext) throws -> StartWorkoutReloadResult = StartWorkoutReloadResult.fetchFromContext,
        onStart: @escaping (WorkoutStartSource) -> Void
    ) {
        self.injectedQueryError = injectedQueryError
        self.onReload = onReload
        self.onStart = onStart
    }

    private var hasLiveQueryError: Bool {
        _recentWorkouts.fetchError != nil || _templates.fetchError != nil || injectedQueryError != nil
    }

    var body: some View {
        let effectiveMode = retryState.effectiveMode(
            environmentMode: snapshotMode,
            hasLiveQueryError: hasLiveQueryError
        )
        let displayedWorkouts = retryState.resolvedWorkouts(
            liveWorkouts: recentWorkouts,
            environmentMode: snapshotMode,
            hasLiveQueryError: hasLiveQueryError
        )
        let displayedTemplates = retryState.resolvedTemplates(
            liveTemplates: templates,
            environmentMode: snapshotMode,
            hasLiveQueryError: hasLiveQueryError
        )
        Group {
            if effectiveMode == .loading {
            DesignStateView(
                .loading,
                title: String(localized: "正在加载训练", comment: "Start workout loading title"),
                message: String(localized: "正在准备训练选项。", comment: "Start workout loading message")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)
            } else if effectiveMode == .error {
            DesignStateView(
                .error,
                title: String(localized: "训练选项加载失败", comment: "Start workout error title"),
                message: String(localized: "请稍后重试。", comment: "Start workout error message"),
                actionTitle: String(localized: "重试", comment: "Start workout retry button"),
                action: performRetry
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)
            } else {
            NavigationStack {
            List {
                Section {
                    Button {
                        dismiss()
                        onStart(.blank)
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(String(localized: "空白训练", comment: ""))
                                    .font(.body)
                                Text(String(localized: "从零开始，逐个添加动作", comment: ""))
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryForeground)
                            }
                        } icon: {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .padding(12)
                        .designSurface(style: .solid, cornerRadius: 16)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                if !displayedWorkouts.isEmpty {
                    Section(String(localized: "从历史复制", comment: "")) {
                        ForEach(displayedWorkouts) { workout in
                            Button {
                                dismiss()
                                onStart(.fromWorkout(workout))
                            } label: {
                                HistoryWorkoutRow(workout: workout)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(12)
                                    .designSurface(style: .solid, cornerRadius: 16)
                            }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                }

                if !displayedTemplates.isEmpty {
                    Section(String(localized: "从模板开始", comment: "")) {
                        ForEach(displayedTemplates) { template in
                            Button {
                                dismiss()
                                onStart(.fromTemplate(template))
                            } label: {
                                TemplateRow(template: template, reloadToken: retryState.retryCount)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(12)
                                    .designSurface(style: .solid, cornerRadius: 16)
                            }
                            .buttonStyle(.plain)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.canvas)
            .navigationTitle(String(localized: "开始训练", comment: "Nav title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "取消", comment: "")) { dismiss() }
                }
            }
            }
            }
        }
        .onChange(of: snapshotMode) { _, updatedMode in
            retryState.syncEnvironmentMode(updatedMode, hasLiveQueryError: hasLiveQueryError)
        }
        .onChange(of: hasLiveQueryError) { _, updatedQueryError in
            retryState.syncEnvironmentMode(snapshotMode, hasLiveQueryError: updatedQueryError)
        }
    }

    private func performRetry() {
        _ = retryState.performReload(using: modelContext, loader: onReload)
    }
}

private struct HistoryWorkoutRow: View {
    @Environment(\.theme) private var theme
    let workout: Workout

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(workout.startDate, style: .date)
                .font(.body)
            let exerciseNames = (workout.exercises ?? [])
                .sorted { $0.order < $1.order }
                .compactMap { $0.exercise?.localizedName }
            if !exerciseNames.isEmpty {
                Text(exerciseNames.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForeground)
                    .lineLimit(1)
            }
        }
    }
}

private struct TemplateRow: View {
    private struct ReloadKey: Equatable {
        let id: PersistentIdentifier
        let reloadToken: Int
    }

    @Environment(\.theme) private var theme
    let template: WorkoutTemplate
    var reloadToken: Int = 0
    @Environment(\.modelContext) private var modelContext
    @State private var historicalAverage: TimeInterval?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(template.name)
                .font(.body)
            HStack(spacing: 4) {
                Text(String(localized: "\(exerciseCount) 个动作", comment: "Exercise count label"))
                    .font(TypeScale.num)
                Text(verbatim: "·")
                durationText
            }
            .font(.caption)
            .foregroundStyle(theme.secondaryForeground)
        }
        .task(id: ReloadKey(id: template.persistentModelID, reloadToken: reloadToken)) {
            historicalAverage = Self.computeHistoricalAverage(
                for: template,
                in: modelContext
            )
        }
    }

    private var exerciseCount: Int {
        template.exercises?.count ?? 0
    }

    private var durationText: Text {
        let seconds = template.estimatedDuration(historicalAverage: historicalAverage)
        guard seconds > 0 else {
            return Text(verbatim: "—")
        }
        let minutes = Int((seconds / 60).rounded())
        return Text(String(localized: "约 \(minutes) 分钟"))
    }

    /// Bounded lookup of recent finished workouts whose exercise set matches
    /// this template's exercise set. Returns the mean duration of up to
    /// `maxMatchedWorkouts` most-recent matches, or `nil` when there is no
    /// signal yet.
    ///
    /// The query stays in the app target on purpose: `VitalModels` remains
    /// query-free (Constitution III), and the pure `estimatedDuration`
    /// function receives the average as a plain parameter.
    private static func computeHistoricalAverage(
        for template: WorkoutTemplate,
        in context: ModelContext
    ) -> TimeInterval? {
        let templateExerciseIDs = Set(
            (template.exercises ?? []).compactMap { $0.exercise?.persistentModelID }
        )
        guard !templateExerciseIDs.isEmpty else { return nil }

        var descriptor = FetchDescriptor<Workout>(
            predicate: #Predicate<Workout> { $0.endDate != nil },
            sortBy: [SortDescriptor(\.startDate, order: .reverse)]
        )
        descriptor.fetchLimit = recentWorkoutScanLimit
        descriptor.relationshipKeyPathsForPrefetching = [\.exercises]

        guard let recent = try? context.fetch(descriptor) else { return nil }

        let matched = recent.lazy
            .filter { workout in
                let ids = Set((workout.exercises ?? []).compactMap { $0.exercise?.persistentModelID })
                return ids == templateExerciseIDs
            }
            .prefix(maxMatchedWorkouts)

        let durations = matched.compactMap { workout -> TimeInterval? in
            guard let endDate = workout.endDate else { return nil }
            let interval = endDate.timeIntervalSince(workout.startDate)
            return interval > 0 ? interval : nil
        }

        guard !durations.isEmpty else { return nil }
        return durations.reduce(0, +) / Double(durations.count)
    }

    private static let recentWorkoutScanLimit = 30
    private static let maxMatchedWorkouts = 5
}

#Preview {
    StartWorkoutView { _ in }
        .modelContainer(TemplateRowPreviewFixture.container(withExercises: false))
        .designThemePreview()
}

@MainActor
private enum TemplateRowPreviewFixture {
    static func container(withExercises: Bool) -> ModelContainer {
        do {
            let container = try ModelContainerConfiguration.makeTestContainer()
            populate(container, withExercises: withExercises)
            return container
        } catch {
            fatalError("Preview container unavailable: \(error)")
        }
    }

    static func templates(in container: ModelContainer) -> [WorkoutTemplate] {
        do {
            return try container.mainContext.fetch(FetchDescriptor<WorkoutTemplate>())
        } catch {
            return []
        }
    }

    private static func populate(_ container: ModelContainer, withExercises: Bool) {
        let context = container.mainContext
        let template = WorkoutTemplate(name: withExercises ? "Push Day" : "Empty Template")
        context.insert(template)

        if withExercises {
            let bench = Exercise(
                nameEn: "Bench Press",
                nameZh: "Bench Press",
                muscleGroup: .chest,
                equipment: .barbell
            )
            let incline = Exercise(
                nameEn: "Incline Dumbbell Press",
                nameZh: "Incline Dumbbell Press",
                muscleGroup: .chest,
                equipment: .dumbbell
            )
            let fly = Exercise(
                nameEn: "Cable Fly",
                nameZh: "Cable Fly",
                muscleGroup: .chest,
                equipment: .cable
            )
            for exercise in [bench, incline, fly] { context.insert(exercise) }

            let templateExercises = [
                TemplateExercise(exercise: bench, targetSets: 4, order: 0),
                TemplateExercise(exercise: incline, targetSets: 4, order: 1),
                TemplateExercise(exercise: fly, targetSets: 4, order: 2),
            ]
            for te in templateExercises { context.insert(te) }
            template.exercises = templateExercises
        }

        do {
            try context.save()
        } catch {
            assertionFailure("Preview fixture save failed: \(error)")
        }
    }
}

#Preview("TemplateRow - empty template") {
    let container = TemplateRowPreviewFixture.container(withExercises: false)
    return List {
        ForEach(TemplateRowPreviewFixture.templates(in: container)) { template in
            TemplateRow(template: template)
        }
    }
    .modelContainer(container)
    .designThemePreview()
}

#Preview("TemplateRow - multi exercise") {
    let container = TemplateRowPreviewFixture.container(withExercises: true)
    return List {
        ForEach(TemplateRowPreviewFixture.templates(in: container)) { template in
            TemplateRow(template: template)
        }
    }
    .modelContainer(container)
    .designThemePreview()
}
