import Foundation
import HealthKit
import HealthKitService
import SwiftData
import Testing
import VitalModels
@testable import VitalStride

private actor RecordingHeartDataProvider: HealthDataProviding {
    struct FetchRecord: Sendable {
        let sampleType: HealthSampleType
        let dateRange: DateInterval?
    }

    var pointsByType: [HealthSampleType: [HealthDataPoint]]
    var errorTypes: Set<HealthSampleType> = []
    var failNextFetchForWindowDurationDays: Int?
    var records: [FetchRecord] = []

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
        }
    }

    func fetchData(
        for sampleType: HealthSampleType,
        dateRange: DateInterval?
    ) async throws -> HealthFetchResult {
        records.append(FetchRecord(sampleType: sampleType, dateRange: dateRange))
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
        #expect(!detailSource.contains("HeartSleepCouplingDetailView"))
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
}
