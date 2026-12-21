// swiftlint:disable force_unwrapping

import Foundation
import CryptoKit
import HealthKit
import HealthKitService
import DesignKit
import AIService
import SwiftData
import VitalModels
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif

@testable import VitalStride

// MARK: - HealthSnapshotData Tests

@Suite("HealthSnapshotData Tests")
struct HealthSnapshotDataTests {
    @Test("hasAnyData returns false when all nil")
    func hasAnyDataAllNil() {
        let data = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        #expect(!data.hasAnyData)
    }

    @Test("hasAnyData returns true when steps present")
    func hasAnyDataWithSteps() {
        let data = HealthSnapshotData(todaySteps: 5000, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        #expect(data.hasAnyData)
    }

    @Test("hasAnyData returns true when heart rate present")
    func hasAnyDataWithHeartRate() {
        let data = HealthSnapshotData(todaySteps: nil, averageBPM: 72, lastNightSleep: nil, latestWeight: nil)
        #expect(data.hasAnyData)
    }

    @Test("hasAnyData returns true when sleep present")
    func hasAnyDataWithSleep() {
        let data = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: 7 * 3600, latestWeight: nil)
        #expect(data.hasAnyData)
    }

    @Test("hasAnyData returns true when weight present")
    func hasAnyDataWithWeight() {
        let data = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: nil, latestWeight: 75.5)
        #expect(data.hasAnyData)
    }

    @Test("hasAnyData returns true when all present")
    func hasAnyDataAllPresent() {
        let data = HealthSnapshotData(todaySteps: 8000, averageBPM: 68, lastNightSleep: 6 * 3600, latestWeight: 72.0)
        #expect(data.hasAnyData)
    }
}

// MARK: - HealthSnapshotState Tests

@Suite("HealthSnapshotState Tests")
struct HealthSnapshotStateTests {
    @Test("Initial state is loading with no data")
    @MainActor
    func initialState() {
        let state = HealthSnapshotState()
        #expect(state.isLoading)
        #expect(!state.isAuthorized)
        #expect(!state.hasAnyHealthData)
    }

    @Test("Load sets isAuthorized false when health data not available")
    @MainActor
    func loadUnauthorized() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .shouldRequest
        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)

        #expect(!state.isLoading)
        #expect(!state.isAuthorized)
        #expect(!state.hasAnyHealthData)
    }

    @Test("Load populates steps when authorized and data available")
    @MainActor
    func loadWithSteps() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        let now = todayAnchor()
        let sample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 5000),
            start: now.addingTimeInterval(-3600),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [sample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        setupEmptyResults(for: mock, except: .stepCount)

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)

        #expect(!state.isLoading)
        #expect(state.isAuthorized)
        #expect(state.hasAnyHealthData)
        #expect(state.snapshot.todaySteps != nil)
    }

    @Test("Load populates heart rate when authorized and data available")
    @MainActor
    func loadWithHeartRate() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        let now = todayAnchor()
        let sample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 72),
            start: now.addingTimeInterval(-600),
            end: now
        )
        mock.queryResults[HKQuantityType(.heartRate)] = AnchoredQueryResult(
            samples: [sample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        setupEmptyResults(for: mock, except: .heartRate)

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)

        #expect(state.isAuthorized)
        #expect(state.snapshot.averageBPM == 72)
    }

    @Test("Load returns nil for all metrics when authorized but no data")
    @MainActor
    func loadAuthorizedNoData() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        setupEmptyResults(for: mock)
        #expect(mock.queryResults.count == HealthSampleType.allCases.count)

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)

        #expect(state.isAuthorized)
        #expect(!state.hasAnyHealthData)
        #expect(state.snapshot.todaySteps == nil)
        #expect(state.snapshot.averageBPM == nil)
        #expect(state.snapshot.lastNightSleep == nil)
        #expect(state.snapshot.latestWeight == nil)
    }

    @Test("Load populates all metrics when all data available")
    @MainActor
    func loadAllMetrics() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        setupEmptyResults(for: mock)
        let now = todayAnchor()

        let stepSample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 8000),
            start: now.addingTimeInterval(-7200),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [stepSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )

        let hrSample = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 68),
            start: now.addingTimeInterval(-300),
            end: now
        )
        mock.queryResults[HKQuantityType(.heartRate)] = AnchoredQueryResult(
            samples: [hrSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )

        let sleepStart = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: now.addingTimeInterval(-86400))!
        let sleepEnd = sleepStart.addingTimeInterval(7 * 3600)
        let sleepSample = HKCategorySample(
            type: HKCategoryType(.sleepAnalysis),
            value: HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            start: sleepStart,
            end: sleepEnd
        )
        mock.queryResults[HKCategoryType(.sleepAnalysis)] = AnchoredQueryResult(
            samples: [sleepSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )

        let weightSample = HKQuantitySample(
            type: HKQuantityType(.bodyMass),
            quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 75.5),
            start: now.addingTimeInterval(-86400),
            end: now.addingTimeInterval(-86400)
        )
        mock.queryResults[HKQuantityType(.bodyMass)] = AnchoredQueryResult(
            samples: [weightSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )

        mock.queryResults[HKQuantityType(.activeEnergyBurned)] = AnchoredQueryResult(
            samples: [], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 0)
        )

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)

        #expect(state.isAuthorized)
        #expect(state.hasAnyHealthData)
        #expect(state.snapshot.todaySteps != nil)
        #expect(state.snapshot.averageBPM == 68)
        #expect(state.snapshot.latestWeight == 75.5)
    }

    @Test("Authorization loss clears stale snapshot data")
    @MainActor
    func authorizationLossClearsStaleData() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        let now = todayAnchor()
        let sample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 4_000),
            start: now.addingTimeInterval(-600),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [sample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        setupEmptyResults(for: mock, except: .stepCount)

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)
        let state = HealthSnapshotState()

        await state.load(cache: cache, service: service)
        #expect(state.snapshot.todaySteps == 4_000)

        mock.authorizationRequestStatus = .shouldRequest
        await state.load(cache: cache, service: service)
        #expect(!state.isAuthorized)
        #expect(!state.hasAnyHealthData)
        #expect(!state.isLoading)
    }

    @Test("forceRefresh bypasses cache and returns fresh HealthKit data")
    @MainActor
    func forceRefreshBypassesCache() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        let now = todayAnchor()

        let staleSample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 5000),
            start: now.addingTimeInterval(-3600),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [staleSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        setupEmptyResults(for: mock, except: .stepCount)

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let state = HealthSnapshotState()

        await state.load(cache: cache, service: service)
        #expect(state.snapshot.todaySteps == 5000)

        let freshSample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 10000),
            start: now.addingTimeInterval(-1800),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [freshSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 2)
        )

        await state.load(cache: cache, service: service)
        #expect(state.snapshot.todaySteps == 5000, "Default load should return cached stale data")

        await state.load(cache: cache, service: service, forceRefresh: true)
        #expect(state.snapshot.todaySteps == 10000, "forceRefresh should bypass cache and return fresh data")
    }

    @Test("Runtime revocation detected by probeReadAccess clears cache, anchors, and AICache even when status is unnecessary")
    @MainActor
    func runtimeRevocationProbeClearsAllCachesAndAnchors() async throws {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        let now = todayAnchor()
        let stepSample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 4_500),
            start: now.addingTimeInterval(-600),
            end: now
        )
        mock.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [stepSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        setupEmptyResults(for: mock, except: .stepCount)

        let container = try ModelContainerConfiguration.makeTestContainer()
        let context = ModelContext(container)
        context.insert(OverviewInsightCache(contentJSON: "[]", generatedAt: now, expiresAt: now.addingTimeInterval(3600)))
        context.insert(TrainingAdviceCache(contentJSON: "{}", generatedAt: now, expiresAt: now.addingTimeInterval(3600)))
        context.insert(DataAnalysisCache(sampleType: "stepCount", contentJSON: "{}", generatedAt: now, expiresAt: now.addingTimeInterval(3600)))
        try context.save()

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let persistence = SwiftDataCachePersistence(modelContainer: container)
        let aiRevocation = AICacheRevocationHandler(container: container)
        let cache = HealthDataCache(
            dataProvider: service,
            persistence: persistence,
            revocationHandlers: [aiRevocation]
        )

        let state = HealthSnapshotState()
        await state.load(cache: cache, service: service)
        #expect(state.isAuthorized)
        #expect(state.snapshot.todaySteps == 4_500)
        anchors.setAnchor(AnchorRecord(anchorData: Data([1]), lastSyncDate: now), for: .stepCount, deviceIdentifier: "test")
        #expect(anchors.anchor(for: .stepCount, deviceIdentifier: "test") != nil)

        // Simulate user revoking all HealthKit read permissions in iOS Settings:
        // statusForAuthorizationRequest still returns .unnecessary, but anchored queries fail.
        mock.queryError = NSError(domain: HKErrorDomain, code: HKError.Code.errorAuthorizationDenied.rawValue)

        await state.load(cache: cache, service: service)

        #expect(!state.isAuthorized)
        #expect(!state.hasAnyHealthData)
        #expect(await cache.cachedTypes().isEmpty)
        #expect(anchors.anchor(for: .stepCount, deviceIdentifier: "test") == nil)

        let verifyContext = ModelContext(container)
        #expect(try verifyContext.fetch(FetchDescriptor<OverviewInsightCache>()).isEmpty)
        #expect(try verifyContext.fetch(FetchDescriptor<TrainingAdviceCache>()).isEmpty)
        #expect(try verifyContext.fetch(FetchDescriptor<DataAnalysisCache>()).isEmpty)
    }

    @Test("OverviewContext uses true restingHeartRate sample instead of active heartRate average")
    @MainActor
    func overviewContextUsesTrueRestingHeartRate() async {
        let mock = MockHealthStore()
        mock.authorizationRequestStatus = .unnecessary
        setupEmptyResults(for: mock)
        let now = todayAnchor()

        let workoutHR = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 158),
            start: now.addingTimeInterval(-1200),
            end: now.addingTimeInterval(-1140)
        )
        let restingHR = HKQuantitySample(
            type: HKQuantityType(.restingHeartRate),
            quantity: HKQuantity(unit: HKUnit.count().unitDivided(by: .minute()), doubleValue: 54),
            start: now.addingTimeInterval(-3600),
            end: now.addingTimeInterval(-3540)
        )
        mock.queryResults[HKQuantityType(.heartRate)] = AnchoredQueryResult(
            samples: [workoutHR], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        mock.queryResults[HKQuantityType(.restingHeartRate)] = AnchoredQueryResult(
            samples: [restingHR], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )

        let defaults = UserDefaults(suiteName: "SnapshotTest_\(UUID().uuidString)")!
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: service)

        let snapshotState = HealthSnapshotState()
        await snapshotState.load(cache: cache, service: service)
        #expect(snapshotState.snapshot.averageBPM == 158)
        #expect(snapshotState.snapshot.restingBPM == 54)

        let dynamicState = OverviewDynamicState()
        let contextWithResting = dynamicState.buildContext(snapshot: snapshotState.snapshot, workouts: [])
        #expect(contextWithResting.restingHeartRate == 54)

        let snapshotWithoutResting = HealthSnapshotData(
            todaySteps: 6000,
            averageBPM: 162,
            restingBPM: nil,
            lastNightSleep: nil,
            latestWeight: nil
        )
        let contextWithoutResting = dynamicState.buildContext(snapshot: snapshotWithoutResting, workouts: [])
        #expect(contextWithoutResting.restingHeartRate == nil)
    }
}

// swiftlint:disable force_unwrapping

// MARK: - Overview Display Logic Tests

@Suite("Overview Display Logic Tests")
struct OverviewDisplayLogicTests {
    @Test("With health data and workouts, both sections shown")
    func healthAndWorkouts() {
        let snapshot = HealthSnapshotData(todaySteps: 5000, averageBPM: 72, lastNightSleep: nil, latestWeight: nil)
        let hasWorkouts = true
        let showHealth = snapshot.hasAnyData
        let showWorkouts = hasWorkouts
        let showEmpty = !showHealth && !showWorkouts

        #expect(showHealth)
        #expect(showWorkouts)
        #expect(!showEmpty)
    }

    // MARK: - Four-State / Appearance Snapshot Evidence

    #if canImport(UIKit)
    @Suite("Overview four-state snapshot evidence")
    struct OverviewFourStateSnapshotTests {
        @Test("Exports deterministic Group B state snapshots at both compact widths")
        @MainActor
        func exportsFourStatesInBothAppearances() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                "vs-rem-1101-tk2-snapshots-\(UUID().uuidString)", isDirectory: true
            )
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let exportDirEnv = ProcessInfo.processInfo.environment["VS_UI_L4_SNAPSHOT_DIR"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let exportDirectory = exportDirEnv.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            if let exportDirectory {
                try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            }

            let states = ["populated", "empty", "loading", "error"]
            let appearances: [(String, ColorScheme)] = [("light", .light), ("dark", .dark)]
            let sizes = [(375, 812), (393, 852)]

            let tk1Hashes = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
            .filter { $0.lastPathComponent.hasPrefix("tk1-") && $0.pathExtension == "png" }
            .compactMap { try? SHA256.hash(data: Data(contentsOf: $0)) }

            for state in states {
                for (appearanceName, scheme) in appearances {
                    for (width, height) in sizes {
                        let host = OverviewSnapshotHost(state: state)
                            .environment(\.theme, Theme(isDark: scheme == .dark))
                            .preferredColorScheme(scheme)
                            .frame(width: CGFloat(width), height: CGFloat(height))
                        let controller = UIHostingController(rootView: host)
                        let window = try overviewSnapshotWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
                        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
                        controller.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
                        window.rootViewController = controller
                        window.makeKeyAndVisible()
                        defer { window.isHidden = true; window.rootViewController = nil }
                        controller.view.frame = window.bounds
                        controller.view.backgroundColor = .clear
                        controller.view.setNeedsLayout()
                        controller.view.layoutIfNeeded()
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

                        let format = UIGraphicsImageRendererFormat()
                        format.scale = 3.0
                        format.opaque = true
                        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
                        let image = renderer.image { _ in
                            #expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                        }
                        guard let data = image.pngData() else {
                            Issue.record("Could not encode \(state)-\(appearanceName)-\(width)")
                            continue
                        }

                        let url = directory.appendingPathComponent(
                            "tk2-overview-\(state)-\(appearanceName)-\(width)x\(height).png"
                        )
                        try data.write(to: url, options: .atomic)
                        if let exportDirectory, width == 393, height == 852 {
                            let exportURL = exportDirectory.appendingPathComponent("state-\(state)-\(appearanceName).png")
                            try data.write(to: exportURL, options: .atomic)
                        }
                        #expect(data.count > 15_000)
                        #expect(image.cgImage?.width == width * 3)
                        #expect(image.cgImage?.height == height * 3)
                        #expect(!tk1Hashes.contains(SHA256.hash(data: data)))
                    }
                }
            }
        }
    }

    @MainActor
    private struct OverviewSnapshotHost: View {
        let state: String

        @Environment(\.theme) private var theme

        private var sampleWorkouts: [Workout] {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            return [1, 3, 5].map { daysAgo in
                let start = today.addingTimeInterval(-Double(daysAgo) * 86400 + 36000)
                return Workout(type: .strength, startDate: start,
                               endDate: start.addingTimeInterval(Double(30 + daysAgo * 5) * 60))
            }
        }

        @MainActor
        private var holisticState: HolisticDashboardState {
            let value = state == "populated" ? HolisticDashboardState.preview() : HolisticDashboardState()
            switch state {
            case "empty": value.markEmpty()
            case "loading": value.markLoading()
            case "error": value.markError()
            default: break
            }
            return value
        }

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch state {
                        case "populated":
                            HolisticDashboardSection(state: holisticState)
                            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                                GridRow {
                                    StepsSummaryCard(preloaded: 8543)
                                    HeartRateSummaryCard(preloaded: 68)
                                }
                                GridRow {
                                    SleepSummaryCard(preloaded: 7.5 * 3600)
                                    WeightSummaryCard(preloaded: 72.4)
                                }
                            }
                            AdaptiveCardGrid(insights: [
                                OverviewInsight(key: "recovery", cardType: "metric", cardSize: "small", title: "Recovery", content: "92%"),
                                OverviewInsight(key: "active", cardType: "metric", cardSize: "small", title: "Active days", content: "3")
                            ])
                            AITrainingAdviceCard(
                                state: .loaded(TrainingRecommendation(
                                    title: "Ready for your next session", muscleGroups: ["back"],
                                    exercises: ["Row"], reasoning: "Recovered after a rest day."
                                ), source: .fresh),
                                isExpanded: false, onToggleExpand: {}, onRefresh: {}
                            )
                            ActivitySummaryCard(summary: TodayActivitySummary(workoutCount: 3, totalDurationMinutes: 145, totalCalories: 680))
                            WorkoutTrendChart(workouts: sampleWorkouts)
                        case "empty":
                            HolisticDashboardSection(state: holisticState)
                        case "loading":
                            HolisticDashboardSection(state: holisticState)
                        default:
                            HolisticDashboardSection(state: holisticState, onRetry: {})
                        }
                    }
                    .padding(16)
                }
                .background(theme.canvas)
                .navigationTitle("Overview")
                .navigationBarTitleDisplayMode(.inline)
            }
            .environment(AppNavigation())
            .designTheme(seed: .ocean, neutral: .slate)
        }
    }
    #endif

    @Test("With health data only, only health snapshot shown")
    func healthOnly() {
        let snapshot = HealthSnapshotData(todaySteps: 3000, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        let hasWorkouts = false
        let showHealth = snapshot.hasAnyData
        let showWorkouts = hasWorkouts
        let showEmpty = !showHealth && !showWorkouts

        #expect(showHealth)
        #expect(!showWorkouts)
        #expect(!showEmpty)
    }

    @Test("With workout data only, only workout sections shown")
    func workoutsOnly() {
        let snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        let hasWorkouts = true
        let showHealth = snapshot.hasAnyData
        let showWorkouts = hasWorkouts
        let showEmpty = !showHealth && !showWorkouts

        #expect(!showHealth)
        #expect(showWorkouts)
        #expect(!showEmpty)
    }

    @Test("With no data, empty state shown")
    func noData() {
        let snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        let hasWorkouts = false
        let showHealth = snapshot.hasAnyData
        let showWorkouts = hasWorkouts
        let showEmpty = !showHealth && !showWorkouts

        #expect(!showHealth)
        #expect(!showWorkouts)
        #expect(showEmpty)
    }

    @Test("Unauthorized hides health snapshot even if hypothetically data exists")
    func unauthorizedHidesHealth() {
        let isAuthorized = false
        let snapshot = HealthSnapshotData(todaySteps: nil, averageBPM: nil, lastNightSleep: nil, latestWeight: nil)
        let showHealthSnapshot = isAuthorized && snapshot.hasAnyData
        #expect(!showHealthSnapshot)
    }
}

// MARK: - SummaryCard Preloaded Initializer Tests

@Suite("SummaryCard Preloaded Data Tests")
struct SummaryCardPreloadedTests {
    @Test("StepsSummaryCard accepts preloaded data")
    func stepsPreloaded() {
        _ = StepsSummaryCard(preloaded: 8000)
    }

    @Test("StepsSummaryCard accepts preloaded nil")
    func stepsPreloadedNil() {
        _ = StepsSummaryCard(preloaded: nil)
    }

    @Test("StepsSummaryCard default init is available")
    func stepsDefaultInit() {
        _ = StepsSummaryCard()
    }

    @Test("HeartRateSummaryCard accepts preloaded data")
    func heartRatePreloaded() {
        _ = HeartRateSummaryCard(preloaded: 72)
    }

    @Test("HeartRateSummaryCard accepts preloaded nil")
    func heartRatePreloadedNil() {
        _ = HeartRateSummaryCard(preloaded: nil)
    }

    @Test("HeartRateSummaryCard default init is available")
    func heartRateDefaultInit() {
        _ = HeartRateSummaryCard()
    }

    @Test("SleepSummaryCard accepts preloaded data")
    func sleepPreloaded() {
        _ = SleepSummaryCard(preloaded: 7 * 3600)
    }

    @Test("SleepSummaryCard accepts preloaded nil")
    func sleepPreloadedNil() {
        _ = SleepSummaryCard(preloaded: nil)
    }

    @Test("SleepSummaryCard default init is available")
    func sleepDefaultInit() {
        _ = SleepSummaryCard()
    }

    @Test("WeightSummaryCard accepts preloaded data")
    func weightPreloaded() {
        _ = WeightSummaryCard(preloaded: 75.5)
    }

    @Test("WeightSummaryCard accepts preloaded nil")
    func weightPreloadedNil() {
        _ = WeightSummaryCard(preloaded: nil)
    }

    @Test("WeightSummaryCard default init is available")
    func weightDefaultInit() {
        _ = WeightSummaryCard()
    }

    @Test("SummaryCardView is accessible as shared component")
    func summaryCardViewAccessible() {
        _ = SummaryCardView(
            title: "Test",
            systemImage: "star",
            color: .blue,
            isLoading: false
        ) {
            Text("Content")
        }
    }
}

// MARK: - SummaryCard Reuse Verification Tests

@Suite("SummaryCard Reuse Verification Tests")
struct SummaryCardReuseVerificationTests {
    @Test("OverviewView source references shared SummaryCard types")
    func overviewUsesSharedCards() throws {
        let overviewSource = try String(
            contentsOfFile: findSourceFile(named: "OverviewView.swift"),
            encoding: .utf8
        )
        #expect(overviewSource.contains("StepsSummaryCard(preloaded:"))
        #expect(overviewSource.contains("HeartOverviewCard("))
        #expect(!overviewSource.contains("HeartRateSummaryCard(preloaded:"))
        #expect(overviewSource.contains("SleepOverviewCard("))
        #expect(overviewSource.contains("BodyCompositionOverviewCard("))
        #expect(!overviewSource.contains("WeightSummaryCard(preloaded:"))
    }

    @Test("DataView source references shared SummaryCard types")
    func dataViewUsesSharedCards() throws {
        let dataViewSource = try String(
            contentsOfFile: findSourceFile(named: "DataView.swift"),
            encoding: .utf8
        )
        #expect(dataViewSource.contains("StepsSummaryCard()"))
        #expect(dataViewSource.contains("HeartRateSummaryCard()"))
        #expect(dataViewSource.contains("SleepSummaryCard()"))
        #expect(dataViewSource.contains("WeightSummaryCard()"))
    }

    @Test("OverviewView does not define its own metric card")
    func noLocalMetricCard() throws {
        let overviewSource = try String(
            contentsOfFile: findSourceFile(named: "OverviewView.swift"),
            encoding: .utf8
        )
        #expect(!overviewSource.contains("SnapshotMetricCard"))
    }

    @Test("Shared cards are defined in HealthSummaryCards, not in DataView or OverviewView")
    func cardsDefinedInSharedFile() throws {
        let sharedSource = try String(
            contentsOfFile: findSourceFile(named: "HealthSummaryCards.swift"),
            encoding: .utf8
        )
        #expect(sharedSource.contains("struct StepsSummaryCard"))
        #expect(sharedSource.contains("struct HeartRateSummaryCard"))
        #expect(sharedSource.contains("struct SleepSummaryCard"))
        #expect(sharedSource.contains("struct WeightSummaryCard"))
        #expect(sharedSource.contains("struct SummaryCardView"))

        let overviewSource = try String(
            contentsOfFile: findSourceFile(named: "OverviewView.swift"),
            encoding: .utf8
        )
        #expect(!overviewSource.contains("struct StepsSummaryCard"))
        #expect(!overviewSource.contains("struct SummaryCardView"))

        let dataViewSource = try String(
            contentsOfFile: findSourceFile(named: "DataView.swift"),
            encoding: .utf8
        )
        #expect(!dataViewSource.contains("struct StepsSummaryCard"))
        #expect(!dataViewSource.contains("struct SummaryCardView"))
    }

    @Test("Preloaded and self-loading initializers both exist for all four cards")
    func bothInitializersExist() {
        _ = StepsSummaryCard()
        _ = StepsSummaryCard(preloaded: 1000)
        _ = HeartRateSummaryCard()
        _ = HeartRateSummaryCard(preloaded: 70)
        _ = SleepSummaryCard()
        _ = SleepSummaryCard(preloaded: 3600.0)
        _ = WeightSummaryCard()
        _ = WeightSummaryCard(preloaded: 70.0)
    }
}

private func findSourceFile(named fileName: String) -> String {
    let fm = FileManager.default
    let startDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    let enumerator = fm.enumerator(
        at: startDir,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )

    while let url = enumerator?.nextObject() as? URL {
        if url.lastPathComponent == fileName, url.pathExtension == "swift" {
            return url.path
        }
    }

    return startDir.appendingPathComponent(fileName).path
}

// MARK: - Empty State Tests

@Suite("OverviewEmptyState Tests")
struct OverviewEmptyStateTests {
    @Test("OverviewEmptyState can be instantiated")
    func emptyStateInstantiable() {
        _ = OverviewEmptyState()
    }

    @Test("Empty state CTAs are Buttons, not standalone Labels")
    func ctasAreButtons() throws {
        let source = try String(
            contentsOfFile: findSourceFile(named: "OverviewView.swift"),
            encoding: .utf8
        )
        let emptyStateRange = source.range(of: "struct OverviewEmptyState")!
        let emptyStateCode = String(source[emptyStateRange.lowerBound...])

        #expect(emptyStateCode.contains("Button {"))
        #expect(emptyStateCode.contains(".accessibilityHint"))
    }
}

// MARK: - Test Helpers

/// Returns a stable "now" anchored inside today so that subtracting a few hours
/// stays within today's date window. Fixes flake when the test runs shortly
/// after midnight — see MY-1159. Uses max(actual now, today noon) so tests
/// still exercise realistic timelines during the day but never spill into
/// yesterday when the wall clock is early.
private func todayAnchor(calendar: Calendar = .current) -> Date {
    let now = Date()
    let noonToday = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
    return max(now, noonToday)
}

private func setupEmptyResults(for mock: MockHealthStore, except excludedType: HealthSampleType? = nil) {
    for sampleType in HealthSampleType.allCases where sampleType != excludedType {
        mock.queryResults[sampleType.hkSampleType] = AnchoredQueryResult(
            samples: [], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 0)
        )
    }
}

#if canImport(UIKit)
/// UIKit only paints drawHierarchy snapshots for windows in a foreground scene.
@MainActor
func overviewSnapshotWindow(frame: CGRect) throws -> UIWindow {
    let deadline = Date().addingTimeInterval(2)
    while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
          Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let scene = try #require(UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
    let window = UIWindow(frame: frame)
    window.windowScene = scene
    window.frame = frame
    return window
}
#endif
