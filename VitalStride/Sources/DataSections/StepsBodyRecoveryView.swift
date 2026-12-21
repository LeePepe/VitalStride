import AIService
import DesignKit
import HealthKitService
import Observation
import SwiftData
import SwiftUI
import VitalModels

@MainActor
@Observable
final class StepsBodyRecoveryState {
    enum LoadState: Equatable { case populated, empty, loading, error }
    private(set) var loadState: LoadState
    private(set) var snapshot: VitalModels.PhysiologicalSnapshot?
    private(set) var report: AIService.HolisticFourLayerReport?
    private(set) var provider: PluggableAIProvider
    private(set) var weightPoints: [WeightDataPoint] = [] {
        didSet { recomputeWeightSummary() }
    }
    private(set) var weightStatistics: WeightStatistics = WeightStatistics(latest: nil, change: nil, max: nil, min: nil)
    private(set) var weightMovingAverage: [WeightDataPoint] = []
    private(set) var bodyFatPercentage: Double?
    private(set) var leanBodyMassKg: Double?
    private(set) var bmi: Double?
    private(set) var hasLoaded: Bool
    private(set) var isRefreshing: Bool = false
    var onRetry: (() -> Void)?

    init(snapshot: VitalModels.PhysiologicalSnapshot? = nil, report: AIService.HolisticFourLayerReport? = nil, provider: PluggableAIProvider = .deterministicFallback, loadState: LoadState = .loading) {
        self.snapshot = snapshot; self.report = report; self.provider = provider; self.loadState = loadState; self.hasLoaded = snapshot != nil || report != nil || loadState != .loading
    }

    private func recomputeWeightSummary() {
        weightStatistics = WeightAnalyzer.computeStatistics(from: weightPoints)
        weightMovingAverage = WeightAnalyzer.movingAverage(of: weightPoints)
    }

    func load(cache: HealthDataCache, workouts: [Workout] = [], generatedAt: Date = Date()) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        loadState = .loading; hasLoaded = false
        let interval = HolisticDashboardState.canonicalQueryInterval(for: generatedAt)
        let requested: Set<HealthSampleType> = [.stepCount, .activeEnergyBurned, .basalEnergyBurned, .appleStandTime, .flightsClimbed, .bodyMass, .bodyFatPercentage, .leanBodyMass, .bodyMassIndex, .restingHeartRate, .heartRateVariabilitySDNN, .heartRate, .sleepAnalysis, .distanceWalkingRunning, .vo2Max]
        var points: [HealthDataPoint] = []
        for type in requested {
            guard !Task.isCancelled else { return }
            if let values = try? await cache.data(for: type, in: interval) { points.append(contentsOf: values) }
        }
        let healthWorkouts = (try? await cache.workoutData(in: interval)) ?? []
        let strengthWorkouts = workouts.compactMap(\.strengthSummaryInput)
        guard let synthesized = await Self.synthesizeRecoveryEvidenceOffMainActor(
            points: points,
            workouts: healthWorkouts,
            strengthWorkouts: strengthWorkouts,
            generatedAt: generatedAt
        ) else {
            markEmpty()
            return
        }
        snapshot = synthesized.vitalSnapshot
        weightPoints = synthesized.weightPoints
        weightStatistics = synthesized.weightStatistics
        weightMovingAverage = synthesized.weightMovingAverage
        bodyFatPercentage = synthesized.bodyFatPercentage
        leanBodyMassKg = synthesized.leanBodyMassKg
        bmi = synthesized.bmi
        let settings = AIModelSettingsStore(defaults: .standard)
        let configuration = settings.configuration
        provider = configuration.provider
        if configuration.provider == .deterministicFallback || !settings.isSelectedProviderReady {
            report = await FourLayerAdviceEngine().generate(snapshot: synthesized.aiSnapshot, model: configuration.modelID)
            provider = .deterministicFallback; loadState = .populated; hasLoaded = true; return
        }
        do {
            report = try await FourLayerAdviceEngine(provider: configuration.makeProvider()).generateCancellable(snapshot: synthesized.aiSnapshot, model: configuration.modelID)
            loadState = .populated; hasLoaded = true
        } catch {
            if error is CancellationError || Task.isCancelled { return }
            report = nil; loadState = .error; hasLoaded = true
            onRetry = { [weak self, cache] in
                guard let self, !self.isRefreshing else { return }
                Task { @MainActor in await self.load(cache: cache, workouts: workouts, generatedAt: generatedAt) }
            }
        }
    }

    private struct RecoverySynthesisResult: Sendable {
        let vitalSnapshot: VitalModels.PhysiologicalSnapshot
        let aiSnapshot: AIService.PhysiologicalSnapshot
        let weightPoints: [WeightDataPoint]
        let weightStatistics: WeightStatistics
        let weightMovingAverage: [WeightDataPoint]
        let bodyFatPercentage: Double?
        let leanBodyMassKg: Double?
        let bmi: Double?
    }

    nonisolated private static func synthesizeRecoveryEvidenceOffMainActor(
        points: [HealthDataPoint],
        workouts: [HealthWorkoutRecord],
        strengthWorkouts: [VitalModels.StrengthWorkoutSummaryInput],
        generatedAt: Date
    ) async -> RecoverySynthesisResult? {
        let vitalSnapshot = HealthMetricsCalculator().physiologicalSnapshot(
            from: points,
            workouts: workouts,
            strengthWorkouts: strengthWorkouts,
            generatedAt: generatedAt
        )
        let calendar = Calendar.current
        let weightWindowStart = calendar.date(byAdding: .day, value: -7, to: generatedAt) ?? generatedAt
        let weightDisplayInterval = DateInterval(start: weightWindowStart, end: max(weightWindowStart, generatedAt.addingTimeInterval(1)))
        let warmupInterval = WeightAnalyzer.warmupInterval(for: weightDisplayInterval, calendar: calendar)
        let warmupStart = warmupInterval.start
        let pointsForWeightWarmup = points.filter {
            $0.sampleType == .bodyMass && $0.startDate >= warmupStart && $0.startDate <= generatedAt
        }
            .map { WeightDataPoint(date: $0.startDate, weight: $0.value) }
            .sorted { $0.date < $1.date }
        let pointsForWeight = pointsForWeightWarmup.filter { $0.date >= weightWindowStart }
        let hasEvidence = vitalSnapshot?.neat.isAvailable == true || !pointsForWeight.isEmpty
        guard hasEvidence,
              let vitalSnapshot,
              let data = try? JSONEncoder().encode(vitalSnapshot),
              let aiSnapshot = try? JSONDecoder().decode(AIService.PhysiologicalSnapshot.self, from: data) else {
            return nil
        }
        return RecoverySynthesisResult(
            vitalSnapshot: vitalSnapshot,
            aiSnapshot: aiSnapshot,
            weightPoints: pointsForWeight,
            weightStatistics: WeightAnalyzer.computeStatistics(from: pointsForWeight),
            weightMovingAverage: WeightAnalyzer.movingAverage(
                of: pointsForWeightWarmup,
                displayInterval: weightDisplayInterval,
                calendar: calendar
            ),
            bodyFatPercentage: latest(points, type: .bodyFatPercentage).flatMap {
                BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: $0)
            },
            leanBodyMassKg: latest(points, type: .leanBodyMass),
            bmi: latest(points, type: .bodyMassIndex)
        )
    }

    func markEmpty() { snapshot = nil; report = nil; loadState = .empty; hasLoaded = true }
    func markLoading() { report = nil; loadState = .loading; hasLoaded = true }
    func markError(onRetry: (() -> Void)? = nil) { report = nil; loadState = .error; hasLoaded = true; self.onRetry = onRetry }

    static func preview() -> StepsBodyRecoveryState {
        let neat = VitalModels.NEATActivitySnapshot(dailySteps: 9_420, nonExerciseActiveEnergy: 340, basalEnergy: 1_680, hourlyMovementConsistency: 0.79, flightsClimbed: 8, nonWorkoutSteps: 7_680, workoutActiveEnergyExcluded: 410, standDuration: 9.4 * 3_600, activeNonWorkoutHourCount: 11, hourlyNonWorkoutDistribution: Dictionary(uniqueKeysWithValues: (0..<24).map { ($0, Double(($0 % 6) + 1)) }))
        let snapshot = VitalModels.PhysiologicalSnapshot(heart: HeartSleepCouplingState.previewHeart, sleep: HeartSleepCouplingState.previewSleep, neat: neat, aerobic: .init(efficiencyFactor: 0, aerobicDecouplingPercentage: 0, vo2Max: nil, vo2MaxTrend: nil, sampleCount: 0), trainingLoad: WorkoutLoadProgressionState.previewSnapshot.trainingLoad)
        let report = AIService.HolisticFourLayerReport(l1: [], l2: [.init(primaryDomain: .neat, secondaryDomain: .heart, relationship: "stepsBodyCoupling", message: StepsBodyCopy.previewCouplingMessage)], l3: .init(readinessScore: 84, autonomicScore: 86, sleepRestorationScore: 81, fatigueBalanceScore: 83, mesocyclePhase: .intensification, recommendedIntensityCap: 0.85), l4: .init(northStarScore: 86, directive: "Recovery and movement support controlled training."))
        let state = StepsBodyRecoveryState(snapshot: snapshot, report: report, provider: .deterministicFallback, loadState: .populated); state.bodyFatPercentage = 15.8; state.leanBodyMassKg = 61.8; state.bmi = 22.4; state.weightPoints = [74.0, 73.9, 73.8, 73.7, 73.6, 73.5, 73.4].enumerated().map { WeightDataPoint(date: Date(timeIntervalSinceReferenceDate: Double($0.offset) * 86_400), weight: $0.element) }; return state
    }

    nonisolated private static func latest(_ points: [HealthDataPoint], type: HealthSampleType) -> Double? { points.filter { $0.sampleType == type }.max { $0.startDate < $1.startDate }?.value }
}

struct StepsBodyRecoveryView: View {
    @State private var state: StepsBodyRecoveryState
    @State private var settingsStore = AIModelSettingsStore()
    @Query(sort: \Workout.startDate, order: .reverse) private var workouts: [Workout]
    @Environment(\.healthDataCache) private var cache
    @Environment(\.theme) private var theme
    #if os(iOS)
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    #endif
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg
    @AppStorage("energyUnit") private var energyUnit: EnergyUnit = .kcal

    init(state: StepsBodyRecoveryState? = nil) { _state = State(initialValue: state ?? StepsBodyRecoveryState()) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xs) {
                switch state.loadState {
                case .populated: if let snapshot = state.snapshot, let report = state.report { populated(snapshot: snapshot, report: report) } else { stateView(.loading, title: StepsBodyCopy.loadingTitle, message: StepsBodyCopy.loadingMessage) }
                case .loading: stateView(.loading, title: StepsBodyCopy.loadingTitle, message: StepsBodyCopy.loadingMessage)
                case .empty: stateView(.empty, title: StepsBodyCopy.emptyTitle, message: StepsBodyCopy.emptyMessage, actionTitle: StepsBodyCopy.settings, action: openHealthSettings)
                case .error: stateView(.error, title: StepsBodyCopy.errorTitle, message: StepsBodyCopy.errorMessage, actionTitle: StepsBodyCopy.retry, action: state.onRetry ?? {})
                }
            }.padding(.horizontal, Space.md).padding(.vertical, Space.xs).frame(maxWidth: Space.contentMaxWidth, alignment: .leading)
        }.background(theme.canvas).navigationTitle(StepsBodyCopy.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task { guard !state.hasLoaded else { return }; await state.load(cache: cache, workouts: workouts) }
    }

    private func openHealthSettings() {
        #if os(iOS)
        navigation?.selectedTab = .settings
        #endif
    }

    @ViewBuilder private func stateView(_ style: DesignStateView.State, title: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View { VStack { Spacer(minLength: Space.lg); DesignStateView(style, title: title, message: message, actionTitle: actionTitle, action: action ?? {}); Spacer(minLength: Space.lg) }.frame(maxWidth: .infinity, minHeight: 760) }

    @ViewBuilder private func populated(snapshot: VitalModels.PhysiologicalSnapshot, report: AIService.HolisticFourLayerReport) -> some View {
        let neat = snapshot.neat
        let coupling = report.l2.first(where: { $0.relationship == "stepsBodyCoupling" }) ?? report.l2.first
        Card {
            HStack { SectionHeader(StepsBodyCopy.couplingHeader, icon: "figure.walk.motion"); Spacer(); StatusPill(StepsBodyCopy.provider(state.provider), tone: .primary) }
            HStack(spacing: Space.sm) { CompactMetric(title: StepsBodyCopy.neat, value: formattedSteps(neat.nonWorkoutSteps)); CompactMetric(title: StepsBodyCopy.readiness, value: "\(report.l3.readinessScore)"); Text(StepsBodyCopy.burden(neat)).font(TypeScale.meta).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85) }
            Text("\(StepsBodyCopy.autonomic(report.l3.autonomicScore)) · \(StepsBodyCopy.fatigue(report.l3.fatigueBalanceScore))").font(TypeScale.meta).foregroundStyle(theme.secondaryForeground).lineLimit(1).minimumScaleFactor(0.85)
            Text(coupling?.message ?? StepsBodyCopy.previewCouplingMessage).font(.caption2).foregroundStyle(theme.secondaryForeground).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        neatCard(neat)
        bodyCard
        Card {
            HStack { SectionHeader(StepsBodyCopy.aiHeader, icon: "cpu.fill"); Spacer(); StatusPill(settingsStore.status.0, tone: settingsStore.status.1) }
            NavigationLink { AIModelConfigurationView(store: settingsStore) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: Space.hair) {
                        Text(StepsBodyCopy.provider(state.provider)).font(TypeScale.title)
                        Text(settingsStore.chainSummary).font(TypeScale.meta).foregroundStyle(theme.secondaryForeground).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(theme.tertiaryForeground).accessibilityHidden(true)
                }.frame(maxWidth: .infinity, minHeight: Space.minTapTarget, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func neatCard(_ neat: VitalModels.NEATActivitySnapshot) -> some View {
        let excludedSteps = formattedSteps(max(0, neat.dailySteps - neat.nonWorkoutSteps))
        let flights = Int(neat.flightsClimbed.rounded())
        return Card {
            HStack { SectionHeader(StepsBodyCopy.neatHeader, icon: "flame.fill"); Spacer(); StatusPill(StepsBodyCopy.activeHours(neat.activeNonWorkoutHourCount), tone: .success) }
            Grid(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) { GridRow { CompactMetric(title: StepsBodyCopy.total, value: formattedSteps(neat.dailySteps)); CompactMetric(title: StepsBodyCopy.activeHoursLabel, value: "\(neat.activeNonWorkoutHourCount)h · \(flights)F"); CompactMetric(title: StepsBodyCopy.consistency, value: StepsBodyCopy.percent(neat.hourlyMovementConsistency)) } }
            CadenceChart(distribution: neat.hourlyNonWorkoutDistribution)
            HStack(spacing: Space.md) { CompactMetric(title: StepsBodyCopy.neatEnergy, value: energy(neat.nonExerciseActiveEnergy)); CompactMetric(title: StepsBodyCopy.basal, value: energy(neat.basalEnergy)) }
            Text(StepsBodyCopy.neatDetail(standing: "\((neat.standDuration / 3_600).formatted(.number.precision(.fractionLength(1))))h", excluded: "\(excludedSteps) · \(energy(neat.workoutActiveEnergyExcluded))"))
                .font(TypeScale.meta).foregroundStyle(theme.secondaryForeground).lineLimit(1).minimumScaleFactor(0.85)
        }
    }

    private var bodyCard: some View {
        let statistics = state.weightStatistics
        let movingAverage = state.weightMovingAverage
        return Card {
            HStack { SectionHeader(StepsBodyCopy.bodyHeader, icon: "scalemass.fill"); Spacer(); StatusPill(StepsBodyCopy.weightDelta(statistics.change, unit: weightUnit), tone: .neutral) }
            HStack(spacing: Space.sm) {
                CompactMetric(title: StepsBodyCopy.latestWeight, value: weightValue(statistics.latest))
                CompactMetric(title: StepsBodyCopy.average, value: weightValue(movingAverage.last?.weight))
                Sparkline(data: movingAverage.map(\.weight), color: theme.chart(0)).frame(width: 72, height: 28)
            }
            Grid(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) { GridRow { CompactMetric(title: StepsBodyCopy.bodyFat, value: state.bodyFatPercentage.flatMap { BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: $0) }.map { "\($0.formatted(.number.precision(.fractionLength(1))))%" } ?? "—"); CompactMetric(title: StepsBodyCopy.leanMass, value: state.leanBodyMassKg.map(weightValue) ?? "—"); CompactMetric(title: "BMI", value: state.bmi.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—") } }
            Text(StepsBodyCopy.guardrail).font(.caption2).foregroundStyle(theme.tertiaryForeground).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func formattedSteps(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) }
    private func weightValue(_ kg: Double?) -> String { guard let kg else { return "—" }; let value = weightUnit == .lb ? kg * 2.20462 : kg; return "\(value.formatted(.number.precision(.fractionLength(1)))) \(weightUnit.rawValue)" }
    private func energy(_ kcal: Double) -> String { "\(energyUnit.convert(fromKcal: kcal).formatted(.number.precision(.fractionLength(0)))) \(energyUnit.abbreviation)" }
}

private struct CompactMetric: View {
    @Environment(\.theme) private var theme
    let title: String; let value: String
    var body: some View { VStack(alignment: .leading, spacing: Space.hair) { Text(title).font(.caption2).foregroundStyle(theme.secondaryForeground).lineLimit(1).minimumScaleFactor(0.85); Text(value).font(TypeScale.num).monospacedDigit().lineLimit(1).layoutPriority(1).minimumScaleFactor(0.85) }.frame(maxWidth: .infinity, alignment: .leading) }
}

private struct CadenceChart: View {
    @Environment(\.theme) private var theme
    let distribution: [Int: Double]
    var body: some View { GeometryReader { proxy in let maximum = distribution.values.max() ?? 1; HStack(alignment: .bottom, spacing: 2) { ForEach(0..<24, id: \.self) { hour in Capsule().fill(theme.chart(hour % 4)).frame(maxWidth: .infinity, maxHeight: proxy.size.height * CGFloat((distribution[hour] ?? 0) / maximum)) } } }.frame(height: 40) }
}

enum StepsBodyCopy {
    static let title = String(localized: "steps_body_title", defaultValue: "Steps / NEAT × Body Recovery", comment: "Steps body title")
    static let couplingHeader = String(localized: "steps_body_coupling_header", defaultValue: "Steps × Body Recovery · L2", comment: "Coupling header")
    static let neatHeader = String(localized: "steps_body_neat_header", defaultValue: "Daily NEAT · L1", comment: "NEAT header")
    static let bodyHeader = String(localized: "steps_body_body_header", defaultValue: "Body mass & composition · L1", comment: "Body header")
    static let aiHeader = String(localized: "steps_body_ai_header", defaultValue: "Pluggable AI routing", comment: "AI header")
    static let neat = String(localized: "steps_body_neat", defaultValue: "Pure NEAT steps", comment: "NEAT metric")
    static let readiness = String(localized: "steps_body_readiness", defaultValue: "Readiness", comment: "Readiness metric")
    static let total = String(localized: "steps_body_total", defaultValue: "Total steps", comment: "Total steps")
    static let activeHoursLabel = String(localized: "steps_body_active_hours_label", defaultValue: "Active hours", comment: "Active hours")
    static let consistency = String(localized: "steps_body_consistency", defaultValue: "Consistency", comment: "Movement consistency")
    static let neatEnergy = String(localized: "steps_body_neat_energy", defaultValue: "NEAT energy", comment: "NEAT energy")
    static let basal = String(localized: "steps_body_basal", defaultValue: "Basal energy", comment: "Basal energy")
    static let latestWeight = String(localized: "steps_body_latest_weight", defaultValue: "Latest weight", comment: "Latest weight")
    static let average = String(localized: "steps_body_average", defaultValue: "7d average", comment: "Seven day average")
    static let bodyFat = String(localized: "steps_body_body_fat", defaultValue: "Body fat", comment: "Body fat")
    static let leanMass = String(localized: "steps_body_lean_mass", defaultValue: "Lean mass", comment: "Lean mass")
    static let previewCouplingMessage = String(localized: "steps_body_preview_coupling", defaultValue: "Steady non-workout movement supports circulation and recovery without inferring calorie balance from activity alone.", comment: "Preview coupling message")
    static let guardrail = String(localized: "steps_body_guardrail", defaultValue: "Observed expenditure and body-mass trends do not infer caloric balance without intake data.", comment: "Scientific guardrail")
    static let loadingTitle = String(localized: "steps_body_loading_title", defaultValue: "Preparing recovery detail", comment: "Loading title")
    static let loadingMessage = String(localized: "steps_body_loading_message", defaultValue: "Gathering movement and body evidence.", comment: "Loading message")
    static let emptyTitle = String(localized: "steps_body_empty_title", defaultValue: "Build your recovery baseline", comment: "Empty title")
    static let emptyMessage = String(localized: "steps_body_empty_message", defaultValue: "Authorize health data to unlock Steps / NEAT and Body Recovery.", comment: "Empty message")
    static let errorTitle = String(localized: "steps_body_error_title", defaultValue: "Recovery detail unavailable", comment: "Error title")
    static let errorMessage = String(localized: "steps_body_error_message", defaultValue: "Local data is safe. Retry when the source is available.", comment: "Error message")
    static let settings = String(localized: "steps_body_settings", defaultValue: "Open Health Settings", comment: "Health settings")
    static let retry = String(localized: "steps_body_retry", defaultValue: "Retry", comment: "Retry")
    static func weightDelta(_ change: Double?, unit: WeightUnit) -> String {
        guard let change else {
            return String(format: String(localized: "steps_body_weight_delta", defaultValue: "7d %@ %@", comment: "Weight delta"), "—", unit.rawValue)
        }
        let converted = unit == .lb ? change * 2.20462 : change
        let value = converted.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
        return String(format: String(localized: "steps_body_weight_delta", defaultValue: "7d %@ %@", comment: "Weight delta"), value, unit.rawValue)
    }
    static func provider(_ provider: PluggableAIProvider) -> String { switch provider { case .foundationModels: String(localized: "ai_config_foundation", defaultValue: "On-device AI", comment: "Provider"); case .customOpenAICompatible: String(localized: "ai_config_custom", defaultValue: "Custom API", comment: "Provider"); case .jevGateway: String(localized: "ai_config_jev", defaultValue: "Jev Gateway", comment: "Provider"); case .deterministicFallback: String(localized: "ai_config_offline", defaultValue: "Offline rules", comment: "Provider") } }
    static func neatDetail(standing: String, excluded: String) -> String {
        String(format: String(localized: "steps_body_neat_detail", defaultValue: "%@ standing · %@ workout energy excluded", comment: "NEAT details"), standing, excluded)
    }
    static func activeHours(_ value: Int) -> String {
        String(format: String(localized: "steps_body_active_hours", defaultValue: "%lld active hours", comment: "Active hours"), value)
    }
    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
    static func burden(_ neat: VitalModels.NEATActivitySnapshot) -> String {
        let ratio = neat.basalEnergy > 0 ? neat.nonExerciseActiveEnergy / neat.basalEnergy : 0
        return String(format: String(localized: "steps_body_burden", defaultValue: "Burden %lld%%", comment: "Burden ratio"), Int((ratio * 100).rounded()))
    }
    static func autonomic(_ value: Int) -> String {
        String(format: String(localized: "steps_body_autonomic", defaultValue: "Autonomic %lld", comment: "Autonomic score"), value)
    }
    static func fatigue(_ value: Int) -> String {
        String(format: String(localized: "steps_body_fatigue", defaultValue: "Fatigue %lld", comment: "Fatigue score"), value)
    }
}

#Preview("Steps body · Light") { NavigationStack { StepsBodyRecoveryView(state: .preview()) }.designThemePreview() }
#Preview("Steps body · Dark") { NavigationStack { StepsBodyRecoveryView(state: .preview()) }.designThemePreview().preferredColorScheme(.dark) }
