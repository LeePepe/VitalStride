import DesignKit
import Foundation
import HealthKit
import HealthKitService
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
import VitalModels
@testable import VitalStride

private actor RecordingHeartDataProvider: HealthDataProviding {
    struct FetchRecord: Sendable {
        let sampleType: HealthSampleType
        let dateRange: DateInterval?
    }

    var pointsByType: [HealthSampleType: [HealthDataPoint]]
    var errorTypes: Set<HealthSampleType> = []
    var customErrorsByType: [HealthSampleType: NSError] = [:]
    var failNextFetchForWindowDurationDays: Int?
    var records: [FetchRecord] = []
    private var pausedFetchTypes: Set<HealthSampleType> = []
    private var fetchEnteredContinuations: [HealthSampleType: CheckedContinuation<Void, Never>] = [:]
    private var fetchReleaseContinuations: [HealthSampleType: CheckedContinuation<Void, Never>] = [:]

    init(pointsByType: [HealthSampleType: [HealthDataPoint]] = [:]) {
        self.pointsByType = pointsByType
    }

    func setPoints(_ points: [HealthDataPoint], for type: HealthSampleType) {
        pointsByType[type] = points
    }

    func setError(_ enabled: Bool, for type: HealthSampleType) {
        if enabled {
            errorTypes.insert(type)
        } else {
            errorTypes.remove(type)
            customErrorsByType.removeValue(forKey: type)
        }
    }

    func setCustomError(_ error: NSError?, for type: HealthSampleType) {
        if let error {
            customErrorsByType[type] = error
            errorTypes.insert(type)
        } else {
            customErrorsByType.removeValue(forKey: type)
            errorTypes.remove(type)
        }
    }

    func pauseNextFetch(for type: HealthSampleType) {
        pausedFetchTypes.insert(type)
    }

    func waitUntilFetchPaused(for type: HealthSampleType) async {
        if fetchReleaseContinuations[type] != nil {
            return
        }
        await withCheckedContinuation { continuation in
            fetchEnteredContinuations[type] = continuation
        }
    }

    func releasePausedFetch(for type: HealthSampleType) {
        fetchReleaseContinuations.removeValue(forKey: type)?.resume()
    }

    func fetchData(
        for sampleType: HealthSampleType,
        dateRange: DateInterval?
    ) async throws -> HealthFetchResult {
        records.append(FetchRecord(sampleType: sampleType, dateRange: dateRange))
        if pausedFetchTypes.remove(sampleType) != nil {
            await withCheckedContinuation { continuation in
                fetchReleaseContinuations[sampleType] = continuation
                fetchEnteredContinuations.removeValue(forKey: sampleType)?.resume()
            }
        }
        if let customError = customErrorsByType[sampleType] {
            throw customError
        }
        if errorTypes.contains(sampleType) {
            throw NSError(domain: "HeartTest", code: 42)
        }
        let all = pointsByType[sampleType] ?? []
        let filtered: [HealthDataPoint]
        if let range = dateRange {
            filtered = all.filter { $0.startDate >= range.start && $0.startDate <= range.end }
        } else {
            filtered = all
        }
        return HealthFetchResult(dataPoints: filtered, deletedObjectIDs: [])
    }

    func fetchedTypes() -> [HealthSampleType] {
        records.map(\.sampleType)
    }

    func recordsFor(_ type: HealthSampleType) -> [FetchRecord] {
        records.filter { $0.sampleType == type }
    }
}

private actor FlakyHeartPersistence: HealthCachePersisting {
    var entries: [String: PersistedCacheEntry] = [:]
    var availableTypes: PersistedAvailableTypes?
    var shouldFailDeleteAll = false

    func setShouldFailDeleteAll(_ fail: Bool) {
        shouldFailDeleteAll = fail
    }

    func loadAll() async throws -> [PersistedCacheEntry] {
        Array(entries.values)
    }

    func load(sampleType: String) async throws -> PersistedCacheEntry? {
        entries[sampleType]
    }

    func upsert(_ entry: PersistedCacheEntry) async throws {
        entries[entry.sampleType] = entry
    }

    func deleteAll() async throws {
        if shouldFailDeleteAll {
            throw NSError(domain: "HeartPersistenceTest", code: 99)
        }
        entries.removeAll()
    }

    func loadAvailableTypes() async throws -> PersistedAvailableTypes? {
        availableTypes
    }

    func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {
        availableTypes = entry
    }

    func deleteAvailableTypes() async throws {
        availableTypes = nil
    }
}

@Suite("HeartAnalyticsState & HealthRevocationCoordinator Tests")
struct HeartAnalyticsStateTests {
    private static func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return cal
    }

    private static func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 9,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private static func makePoint(
        type: HealthSampleType,
        date: Date,
        value: Double,
        unit: String
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: UUID(),
            sampleType: type,
            startDate: date,
            endDate: date.addingTimeInterval(60),
            value: value,
            unit: unit,
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
    }

    @Test("Overview mode never fetches VO2Max or raw heartRate")
    @MainActor
    func overviewModeTieredFetching() async {
        let calendar = Self.makeCalendar()
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: asOf)

        var hrv: [HealthDataPoint] = []
        var rhr: [HealthDataPoint] = []
        for offset in 0..<20 {
            if let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) {
                hrv.append(Self.makePoint(type: .heartRateVariabilitySDNN, date: day.addingTimeInterval(25_200), value: 65, unit: "ms"))
                rhr.append(Self.makePoint(type: .restingHeartRate, date: day.addingTimeInterval(25_200), value: 54, unit: "bpm"))
            }
        }
        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRateVariabilitySDNN: hrv,
            .restingHeartRate: rhr,
            .vo2Max: [Self.makePoint(type: .vo2Max, date: todayStart.addingTimeInterval(36_000), value: 48.0, unit: "mL/kg·min")],
            .heartRate: [Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(36_000), value: 72.0, unit: "bpm")],
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)

        await state.load(cache: cache, asOf: asOf, calendar: calendar)

        let fetched = await provider.fetchedTypes()
        #expect(fetched.contains(.heartRateVariabilitySDNN))
        #expect(fetched.contains(.restingHeartRate))
        #expect(!fetched.contains(.vo2Max))
        #expect(!fetched.contains(.heartRate))
        #expect(state.windowAnalytics?.hrvCorridor.isAvailable == true)
    }

    @Test("Detail mode fetches single-day raw heartRate strictly on demand without wide-window HR fetch")
    @MainActor
    func detailModeSingleDayHeartRateIsolation() async {
        let calendar = Self.makeCalendar()
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 18, calendar: calendar)
        let todayStart = calendar.startOfDay(for: asOf)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart

        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRateVariabilitySDNN: [
                Self.makePoint(type: .heartRateVariabilitySDNN, date: yesterdayStart.addingTimeInterval(25_200), value: 58, unit: "ms"),
                Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(25_200), value: 66, unit: "ms"),
            ],
            .restingHeartRate: [
                Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(25_200), value: 52, unit: "bpm"),
            ],
            .heartRate: [
                Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(28_800), value: 55, unit: "bpm"),
                Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(43_200), value: 115, unit: "bpm"),
                Self.makePoint(type: .heartRate, date: yesterdayStart.addingTimeInterval(36_000), value: 78, unit: "bpm"),
            ],
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)

        await state.load(cache: cache, asOf: asOf, calendar: calendar)

        let hrRecords = await provider.recordsFor(.heartRate)
        #expect(hrRecords.count == 1)
        if let hrInterval = hrRecords.first?.dateRange {
            #expect(hrInterval.duration <= 24 * 3_600)
        }
        #expect(state.selectedDayHeartRate?.minHeartRate == 55)
        #expect(state.selectedDayHeartRate?.maxHeartRate == 115)
        #expect(await cache.cachedTypes().contains(.heartRate) == false)

        let initialWindowGen = state.windowGeneration
        let initialHRGen = state.selectedDayHRGeneration
        if let prevDay = state.stepToPreviousDay() {
            await state.loadSelectedDayHeartRate(dayDate: prevDay, cache: cache, asOf: asOf, calendar: calendar)
        }
        #expect(state.windowGeneration == initialWindowGen)
        #expect(state.selectedDayHRGeneration == initialHRGen + 1)
        #expect(state.selectedDayHeartRate?.avgHeartRate == 78)
    }

    @Test("Window switch error rolls back selectedWindow without clearing existing populated data")
    @MainActor
    func windowSwitchErrorRollsBackSelectedWindow() async {
        let calendar = Self.makeCalendar()
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: asOf)

        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRateVariabilitySDNN: [
                Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(25_200), value: 64, unit: "ms"),
            ],
            .restingHeartRate: [
                Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(25_200), value: 53, unit: "bpm"),
            ],
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: false)

        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadedWindow == .sevenDays)
        #expect(state.windowAnalytics != nil)

        await provider.setError(true, for: .heartRateVariabilitySDNN)
        await state.load(cache: cache, window: .ninetyDays, forceRefresh: true, asOf: asOf, calendar: calendar)

        #expect(state.selectedWindow == .sevenDays)
        #expect(state.failedWindow == .ninetyDays)
        #expect(state.windowAnalytics != nil)
    }

    @Test("Comparable disappearance triggers global revocation while unobserved or transient errors do not")
    @MainActor
    func comparableDisappearancePolicy() async {
        let calendar = Self.makeCalendar()
        let asOf = Self.makeDate(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: asOf)
        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRateVariabilitySDNN: [
                Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(25_200), value: 60, unit: "ms"),
            ],
            .restingHeartRate: [
                Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(25_200), value: 55, unit: "bpm"),
            ],
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)

        var broadcastCount = 0
        let token = coordinator.registerHandler { _ in
            broadcastCount += 1
        }
        defer { coordinator.unregisterHandler(token) }

        await state.load(cache: cache, coordinator: coordinator, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics != nil)
        #expect(broadcastCount == 0)

        // Transient error must NOT trigger revocation.
        await provider.setError(true, for: .heartRateVariabilitySDNN)
        await state.revalidateOnForeground(cache: cache, coordinator: coordinator, asOf: asOf, calendar: calendar)
        #expect(broadcastCount == 0)
        #expect(state.loadState == .error)

        // Silent revocation of HRV (previously observed on todayStart, now empty without error) MUST trigger revocation.
        await provider.setError(false, for: .heartRateVariabilitySDNN)
        await provider.setPoints([], for: .heartRateVariabilitySDNN)
        await state.revalidateOnForeground(cache: cache, coordinator: coordinator, asOf: asOf, calendar: calendar)
        #expect(broadcastCount == 1)
        #expect(state.loadState == .empty)
        #expect(coordinator.revocationEpoch == 1)
    }

    @Test("Failed persistence purge persists across cold-start HealthDataCache instances and blocks L2 reads")
    @MainActor
    func failedPurgeBlocksL2AcrossRestart() async throws {
        let suiteName = "HeartPurgeRestart_\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let persistence = FlakyHeartPersistence()
        let now = Date()
        let sample = Self.makePoint(
            type: .heartRateVariabilitySDNN,
            date: now.addingTimeInterval(-3_600),
            value: 70,
            unit: "ms"
        )
        let encoded = try JSONEncoder().encode([sample])
        try await persistence.upsert(
            PersistedCacheEntry(
                sampleType: HealthSampleType.heartRateVariabilitySDNN.rawValue,
                dataPointsData: encoded,
                fetchedAt: now,
                coveredRangeStart: now.addingTimeInterval(-86_400),
                coveredRangeEnd: now
            )
        )
        await persistence.setShouldFailDeleteAll(true)

        let emptyProvider = RecordingHeartDataProvider()
        let firstCache = HealthDataCache(
            dataProvider: emptyProvider,
            persistence: persistence,
            stateDefaults: UserDefaults(suiteName: suiteName)
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let firstPurgeOk = await coordinator.triggerRevocation(
            cache: firstCache,
            service: nil,
            reason: "test_failed_purge"
        )
        #expect(firstPurgeOk == false)
        #expect(await firstCache.isPersistencePurgePending == true)

        // Simulate process restart with a brand new HealthDataCache pointing at same UserDefaults & persistence.
        let restartedCache = HealthDataCache(
            dataProvider: emptyProvider,
            persistence: persistence,
            stateDefaults: UserDefaults(suiteName: suiteName)
        )
        #expect(await restartedCache.isPersistencePurgePending == true)
        await restartedCache.hydrate(types: Set([HealthSampleType.heartRateVariabilitySDNN]))
        #expect(await restartedCache.cachedTypes().isEmpty)

        // Once persistence recovers, retry purge clears pending flag.
        await persistence.setShouldFailDeleteAll(false)
        let retryPurgeOk = await coordinator.triggerRevocation(
            cache: restartedCache,
            service: nil,
            reason: "test_retry_purge"
        )
        #expect(retryPurgeOk == true)
        #expect(await restartedCache.isPersistencePurgePending == false)
    }

    @Test("HeartOverviewCard VoiceOver label explicitly announces missing today and latest real date")
    @MainActor
    func overviewCardVoiceOverAnnouncesMissingTodayAndRealDate() {
        let state = HeartAnalyticsState.previewPopulated(
            window: .sevenDays,
            isOverviewMode: true,
            todayMissing: true
        )
        guard let analytics = state.windowAnalytics else {
            Issue.record("Expected populated preview analytics")
            return
        }
        let staleLabel = HeartOverviewCard.staleDateLabel(for: analytics)
        #expect(staleLabel != nil)
        let a11y = HeartOverviewCard.populatedAccessibilityLabel(
            analytics: analytics,
            primaryText: "64 ms",
            badge: nil,
            staleRecordDateLabel: staleLabel
        )
        #expect(a11y.contains("64 ms"))
        if let staleLabel {
            #expect(a11y.contains(staleLabel))
        }
    }

    @Test("HeartDetailView More Analysis is strictly local-only with zero remote AI dependencies")
    func heartDetailMoreAnalysisIsStrictlyLocalOnly() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let detailPath = repoRoot
            .appendingPathComponent("VitalStride/Sources/DataSections/HeartDetailView.swift")
            .path
        let detailSource = try String(
            contentsOfFile: detailPath,
            encoding: .utf8
        )
        #expect(!detailSource.contains("AIDataAnalysisSection"))
        #expect(detailSource.contains("HeartSleepCouplingDetailView"))
        #expect(!detailSource.contains("AIAnalysisService"))
        #expect(detailSource.contains("HeartLocalNarrativeBuilder"))
        #expect(detailSource.contains("PlatformHealthDetailActionButton"))
    }

    @Test("Indeterminate probe error keeps L2 hydration unverified and never false-purges")
    @MainActor
    func indeterminateProbeKeepsL2BlockedWithoutFalsePurge() async throws {
        let suiteName = "com.vitalstride.tests.indeterminate.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        struct ThrowingProbe: SampleExistenceProbing {
            struct ProbeFailure: Error {}
            func hasSamples(for sampleType: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                throw ProbeFailure()
            }
        }

        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 7, day: 15, hour: 12, calendar: calendar)
        let provider = RecordingHeartDataProvider()
        let cache = HealthDataCache(
            dataProvider: provider,
            sampleExistenceProber: ThrowingProbe(),
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "indeterminate",
            requireHydrationVerification: true
        )
        await cache.recordObservedDay(now, for: .heartRateVariabilitySDNN, calendar: calendar)

        let coordinator = HealthRevocationCoordinator()
        let probeResult = await coordinator.probeObservedDay(
            for: .heartRateVariabilitySDNN,
            observedDayStart: now,
            cache: cache,
            calendar: calendar
        )
        #expect(probeResult == .failed)
        #expect(coordinator.revocationEpoch == 0)
        #expect(await cache.isHydrationVerified == false)

        // HeartAnalyticsState must never bypass HealthRevocationCoordinator to set hydrationVerified = true.
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: false)
        await state.load(
            cache: cache,
            service: nil,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: now,
            calendar: calendar
        )
        #expect(await cache.isHydrationVerified == false)
    }

    @Test("Detail mode supports HR-only local days without HRV or RHR")
    @MainActor
    func detailModeSupportsHROnlyLocalDay() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 7, day: 15, hour: 15, calendar: calendar)
        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRate: [
                Self.makePoint(
                    type: .heartRate,
                    date: Self.makeDate(year: 2026, month: 7, day: 15, hour: 8, calendar: calendar),
                    value: 58,
                    unit: "count/min"
                ),
                Self.makePoint(
                    type: .heartRate,
                    date: Self.makeDate(year: 2026, month: 7, day: 15, hour: 12, calendar: calendar),
                    value: 110,
                    unit: "count/min"
                )
            ]
        ])

        let cache = HealthDataCache(dataProvider: provider)
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: false)
        await state.load(
            cache: cache,
            service: nil,
            coordinator: nil,
            window: .sevenDays,
            asOf: now,
            calendar: calendar
        )

        #expect(state.windowAnalytics != nil)
        #expect(state.selectedDay != nil)
        #expect(state.selectedDay?.hrvSDNN == nil)
        #expect(state.selectedDay?.restingHeartRate == nil)
        #expect(state.selectedDayHeartRate?.minHeartRate == 58)
        #expect(state.selectedDayHeartRate?.maxHeartRate == 110)
        #expect(state.canStepToPreviousDay == true)
    }

    @Test("Overview SleepAnalyticsState skips raw heartRate and HRV fetches")
    @MainActor
    func overviewSleepStateSkipsHeartRateAndHRV() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 7, day: 15, hour: 10, calendar: calendar)
        let provider = RecordingHeartDataProvider(pointsByType: [
            .sleepAnalysis: [
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .sleepAnalysis,
                    startDate: Self.makeDate(year: 2026, month: 7, day: 14, hour: 23, calendar: calendar),
                    endDate: Self.makeDate(year: 2026, month: 7, day: 15, hour: 7, calendar: calendar),
                    value: 8 * 3600,
                    unit: "s",
                    sleepStage: .asleepCore,
                    sourceName: "Apple Watch"
                )
            ]
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let sleepOverview = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        await sleepOverview.load(
            cache: cache,
            service: nil,
            coordinator: nil,
            window: .sevenDays,
            asOf: now,
            calendar: calendar
        )

        let requested = await provider.fetchedTypes()
        #expect(requested.contains(.sleepAnalysis))
        #expect(!requested.contains(.heartRate))
        #expect(!requested.contains(.heartRateVariabilitySDNN))
    }

    @Test("classifyFreshFetchResult requires full observed-day coverage rather than partial overlap")
    @MainActor
    func comparableEmptyRequiresFullDayCoverage() async {
        let calendar = Self.makeCalendar()
        let observedDay = Self.makeDate(year: 2026, month: 7, day: 10, hour: 0, calendar: calendar)
        let cache = HealthDataCache(dataProvider: RecordingHeartDataProvider())
        await cache.recordObservedDay(observedDay, for: .heartRateVariabilitySDNN, calendar: calendar)

        let coordinator = HealthRevocationCoordinator()
        // Partial overlap: starts mid-day on July 10
        let partialInterval = DateInterval(
            start: Self.makeDate(year: 2026, month: 7, day: 10, hour: 12, calendar: calendar),
            end: Self.makeDate(year: 2026, month: 7, day: 15, hour: 12, calendar: calendar)
        )
        let partialResult = await coordinator.classifyFreshFetchResult(
            for: .heartRateVariabilitySDNN,
            freshPoints: [],
            queriedInterval: partialInterval,
            cache: cache,
            calendar: calendar
        )
        #expect(partialResult == .incomparableEmpty)

        // Full coverage: covers [July 10 00:00, July 11 00:00]
        let fullInterval = DateInterval(
            start: observedDay,
            end: Self.makeDate(year: 2026, month: 7, day: 15, hour: 12, calendar: calendar)
        )
        let fullResult = await coordinator.classifyFreshFetchResult(
            for: .heartRateVariabilitySDNN,
            freshPoints: [],
            queriedInterval: fullInterval,
            cache: cache,
            calendar: calendar
        )
        #expect(fullResult == .comparableEmpty)
    }

    @Test("Detail mode surfaces historical HR-only day when today has no HR/HRV/RHR")
    @MainActor
    func detailModeDiscoversHistoricalHROnlyDay() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 7, day: 15, hour: 15, calendar: calendar)
        let twoDaysAgo = Self.makeDate(year: 2026, month: 7, day: 13, hour: 0, calendar: calendar)

        struct HistoricalHRProbe: SampleExistenceProbing {
            let targetDay: Date
            let calendar: Calendar
            func hasSamples(for sampleType: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                sampleType == .heartRate && self.calendar.isDate(dayStart, inSameDayAs: targetDay)
            }
        }

        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRate: [
                Self.makePoint(
                    type: .heartRate,
                    date: Self.makeDate(year: 2026, month: 7, day: 13, hour: 9, calendar: calendar),
                    value: 62,
                    unit: "bpm"
                ),
                Self.makePoint(
                    type: .heartRate,
                    date: Self.makeDate(year: 2026, month: 7, day: 13, hour: 18, calendar: calendar),
                    value: 118,
                    unit: "bpm"
                )
            ]
        ])
        let cache = HealthDataCache(
            dataProvider: provider,
            sampleExistenceProber: HistoricalHRProbe(targetDay: twoDaysAgo, calendar: calendar)
        )
        let state = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: false)
        await state.load(
            cache: cache,
            service: nil,
            coordinator: nil,
            window: .sevenDays,
            asOf: now,
            calendar: calendar
        )

        #expect(state.loadState.windowAnalytics != nil)
        #expect(state.selectedDayDate == twoDaysAgo)
        #expect(state.selectedDayHeartRate?.minHeartRate == 62)
        #expect(state.selectedDayHeartRate?.maxHeartRate == 118)
    }

    @Test("Post-midnight sleep sample records real startDate day so foreground probe never false-purges")
    @MainActor
    func postMidnightSleepRecordsRealSampleDay() async {
        let calendar = Self.makeCalendar()
        // Sleep started at 00:30 on July 15 (attributed to night of July 14 under 18:00 anchor).
        let sleepStart = Self.makeDate(year: 2026, month: 7, day: 15, hour: 0, calendar: calendar)
            .addingTimeInterval(30 * 60)
        let sleepEnd = Self.makeDate(year: 2026, month: 7, day: 15, hour: 7, calendar: calendar)
        let now = Self.makeDate(year: 2026, month: 7, day: 15, hour: 10, calendar: calendar)
        let july15Start = calendar.startOfDay(for: sleepStart)

        struct ExactStartDateSleepProbe: SampleExistenceProbing {
            let sampleDay: Date
            let calendar: Calendar
            func hasSamples(for sampleType: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                sampleType == .sleepAnalysis && self.calendar.isDate(dayStart, inSameDayAs: sampleDay)
            }
        }

        let provider = RecordingHeartDataProvider(pointsByType: [
            .sleepAnalysis: [
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .sleepAnalysis,
                    startDate: sleepStart,
                    endDate: sleepEnd,
                    value: sleepEnd.timeIntervalSince(sleepStart),
                    unit: "s",
                    sleepStage: .asleepCore,
                    sourceName: "Apple Watch"
                )
            ]
        ])
        let cache = HealthDataCache(
            dataProvider: provider,
            sampleExistenceProber: ExactStartDateSleepProbe(sampleDay: july15Start, calendar: calendar)
        )
        let sleepState = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: false)
        await sleepState.load(
            cache: cache,
            service: nil,
            coordinator: nil,
            window: .sevenDays,
            asOf: now,
            calendar: calendar
        )

        let recordedDay = await cache.lastObservedDay(for: .sleepAnalysis)
        #expect(recordedDay == july15Start)

        let coordinator = HealthRevocationCoordinator()
        let probeResult = await coordinator.probeObservedDay(
            for: .sleepAnalysis,
            observedDayStart: recordedDay ?? july15Start,
            cache: cache,
            calendar: calendar
        )
        #expect(probeResult == .observed)
        #expect(coordinator.revocationEpoch == 0)
    }

    @Test("Legacy 18:00 night-anchored sleep metadata with 00:30 post-midnight sample does not trigger false purge")
    @MainActor
    func legacy18hSleepMetadataPostMidnightDoesNotFalsePurge() async {
        let calendar = Self.makeCalendar()
        let july14Start = Self.makeDate(year: 2026, month: 7, day: 14, hour: 0, calendar: calendar)
        let postMidnightSampleStart = Self.makeDate(year: 2026, month: 7, day: 15, hour: 0, calendar: calendar)
            .addingTimeInterval(30 * 60)

        struct IntervalSleepProbe: SampleExistenceProbing, Sendable {
            let sampleStart: Date

            func hasSamples(for sampleType: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                let start = calendar.startOfDay(for: dayStart)
                let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
                return sampleStart >= start && sampleStart < end
            }

            func hasSamples(for sampleType: HealthSampleType, in dateRange: DateInterval) async throws -> Bool {
                sampleType == .sleepAnalysis && dateRange.contains(sampleStart)
            }
        }

        let suiteName = "vitalstride.test.legacy-sleep-probe.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let cache = HealthDataCache(
            dataProvider: RecordingHeartDataProvider(pointsByType: [:]),
            sampleExistenceProber: IntervalSleepProbe(sampleStart: postMidnightSampleStart),
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "legacy-sleep"
        )
        // Simulate legacy 18:00 night-anchor metadata recorded under July 14 while the sample
        // actually started post-midnight at July 15 00:30.
        await cache.recordObservedDay(july14Start, for: .sleepAnalysis, calendar: calendar)

        let coordinator = HealthRevocationCoordinator()
        let probeResult = await coordinator.probeObservedDay(
            for: .sleepAnalysis,
            observedDayStart: july14Start,
            cache: cache,
            calendar: calendar
        )
        #expect(probeResult == .observed)
        #expect(coordinator.revocationEpoch == 0)
    }

    @Test("Empty silent-revocation probe does not open unverified persisted L2 cache")
    @MainActor
    func emptySilentRevocationProbeDoesNotOpenUnverifiedL2() async {
        let suiteName = "vitalstride.test.unverified-l2.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        actor SeededL2Persistence: HealthCachePersisting {
            func loadAll() async throws -> [PersistedCacheEntry] {
                [
                    PersistedCacheEntry(
                        sampleType: HealthSampleType.heartRateVariabilitySDNN.rawValue,
                        dataPointsData: Data("[]".utf8),
                        fetchedAt: Date(),
                        coveredRangeStart: Date(timeIntervalSinceNow: -86_400),
                        coveredRangeEnd: Date()
                    )
                ]
            }
            func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
            func upsert(_ entry: PersistedCacheEntry) async throws {}
            func deleteAll() async throws {}
            func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
            func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
            func deleteAvailableTypes() async throws {}
        }

        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let service = HealthKitService(
            healthStore: mockStore,
            deviceIdentifier: "test-unverified-l2"
        )
        let cache = HealthDataCache(
            dataProvider: service,
            persistence: SeededL2Persistence(),
            sampleExistenceProber: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "unverified-l2",
            requireHydrationVerification: true
        )

        let coordinator = HealthRevocationCoordinator()
        let verified = await coordinator.verifyAndHydrateOnLaunch(
            cache: cache,
            service: service,
            hydrateTypes: [.heartRateVariabilitySDNN]
        )
        #expect(verified == false)
        #expect(await cache.isHydrationVerified == false)
    }

    @Test("Persisted L2 inventory read failure fails closed without opening unverified L2")
    @MainActor
    func persistedInventoryReadFailureFailsClosed() async {
        let suiteName = "vitalstride.test.inventory-fail-closed.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        actor FailingInventoryPersistence: HealthCachePersisting {
            struct InventoryReadError: Error {}
            func loadAll() async throws -> [PersistedCacheEntry] { throw InventoryReadError() }
            func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
            func upsert(_ entry: PersistedCacheEntry) async throws {}
            func deleteAll() async throws {}
            func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
            func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
            func deleteAvailableTypes() async throws {}
        }

        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let service = HealthKitService(
            healthStore: mockStore,
            deviceIdentifier: "test-inventory-fail-closed"
        )
        let cache = HealthDataCache(
            dataProvider: service,
            persistence: FailingInventoryPersistence(),
            sampleExistenceProber: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "inventory-fail-closed",
            requireHydrationVerification: true
        )

        let coordinator = HealthRevocationCoordinator()
        let verified = await coordinator.verifyAndHydrateOnLaunch(
            cache: cache,
            service: service,
            hydrateTypes: [.heartRateVariabilitySDNN]
        )
        #expect(verified == false)
        #expect(await cache.isHydrationVerified == false)
    }

    @Test("Indeterminate access hides in-memory overview insights without deleting persisted disk cache")
    @MainActor
    func indeterminateAccessHidesInMemoryInsightsWithoutDeletingDiskCache() async throws {
        let schema = Schema([OverviewInsightCache.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let cached = OverviewInsightCache(
            contentJSON: "[]",
            generatedAt: Date(),
            expiresAt: Date(timeIntervalSinceNow: 3_600)
        )
        context.insert(cached)
        try context.save()

        let state = OverviewDynamicState()
        state.resetInMemoryForIndeterminateAccess()

        if case .fallback = state.layoutState {
            // Expected: unverified health insights hidden in memory.
        } else {
            Issue.record("Expected layoutState == .fallback after indeterminate access reset")
        }

        let remaining = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(remaining.count == 1)
    }

    @Test("Mixed observed-day metadata and unverified persisted L2 type blocks L2 hydration")
    @MainActor
    func mixedObservedDayAndUnverifiedPersistedL2BlocksHydration() async {
        let suiteName = "vitalstride.test.mixed-l2-inventory.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        actor MixedL2Persistence: HealthCachePersisting {
            func loadAll() async throws -> [PersistedCacheEntry] {
                [
                    PersistedCacheEntry(
                        sampleType: HealthSampleType.stepCount.rawValue,
                        dataPointsData: Data("[]".utf8),
                        fetchedAt: Date(),
                        coveredRangeStart: Date(timeIntervalSinceNow: -86_400),
                        coveredRangeEnd: Date()
                    ),
                    PersistedCacheEntry(
                        sampleType: HealthSampleType.heartRateVariabilitySDNN.rawValue,
                        dataPointsData: Data("[]".utf8),
                        fetchedAt: Date(),
                        coveredRangeStart: Date(timeIntervalSinceNow: -86_400),
                        coveredRangeEnd: Date()
                    )
                ]
            }
            func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
            func upsert(_ entry: PersistedCacheEntry) async throws {}
            func deleteAll() async throws {}
            func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
            func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
            func deleteAvailableTypes() async throws {}
        }

        struct StepCountOnlyProbe: SampleExistenceProbing, Sendable {
            func hasSamples(for type: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                type == .stepCount
            }
            func hasSamples(for type: HealthSampleType, in dateRange: DateInterval) async throws -> Bool {
                type == .stepCount
            }
        }

        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let service = HealthKitService(
            healthStore: mockStore,
            deviceIdentifier: "test-mixed-l2-inventory"
        )
        let cache = HealthDataCache(
            dataProvider: service,
            persistence: MixedL2Persistence(),
            sampleExistenceProber: StepCountOnlyProbe(),
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "mixed-l2-inventory",
            requireHydrationVerification: true
        )
        let calendar = Calendar.current
        await cache.recordObservedDay(
            Date(),
            for: .stepCount,
            calendar: calendar
        )

        let coordinator = HealthRevocationCoordinator()
        let verified = await coordinator.verifyAndHydrateOnLaunch(
            cache: cache,
            service: service,
            hydrateTypes: [.stepCount, .heartRateVariabilitySDNN],
            calendar: calendar
        )
        #expect(verified == false)
        #expect(await cache.isHydrationVerified == false)
    }

    @Test("Observed-day metadata with failing persisted L2 inventory read fails closed")
    @MainActor
    func observedDayWithFailingInventoryReadFailsClosed() async {
        let suiteName = "vitalstride.test.observed-failing-inventory.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        actor FailingInventoryPersistence: HealthCachePersisting {
            struct InventoryReadError: Error {}
            func loadAll() async throws -> [PersistedCacheEntry] { throw InventoryReadError() }
            func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
            func upsert(_ entry: PersistedCacheEntry) async throws {}
            func deleteAll() async throws {}
            func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
            func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
            func deleteAvailableTypes() async throws {}
        }

        struct AlwaysObservedProbe: SampleExistenceProbing, Sendable {
            func hasSamples(for type: HealthSampleType, onLocalDay dayStart: Date, calendar: Calendar) async throws -> Bool {
                true
            }
            func hasSamples(for type: HealthSampleType, in dateRange: DateInterval) async throws -> Bool {
                true
            }
        }

        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let service = HealthKitService(
            healthStore: mockStore,
            deviceIdentifier: "test-observed-failing-inventory"
        )
        let cache = HealthDataCache(
            dataProvider: service,
            persistence: FailingInventoryPersistence(),
            sampleExistenceProber: AlwaysObservedProbe(),
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "observed-failing-inventory",
            requireHydrationVerification: true
        )
        await cache.recordObservedDay(
            Date(),
            for: .stepCount,
            calendar: .current
        )

        let coordinator = HealthRevocationCoordinator()
        let verified = await coordinator.verifyAndHydrateOnLaunch(
            cache: cache,
            service: service,
            hydrateTypes: [.stepCount]
        )
        #expect(verified == false)
        #expect(await cache.isHydrationVerified == false)
    }

    @Test("Confirmed revocation with local workouts enters non-loading workout-only fallback")
    @MainActor
    func confirmedRevocationWithLocalWorkoutsEntersWorkoutOnlyFallback() async throws {
        let schema = Schema([OverviewInsightCache.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.insert(
            OverviewInsightCache(
                contentJSON: "[]",
                generatedAt: Date(),
                expiresAt: Date(timeIntervalSinceNow: 3_600)
            )
        )
        try context.save()

        let state = OverviewDynamicState()
        state.resetForAuthorizationRevoked(container: container)
        state.enterWorkoutOnlyFallback()

        if case .fallback = state.layoutState {
            // Expected: non-loading fallback for local workouts.
        } else {
            Issue.record("Expected layoutState == .fallback after entering workout-only fallback")
        }
        let loading = OverviewView.isAnyLoading(
            snapshotIsLoading: false,
            snapshotIsAuthorized: false,
            hasWorkoutData: true,
            dynamicLayoutState: state.layoutState
        )
        #expect(loading == false)

        let remaining = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(remaining.isEmpty)
    }

    @Test("Production overview orchestration blocks holistic/dynamic and enters fallback on mid-flight revocation")
    @MainActor
    func revocationDuringActiveOverviewSubLoadBlocksHolisticAndDynamicAndStaysFallback() async throws {
        let suiteName = "vitalstride.test.overview-subload-revocation.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let schema = Schema([OverviewInsightCache.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.insert(
            OverviewInsightCache(
                contentJSON: "[]",
                generatedAt: Date(),
                expiresAt: Date(timeIntervalSinceNow: 3_600)
            )
        )
        try context.save()

        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let startEpoch = coordinator.revocationEpoch
        let dynamicState = OverviewDynamicState()
        let snapshotState = HealthSnapshotState()
        snapshotState.isAuthorized = true

        var revocationHandlerCalled = false
        let token = coordinator.registerHandler { _ in
            revocationHandlerCalled = true
            snapshotState.resetForAuthorizationRevoked()
            dynamicState.resetForAuthorizationRevoked(container: container)
            dynamicState.enterWorkoutOnlyFallback()
        }
        defer { coordinator.unregisterHandler(token) }

        let mockStore = MockHealthStore()
        let service = HealthKitService(healthStore: mockStore, deviceIdentifier: "test-subload-revocation")
        let cache = HealthDataCache(
            dataProvider: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "subload-revocation"
        )

        var subLoadStarted: CheckedContinuation<Void, Never>?
        var releaseSubLoad: CheckedContinuation<Void, Never>?
        var instinctSnapshotCalled = false
        var holisticCalled = false
        var dynamicCalled = false
        var blockedFallbackCalled = false

        let task = Task { @MainActor in
            await OverviewView.runPostSnapshotPhases(
                startEpoch: startEpoch,
                currentEpoch: { coordinator.revocationEpoch },
                isAuthorized: { snapshotState.isAuthorized },
                onBlockedByRevocation: {
                    blockedFallbackCalled = true
                    dynamicState.enterWorkoutOnlyFallback()
                },
                runSubLoads: {
                    subLoadStarted?.resume()
                    subLoadStarted = nil
                    await withCheckedContinuation { continuation in
                        releaseSubLoad = continuation
                    }
                },
                loadInstinctSnapshot: {
                    instinctSnapshotCalled = true
                },
                runHolistic: { _ in
                    holisticCalled = true
                },
                runDynamic: {
                    dynamicCalled = true
                }
            )
        }

        await withCheckedContinuation { continuation in
            subLoadStarted = continuation
        }
        _ = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "subload_revocation"
        )
        releaseSubLoad?.resume()
        releaseSubLoad = nil
        await task.value

        #expect(revocationHandlerCalled == true)
        #expect(blockedFallbackCalled == true)
        #expect(instinctSnapshotCalled == false)
        #expect(holisticCalled == false)
        #expect(dynamicCalled == false)
        #expect(coordinator.revocationEpoch > startEpoch)

        if case .fallback = dynamicState.layoutState {
            // Expected: stays in workout-only fallback and never enters holistic/dynamic loadInitial.
        } else {
            Issue.record("Expected dynamicState.layoutState == .fallback after mid-flight sub-load revocation")
        }

        let remaining = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(remaining.isEmpty)
    }

    @Test("Cancelled overview task exits without mutating shared dynamicState into fallback")
    @MainActor
    func cancelledOverviewTaskDoesNotOverwriteSharedStateWithFallback() async {
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let startEpoch = coordinator.revocationEpoch
        let dynamicState = OverviewDynamicState()
        let snapshotState = HealthSnapshotState()
        snapshotState.isAuthorized = true

        var subLoadStarted: CheckedContinuation<Void, Never>?
        var releaseSubLoad: CheckedContinuation<Void, Never>?
        var blockedFallbackCalled = false
        var holisticCalled = false
        var dynamicCalled = false

        let task = Task { @MainActor in
            await OverviewView.runPostSnapshotPhases(
                startEpoch: startEpoch,
                currentEpoch: { coordinator.revocationEpoch },
                isAuthorized: { snapshotState.isAuthorized },
                onBlockedByRevocation: {
                    blockedFallbackCalled = true
                    dynamicState.enterWorkoutOnlyFallback()
                },
                runSubLoads: {
                    subLoadStarted?.resume()
                    subLoadStarted = nil
                    await withCheckedContinuation { continuation in
                        releaseSubLoad = continuation
                    }
                },
                loadInstinctSnapshot: {},
                runHolistic: { _ in
                    holisticCalled = true
                },
                runDynamic: {
                    dynamicCalled = true
                }
            )
        }

        await withCheckedContinuation { continuation in
            subLoadStarted = continuation
        }
        task.cancel()
        releaseSubLoad?.resume()
        releaseSubLoad = nil
        await task.value

        #expect(blockedFallbackCalled == false)
        #expect(holisticCalled == false)
        #expect(dynamicCalled == false)
        if case .loading = dynamicState.layoutState {
            // Expected: cancelled stale task leaves shared dynamicState untouched.
        } else {
            Issue.record("Expected cancelled task to leave dynamicState.layoutState untouched (.loading)")
        }
    }

    @Test("Revocation or cancellation during instinctSnapshot load blocks holistic and dynamic phases")
    @MainActor
    func revocationAndCancellationDuringInstinctSnapshotLoadBlockHolisticAndDynamic() async throws {
        let suiteName = "vitalstride.test.overview-instinct-revocation.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let schema = Schema([OverviewInsightCache.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        context.insert(
            OverviewInsightCache(
                contentJSON: "[]",
                generatedAt: Date(),
                expiresAt: Date(timeIntervalSinceNow: 3_600)
            )
        )
        try context.save()

        // 1. Revocation while loadInstinctSnapshot is suspended blocks holistic/dynamic and enters fallback.
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let startEpoch = coordinator.revocationEpoch
        let dynamicState = OverviewDynamicState()
        let snapshotState = HealthSnapshotState()
        snapshotState.isAuthorized = true

        let token = coordinator.registerHandler { _ in
            snapshotState.resetForAuthorizationRevoked()
            dynamicState.resetForAuthorizationRevoked(container: container)
            dynamicState.enterWorkoutOnlyFallback()
        }
        defer { coordinator.unregisterHandler(token) }

        let mockStore = MockHealthStore()
        let service = HealthKitService(healthStore: mockStore, deviceIdentifier: "test-instinct-revocation")
        let cache = HealthDataCache(
            dataProvider: service,
            stateDefaults: UserDefaults(suiteName: suiteName),
            stateKeyPrefix: "instinct-revocation"
        )

        var snapshotStarted: CheckedContinuation<Void, Never>?
        var releaseSnapshot: CheckedContinuation<Void, Never>?
        var holisticCalled = false
        var dynamicCalled = false
        var blockedFallbackCalled = false

        let revocationTask = Task { @MainActor in
            await OverviewView.runPostSnapshotPhases(
                startEpoch: startEpoch,
                currentEpoch: { coordinator.revocationEpoch },
                isAuthorized: { snapshotState.isAuthorized },
                onBlockedByRevocation: {
                    blockedFallbackCalled = true
                    dynamicState.enterWorkoutOnlyFallback()
                },
                runSubLoads: {},
                loadInstinctSnapshot: {
                    snapshotStarted?.resume()
                    snapshotStarted = nil
                    await withCheckedContinuation { continuation in
                        releaseSnapshot = continuation
                    }
                },
                runHolistic: { _ in
                    holisticCalled = true
                },
                runDynamic: {
                    dynamicCalled = true
                }
            )
        }

        await withCheckedContinuation { continuation in
            snapshotStarted = continuation
        }
        _ = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "instinct_snapshot_revocation"
        )
        releaseSnapshot?.resume()
        releaseSnapshot = nil
        await revocationTask.value

        #expect(blockedFallbackCalled == true)
        #expect(holisticCalled == false)
        #expect(dynamicCalled == false)
        if case .fallback = dynamicState.layoutState {
            // Expected
        } else {
            Issue.record("Expected dynamicState.layoutState == .fallback after revocation during instinctSnapshot")
        }
        let remaining = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(remaining.isEmpty)

        // 2. Cancellation while loadInstinctSnapshot is suspended exits silently without mutating dynamicState.
        let cancelDynamicState = OverviewDynamicState()
        let cancelSnapshotState = HealthSnapshotState()
        cancelSnapshotState.isAuthorized = true
        let cancelStartEpoch = coordinator.revocationEpoch
        var cancelStarted: CheckedContinuation<Void, Never>?
        var cancelRelease: CheckedContinuation<Void, Never>?
        var cancelFallbackCalled = false
        var cancelHolisticCalled = false
        var cancelDynamicCalled = false

        let cancelTask = Task { @MainActor in
            await OverviewView.runPostSnapshotPhases(
                startEpoch: cancelStartEpoch,
                currentEpoch: { coordinator.revocationEpoch },
                isAuthorized: { cancelSnapshotState.isAuthorized },
                onBlockedByRevocation: {
                    cancelFallbackCalled = true
                    cancelDynamicState.enterWorkoutOnlyFallback()
                },
                runSubLoads: {},
                loadInstinctSnapshot: {
                    cancelStarted?.resume()
                    cancelStarted = nil
                    await withCheckedContinuation { continuation in
                        cancelRelease = continuation
                    }
                },
                runHolistic: { _ in
                    cancelHolisticCalled = true
                },
                runDynamic: {
                    cancelDynamicCalled = true
                }
            )
        }

        await withCheckedContinuation { continuation in
            cancelStarted = continuation
        }
        cancelTask.cancel()
        cancelRelease?.resume()
        cancelRelease = nil
        await cancelTask.value

        #expect(cancelFallbackCalled == false)
        #expect(cancelHolisticCalled == false)
        #expect(cancelDynamicCalled == false)
        if case .loading = cancelDynamicState.layoutState {
            // Expected: cancelled task does not overwrite shared dynamicState.
        } else {
            Issue.record("Expected cancelled task during instinctSnapshot to leave dynamicState untouched (.loading)")
        }
    }

    // MARK: - Heart 3-Tier Redesign (L1 H1 Option 2, L2 v01, L3 Sheets, SWR, Privacy & macOS)

    @Test("L1 H1 Option-2 vertical tick ruler computes bounded corridor ratios and degrades honestly without baseline")
    @MainActor
    func h1Option2CorridorRulerMetricsAndA11y() {
        let now = Date()
        let readyCorridor = HeartBaselineCorridor(
            observedDays: 24,
            requiredDays: 14,
            isAvailable: true,
            mean: 63.0,
            standardDeviation: 9.0,
            lowerBound: 54.0,
            upperBound: 72.0,
            windowStartDay: now.addingTimeInterval(-60 * 86_400),
            windowEndDay: now.addingTimeInterval(-86_400)
        )
        let metrics = HeartOverviewCard.hrvCorridorRulerMetrics(hrv: 68.0, corridor: readyCorridor)
        #expect(metrics != nil)
        if let metrics {
            #expect(metrics.lowerBoundInt == 54)
            #expect(metrics.upperBoundInt == 72)
            #expect(metrics.bandStartRatio > 0.0 && metrics.bandStartRatio < metrics.bandEndRatio)
            #expect(metrics.bandEndRatio < 1.0)
            if let marker = metrics.markerRatio {
                #expect(marker >= metrics.bandStartRatio && marker <= metrics.bandEndRatio)
            } else {
                Issue.record("Expected non-nil marker ratio when HRV is present")
            }
        }

        let buildingCorridor = HeartBaselineCorridor(
            observedDays: 5,
            requiredDays: 14,
            isAvailable: false,
            mean: nil,
            standardDeviation: nil,
            lowerBound: nil,
            upperBound: nil,
            windowStartDay: now.addingTimeInterval(-60 * 86_400),
            windowEndDay: now.addingTimeInterval(-86_400)
        )
        #expect(HeartOverviewCard.hrvCorridorRulerMetrics(hrv: 68.0, corridor: buildingCorridor) == nil)

        let populatedState = HeartAnalyticsState.previewPopulated(window: .sevenDays, isOverviewMode: true)
        guard let analytics = populatedState.windowAnalytics else {
            Issue.record("Expected preview populated analytics")
            return
        }
        let hrvA11y = HeartOverviewCard.hrvTileAccessibilityLabel(for: analytics)
        let rhrA11y = HeartOverviewCard.rhrTileAccessibilityLabel(for: analytics)
        #expect(hrvA11y.contains("ms"))
        #expect(rhrA11y.contains("bpm"))
        #expect(HeartOverviewCard.usesVerticalAccessibilityStack(for: .large) == false)
        #expect(HeartOverviewCard.usesVerticalAccessibilityStack(for: .accessibility1) == true)
    }

    @Test("True SWR foreground revalidation keeps populated data visible without flashing loading")
    @MainActor
    func swrForegroundRevalidationDoesNotFlashLoading() async {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        var hrvPoints: [HealthDataPoint] = []
        var rhrPoints: [HealthDataPoint] = []
        for offset in 0..<20 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let sampleTime = day.addingTimeInterval(7 * 3_600)
            hrvPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .heartRateVariabilitySDNN,
                    startDate: sampleTime,
                    endDate: sampleTime.addingTimeInterval(60),
                    value: 64.0,
                    unit: "ms",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
            rhrPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .restingHeartRate,
                    startDate: sampleTime,
                    endDate: sampleTime.addingTimeInterval(60),
                    value: 53.0,
                    unit: "bpm",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
        }

        let provider = RecordingHeartDataProvider(pointsByType: [
            .heartRateVariabilitySDNN: hrvPoints,
            .restingHeartRate: rhrPoints
        ])
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)

        await state.load(cache: cache, service: nil, coordinator: coordinator, window: .thirtyDays, asOf: now, calendar: calendar)
        #expect(state.windowAnalytics != nil)

        var sawLoadingDuringSWR = false
        state.onDidCheckPendingPurgeForTesting = {
            if case .loading = state.loadState {
                sawLoadingDuringSWR = true
            }
        }

        await state.revalidateOnForeground(
            cache: cache,
            service: nil,
            coordinator: coordinator,
            window: .thirtyDays,
            asOf: now,
            calendar: calendar
        )
        #expect(sawLoadingDuringSWR == false)
        #expect(state.windowAnalytics != nil)
        #expect(state.isRefreshing == false)

        // Pure counter Retry trigger strictly advances without storing any view-capturing closure.
        let firstTrigger = HeartDetailView.nextRetryLoadTrigger(after: 0)
        let secondTrigger = HeartDetailView.nextRetryLoadTrigger(after: firstTrigger)
        #expect(firstTrigger == 1)
        #expect(secondTrigger == 2)
        #expect(HeartDetailView.nextRetryLoadTrigger(after: .max) == 0)
    }

    @Test("Uncoordinated revocation or failed persistence purge scrubs health values, closes sheet, and fails closed to error")
    @MainActor
    func failedPurgeAndNilCoordinatorFailClosedAndCloseSheet() async {
        let state = HeartAnalyticsState.previewPopulated(window: .thirtyDays, isOverviewMode: false)
        state.activeSheet = .hrvCorridor
        #expect(state.windowAnalytics != nil)
        #expect(state.activeSheet == .hrvCorridor)

        // Synchronous pre-purge scrub immediately hides populated values and closes active sheet.
        state.scrubInMemoryHealthValuesBeforePurge()
        #expect(state.windowAnalytics == nil)
        #expect(state.activeSheet == nil)
        #expect(state.isAccessVerified == false)

        // Incomplete purge must fail closed to retryable .error (never .empty).
        state.applyCompletedPurgeOutcome(newEpoch: 3, persistencePurgeSucceeded: false)
        #expect(state.loadState == .error)
        #expect(state.activeSheet == nil)
        #expect(state.hasUnpurgedHeartData == true)

        // Confirmed purge transitions cleanly to .empty.
        state.applyCompletedPurgeOutcome(newEpoch: 4, persistencePurgeSucceeded: true)
        #expect(state.loadState == .empty)
        #expect(state.hasUnpurgedHeartData == false)
    }

    @Test("Explicit HealthKit authorization denial is detected even when wrapped in queryFailed")
    func explicitHealthKitDenialClassification() {
        let denied = NSError(domain: HKErrorDomain, code: HKError.Code.errorAuthorizationDenied.rawValue)
        let wrapped = HealthKitServiceError.queryFailed(underlying: denied)
        let transient = NSError(domain: HKErrorDomain, code: HKError.Code.errorDatabaseInaccessible.rawValue)
        #expect(HeartAnalyticsState.isExplicitHealthKitAuthorizationDenial(denied) == true)
        #expect(HeartAnalyticsState.isExplicitHealthKitAuthorizationDenial(wrapped) == true)
        #expect(HeartAnalyticsState.isExplicitHealthKitAuthorizationDenial(transient) == false)
    }

    @Test("OverviewView RefreshOwnership fence blocks stale outer heart refresh and reconciles revoked state")
    @MainActor
    func overviewHeartRefreshOwnershipFence() async {
        let cache = HealthDataCache(dataProvider: RecordingHeartDataProvider())
        let coordinator = HealthRevocationCoordinator()
        let heartState = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)

        let staleOwnership = heartState.captureRefreshOwnership(coordinator: coordinator)
        // Simulate a newer load advancing invocation/generation while the outer snapshot was suspended.
        heartState.markLoading()
        var subLoadExecuted = false
        let allowed = await OverviewView.runAuthorizedHeartOverviewSubLoad(
            heartState: heartState,
            coordinator: coordinator,
            ownership: staleOwnership
        ) {
            subLoadExecuted = true
        }
        #expect(allowed == false)
        #expect(subLoadExecuted == false)

        // Fresh ownership reconciles revoked state fail-closed when coordinator is nil.
        let freshState = HeartAnalyticsState.previewPopulated(window: .sevenDays, isOverviewMode: true)
        let freshOwnership = freshState.captureRefreshOwnership(coordinator: nil)
        let reconciled = await OverviewView.reconcileRevokedHeartOverview(
            heartState: freshState,
            cache: cache,
            coordinator: nil,
            ownership: freshOwnership,
            isStillUnauthorized: { true }
        )
        #expect(reconciled == true)
        #expect(freshState.loadState == .error)
    }

    @Test("90D and 1Y suppress per-day point markers and accessibility sizes collapse bottom grid to single column")
    @MainActor
    func longWindowPointMarkerSuppressionAndAccessibilityGrid() {
        #expect(HeartHRVCorridorChart.showsPointMarkers(for: .sevenDays) == true)
        #expect(HeartHRVCorridorChart.showsPointMarkers(for: .thirtyDays) == true)
        #expect(HeartHRVCorridorChart.showsPointMarkers(for: .ninetyDays) == false)
        #expect(HeartHRVCorridorChart.showsPointMarkers(for: .oneYear) == false)

        #expect(HeartRHRTrendChart.showsPointMarkers(for: .sevenDays) == true)
        #expect(HeartRHRTrendChart.showsPointMarkers(for: .thirtyDays) == true)
        #expect(HeartRHRTrendChart.showsPointMarkers(for: .ninetyDays) == false)
        #expect(HeartRHRTrendChart.showsPointMarkers(for: .oneYear) == false)

        #expect(HeartDetailView.usesSingleColumnBottomGrid(for: .large) == false)
        #expect(HeartDetailView.usesSingleColumnBottomGrid(for: .accessibility2) == true)
    }

    @Test("macOS 7-day trend summary uses newest suffix(7) observations and formats empty as --")
    @MainActor
    func macOSTrendSummaryUsesNewestSevenDaysAndEmptyPlaceholder() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        // 15 days where oldest days are ~40 ms and newest 7 days are 71..77 ms.
        var hrvPoints: [HealthDataPoint] = []
        for offset in 0..<15 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let value = offset < 7 ? Double(77 - offset) : 40.0
            hrvPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .heartRateVariabilitySDNN,
                    startDate: day.addingTimeInterval(7 * 3_600),
                    endDate: day.addingTimeInterval(7 * 3_600 + 60),
                    value: value,
                    unit: "ms",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
        }
        let calc = HeartRecoveryAnalyticsCalculator()
        let populatedAnalytics = calc.analyzeWindow(
            hrvPoints: hrvPoints,
            restingHeartRatePoints: [],
            window: .thirtyDays,
            asOf: now,
            calendar: calendar
        )
        let summary = HeartDetailView.macOSTrendSummary(for: populatedAnalytics)
        #expect(summary.points.count == 7)
        #expect(summary.minimum == 71.0)
        #expect(summary.maximum == 77.0)
        #expect(summary.averageFormatted == "74 ms")

        // Sparse calendar-day slice: observations only on days 10..14 ago (outside trailing 7 calendar days)
        // must NOT leak older days into the trailing 7-day calendar summary.
        var oldOnlyPoints: [HealthDataPoint] = []
        for offset in 10..<15 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            oldOnlyPoints.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .heartRateVariabilitySDNN,
                    startDate: day.addingTimeInterval(7 * 3_600),
                    endDate: day.addingTimeInterval(7 * 3_600 + 60),
                    value: 50.0,
                    unit: "ms",
                    sleepStage: nil,
                    sourceName: "Apple Watch"
                )
            )
        }
        let oldOnlyAnalytics = calc.analyzeWindow(
            hrvPoints: oldOnlyPoints,
            restingHeartRatePoints: [],
            window: .thirtyDays,
            asOf: now,
            calendar: calendar
        )
        let oldOnlySummary = HeartDetailView.macOSTrendSummary(for: oldOnlyAnalytics)
        #expect(oldOnlySummary.points.isEmpty)
        #expect(oldOnlySummary.averageFormatted == "--")

        let emptyAnalytics = calc.analyzeWindow(
            hrvPoints: [],
            restingHeartRatePoints: [],
            window: .thirtyDays,
            asOf: now,
            calendar: calendar
        )
        let emptySummary = HeartDetailView.macOSTrendSummary(for: emptyAnalytics)
        #expect(emptySummary.points.isEmpty)
        #expect(emptySummary.averageFormatted == "--")
        #expect(emptySummary.minimumFormatted == "--")
        #expect(emptySummary.maximumFormatted == "--")
    }

    @Test("Async end-to-end: explicit raw HR denial triggers global HealthRevocationCoordinator purge and closes sheet before await")
    @MainActor
    func asyncRawHRDenialTriggersGlobalPurgeAndScrubsBeforeAwait() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 64, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(7 * 3_600), value: 53, unit: "bpm")
                ],
                .heartRate: [
                    Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(9 * 3_600), value: 72, unit: "bpm")
                ]
            ]
        )
        let persistence = FlakyHeartPersistence()
        let cache = HealthDataCache(dataProvider: provider, persistence: persistence)
        let coordinator = HealthRevocationCoordinator()
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)

        await state.load(cache: cache, coordinator: coordinator, window: .thirtyDays, asOf: now, calendar: calendar)
        #expect(state.windowAnalytics != nil)
        state.activeSheet = .allDayHeartRate

        let denied = NSError(domain: HKErrorDomain, code: HKError.Code.errorAuthorizationDenied.rawValue)
        await provider.setCustomError(denied, for: .heartRate)

        let initialEpoch = coordinator.revocationEpoch
        var resumeGate: CheckedContinuation<Void, Never>?
        var enteredSuspendedAwait = false
        var gateWaiter: CheckedContinuation<Void, Never>?
        state.onBeforeTerminalCacheEpochAwaitForTesting = {
            enteredSuspendedAwait = true
            gateWaiter?.resume()
            gateWaiter = nil
            await withCheckedContinuation { continuation in
                resumeGate = continuation
            }
        }

        let loadTask = Task { @MainActor in
            await state.loadSelectedDayHeartRate(
                dayDate: todayStart,
                cache: cache,
                coordinator: coordinator,
                asOf: now,
                calendar: calendar
            )
        }

        if !enteredSuspendedAwait {
            await withCheckedContinuation { continuation in
                gateWaiter = continuation
            }
        }
        // Assert synchronous pre-await scrubbing WHILE the cache-epoch await is still suspended!
        #expect(state.windowAnalytics == nil)
        #expect(state.selectedDayHeartRate == nil)
        #expect(state.activeSheet == nil)

        resumeGate?.resume()
        await loadTask.value
        state.onBeforeTerminalCacheEpochAwaitForTesting = nil

        #expect(coordinator.revocationEpoch == initialEpoch &+ 1)
        #expect(state.windowAnalytics == nil)
        #expect(state.activeSheet == nil)
        #expect(state.loadState == .empty)

        // Direct coordinator.probeObservedDay must also classify explicit HK denial as .comparableEmpty (revoked), never .failed.
        let probeOutcome = await coordinator.probeObservedDay(
            for: .heartRate,
            observedDayStart: todayStart,
            cache: cache,
            calendar: calendar
        )
        #expect(probeOutcome == .comparableEmpty)
    }

    @Test("Async end-to-end: uncoordinated revocation and failed persistence purge scrub before await and fail closed to error")
    @MainActor
    func asyncUncoordinatedAndFailedPurgeFailClosedToError() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 66, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(7 * 3_600), value: 52, unit: "bpm")
                ]
            ]
        )
        let persistence = FlakyHeartPersistence()
        let cache = HealthDataCache(dataProvider: provider, persistence: persistence)
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)

        await state.load(cache: cache, coordinator: nil, window: .thirtyDays, asOf: now, calendar: calendar)
        #expect(state.windowAnalytics != nil)
        state.activeSheet = .hrvCorridor

        // Explicit denial with nil coordinator must scrub before terminal cache-epoch await and fail closed to .error.
        let denied = NSError(domain: HKErrorDomain, code: HKError.Code.errorAuthorizationDenied.rawValue)
        await provider.setCustomError(denied, for: .heartRateVariabilitySDNN)

        var resumeTerminalGate: CheckedContinuation<Void, Never>?
        var enteredTerminalAwait = false
        var terminalWaiter: CheckedContinuation<Void, Never>?
        state.onBeforeTerminalCacheEpochAwaitForTesting = {
            enteredTerminalAwait = true
            terminalWaiter?.resume()
            terminalWaiter = nil
            await withCheckedContinuation { continuation in
                resumeTerminalGate = continuation
            }
        }

        let uncoordTask = Task { @MainActor in
            await state.load(
                cache: cache,
                coordinator: nil,
                window: .thirtyDays,
                forceRefresh: true,
                revalidatingAuthorization: true,
                asOf: now,
                calendar: calendar
            )
        }

        if !enteredTerminalAwait {
            await withCheckedContinuation { continuation in
                terminalWaiter = continuation
            }
        }
        // Assert synchronous pre-await scrubbing WHILE terminal cache-epoch await is still suspended!
        #expect(state.windowAnalytics == nil)
        #expect(state.activeSheet == nil)

        resumeTerminalGate?.resume()
        await uncoordTask.value
        state.onBeforeTerminalCacheEpochAwaitForTesting = nil

        #expect(state.windowAnalytics == nil)
        #expect(state.activeSheet == nil)
        #expect(state.loadState == .error)

        // Now test failed persistence purge WITH coordinator: must stay fail-closed .error and never lock verification ownership.
        await provider.setCustomError(nil, for: .heartRateVariabilitySDNN)
        let coordinator = HealthRevocationCoordinator()
        let state2 = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        await state2.load(cache: cache, coordinator: coordinator, window: .thirtyDays, asOf: now, calendar: calendar)
        #expect(state2.windowAnalytics != nil)
        state2.activeSheet = .restingHeartRate

        await persistence.setShouldFailDeleteAll(true)
        await provider.setCustomError(denied, for: .restingHeartRate)
        await state2.load(
            cache: cache,
            coordinator: coordinator,
            window: .thirtyDays,
            forceRefresh: true,
            revalidatingAuthorization: true,
            asOf: now,
            calendar: calendar
        )
        #expect(state2.windowAnalytics == nil)
        #expect(state2.activeSheet == nil)
        #expect(state2.loadState == .error)

        // Subsequent retry after persistence recovers and denial clears must not be deadlocked by stale verificationGeneration.
        await persistence.setShouldFailDeleteAll(false)
        await provider.setCustomError(nil, for: .restingHeartRate)
        await state2.load(
            cache: cache,
            coordinator: coordinator,
            window: .thirtyDays,
            forceRefresh: true,
            asOf: now,
            calendar: calendar
        )
        #expect(state2.windowAnalytics != nil)
    }

    @Test("All-day heart rate copy uses honest date label for non-today observations instead of Today")
    @MainActor
    func allDayHeartRateCopyDoesNotMislabelPriorDayAsToday() {
        let calendar = Self.makeCalendar()
        let today = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let yesterday = Self.makeDate(year: 2026, month: 4, day: 17, hour: 12, calendar: calendar)

        let todaySummary = SelectedDayHeartRateSummary(
            dayDate: calendar.startOfDay(for: today),
            minHeartRate: 48,
            avgHeartRate: 68,
            maxHeartRate: 142
        )
        let yesterdaySummary = SelectedDayHeartRateSummary(
            dayDate: calendar.startOfDay(for: yesterday),
            minHeartRate: 50,
            avgHeartRate: 66,
            maxHeartRate: 130
        )

        let todaySubtitle = HeartDetailView.allDayAverageSubtitle(for: todaySummary, asOf: today, now: today, calendar: calendar)
        let yesterdaySubtitle = HeartDetailView.allDayAverageSubtitle(for: yesterdaySummary, asOf: today, now: today, calendar: calendar)
        let postMidnightNextDay = Self.makeDate(year: 2026, month: 4, day: 19, hour: 1, calendar: calendar)
        let postMidnightSubtitle = HeartDetailView.allDayAverageSubtitle(
            for: todaySummary,
            asOf: today,
            now: postMidnightNextDay,
            calendar: calendar
        )
        #expect(todaySubtitle != yesterdaySubtitle)
        #expect(!yesterdaySubtitle.contains("今日"))
        #expect(!yesterdaySubtitle.localizedCaseInsensitiveContains("today"))
        #expect(!postMidnightSubtitle.contains("今日"))
        #expect(!postMidnightSubtitle.localizedCaseInsensitiveContains("today"))

        let todayLabels = HeartDetailView.allDayMetricLabels(for: todaySummary.dayDate, asOf: today, now: today, calendar: calendar)
        let yesterdayLabels = HeartDetailView.allDayMetricLabels(for: yesterdaySummary.dayDate, asOf: today, now: today, calendar: calendar)
        let postMidnightLabels = HeartDetailView.allDayMetricLabels(
            for: todaySummary.dayDate,
            asOf: today,
            now: postMidnightNextDay,
            calendar: calendar
        )
        #expect(todayLabels.avg != yesterdayLabels.avg)
        #expect(!yesterdayLabels.min.contains("今日"))
        #expect(!yesterdayLabels.avg.contains("今日"))
        #expect(!yesterdayLabels.max.contains("今日"))
        #expect(!yesterdayLabels.avg.localizedCaseInsensitiveContains("today"))
        #expect(!postMidnightLabels.min.contains("今日"))
        #expect(!postMidnightLabels.avg.contains("今日"))
        #expect(!postMidnightLabels.max.contains("今日"))
        #expect(!postMidnightLabels.avg.localizedCaseInsensitiveContains("today"))

        // HRV corridor right axis label also respects post-midnight boundary and never hardcodes Today.
        let sameDayAxis = HeartDetailView.hrvCorridorEndAxisLabel(
            endDay: todaySummary.dayDate,
            asOf: today,
            now: today,
            calendar: calendar
        )
        let postMidnightAxis = HeartDetailView.hrvCorridorEndAxisLabel(
            endDay: todaySummary.dayDate,
            asOf: today,
            now: postMidnightNextDay,
            calendar: calendar
        )
        #expect(sameDayAxis != postMidnightAxis)
        #expect(!postMidnightAxis.contains("今日"))
        #expect(!postMidnightAxis.localizedCaseInsensitiveContains("today"))
    }

    @Test("Stale per-day HR task resuming after a newer window switch never scrubs or overwrites newer window state")
    @MainActor
    func stalePerDayTaskResumingAfterNewWindowSwitchNeverClobbersNewerWindow() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 68, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(7 * 3_600), value: 52, unit: "bpm")
                ]
            ]
        )
        let cache = HealthDataCache(dataProvider: provider)
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        await state.load(cache: cache, window: .thirtyDays, asOf: now, calendar: calendar)
        #expect(state.windowAnalytics?.window == .thirtyDays)

        // Seed a valid selectedDayHeartRate so we can prove the stale per-day task never scrubs it.
        await provider.setPoints(
            [Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(9 * 3_600), value: 72, unit: "bpm")],
            for: .heartRate
        )
        await state.loadSelectedDayHeartRate(dayDate: todayStart, cache: cache, asOf: now, calendar: calendar)
        #expect(state.selectedDayHeartRate?.avgHeartRate == 72)

        // Start a 30D per-day HR task that will throw errorAuthorizationNotDetermined (hitting the auth-error
        // scrub/error branch in HeartAnalyticsState), suspended inside fetchDirect BEFORE the catch runs.
        let notDetermined = NSError(
            domain: HKErrorDomain,
            code: HKError.Code.errorAuthorizationNotDetermined.rawValue
        )
        await provider.setCustomError(notDetermined, for: .heartRate)
        await provider.pauseNextFetch(for: .heartRate)
        let staleDayTask = Task { @MainActor in
            await state.loadSelectedDayHeartRate(dayDate: todayStart, cache: cache, asOf: now, calendar: calendar)
        }
        await provider.waitUntilFetchPaused(for: .heartRate)

        let hrGenBeforeSwitch = state.selectedDayHRGeneration
        let windowGenBeforeSwitch = state.windowGeneration

        // Suspend the 90D window load BEFORE it writes any state, right after windowGeneration advances
        // while selectedDayHRGeneration is still equal.
        var enteredNinetyDayHookContinuation: CheckedContinuation<Void, Never>?
        var releaseNinetyDayHookContinuation: CheckedContinuation<Void, Never>?
        let enteredNinetyDayHook = Task { @MainActor in
            await withCheckedContinuation { continuation in
                enteredNinetyDayHookContinuation = continuation
            }
        }
        state.onDidCheckPendingPurgeForTesting = {
            enteredNinetyDayHookContinuation?.resume()
            await withCheckedContinuation { continuation in
                releaseNinetyDayHookContinuation = continuation
            }
        }
        let ninetyDayTask = Task { @MainActor in
            await state.load(cache: cache, window: .ninetyDays, forceRefresh: true, asOf: now, calendar: calendar)
        }
        await enteredNinetyDayHook.value
        state.onDidCheckPendingPurgeForTesting = nil
        #expect(state.windowGeneration > windowGenBeforeSwitch)
        #expect(state.selectedDayHRGeneration == hrGenBeforeSwitch)

        // Release the stale 30D per-day task so it throws errorAuthorizationNotDetermined while 90D is STILL suspended.
        // Both the pre-await guard and the terminal guard must reject the stale auth error without scrubbing
        // loadState, isAccessVerified, or selectedDayHeartRate.
        await provider.releasePausedFetch(for: .heartRate)
        await staleDayTask.value
        await provider.setCustomError(nil, for: .heartRate)
        #expect(state.loadState != .error)
        #expect(state.windowAnalytics?.window == .thirtyDays)
        #expect(state.isAccessVerified == true)
        #expect(state.selectedDayHeartRate?.avgHeartRate == 72)

        // Now release the suspended 90D window load and verify it completes cleanly.
        releaseNinetyDayHookContinuation?.resume()
        await ninetyDayTask.value
        #expect(state.windowAnalytics?.window == .ninetyDays)
        #expect(state.isAccessVerified == true)
        #expect(state.loadState != .error)
    }

    @Test("Per-day raw HR indeterminate auth scrubs stale values before await and enters retryable error without global purge")
    @MainActor
    func perDayRawHRIndeterminateAuthScrubsBeforeAwaitAndFailsClosed() async {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 64, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(7 * 3_600), value: 53, unit: "bpm")
                ],
                .heartRate: [
                    Self.makePoint(type: .heartRate, date: todayStart.addingTimeInterval(8 * 3_600), value: 70, unit: "bpm")
                ]
            ]
        )
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator()
        let state = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)

        await state.load(cache: cache, coordinator: coordinator, window: .thirtyDays, asOf: now, calendar: calendar)
        await state.loadSelectedDayHeartRate(dayDate: todayStart, cache: cache, coordinator: coordinator, asOf: now, calendar: calendar)
        #expect(state.windowAnalytics != nil)
        #expect(state.selectedDayHeartRate?.hasData == true)
        state.activeSheet = .allDayHeartRate

        let notDetermined = NSError(domain: HKErrorDomain, code: HKError.Code.errorAuthorizationNotDetermined.rawValue)
        await provider.setCustomError(notDetermined, for: .heartRate)

        var resumeGate: CheckedContinuation<Void, Never>?
        var enteredGate = false
        var gateWaiter: CheckedContinuation<Void, Never>?
        state.onBeforeTerminalCacheEpochAwaitForTesting = {
            enteredGate = true
            gateWaiter?.resume()
            gateWaiter = nil
            await withCheckedContinuation { continuation in
                resumeGate = continuation
            }
        }

        let initialEpoch = coordinator.revocationEpoch
        let dayTask = Task { @MainActor in
            await state.loadSelectedDayHeartRate(
                dayDate: todayStart,
                cache: cache,
                coordinator: coordinator,
                asOf: now,
                calendar: calendar
            )
        }
        if !enteredGate {
            await withCheckedContinuation { continuation in
                gateWaiter = continuation
            }
        }
        // Pre-await synchronous scrub while suspended.
        #expect(state.windowAnalytics == nil)
        #expect(state.selectedDayHeartRate == nil)
        #expect(state.activeSheet == nil)

        resumeGate?.resume()
        await dayTask.value
        state.onBeforeTerminalCacheEpochAwaitForTesting = nil

        #expect(state.loadState == .error)
        #expect(state.windowAnalytics == nil)
        #expect(state.selectedDayHeartRate == nil)
        #expect(state.activeSheet == nil)
        // Indeterminate auth must NOT trigger a global revocation purge.
        #expect(coordinator.revocationEpoch == initialEpoch)
    }

    @Test("Low resting heart rate (35 bpm) safeYDomain never traps and keeps upper > lower")
    @MainActor
    func lowRestingHeartRateYDomainNeverTraps() {
        let domain35 = HeartRHRCompactWaveChart.safeYDomain(minValue: 35, maxValue: 35)
        #expect(domain35.lowerBound < domain35.upperBound)
        #expect(domain35.lowerBound <= 35)
        #expect(domain35.upperBound >= 35)

        let domainExtreme = HeartRHRCompactWaveChart.safeYDomain(minValue: 26, maxValue: 26)
        #expect(domainExtreme.lowerBound < domainExtreme.upperBound)
        #expect(domainExtreme.lowerBound <= 26)
        #expect(domainExtreme.upperBound >= 26)

        let domainAthlete = HeartRHRCompactWaveChart.safeYDomain(minValue: 34, maxValue: 42)
        #expect(domainAthlete.lowerBound < domainAthlete.upperBound)
        #expect(domainAthlete.lowerBound <= 34)
        #expect(domainAthlete.upperBound >= 42)
    }

    @Test("macOS 7-day calendar slice preserves missing-day slots without compressing older weeks")
    @MainActor
    func macOSCalendarSlicePreservesMissingDayGaps() throws {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let calculator = HeartRecoveryAnalyticsCalculator()

        // Put an observation 3 days ago and today; other 5 days in the trailing 7-day window are missing.
        let threeDaysAgo = try #require(calendar.date(byAdding: .day, value: -3, to: todayStart))
        let olderDay = try #require(calendar.date(byAdding: .day, value: -12, to: todayStart))
        let analytics = calculator.analyzeWindow(
            hrvPoints: [
                Self.makePoint(type: .heartRateVariabilitySDNN, date: olderDay.addingTimeInterval(7 * 3_600), value: 99, unit: "ms"),
                Self.makePoint(type: .heartRateVariabilitySDNN, date: threeDaysAgo.addingTimeInterval(7 * 3_600), value: 60, unit: "ms"),
                Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 70, unit: "ms")
            ],
            restingHeartRatePoints: [],
            window: .thirtyDays,
            asOf: now,
            calendar: calendar
        )

        let slots = HeartDetailView.recentWindowCalendarHRVSlots(for: analytics)
        #expect(slots.count == 7)
        #expect(slots.compactMap { $0 }.count == 2)
        #expect(slots[3] == 60)
        #expect(slots[6] == 70)
        #expect(slots[0] == nil)

        let summary = HeartDetailView.macOSTrendSummary(for: analytics)
        #expect(summary.points.count == 7)
        #expect(summary.points[0].rawValue == 0)
        #expect(summary.points[3].rawValue == 60)
        #expect(summary.points[6].rawValue == 70)
        #expect(summary.average == 65)
        #expect(summary.minimum == 60)
        #expect(summary.maximum == 70)
    }

    @Test("Overview keeps HeartOverviewCard Retry reachable even when user has zero workouts")
    @MainActor
    func overviewKeepsRetryReachableWithZeroWorkouts() async throws {
        // Unauthorized + zero workouts + error heart card must NOT collapse into OverviewEmptyState.
        #expect(
            OverviewView.shouldShowOverviewEmptyState(
                isAuthorized: false,
                hasWorkoutData: false,
                sleepLoadState: .empty,
                heartLoadState: .error
            ) == false
        )
        // Unauthorized + zero workouts + no error cards still shows OverviewEmptyState.
        #expect(
            OverviewView.shouldShowOverviewEmptyState(
                isAuthorized: false,
                hasWorkoutData: false,
                sleepLoadState: .empty,
                heartLoadState: .empty
            ) == true
        )
        // Verify HeartOverviewCard error Retry triggers a real async reload and recovers populated state.
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(year: 2026, month: 4, day: 18, hour: 12, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: todayStart.addingTimeInterval(7 * 3_600), value: 66, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: todayStart.addingTimeInterval(7 * 3_600), value: 53, unit: "bpm")
                ]
            ]
        )
        let cache = HealthDataCache(dataProvider: provider)
        var retryCount = 0
        var reloadTask: Task<Void, Never>?
        let errState = HeartAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        errState.markError()
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let card = HeartOverviewCard(state: errState) {
            retryCount += 1
            reloadTask = Task { @MainActor in
                let ownership = errState.captureRefreshOwnership(coordinator: coordinator)
                await OverviewView.runAuthorizedHeartOverviewSubLoad(
                    heartState: errState,
                    coordinator: coordinator,
                    ownership: ownership
                ) {
                    await errState.load(
                        cache: cache,
                        coordinator: coordinator,
                        window: .sevenDays,
                        forceRefresh: true,
                        asOf: now,
                        calendar: calendar
                    )
                }
            }
        }
        #if os(iOS)
        let cardHost = UIHostingController(
            rootView: card.designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        )
        let cardWindow = Self.makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 390, height: 260),
            rootViewController: cardHost
        )
        defer {
            cardWindow.isHidden = true
            cardWindow.rootViewController = nil
        }
        try? await Task.sleep(for: .milliseconds(50))
        cardHost.view.layoutIfNeeded()

        let retryButton = try #require(
            Self.findUIButton(in: cardHost.view, accessibilityIdentifier: "heart_overview_retry_button")
        )
        #expect(retryButton.bounds.width >= 44)
        #expect(retryButton.bounds.height >= 44)
        #expect(retryButton.isAccessibilityElement == true)
        #expect(retryButton.accessibilityTraits.contains(.button))
        Self.assertUIButtonHitTestable(in: cardWindow, button: retryButton)
        retryButton.sendActions(for: .touchUpInside)
        #else
        card.onRetry()
        #endif
        await reloadTask?.value
        #expect(retryCount == 1)
        #expect(errState.windowAnalytics?.latestObservedHRVDay?.hrvSDNN == 66)
    }

    @Test("HealthRevocationCoordinator treats .shouldRequest/.unknown as .indeterminate, never .revoked")
    @MainActor
    func coordinatorTreatsUndeterminedAuthAsIndeterminateNotRevoked() async throws {
        for status in [HKAuthorizationRequestStatus.shouldRequest, .unknown] {
            let mock = MockHealthStore()
            mock.authorizationRequestStatus = status
            let suite = "HeartCoordTest_\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
            let service = HealthKitService(healthStore: mock, anchorStore: anchors, deviceIdentifier: "test")
            let cache = HealthDataCache(dataProvider: service)
            let coordinator = HealthRevocationCoordinator()

            let outcome = await coordinator.verifyComparableAccess(cache: cache, service: service)
            #expect(outcome == .indeterminate)
            #expect(coordinator.revocationEpoch == 0)
        }
    }

    #if os(iOS)
    @Test("HeartDetailView bottom period switcher and error Retry button meet 44x44pt hit targets")
    @MainActor
    func heartDetailPeriodSwitcherHitTargetMeets44pt() async throws {
        let view = HeartDetailView(state: .previewPopulated(window: .thirtyDays, isOverviewMode: false))
            .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        #expect(HeartDetailView.periodSwitcherMinTapSize >= 44.0)
        let probePoint = CGPoint(x: 195, y: 790)
        #expect(window.hitTest(probePoint, with: nil) != nil)

        // Error state Retry button must render with >= 44x44pt hit target in a real UIWindow.
        let errorState = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        errorState.markError()
        let errorView = NavigationStack {
            HeartDetailView(state: errorState, autoLoadOnAppear: false)
        }
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        let errorHost = UIHostingController(rootView: errorView)
        let errorWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        errorWindow.rootViewController = errorHost
        errorWindow.makeKeyAndVisible()
        errorHost.view.setNeedsLayout()
        errorHost.view.layoutIfNeeded()
        #expect(errorWindow.hitTest(CGPoint(x: 80, y: 260), with: nil) != nil)

        // Verify HeartDetailView retry trigger counter increments cleanly without no-op.
        let t0: UInt64 = 0
        let t1 = HeartDetailView.nextRetryLoadTrigger(after: t0)
        let t2 = HeartDetailView.nextRetryLoadTrigger(after: t1)
        #expect(t1 == 1 && t2 == 2)

        // Verify production Retry load path actually reloads and recovers from .error -> .populated.
        // Use a completed prior day (yesterday noon) so the sample is never filtered out before 07:00 local time.
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayNoon = try #require(
            calendar.date(byAdding: .day, value: -1, to: todayStart)
        ).addingTimeInterval(12 * 3_600)
        let provider = RecordingHeartDataProvider(
            pointsByType: [
                .heartRateVariabilitySDNN: [
                    Self.makePoint(type: .heartRateVariabilitySDNN, date: yesterdayNoon, value: 68, unit: "ms")
                ],
                .restingHeartRate: [
                    Self.makePoint(type: .restingHeartRate, date: yesterdayNoon, value: 52, unit: "bpm")
                ]
            ]
        )
        let cache = HealthDataCache(dataProvider: provider)
        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let suite = "HeartDetailRetryTest_\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let authorizedService = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let retryState = HeartAnalyticsState(selectedWindow: .thirtyDays, isOverviewMode: false)
        retryState.markError()
        #expect(retryState.loadState == .error)
        let retryView = NavigationStack {
            HeartDetailView(state: retryState, autoLoadOnAppear: false)
        }
        .environment(\.healthDataCache, cache)
        .environment(\.healthKitService, authorizedService)
        .environment(\.healthRevocationCoordinator, coordinator)
        .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
        let retryHost = UIHostingController(rootView: retryView)
        let retryWindow = Self.makeTestWindow(
            frame: CGRect(x: 0, y: 0, width: 390, height: 844),
            rootViewController: retryHost
        )
        defer {
            retryWindow.isHidden = true
            retryWindow.rootViewController = nil
        }
        try? await Task.sleep(for: .milliseconds(100))
        retryHost.view.layoutIfNeeded()

        // With autoLoadOnAppear: false, mounting must stay in .error with 0 fetches until a hosted trigger fires.
        #expect(retryState.loadState == .error)
        let fetchesBeforeTrigger = await provider.recordsFor(.heartRateVariabilitySDNN).count
        #expect(fetchesBeforeTrigger == 0)

        // Locate and activate the rendered production HeartDetailView Retry UIButton control directly
        // (driving triggerRefresh() -> windowLoadTrigger -> .task(id: windowLoadTrigger)).
        let detailRetryButton = try #require(
            Self.findUIButton(in: retryHost.view, accessibilityIdentifier: "heart_detail_retry_button")
        )
        #expect(detailRetryButton.bounds.width >= 44)
        #expect(detailRetryButton.bounds.height >= 44)
        #expect(detailRetryButton.isAccessibilityElement == true)
        #expect(detailRetryButton.accessibilityTraits.contains(.button))
        Self.assertUIButtonHitTestable(in: retryWindow, button: detailRetryButton)
        detailRetryButton.sendActions(for: .touchUpInside)
        for _ in 0..<100 where retryState.loadState == .error || retryState.loadState == .loading {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let hrvFetchesAfterFirst = await provider.recordsFor(.heartRateVariabilitySDNN).count
        #expect(hrvFetchesAfterFirst == 1)
        #expect(retryState.windowAnalytics?.latestObservedHRVDay?.hrvSDNN == 68)

        // Re-entering .error and tapping the rendered Retry button again must increment windowLoadTrigger and re-fetch.
        retryState.markError()
        #expect(retryState.loadState == .error)
        try? await Task.sleep(for: .milliseconds(50))
        retryHost.view.layoutIfNeeded()
        let secondRetryButton = try #require(
            Self.findUIButton(in: retryHost.view, accessibilityIdentifier: "heart_detail_retry_button")
        )
        secondRetryButton.sendActions(for: .touchUpInside)
        for _ in 0..<100 where retryState.loadState == .error || retryState.loadState == .loading {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let hrvFetchesAfterSecond = await provider.recordsFor(.heartRateVariabilitySDNN).count
        #expect(hrvFetchesAfterSecond == 2)
        #expect(retryState.windowAnalytics?.latestObservedHRVDay?.hrvSDNN == 68)
    }

    @MainActor
    private static func makeTestWindow(frame: CGRect, rootViewController: UIViewController) -> UIWindow {
        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window: UIWindow
        if let windowScene {
            window = UIWindow(windowScene: windowScene)
        } else {
            window = UIWindow(frame: frame)
        }
        window.frame = frame
        window.rootViewController = rootViewController
        window.makeKeyAndVisible()
        rootViewController.view.frame = frame
        rootViewController.view.setNeedsLayout()
        rootViewController.view.layoutIfNeeded()
        return window
    }

    @MainActor
    private static func findUIButton(in root: UIView, accessibilityIdentifier: String) -> UIButton? {
        if let button = root as? UIButton, button.accessibilityIdentifier == accessibilityIdentifier {
            return button
        }
        for subview in root.subviews {
            if let found = findUIButton(in: subview, accessibilityIdentifier: accessibilityIdentifier) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private static func assertUIButtonHitTestable(in window: UIWindow, button: UIButton) {
        let rect = button.bounds
        let inset: CGFloat = 2
        let localPoints: [CGPoint] = [
            CGPoint(x: rect.midX, y: rect.midY),
            CGPoint(x: rect.minX + inset, y: rect.minY + inset),
            CGPoint(x: rect.maxX - inset, y: rect.minY + inset),
            CGPoint(x: rect.minX + inset, y: rect.maxY - inset),
            CGPoint(x: rect.maxX - inset, y: rect.maxY - inset)
        ]
        for localPoint in localPoints {
            let pointInWindow = button.convert(localPoint, to: window)
            let hitView = window.hitTest(pointInWindow, with: nil)
            #expect(hitView != nil)
            #expect(hitView?.isDescendant(of: button) == true)
        }
    }

    @Test("Export Layer 3 production visual verification PNGs when HEART_LAYER3_VERIFY_DIR is set")
    @MainActor
    func exportLayer3VisualVerificationWhenRequested() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["HEART_LAYER3_VERIFY_DIR"],
              !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first

        func render<V: View>(
            _ view: V,
            colorScheme: ColorScheme,
            filename: String,
            settleMs: UInt64 = 250
        ) async throws {
            let wrapped = view
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .preferredColorScheme(colorScheme)
            let host = UIHostingController(rootView: wrapped)
            let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            let window: UIWindow
            if let windowScene {
                window = UIWindow(windowScene: windowScene)
            } else {
                window = UIWindow(frame: frame)
            }
            window.frame = frame
            window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = frame
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(settleMs))
            host.view.layoutIfNeeded()

            let format = UIGraphicsImageRendererFormat()
            format.scale = 2.0
            let image = UIGraphicsImageRenderer(bounds: frame, format: format).image { _ in
                _ = window.drawHierarchy(in: frame, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            try data.write(to: dirURL.appendingPathComponent(filename))
            window.isHidden = true
            window.rootViewController = nil
        }

        let l1View = NavigationStack {
            ScrollView {
                VStack(spacing: Space.md) {
                    SleepOverviewCard(state: .previewPopulated(window: .sevenDays), onRetry: {})
                    HeartOverviewCard(state: .previewPopulated(window: .sevenDays, isOverviewMode: true), onRetry: {})
                }
                .padding(Space.md)
            }
            .navigationTitle("Overview")
        }
        try await render(l1View, colorScheme: .light, filename: "l1-overview-light.png")
        try await render(l1View, colorScheme: .dark, filename: "l1-overview-dark.png")

        let l2View = NavigationStack {
            HeartDetailView(state: .previewPopulated(window: .thirtyDays, isOverviewMode: false), autoLoadOnAppear: false)
        }
        try await render(l2View, colorScheme: .light, filename: "l2-detail-light.png")
        try await render(l2View, colorScheme: .dark, filename: "l2-detail-dark.png")

        let hrvSheetState = HeartAnalyticsState.previewPopulated(window: .thirtyDays, isOverviewMode: false)
        hrvSheetState.activeSheet = .hrvCorridor
        try await render(
            NavigationStack { HeartDetailView(state: hrvSheetState, autoLoadOnAppear: false) },
            colorScheme: .dark,
            filename: "l3-hrv-sheet-dark.png",
            settleMs: 600
        )

        let allDaySheetState = HeartAnalyticsState.previewPopulated(window: .thirtyDays, isOverviewMode: false)
        allDaySheetState.activeSheet = .allDayHeartRate
        try await render(
            NavigationStack { HeartDetailView(state: allDaySheetState, autoLoadOnAppear: false) },
            colorScheme: .light,
            filename: "l3-allday-sheet-light.png",
            settleMs: 600
        )
    }
    #endif
}
