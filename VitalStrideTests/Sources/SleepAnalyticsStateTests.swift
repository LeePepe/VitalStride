import AIService
import DesignKit
import Foundation
import HealthKit
import HealthKitService
import SwiftData
import SwiftUI
import Testing
import VitalModels
#if canImport(UIKit)
import UIKit
#endif
@testable import VitalStride

private actor ControlledSleepDataProvider: HealthDataProviding {
    private var handler: @Sendable (HealthSampleType, DateInterval?) async throws -> [HealthDataPoint]

    init(handler: @escaping @Sendable (HealthSampleType, DateInterval?) async throws -> [HealthDataPoint]) {
        self.handler = handler
    }

    func updateHandler(_ newHandler: @escaping @Sendable (HealthSampleType, DateInterval?) async throws -> [HealthDataPoint]) {
        handler = newHandler
    }

    func fetchData(for sampleType: HealthSampleType, dateRange: DateInterval?) async throws -> HealthFetchResult {
        let current = handler
        let points = try await current(sampleType, dateRange)
        return HealthFetchResult(dataPoints: points, deletedObjectIDs: [])
    }
}

private enum SleepTestFailure: Error {
    case simulatedError
}

@Suite("SleepAnalyticsState")
struct SleepAnalyticsStateTests {
    private func makeCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        return calendar
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0, calendar: Calendar) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func sampleSleepNights(days: [Int], calendar: Calendar) -> [HealthDataPoint] {
        days.flatMap { day -> [HealthDataPoint] in
            let onset = makeDate(year: 2026, month: 12, day: day, hour: 23, minute: 0, calendar: calendar)
            let deepEnd = onset.addingTimeInterval(3_600)
            let coreEnd = deepEnd.addingTimeInterval(18_000)
            let remEnd = coreEnd.addingTimeInterval(5_400)
            return [
                HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: onset, endDate: deepEnd, value: 1, unit: "stage", sleepStage: .asleepDeep, sourceName: "Watch"),
                HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: deepEnd, endDate: coreEnd, value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Watch"),
                HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: coreEnd, endDate: remEnd, value: 1, unit: "stage", sleepStage: .asleepREM, sourceName: "Watch")
            ]
        }
    }

    @MainActor
    @Test("Four-state transitions: empty, populated with gaps, error, and revocation reset")
    func fourStateTransitionsAndRevocation() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)

        // 1. Empty state
        let emptyProvider = ControlledSleepDataProvider { _, _ in [] }
        let emptyCache = HealthDataCache(dataProvider: emptyProvider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        await state.load(cache: emptyCache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadState == .empty)
        #expect(state.selectedNight == nil)

        // 2. Error state when no prior data exists
        let errorProvider = ControlledSleepDataProvider { _, _ in throw SleepTestFailure.simulatedError }
        let errorCache = HealthDataCache(dataProvider: errorProvider)
        await state.load(cache: errorCache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadState == .error)

        // 3. Populated state with missing gaps (3 of 7 nights recorded)
        let points = sampleSleepNights(days: [14, 16, 19], calendar: calendar)
        let populatedProvider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let populatedCache = HealthDataCache(dataProvider: populatedProvider)
        await state.load(cache: populatedCache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.calendarDays.count == 7)
        #expect(state.windowAnalytics?.observedCount == 3)
        #expect(state.windowAnalytics?.missingCount == 4)
        #expect(state.selectedNight != nil)

        // 4. Authorization revocation clears derived state immediately
        state.resetForAuthorizationRevoked()
        #expect(state.loadState == .empty)
        #expect(state.selectedNightDate == nil)
        #expect(state.windowAnalytics == nil)
    }

    @MainActor
    @Test("SWR forceRefresh keeps populated data visible on transient refresh error")
    func swrRefreshPreservesPopulatedStateOnError() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        let initialAnalytics = state.windowAnalytics
        #expect(initialAnalytics?.observedCount == 3)

        // Simulate transient error during SWR forceRefresh -> must NOT blank out existing data.
        await provider.updateHandler { _, _ in throw SleepTestFailure.simulatedError }
        await state.load(cache: cache, window: .sevenDays, forceRefresh: true, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics == initialAnalytics)
        #expect(state.isRefreshing == false)
    }

    @MainActor
    @Test("Concurrent window switch prevents stale slower request from overwriting latest window")
    func generationGuardPreventsStaleOverwrite() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [15, 16, 17, 18, 19], calendar: calendar)

        let provider = ControlledSleepDataProvider { type, interval in
            guard type == .sleepAnalysis else { return [] }
            let spanDays = interval.map { $0.duration / 86_400.0 } ?? 0
            // Make the 90-day request deliberately slower than the 7-day request.
            if spanDays > 40 {
                try await Task.sleep(for: .milliseconds(120))
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .ninetyDays)

        let slowTask = Task {
            await state.load(cache: cache, window: .ninetyDays, forceRefresh: true, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(15))
        let fastTask = Task {
            await state.load(cache: cache, window: .sevenDays, forceRefresh: true, asOf: asOf, calendar: calendar)
        }

        await fastTask.value
        await slowTask.value

        #expect(state.selectedWindow == .sevenDays)
        #expect(state.windowAnalytics?.windowDays == 7)
    }

    @MainActor
    @Test("Stepping and chart selection update selectedNightDate within observed nights")
    func nightSteppingAndChartSelection() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [15, 17, 19], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)

        #expect(state.observedNights.count == 3)
        #expect(state.canStepToNextNight == false)
        #expect(state.canStepToPreviousNight == true)

        state.stepToPreviousNight()
        #expect(state.selectedNight?.nightDate == state.observedNights[1].nightDate)
        #expect(state.canStepToNextNight == true)

        // Selecting a missing day (Dec 16) snaps cleanly to nearest observed night.
        let missingDay = makeDate(year: 2026, month: 12, day: 16, hour: 12, minute: 0, calendar: calendar)
        state.selectNight(near: missingDay, calendar: calendar)
        #expect(state.selectedNight != nil)
    }

    @MainActor
    @Test("7D window with zero recent nights still preserves 14D sleep debt instead of dropping to empty")
    func preserves14DayDebtWhen7DayEmpty() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        // Trailing 7D is Dec 13..19; record nights only on Dec 8..10 (inside 14D window Dec 6..19).
        let points = sampleSleepNights(days: [8, 9, 10], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)

        #expect(state.windowAnalytics != nil)
        #expect(state.windowAnalytics?.observedCount == 0)
        #expect(state.windowAnalytics?.debt.observedNightCount7d == 0)
        #expect(state.windowAnalytics?.debt.observedNightCount14d == 3)
        #expect(state.selectedNight == nil)
    }

    @MainActor
    @Test("Failed window switch rolls selectedWindow back to loadedWindow and records failedWindow")
    func failedWindowSwitchDoesNotMislabelStaleData() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, interval in
            guard type == .sleepAnalysis else { return [] }
            let spanDays = interval.map { $0.duration / 86_400.0 } ?? 0
            if spanDays > 40 {
                throw SleepTestFailure.simulatedError
            }
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadedWindow == .sevenDays)
        #expect(state.selectedWindow == .sevenDays)
        #expect(state.failedWindow == nil)

        await state.load(cache: cache, window: .ninetyDays, forceRefresh: true, asOf: asOf, calendar: calendar)
        #expect(state.selectedWindow == .sevenDays)
        #expect(state.loadedWindow == .sevenDays)
        #expect(state.failedWindow == .ninetyDays)
        #expect(state.windowAnalytics?.windowDays == 7)

        // Retrying the failed 90D window once provider recovers clears failedWindow and loads 90D.
        let recoveredProvider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let recoveredCache = HealthDataCache(dataProvider: recoveredProvider)
        await state.load(
            cache: recoveredCache,
            window: state.failedWindow ?? state.selectedWindow,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.selectedWindow == .ninetyDays)
        #expect(state.loadedWindow == .ninetyDays)
        #expect(state.failedWindow == nil)
        #expect(state.windowAnalytics?.windowDays == 90)
    }

    @MainActor
    @Test("DST spring-forward and fall-back nights preserve exact wall-clock wake coordinates")
    func dstCorridorWallClockCoordinates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt

        // Spring forward: 2026-03-07 23:00 EST -> 2026-03-08 07:00 EDT (7h elapsed, 07:00 wall clock)
        let springNight = makeDate(year: 2026, month: 3, day: 7, hour: 0, minute: 0, calendar: calendar)
        let springOnset = makeDate(year: 2026, month: 3, day: 7, hour: 23, minute: 0, calendar: calendar)
        let springWake = makeDate(year: 2026, month: 3, day: 8, hour: 7, minute: 0, calendar: calendar)
        let springCoords = SleepConsistencyChart.corridorWallClockHours(
            nightDate: springNight,
            onset: springOnset,
            wake: springWake,
            calendar: calendar
        )
        #expect(abs(springCoords.onsetHour - (-1.0)) < 1e-6)
        #expect(abs(springCoords.wakeHour - 7.0) < 1e-6)

        // Fall back: 2026-10-31 23:00 EDT -> 2026-11-01 07:00 EST (9h elapsed, 07:00 wall clock)
        let fallNight = makeDate(year: 2026, month: 10, day: 31, hour: 0, minute: 0, calendar: calendar)
        let fallOnset = makeDate(year: 2026, month: 10, day: 31, hour: 23, minute: 0, calendar: calendar)
        let fallWake = makeDate(year: 2026, month: 11, day: 1, hour: 7, minute: 0, calendar: calendar)
        let fallCoords = SleepConsistencyChart.corridorWallClockHours(
            nightDate: fallNight,
            onset: fallOnset,
            wake: fallWake,
            calendar: calendar
        )
        #expect(abs(fallCoords.onsetHour - (-1.0)) < 1e-6)
        #expect(abs(fallCoords.wakeHour - 7.0) < 1e-6)

        // Fall back repeated 01:00 hour: first 01:45 EDT -> second 01:15 EST (30m elapsed)
        // must remain monotonic (~1.75 -> ~2.25) instead of jumping +24h to 25.25.
        let first0145UTC = Date(timeIntervalSince1970: 1_793_511_900) // 2026-11-01 05:45:00Z == 01:45 EDT
        let second0115UTC = first0145UTC.addingTimeInterval(30 * 60) // 2026-11-01 06:15:00Z == 01:15 EST
        let repeatedHourCoords = SleepConsistencyChart.corridorWallClockHours(
            nightDate: fallNight,
            onset: first0145UTC,
            wake: second0115UTC,
            calendar: calendar
        )
        #expect(abs(repeatedHourCoords.onsetHour - 1.75) < 1e-6)
        #expect(abs(repeatedHourCoords.wakeHour - 2.25) < 1e-6)
        #expect(repeatedHourCoords.wakeHour < 24.0)

        // Fall back repeated 01:00 hour with identical wall-clock times:
        // first 01:15 EDT -> second 01:15 EST (1.0h elapsed) must preserve 1.0h bar height.
        let first0115UTC = Date(timeIntervalSince1970: 1_793_510_100) // 2026-11-01 05:15:00Z == 01:15 EDT
        let second0115EqualUTC = first0115UTC.addingTimeInterval(3_600) // 2026-11-01 06:15:00Z == 01:15 EST
        let equalWallClockCoords = SleepConsistencyChart.corridorWallClockHours(
            nightDate: fallNight,
            onset: first0115UTC,
            wake: second0115EqualUTC,
            calendar: calendar
        )
        #expect(abs(equalWallClockCoords.onsetHour - 1.25) < 1e-6)
        #expect(abs((equalWallClockCoords.wakeHour - equalWallClockCoords.onsetHour) - 1.0) < 1e-6)
    }

    @MainActor
    @Test("Foreground revalidation purges cached sleep data on silent HealthKit read revocation")
    func foregroundRevalidationPurgesSilentRevocation() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            return await revokedFlag.isRevoked ? [] : points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.observedCount == 3)
        #expect(state.selectedNight != nil)

        // Simulate silent HealthKit Settings revocation: fresh query returns [] without throwing.
        await revokedFlag.setRevoked(true)
        await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(state.selectedNight == nil)
        #expect(state.loadedWindow == nil)
        let telemetry = await cache.telemetry(for: .sleepAnalysis)
        #expect(telemetry.hits == 0)
        #expect(telemetry.misses == 0)
    }

    @MainActor
    @Test("Overlapping foreground revalidations still purge cache and notify callback on silent revocation")
    func overlappingForegroundRevalidationsStillPurgeSilentRevocation() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            if await revokedFlag.isRevoked {
                try? await Task.sleep(for: .milliseconds(30))
                return []
            }
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        let snapshotState = HealthSnapshotState()
        snapshotState.snapshot = HealthSnapshotData(
            todaySteps: 5_000,
            averageBPM: 70,
            restingBPM: 55,
            lastNightSleep: 7.5,
            latestWeight: nil
        )
        var purgeCallbackCount = 0
        state.onSilentRevocationPurged = {
            purgeCallbackCount += 1
            snapshotState.resetForAuthorizationRevoked()
        }

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.observedCount == 3)

        // Trigger two overlapping foreground revalidations (e.g. scenePhase == .active + auth notification).
        await revokedFlag.setRevoked(true)
        let firstTask = Task {
            await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(5))
        let secondTask = Task {
            await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        await firstTask.value
        await secondTask.value

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(purgeCallbackCount == 1)
        #expect(snapshotState.snapshot.lastNightSleep == nil)
        let telemetry = await cache.telemetry(for: .sleepAnalysis)
        #expect(telemetry.hits == 0)
        #expect(telemetry.misses == 0)
    }

    @MainActor
    @Test("Normal load preempting foreground revalidation preserves sticky revocation check and purges")
    func normalLoadPreemptingForegroundRevalidationStillPurges() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            if await revokedFlag.isRevoked {
                try? await Task.sleep(for: .milliseconds(25))
                return []
            }
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        var purgeCallbackCount = 0
        state.onSilentRevocationPurged = {
            purgeCallbackCount += 1
        }

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.observedCount == 3)

        // Start foreground revalidation on silent revocation, then immediately preempt with a normal load.
        await revokedFlag.setRevoked(true)
        let revalidationTask = Task {
            await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(5))
        let normalLoadTask = Task {
            await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        await revalidationTask.value
        await normalLoadTask.value

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(purgeCallbackCount == 1)
        let telemetry = await cache.telemetry(for: .sleepAnalysis)
        #expect(telemetry.hits == 0)
        #expect(telemetry.misses == 0)
    }

    @MainActor
    @Test("HealthSnapshotState generation guard blocks late in-flight write after resetForAuthorizationRevoked")
    func snapshotStateGenerationGuardBlocksLateWriteAfterRevocation() async {
        let calendar = makeCalendar()
        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let sampleNow = Date()
        let probeSample = HKQuantitySample(
            type: HKQuantityType(.stepCount),
            quantity: HKQuantity(unit: .count(), doubleValue: 100),
            start: sampleNow.addingTimeInterval(-600),
            end: sampleNow
        )
        mockStore.queryResults[HKQuantityType(.stepCount)] = AnchoredQueryResult(
            samples: [probeSample], deletedObjectUUIDs: [], newAnchor: HKQueryAnchor(fromValue: 1)
        )
        let defaults = UserDefaults(suiteName: "SleepAnalyticsSnapshotGuard_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")
        let provider = ControlledSleepDataProvider { type, _ in
            if type == .sleepAnalysis {
                try? await Task.sleep(for: .milliseconds(40))
                return self.sampleSleepNights(days: [19], calendar: calendar)
            }
            return []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let snapshotState = HealthSnapshotState()

        let inFlightLoad = Task {
            await snapshotState.load(cache: cache, service: service, forceRefresh: true)
        }
        try? await Task.sleep(for: .milliseconds(10))
        snapshotState.resetForAuthorizationRevoked()
        await inFlightLoad.value

        #expect(snapshotState.isAuthorized == false)
        #expect(snapshotState.snapshot.lastNightSleep == nil)
        #expect(snapshotState.hasAnyHealthData == false)

        // Even if a subsequent probe succeeds with empty data (silent read revocation),
        // HealthSnapshotState must stay unauthorized until real readable data appears.
        let emptyProvider = ControlledSleepDataProvider { _, _ in [] }
        let emptyCache = HealthDataCache(dataProvider: emptyProvider)
        await snapshotState.load(cache: emptyCache, service: service, forceRefresh: true)
        #expect(snapshotState.isAuthorized == false)
        #expect(snapshotState.hasAnyHealthData == false)
    }

    @MainActor
    @Test("Cancelled normal load does not cancel active foreground revalidation or clear pending flag")
    func cancelledNormalLoadDoesNotLoseForegroundRevalidation() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            if await revokedFlag.isRevoked {
                try? await Task.sleep(for: .milliseconds(35))
                return []
            }
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        var purgeCount = 0
        state.onSilentRevocationPurged = { purgeCount += 1 }

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.observedCount == 3)

        await revokedFlag.setRevoked(true)
        let revalidationTask = Task {
            await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(5))
        let cancelledNormalLoad = Task {
            await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        cancelledNormalLoad.cancel()
        await cancelledNormalLoad.value
        await revalidationTask.value

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(purgeCount == 1)
    }

    @MainActor
    @Test("Persistence deletion failure during silent revocation keeps hasUnpurgedSleepData true for retry")
    func persistenceDeleteFailureRetainsUnpurgedFlagForRetry() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            return await revokedFlag.isRevoked ? [] : points
        }
        let persistence = FailingDeletePersistenceActor()
        let cache = HealthDataCache(dataProvider: provider, persistence: persistence)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.hasUnpurgedSleepData == true)

        await revokedFlag.setRevoked(true)
        await persistence.setShouldFailDelete(true)
        await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadState == .error)
        #expect(state.hasUnpurgedSleepData == true)
        #expect(await persistence.deleteAttempts == 1)

        // Next foreground revalidation retries the purge and clears the flag once persistence succeeds.
        await persistence.setShouldFailDelete(false)
        await state.revalidateOnForeground(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadState == .empty)
        #expect(state.hasUnpurgedSleepData == false)
        #expect(await persistence.deleteAttempts == 2)
    }

    @MainActor
    @Test("External resetForAuthorizationRevoked preserves failed persistence purge retry flag by default")
    func externalResetPreservesFailedPurgeRetryFlag() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [18, 19], calendar: calendar)
        let revokedFlag = RevocationFlagActor()
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            return await revokedFlag.isRevoked ? [] : points
        }
        let persistence = FailingDeletePersistenceActor()
        let cache = HealthDataCache(dataProvider: provider, persistence: persistence)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        await revokedFlag.setRevoked(true)
        await persistence.setShouldFailDelete(true)
        await state.revalidateOnForeground(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.loadState == .error)
        #expect(state.hasUnpurgedSleepData == true)

        // External memory-only reset must not clear the retry flag.
        state.resetForAuthorizationRevoked()
        #expect(state.loadState == .empty)
        #expect(state.hasUnpurgedSleepData == true)
    }

    @MainActor
    @Test("Switching window during foreground revalidation preserves and loads the newly selected window")
    func windowSwitchDuringForegroundRevalidationLoadsNewWindow() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [10, 15, 18, 19], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            try? await Task.sleep(for: .milliseconds(35))
            return points
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        let revalidationTask = Task {
            await state.revalidateOnForeground(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(10))
        await state.load(cache: cache, window: .thirtyDays, asOf: asOf, calendar: calendar)
        await revalidationTask.value

        #expect(state.selectedWindow == .thirtyDays)
        #expect(state.loadedWindow == .thirtyDays)
        #expect(state.windowAnalytics?.windowDays == 30)
        #expect(state.isForegroundRevalidationPending == false)
    }

    @MainActor
    @Test("Foreground revalidation failure preserves newly selected window as retry target")
    func foregroundRevalidationFailurePreservesNewWindowForRetry() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            try? await Task.sleep(for: .milliseconds(35))
            throw SleepTestFailure.simulatedError
        }
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        let revalidationTask = Task {
            await state.revalidateOnForeground(cache: cache, window: .sevenDays, asOf: asOf, calendar: calendar)
        }
        try? await Task.sleep(for: .milliseconds(10))
        await state.load(cache: cache, window: .ninetyDays, asOf: asOf, calendar: calendar)
        await revalidationTask.value

        #expect(state.loadState == .error)
        #expect(state.selectedWindow == .ninetyDays)
        #expect(state.failedWindow == .ninetyDays)
    }

    @MainActor
    @Test("HealthSnapshotState does not set isAuthorized early if cancelled mid-probe")
    func healthSnapshotStateDoesNotPrematurelyAuthorizeWhenCancelled() async {
        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let defaults = UserDefaults(suiteName: "SleepAnalyticsCancelProbe_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")
        let provider = ControlledSleepDataProvider { _, _ in
            try? await Task.sleep(for: .milliseconds(80))
            return []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let snapshotState = HealthSnapshotState()
        snapshotState.resetForAuthorizationRevoked()

        let task = Task {
            await snapshotState.load(cache: cache, service: service, forceRefresh: true)
        }
        try? await Task.sleep(for: .milliseconds(15))
        task.cancel()
        await task.value

        #expect(snapshotState.isAuthorized == false)
    }

    @MainActor
    @Test("HolisticDashboardState generation guard blocks late in-flight load after markEmpty")
    func holisticDashboardGenerationGuardBlocksLateWriteAfterMarkEmpty() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let points = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let provider = ControlledSleepDataProvider { type, _ in
            if type == .sleepAnalysis {
                try? await Task.sleep(for: .milliseconds(40))
                return points
            }
            return []
        }
        let cache = HealthDataCache(dataProvider: provider)
        let holisticState = HolisticDashboardState(
            configuration: UserAIModelConfiguration(provider: .deterministicFallback)
        )

        let inFlightLoad = Task {
            await holisticState.load(cache: cache, workouts: [], forceRefresh: true, generatedAt: asOf)
        }
        try? await Task.sleep(for: .milliseconds(10))
        holisticState.markEmpty()
        await inFlightLoad.value

        #expect(holisticState.loadState == .empty)
        #expect(holisticState.report == nil)
        #expect(holisticState.snapshot == nil)
    }

    @MainActor
    @Test("OverviewDynamicState generation guard blocks stale background result after resetForAuthorizationRevoked")
    func overviewDynamicStateGenerationGuardBlocksStaleWriteAfterRevocation() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: OverviewInsightCache.self, configurations: config)
        let dynamicState = OverviewDynamicState()
        let staleGeneration = dynamicState.loadGeneration

        dynamicState.resetForAuthorizationRevoked()

        // Seed persisted OverviewInsightCache and verify resetForAuthorizationRevoked deletes it.
        let context = ModelContext(container)
        context.insert(
            OverviewInsightCache(
                contentJSON: "[]",
                generatedAt: Date(),
                expiresAt: Date().addingTimeInterval(3600)
            )
        )
        try context.save()
        dynamicState.resetForAuthorizationRevoked(container: container)
        let remaining = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(remaining.isEmpty)

        let staleResponse = AIAnalysisResponse(
            headline: "Stale headline",
            insights: [
                OverviewInsight(
                    key: "stale-sleep",
                    cardType: "metric",
                    cardSize: "medium",
                    title: "Stale Sleep",
                    content: "Old summary"
                )
            ]
        )
        dynamicState.applyBackgroundRefreshResult(
            staleResponse,
            container: container,
            expectedGeneration: staleGeneration
        )

        #expect(dynamicState.pendingResponse == nil)
        if case .loading = dynamicState.layoutState {
            // Expected: stale background result did not overwrite reset layoutState.
        } else {
            Issue.record("Expected layoutState to remain .loading after stale background refresh")
        }
    }

    @MainActor
    @Test("OverviewDynamicState late stale commit never deletes newer cache across supersession or re-authorization")
    func overviewDynamicStateDistinguishesSupersessionFromRevocation() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: OverviewInsightCache.self, configurations: config)
        let dynamicState = OverviewDynamicState()
        let staleGeneration = dynamicState.loadGeneration
        let initialRevocationGeneration = dynamicState.revocationGeneration

        // Simulate a newer legitimate load superseding staleGeneration without revocation.
        let emptySnapshot = HealthSnapshotData(
            todaySteps: nil,
            averageBPM: nil,
            restingBPM: nil,
            lastNightSleep: nil,
            latestWeight: nil
        )
        await dynamicState.loadInitial(container: container, snapshot: emptySnapshot, workouts: [])
        let newerGeneration = dynamicState.loadGeneration
        #expect(newerGeneration != staleGeneration)
        #expect(dynamicState.revocationGeneration == initialRevocationGeneration)

        let newerResponse = AIAnalysisResponse(
            headline: nil,
            insights: [
                OverviewInsight(key: "n1", cardType: "metric", cardSize: "medium", title: "New 1", content: "Fresh 1"),
                OverviewInsight(key: "n2", cardType: "metric", cardSize: "medium", title: "New 2", content: "Fresh 2"),
                OverviewInsight(key: "n3", cardType: "metric", cardSize: "medium", title: "New 3", content: "Fresh 3")
            ]
        )
        let newerCommitted = dynamicState.commitFetchedResponse(
            newerResponse,
            container: container,
            expectedGeneration: newerGeneration,
            expectedRevocationGeneration: initialRevocationGeneration
        )
        #expect(newerCommitted == true)

        // Late arrival from staleGeneration (same revocationGeneration) must NOT wipe newer cache.
        let staleResponse = AIAnalysisResponse(
            headline: nil,
            insights: [
                OverviewInsight(key: "s1", cardType: "metric", cardSize: "medium", title: "Stale 1", content: "Old 1")
            ]
        )
        let staleCommitted = dynamicState.commitFetchedResponse(
            staleResponse,
            container: container,
            expectedGeneration: staleGeneration,
            expectedRevocationGeneration: initialRevocationGeneration
        )
        #expect(staleCommitted == false)
        let afterSupersession = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(afterSupersession.count == 1)

        // Trigger revocation (which clears old disk cache), then simulate re-authorization writing a new cache.
        dynamicState.resetForAuthorizationRevoked(container: container)
        let afterRevocation = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(afterRevocation.isEmpty)

        let reauthorizedGeneration = dynamicState.loadGeneration
        let reauthorizedRevocationGeneration = dynamicState.revocationGeneration
        let reauthorizedCommitted = dynamicState.commitFetchedResponse(
            newerResponse,
            container: container,
            expectedGeneration: reauthorizedGeneration,
            expectedRevocationGeneration: reauthorizedRevocationGeneration
        )
        #expect(reauthorizedCommitted == true)

        // A stale response from before revocation arriving after re-authorization must NOT delete the new cache.
        let revokedCommitted = dynamicState.commitFetchedResponse(
            staleResponse,
            container: container,
            expectedGeneration: newerGeneration,
            expectedRevocationGeneration: initialRevocationGeneration
        )
        #expect(revokedCommitted == false)
        let afterLateArrival = try ModelContext(container).fetch(FetchDescriptor<OverviewInsightCache>())
        #expect(afterLateArrival.count == 1)
    }

    @MainActor
    @Test("SleepOverviewCard accessibility label announces missing last night and stale record date")
    func sleepOverviewCardAccessibilityLabelAnnouncesMissingLastNight() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        // Dec 19 (last night) is missing; latest observed record is Dec 17.
        let points = sampleSleepNights(days: [16, 17], calendar: calendar)
        let calculator = SleepAnalyticsCalculator()
        let analytics = calculator.analyzeWindow(
            windowDays: 7,
            sleepPoints: points,
            asOf: asOf,
            calendar: calendar
        )
        guard let fallbackNight = analytics.observedNights.last else {
            Issue.record("Expected fallback observed night")
            return
        }
        let staleDate = fallbackNight.nightDate.formatted(.dateTime.month().day())
        let staleLabel = "Latest · \(staleDate)"
        let primaryText = SleepAnalyticsFormatter.duration(fallbackNight.totalSleepDuration)
        let a11y = SleepOverviewCard.populatedAccessibilityLabel(
            analytics: analytics,
            primaryText: primaryText,
            badge: nil,
            staleRecordDateLabel: staleLabel
        )
        let missingBadge = String(
            localized: "sleep_overview_missing_last_night_badge",
            defaultValue: "Last night missing",
            comment: "Badge shown when last night has no recorded sleep"
        )
        #expect(a11y.contains(missingBadge))
        #expect(a11y.contains(staleDate))
        #expect(a11y.contains(primaryText))
    }

    @Test("SleepStagePalette enforces exact light and dark 4-stage tonal hexes")
    func sleepStagePaletteExactHexes() {
        #expect(SleepStagePalette.hex(for: .deep, isDark: false) == "#1B4F72")
        #expect(SleepStagePalette.hex(for: .core, isDark: false) == "#0E7C82")
        #expect(SleepStagePalette.hex(for: .rem, isDark: false) == "#38A3B8")
        #expect(SleepStagePalette.hex(for: .awake, isDark: false) == "#D97706")

        #expect(SleepStagePalette.hex(for: .deep, isDark: true) == "#4A89DC")
        #expect(SleepStagePalette.hex(for: .core, isDark: true) == "#2FA4AA")
        #expect(SleepStagePalette.hex(for: .rem, isDark: true) == "#87CED2")
        #expect(SleepStagePalette.hex(for: .awake, isDark: true) == "#F5B82E")
    }

    @MainActor
    @Test("L1 O3-A card and L2 Push detail enforce barless/ringless/boxless contracts and Dynamic Type reflow")
    func sleepThreeTierLayoutAndAccessibilityContracts() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let overviewSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/Overview/SleepOverviewCard.swift"),
            encoding: .utf8
        )
        #expect(!overviewSource.contains("SleepGapPreservingMiniBars"))
        #expect(!overviewSource.contains("RingGauge"))
        #expect(!overviewSource.contains("Sparkline"))
        #expect(!overviewSource.contains("CardInner"))
        #expect(!overviewSource.contains("Divider()"))
        #expect(overviewSource.contains("1.0 / max(1.0, displayScale)"))
        #expect(overviewSource.contains("NavigationLink"))
        #expect(overviewSource.contains("SleepDetailView()"))

        let detailSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/DataSections/SleepDetailView.swift"),
            encoding: .utf8
        )
        #expect(!detailSource.contains("DesignSegmentedBar"))
        #expect(!detailSource.contains("CardInner"))
        #expect(detailSource.contains(".glassEffect(.regular, in: Capsule())"))
        #expect(detailSource.contains("accessibilityReduceTransparency"))
        #expect(detailSource.contains(".presentationDragIndicator(.visible)"))
        #expect(detailSource.contains(".presentationDetents([.large])"))

        let macRootSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStrideMac/Sources/MacContentView.swift"),
            encoding: .utf8
        )
        #expect(macRootSource.contains(".designTheme(seed: .poolsidePlay, neutral: .warmBasalt)"))

        for standardSize in [DynamicTypeSize.xSmall, .medium, .large, .xxxLarge] {
            #expect(SleepOverviewCard.usesVerticalAccessibilityStack(for: standardSize) == false)
            #expect(SleepDetailView.usesSingleColumnBottomCards(for: standardSize) == false)
        }
        for a11ySize in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
            #expect(SleepOverviewCard.usesVerticalAccessibilityStack(for: a11ySize) == true)
            #expect(SleepDetailView.usesSingleColumnBottomCards(for: a11ySize) == true)
        }
    }

    @MainActor
    @Test("True SWR foreground revalidation keeps populated data on screen without flashing .loading")
    func trueSWRForegroundRefreshDoesNotFlashLoading() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let initialPoints = sampleSleepNights(days: [17, 18, 19], calendar: calendar)
        let updatedPoints = sampleSleepNights(days: [16, 17, 18, 19], calendar: calendar)

        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let provider = ControlledSleepDataProvider { type, _ in
            guard type == .sleepAnalysis else { return [] }
            return initialPoints
        }
        let defaults = UserDefaults(suiteName: "SleepSWRForeground_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")
        let cache = HealthDataCache(dataProvider: provider)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)

        await state.load(cache: cache, service: service, window: .sevenDays, asOf: asOf, calendar: calendar)
        #expect(state.windowAnalytics?.observedCount == 3)
        #expect(state.isRefreshing == false)

        await provider.updateHandler { type, _ in
            guard type == .sleepAnalysis else { return [] }
            try await Task.sleep(for: .milliseconds(60))
            return updatedPoints
        }

        let swrTask = Task {
            await state.revalidateOnForeground(
                cache: cache,
                service: service,
                window: .sevenDays,
                asOf: asOf,
                calendar: calendar
            )
        }

        try? await Task.sleep(for: .milliseconds(15))
        #expect(state.loadState != .loading)
        #expect(state.windowAnalytics?.observedCount == 3)
        #expect(state.isRefreshing == true)

        await swrTask.value
        #expect(state.windowAnalytics?.observedCount == 4)
        #expect(state.isRefreshing == false)
    }

    @MainActor
    @Test("Production-wired revocation handlers, explicit HKError denial, and indeterminate errors enforce privacy and sheet dismissal")
    func revocationWillPurgeAndIndeterminateDismissSheetsAndPurgeData() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let sleepPoints = sampleSleepNights(days: [18, 19], calendar: calendar)
        let onset19 = makeDate(year: 2026, month: 12, day: 19, hour: 23, minute: 30, calendar: calendar)
        let hrPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .heartRate,
            startDate: onset19,
            endDate: onset19,
            value: 49,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Watch"
        )
        let rhrPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: asOf.addingTimeInterval(-3_600),
            endDate: asOf.addingTimeInterval(-3_600),
            value: 52,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Watch"
        )
        let hrvPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .heartRateVariabilitySDNN,
            startDate: onset19.addingTimeInterval(3_600),
            endDate: onset19.addingTimeInterval(3_660),
            value: 68,
            unit: "ms",
            sleepStage: nil,
            sourceName: "Watch"
        )

        let deleteGate = AsyncGateActor()
        let gatedPersistence = GatedDeletePersistenceActor(gate: deleteGate)
        let provider = ControlledSleepDataProvider { type, _ in
            switch type {
            case .sleepAnalysis: sleepPoints
            case .heartRate: [hrPoint]
            case .restingHeartRate: [rhrPoint]
            case .heartRateVariabilitySDNN: [hrvPoint]
            default: []
            }
        }
        let cache = HealthDataCache(dataProvider: provider, persistence: gatedPersistence)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        let couplingState = HeartSleepCouplingState()
        let tokens = SleepDetailView.registerRevocationHandlers(
            state: state,
            couplingState: couplingState,
            on: coordinator
        )
        defer {
            SleepDetailView.unregisterRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
        }

        await state.load(cache: cache, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        state.activeSheet = .stages
        await couplingState.load(cache: cache, coordinator: coordinator, generatedAt: asOf)
        #expect(state.windowAnalytics != nil)
        #expect(!state.overnightHeartRateByNight.isEmpty)
        #expect(state.activeSheet == .stages)
        #expect(couplingState.loadState == .populated)
        #expect(couplingState.snapshot != nil)
        #expect(couplingState.report != nil)

        // 1. Synchronous willPurge clears both sleep state and couplingState BEFORE persistence delete finishes
        await gatedPersistence.setPaused(true)
        let revokeTask = Task {
            await coordinator.triggerRevocation(cache: cache, service: nil, reason: "unit_test_will_purge")
        }
        await deleteGate.waitUntilEntered()
        #expect(coordinator.isPurgeInFlight == true)
        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(state.overnightHeartRateByNight.isEmpty)
        #expect(state.activeSheet == nil)
        #expect(couplingState.loadState == .empty)
        #expect(couplingState.snapshot == nil)
        #expect(couplingState.report == nil)
        await deleteGate.release()
        _ = await revokeTask.value
        await gatedPersistence.setPaused(false)
        #expect(await gatedPersistence.deleteAttempts == 1)

        // 2. Explicit HKError.errorAuthorizationDenied when status == .unnecessary triggers global coordinator purge
        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        let defaults = UserDefaults(suiteName: "SleepRevokeSheet_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")

        await state.load(cache: cache, service: service, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        state.activeSheet = .physiology
        await couplingState.load(
            cache: cache,
            coordinator: coordinator,
            isContextActive: { state.activeSheet == .physiology },
            generatedAt: asOf
        )
        #expect(state.windowAnalytics != nil)
        #expect(couplingState.loadState == .populated)
        let epochBeforeExplicitDenial = coordinator.revocationEpoch

        mockStore.queryError = NSError(
            domain: HKErrorDomain,
            code: HKError.Code.errorAuthorizationDenied.rawValue
        )
        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(coordinator.revocationEpoch == epochBeforeExplicitDenial + 1)
        #expect(await gatedPersistence.deleteAttempts == 2)
        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(state.overnightHeartRateByNight.isEmpty)
        #expect(state.activeSheet == nil)
        #expect(couplingState.loadState == .empty)
        #expect(couplingState.snapshot == nil)
        #expect(couplingState.report == nil)

        // 3. .indeterminate probe error hides stale health data and closes sheet WITHOUT triggering global purge
        mockStore.authorizationRequestStatus = .unnecessary
        mockStore.queryError = nil
        await state.load(cache: cache, service: service, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        state.activeSheet = .trendAndDebt
        #expect(state.windowAnalytics != nil)
        let epochBeforeIndeterminate = coordinator.revocationEpoch
        let deleteCountBeforeIndeterminate = await gatedPersistence.deleteAttempts

        mockStore.queryError = SleepTestFailure.simulatedError
        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.loadState == .error)
        #expect(state.windowAnalytics == nil)
        #expect(state.overnightHeartRateByNight.isEmpty)
        #expect(state.activeSheet == nil)
        #expect(coordinator.revocationEpoch == epochBeforeIndeterminate)
        #expect(await gatedPersistence.deleteAttempts == deleteCountBeforeIndeterminate)
    }

    @MainActor
    @Test("purge-in-flight and sheet dismissal deterministically block late await writebacks in SleepAnalyticsState and HeartSleepCouplingState")
    func purgeInFlightAndSheetDismissalBlockLateWritebacks() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let sleepPoints = sampleSleepNights(days: [18, 19], calendar: calendar)
        let rhrPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: asOf.addingTimeInterval(-3_600),
            endDate: asOf.addingTimeInterval(-3_600),
            value: 52,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Watch"
        )

        let sleepFetchGate = AsyncGateActor()
        let couplingFetchGate = AsyncGateActor()
        let deleteGate = AsyncGateActor()
        let gatedPersistence = GatedDeletePersistenceActor(gate: deleteGate)
        await gatedPersistence.setPaused(true)

        let sleepProvider = ControlledSleepDataProvider { type, _ in
            if type == .sleepAnalysis {
                await sleepFetchGate.enterAndWait()
                return sleepPoints
            }
            return []
        }
        let couplingProvider = ControlledSleepDataProvider { type, _ in
            if type == .restingHeartRate {
                await couplingFetchGate.enterAndWait()
                return [rhrPoint]
            }
            if type == .sleepAnalysis {
                return sleepPoints
            }
            return []
        }

        let sleepCache = HealthDataCache(dataProvider: sleepProvider, persistence: gatedPersistence)
        let couplingCache = HealthDataCache(dataProvider: couplingProvider)
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        let couplingState = HeartSleepCouplingState()
        state.activeSheet = .physiology

        let tokens = SleepDetailView.registerRevocationHandlers(
            state: state,
            couplingState: couplingState,
            on: coordinator
        )
        defer {
            SleepDetailView.unregisterRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
        }

        let inFlightSleep = Task {
            await state.load(
                cache: sleepCache,
                coordinator: coordinator,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
        }
        let inFlightCoupling = Task {
            await couplingState.load(
                cache: couplingCache,
                coordinator: coordinator,
                isContextActive: { state.activeSheet == .physiology },
                generatedAt: asOf
            )
        }

        await sleepFetchGate.waitUntilEntered()
        await couplingFetchGate.waitUntilEntered()

        // Start global revocation purge and pause while isPurgeInFlight == true
        let purgeTask = Task {
            await coordinator.triggerRevocation(cache: sleepCache, service: nil, reason: "test_purge_in_flight")
        }
        await deleteGate.waitUntilEntered()
        #expect(coordinator.isPurgeInFlight == true)
        #expect(state.activeSheet == nil)

        // Resume both suspended fetches while purge is still in flight — neither may commit stale data
        await sleepFetchGate.release()
        await couplingFetchGate.release()
        await inFlightSleep.value
        await inFlightCoupling.value

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(couplingState.loadState == .empty)
        #expect(couplingState.snapshot == nil)
        #expect(couplingState.report == nil)

        await deleteGate.release()
        _ = await purgeTask.value

        // Verify dismissing Sheet 3 synchronously resets couplingState and blocks in-flight writeback
        let dismissGate = AsyncGateActor()
        let dismissProvider = ControlledSleepDataProvider { type, _ in
            if type == .restingHeartRate {
                await dismissGate.enterAndWait()
                return [rhrPoint]
            }
            return type == .sleepAnalysis ? sleepPoints : []
        }
        let dismissCouplingCache = HealthDataCache(dataProvider: dismissProvider)
        state.activeSheet = .physiology
        let sheetCouplingTask = Task {
            await couplingState.load(
                cache: dismissCouplingCache,
                coordinator: coordinator,
                isContextActive: { state.activeSheet == .physiology },
                generatedAt: asOf
            )
        }
        await dismissGate.waitUntilEntered()
        state.activeSheet = nil
        SleepDetailView.handleActiveSheetChange(newSheet: nil, couplingState: couplingState)
        await dismissGate.release()
        await sheetCouplingTask.value

        #expect(couplingState.loadState == .empty)
        #expect(couplingState.snapshot == nil)
        #expect(couplingState.report == nil)

        // Verify terminal MainActor guard AFTER final cache-epoch await in BOTH SleepAnalyticsState
        // and HeartSleepCouplingState: cache.currentPurgeEpoch has ALREADY returned 0 (== capturedCacheEpoch),
        // and willPurge / revocationEpoch increments before resuming on MainActor.
        let terminalSleepEpochGate = AsyncGateActor()
        let terminalCouplingEpochGate = AsyncGateActor()
        let unpurgedTerminalSleepCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                type == .sleepAnalysis ? sleepPoints : []
            }
        )
        let unpurgedTerminalCouplingCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                switch type {
                case .restingHeartRate: [rhrPoint]
                case .sleepAnalysis: sleepPoints
                default: []
                }
            }
        )
        let separatePurgeCache = HealthDataCache(dataProvider: ControlledSleepDataProvider { _, _ in [] })
        state.activeSheet = .physiology
        state.onDidReadTerminalCacheEpochForTesting = {
            await terminalSleepEpochGate.enterAndWait()
        }
        couplingState.onDidReadTerminalCacheEpochForTesting = {
            await terminalCouplingEpochGate.enterAndWait()
        }
        defer {
            state.onDidReadTerminalCacheEpochForTesting = nil
            couplingState.onDidReadTerminalCacheEpochForTesting = nil
        }

        let terminalSleepTask = Task {
            await state.load(
                cache: unpurgedTerminalSleepCache,
                coordinator: coordinator,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
        }
        let terminalCouplingTask = Task {
            await couplingState.load(
                cache: unpurgedTerminalCouplingCache,
                coordinator: coordinator,
                isContextActive: { state.activeSheet == .physiology },
                generatedAt: asOf
            )
        }

        await terminalSleepEpochGate.waitUntilEntered()
        await terminalCouplingEpochGate.waitUntilEntered()
        #expect(await unpurgedTerminalSleepCache.currentPurgeEpoch == 0)
        #expect(await unpurgedTerminalCouplingCache.currentPurgeEpoch == 0)

        _ = await coordinator.triggerRevocation(
            cache: separatePurgeCache,
            service: nil,
            reason: "test_terminal_await_epoch_bump"
        )
        #expect(state.activeSheet == nil)

        await terminalSleepEpochGate.release()
        await terminalCouplingEpochGate.release()
        await terminalSleepTask.value
        await terminalCouplingTask.value

        #expect(state.loadState == .empty)
        #expect(state.windowAnalytics == nil)
        #expect(state.isAccessVerified == false)
        #expect(couplingState.loadState == .empty)
        #expect(couplingState.snapshot == nil)
        #expect(couplingState.report == nil)
        #expect(couplingState.isAccessVerified == false)
    }

    @MainActor
    @Test("Optional HR/HRV explicit authorization denial triggers global purge while undetermined probes and failed purges fail closed to .error")
    func optionalPhysiologyDenialUndeterminedProbeAndFailedPurgeContracts() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let sleepPoints = sampleSleepNights(days: [18, 19], calendar: calendar)

        // 1. Optional nocturnal HR / HRV explicit HKError.errorAuthorizationDenied triggers global purge
        for deniedOptionalType in [HealthSampleType.heartRate, .heartRateVariabilitySDNN] {
            let persistence = FailingDeletePersistenceActor()
            let provider = ControlledSleepDataProvider { type, _ in
                if type == .sleepAnalysis {
                    return sleepPoints
                }
                if type == deniedOptionalType {
                    throw HealthKitServiceError.queryFailed(
                        underlying: NSError(
                            domain: HKErrorDomain,
                            code: HKError.Code.errorAuthorizationDenied.rawValue
                        )
                    )
                }
                return []
            }
            let cache = HealthDataCache(dataProvider: provider, persistence: persistence)
            let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
            let state = SleepAnalyticsState(selectedWindow: .sevenDays)
            let couplingState = HeartSleepCouplingState()
            let tokens = SleepDetailView.registerRevocationHandlers(
                state: state,
                couplingState: couplingState,
                on: coordinator
            )
            defer {
                SleepDetailView.unregisterRevocationHandlers(
                    willPurgeToken: tokens?.willPurge,
                    didPurgeToken: tokens?.didPurge,
                    from: coordinator
                )
            }

            state.activeSheet = .physiology
            await state.load(
                cache: cache,
                coordinator: coordinator,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
            #expect(coordinator.revocationEpoch == 1)
            #expect(await persistence.deleteAttempts == 1)
            #expect(state.loadState == .empty)
            #expect(state.windowAnalytics == nil)
            #expect(state.activeSheet == nil)
            #expect(state.isAccessVerified == false)
        }

        // 2. Undetermined authorizationStatus (.shouldRequest / .unknown) and HKError.errorAuthorizationNotDetermined
        //    hide stale data and enter retryable .error WITHOUT triggering global coordinator purge
        let mockStore = MockHealthStore()
        let defaults = UserDefaults(suiteName: "SleepUndeterminedProbe_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")
        let persistence = FailingDeletePersistenceActor()
        let cache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                type == .sleepAnalysis ? sleepPoints : []
            },
            persistence: persistence
        )
        let coordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        let couplingState = HeartSleepCouplingState()
        let tokens = SleepDetailView.registerRevocationHandlers(
            state: state,
            couplingState: couplingState,
            on: coordinator
        )
        defer {
            SleepDetailView.unregisterRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: coordinator
            )
        }

        for undeterminedStatus in [HKAuthorizationRequestStatus.shouldRequest, .unknown] {
            mockStore.authorizationRequestStatus = .unnecessary
            mockStore.queryError = nil
            await state.load(cache: cache, service: service, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
            state.activeSheet = .stages
            #expect(state.windowAnalytics != nil)
            let epochBefore = coordinator.revocationEpoch

            mockStore.authorizationRequestStatus = undeterminedStatus
            await state.revalidateOnForeground(
                cache: cache,
                service: service,
                coordinator: coordinator,
                window: .sevenDays,
                asOf: asOf,
                calendar: calendar
            )
            #expect(state.loadState == .error)
            #expect(state.windowAnalytics == nil)
            #expect(state.activeSheet == nil)
            #expect(state.isAccessVerified == false)
            #expect(coordinator.revocationEpoch == epochBefore)
            #expect(await persistence.deleteAttempts == 0)
        }

        mockStore.authorizationRequestStatus = .unnecessary
        mockStore.queryError = nil
        await state.load(cache: cache, service: service, coordinator: coordinator, window: .sevenDays, asOf: asOf, calendar: calendar)
        state.activeSheet = .stages
        #expect(state.windowAnalytics != nil)
        mockStore.queryError = NSError(
            domain: HKErrorDomain,
            code: HKError.Code.errorAuthorizationNotDetermined.rawValue
        )
        await state.revalidateOnForeground(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.loadState == .error)
        #expect(state.windowAnalytics == nil)
        #expect(state.activeSheet == nil)
        #expect(coordinator.revocationEpoch == 0)
        #expect(await persistence.deleteAttempts == 0)

        // 3. Failed persistence purge (isPersistencePurgePending retry & didPurge(false)) NEVER degrades to .empty;
        //    it stays fail-closed in retryable .error until deleteAll succeeds.
        mockStore.queryError = nil
        await persistence.setShouldFailDelete(true)
        let purgeOk = await coordinator.triggerRevocation(
            cache: cache,
            service: service,
            reason: "test_failed_purge_fail_closed"
        )
        #expect(purgeOk == false)
        #expect(await cache.isPersistencePurgePending == true)
        #expect(state.loadState == .error)
        #expect(state.hasUnpurgedSleepData == true)
        #expect(state.failedWindow == .sevenDays)

        // Retrying load while persistence delete still fails MUST remain .error, never .empty
        await state.load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(state.loadState == .error)
        #expect(state.hasUnpurgedSleepData == true)
        #expect(await cache.lastObservedDay(for: .sleepAnalysis) == nil)

        // Once persistence delete succeeds, pending purge clears and load recovers cleanly
        await persistence.setShouldFailDelete(false)
        await state.load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(await cache.isPersistencePurgePending == false)
        #expect(state.hasUnpurgedSleepData == true)
        #expect(state.windowAnalytics?.observedCount == 2)
        #expect(await cache.lastObservedDay(for: .sleepAnalysis) != nil)
    }

    @MainActor
    @Test("Post-purge await fences block stale revocation writebacks when a newer verification/load starts concurrently and all incomplete purges fail closed to .error")
    func postPurgeAwaitGenerationFenceAndUnifiedFailClosedPurgeOutcomes() async {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let sleepPoints = sampleSleepNights(days: [18, 19], calendar: calendar)
        let rhrPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: asOf.addingTimeInterval(-3_600),
            endDate: asOf.addingTimeInterval(-3_600),
            value: 54,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Watch"
        )

        // 1. Post-purge await race in SleepAnalyticsState & HeartSleepCouplingState:
        //    Purge finishes awaiting triggerRevocation, suspends before post-purge UI write,
        //    user re-authorizes and runs a new load(), then stale post-purge path resumes —
        //    neither state may overwrite the newly populated load.
        let mockStore = MockHealthStore()
        mockStore.authorizationRequestStatus = .unnecessary
        mockStore.queryError = NSError(
            domain: HKErrorDomain,
            code: HKError.Code.errorAuthorizationDenied.rawValue
        )
        let defaults = UserDefaults(suiteName: "PostPurgeRace_\(UUID().uuidString)") ?? .standard
        let anchors = HealthKitAnchorStore(defaults: defaults, keyPrefix: "test")
        let service = HealthKitService(healthStore: mockStore, anchorStore: anchors, deviceIdentifier: "test")

        let sleepCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let couplingCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let sleepCache = HealthDataCache(dataProvider: ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? sleepPoints : []
        })
        let couplingDeniedFlag = RevocationFlagActor()
        await couplingDeniedFlag.setRevoked(true)
        let couplingCache = HealthDataCache(dataProvider: ControlledSleepDataProvider { type, _ in
            if await couplingDeniedFlag.isRevoked {
                throw HealthKitServiceError.queryFailed(
                    underlying: NSError(
                        domain: HKErrorDomain,
                        code: HKError.Code.errorAuthorizationDenied.rawValue
                    )
                )
            }
            switch type {
            case .restingHeartRate: return [rhrPoint]
            case .sleepAnalysis: return sleepPoints
            default: return []
            }
        })

        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        let couplingState = HeartSleepCouplingState()
        let sleepPostPurgeGate = AsyncGateActor()
        let couplingPostPurgeGate = AsyncGateActor()
        state.onDidCompletePurgeAwaitForTesting = {
            await sleepPostPurgeGate.enterAndWait()
        }
        couplingState.onDidCompletePurgeAwaitForTesting = {
            await couplingPostPurgeGate.enterAndWait()
        }

        let staleSleepPurgeTask = Task {
            await state.load(
                cache: sleepCache,
                service: service,
                coordinator: sleepCoordinator,
                window: .sevenDays,
                asOf: asOf,
                calendar: calendar
            )
        }
        let staleCouplingPurgeTask = Task {
            await couplingState.load(
                cache: couplingCache,
                coordinator: couplingCoordinator,
                generatedAt: asOf
            )
        }

        await sleepPostPurgeGate.waitUntilEntered()
        await couplingPostPurgeGate.waitUntilEntered()

        // Disarm hooks so the new re-authorized loads run straight through to .populated
        state.onDidCompletePurgeAwaitForTesting = nil
        couplingState.onDidCompletePurgeAwaitForTesting = nil
        mockStore.queryError = nil
        await couplingDeniedFlag.setRevoked(false)

        await state.load(
            cache: sleepCache,
            service: service,
            coordinator: sleepCoordinator,
            window: .sevenDays,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
        await couplingState.load(
            cache: couplingCache,
            service: service,
            coordinator: couplingCoordinator,
            generatedAt: asOf
        )
        #expect(state.windowAnalytics?.observedCount == 2)
        #expect(state.isAccessVerified == true)
        #expect(couplingState.loadState == .populated)
        #expect(couplingState.snapshot != nil)
        #expect(couplingState.isAccessVerified == true)

        // Release the older post-purge tasks — generation fences must reject stale .empty/.error resets
        await sleepPostPurgeGate.release()
        await couplingPostPurgeGate.release()
        await staleSleepPurgeTask.value
        await staleCouplingPurgeTask.value

        #expect(state.windowAnalytics?.observedCount == 2)
        #expect(state.isAccessVerified == true)
        #expect(couplingState.loadState == .populated)
        #expect(couplingState.snapshot != nil)
        #expect(couplingState.report != nil)
        #expect(couplingState.isAccessVerified == true)

        // 2. HeartSleepCouplingState with coordinator == nil or failed coordinator purge fails closed to .error (never .empty)
        let uncoordinatedDeniedCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { _, _ in
                throw HealthKitServiceError.queryFailed(
                    underlying: NSError(
                        domain: HKErrorDomain,
                        code: HKError.Code.errorAuthorizationDenied.rawValue
                    )
                )
            }
        )
        let uncoordinatedCoupling = HeartSleepCouplingState()
        await uncoordinatedCoupling.load(
            cache: uncoordinatedDeniedCache,
            coordinator: nil,
            generatedAt: asOf
        )
        #expect(uncoordinatedCoupling.loadState == .error)
        #expect(uncoordinatedCoupling.snapshot == nil)
        #expect(uncoordinatedCoupling.report == nil)

        let failingPersistence = FailingDeletePersistenceActor()
        await failingPersistence.setShouldFailDelete(true)
        let failingCouplingCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { _, _ in
                throw HealthKitServiceError.queryFailed(
                    underlying: NSError(
                        domain: HKErrorDomain,
                        code: HKError.Code.errorAuthorizationDenied.rawValue
                    )
                )
            },
            persistence: failingPersistence
        )
        let failingCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let overviewSleepState = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        let detailCouplingState = HeartSleepCouplingState()
        let tokens = SleepDetailView.registerRevocationHandlers(
            state: overviewSleepState,
            couplingState: detailCouplingState,
            on: failingCoordinator
        )
        defer {
            SleepDetailView.unregisterRevocationHandlers(
                willPurgeToken: tokens?.willPurge,
                didPurgeToken: tokens?.didPurge,
                from: failingCoordinator
            )
        }
        await detailCouplingState.load(
            cache: failingCouplingCache,
            coordinator: failingCoordinator,
            generatedAt: asOf
        )
        #expect(overviewSleepState.loadState == .error)
        #expect(detailCouplingState.loadState == .error)
        #expect(detailCouplingState.hasIncompletePurge == true)

        // Unified outcome contract used by OverviewView and MacContentView didPurge handlers:
        let overviewCardState = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        overviewCardState.applyCompletedPurgeOutcome(newEpoch: 1, persistencePurgeSucceeded: false)
        #expect(overviewCardState.loadState == .error)
        overviewCardState.applyCompletedPurgeOutcome(newEpoch: 2, persistencePurgeSucceeded: true)
        #expect(overviewCardState.loadState == .empty)
    }

    @Test("SleepClockDialMath maps 24-hour bedtime and wake angles accurately across midnight")
    func sleepClockDial24HourAngleMapping() {
        #expect(abs(SleepClockDialMath.angleDegrees(minutesFromMidnight: 0) - (-90.0)) < 1e-6)
        #expect(abs(SleepClockDialMath.angleDegrees(minutesFromMidnight: 360) - 0.0) < 1e-6)
        #expect(abs(SleepClockDialMath.angleDegrees(minutesFromMidnight: 720) - 90.0) < 1e-6)
        #expect(abs(SleepClockDialMath.angleDegrees(minutesFromMidnight: 1_080) - 180.0) < 1e-6)

        // 23:24 (-36m or 1404m) -> 06:48 (408m) == 444m == 7h 24m == 111 degrees sweep
        let negativeBedArc = SleepClockDialMath.sleepArcAngles(
            bedtimeMinutesFromMidnight: -36.0,
            wakeMinutesFromMidnight: 408.0
        )
        let wrappedBedArc = SleepClockDialMath.sleepArcAngles(
            bedtimeMinutesFromMidnight: 1_404.0,
            wakeMinutesFromMidnight: 408.0
        )
        #expect(abs(negativeBedArc.startDegrees - 261.0) < 1e-6)
        #expect(abs(negativeBedArc.sweepDegrees - 111.0) < 1e-6)
        #expect(abs(negativeBedArc.endDegrees - 372.0) < 1e-6)
        #expect(abs(negativeBedArc.trimFraction - (111.0 / 360.0)) < 1e-6)
        #expect(abs(wrappedBedArc.startDegrees - negativeBedArc.startDegrees) < 1e-6)
        #expect(abs(wrappedBedArc.sweepDegrees - negativeBedArc.sweepDegrees) < 1e-6)

        let center = CGPoint(x: 50, y: 50)
        let midnightPoint = SleepClockDialMath.pointOnCircle(center: center, radius: 20, angleDegrees: -90)
        let sixAMPoint = SleepClockDialMath.pointOnCircle(center: center, radius: 20, angleDegrees: 0)
        #expect(abs(midnightPoint.x - 50) < 1e-5)
        #expect(abs(midnightPoint.y - 30) < 1e-5)
        #expect(abs(sixAMPoint.x - 70) < 1e-5)
        #expect(abs(sixAMPoint.y - 50) < 1e-5)
    }

    @MainActor
    @Test("macOS sleep 7-day trend summary formats durations instead of raw seconds")
    func macOSSleepTrendSummaryFormatsHoursAndMinutes() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let d17 = makeDate(year: 2026, month: 12, day: 17, hour: 23, minute: 0, calendar: calendar)
        let d18 = makeDate(year: 2026, month: 12, day: 18, hour: 23, minute: 0, calendar: calendar)
        let d19 = makeDate(year: 2026, month: 12, day: 19, hour: 23, minute: 0, calendar: calendar)
        let points: [HealthDataPoint] = [
            HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: d17, endDate: d17.addingTimeInterval(27_120), value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Watch"),
            HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: d18, endDate: d18.addingTimeInterval(25_200), value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Watch"),
            HealthDataPoint(id: UUID(), sampleType: .sleepAnalysis, startDate: d19, endDate: d19.addingTimeInterval(28_800), value: 1, unit: "stage", sleepStage: .asleepCore, sourceName: "Watch")
        ]
        let state = SleepAnalyticsState(selectedWindow: .sevenDays)
        await state.load(
            cache: HealthDataCache(dataProvider: ControlledSleepDataProvider { type, _ in
                type == .sleepAnalysis ? points : []
            }),
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        guard let analytics = state.windowAnalytics else {
            Issue.record("Expected populated 7D sleep analytics")
            return
        }
        let actionButton = SleepDetailView.physiologyAppleHealthAction(for: analytics)
        let popoverPresentation = actionButton.macTrendPopoverContent()
        let summary = popoverPresentation.popover.summary
        let expectedMin = SleepAnalyticsFormatter.duration(25_200)
        let expectedMax = SleepAnalyticsFormatter.duration(28_800)
        let expectedAvg = SleepAnalyticsFormatter.duration(27_040)

        #expect(summary.minimumFormatted == expectedMin)
        #expect(summary.maximumFormatted == expectedMax)
        #expect(summary.averageFormatted == expectedAvg)
        #expect(!summary.minimumFormatted.contains("25200"))
        #expect(!summary.maximumFormatted.contains("28800"))
        #expect(!summary.averageFormatted.contains("27040"))

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let summarySource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/Overview/FourLayerSummaryComponents.swift"),
            encoding: .utf8
        )
        #expect(summarySource.contains(".popover(isPresented: $showTrend) {\n            macTrendPopoverContent()\n        }"))

        #if canImport(UIKit)
        let renderedStats = try renderMacTrendPopoverStatValues(popoverPresentation)
        #expect(renderedStats == [expectedAvg, expectedMin, expectedMax])
        for stat in renderedStats {
            #expect(!stat.contains("25200"))
            #expect(!stat.contains("28800"))
            #expect(!stat.contains("27040"))
        }
        #endif
    }

    @MainActor
    @Test("macOS sleep window summary scopes to active window trailing 7 days and displays placeholder instead of 0m when empty")
    func macOSSleepWindowSummaryPreventsCrossWindowMixAndZeroMinutePlaceholder() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)

        // 1. 7D window has 0 observed nights while 14D debt keeps .populated -> summary must be "--", never "0m"
        let debtOnlyPoints = sampleSleepNights(days: [8, 9, 10], calendar: calendar)
        let debtOnlyProvider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? debtOnlyPoints : []
        }
        let debtOnlyState = SleepAnalyticsState(selectedWindow: .sevenDays)
        await debtOnlyState.load(
            cache: HealthDataCache(dataProvider: debtOnlyProvider),
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        guard let empty7DAnalytics = debtOnlyState.windowAnalytics else {
            Issue.record("Expected populated analytics from 14D sleep debt")
            return
        }
        #expect(SleepDetailView.recentWindowObservedSleepDurations(for: empty7DAnalytics).isEmpty)
        let emptyActionButton = SleepDetailView.physiologyAppleHealthAction(for: empty7DAnalytics)
        let emptyPresentation = emptyActionButton.macTrendPopoverContent()
        let emptySummary = emptyPresentation.popover.summary
        #expect(emptySummary.points.isEmpty)
        #expect(emptySummary.averageFormatted == "--")
        #expect(emptySummary.minimumFormatted == "--")
        #expect(emptySummary.maximumFormatted == "--")
        #if canImport(UIKit)
        let emptyRenderedStats = try renderMacTrendPopoverStatValues(emptyPresentation)
        #expect(emptyRenderedStats == ["--", "--", "--"])
        #endif

        // 2. 90D window where only nights >20 days ago exist and trailing 7 calendar days are empty -> no cross-window mix
        let novemberNightOnset = makeDate(year: 2026, month: 11, day: 15, hour: 23, minute: 0, calendar: calendar)
        let oldPoints = [
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: novemberNightOnset,
                endDate: novemberNightOnset.addingTimeInterval(7.5 * 3_600),
                value: 1,
                unit: "stage",
                sleepStage: .asleepCore,
                sourceName: "Watch"
            )
        ]
        let oldProvider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? oldPoints : []
        }
        let ninetyDayState = SleepAnalyticsState(selectedWindow: .ninetyDays)
        await ninetyDayState.load(
            cache: HealthDataCache(dataProvider: oldProvider),
            window: .ninetyDays,
            asOf: asOf,
            calendar: calendar
        )
        guard let ninetyAnalytics = ninetyDayState.windowAnalytics else {
            Issue.record("Expected populated 90D analytics")
            return
        }
        #expect(ninetyAnalytics.observedCount == 1)
        #expect(SleepDetailView.recentWindowObservedSleepDurations(for: ninetyAnalytics).isEmpty)
        let ninetyActionButton = SleepDetailView.physiologyAppleHealthAction(for: ninetyAnalytics)
        let ninetyPresentation = ninetyActionButton.macTrendPopoverContent()
        let ninetyTrailingSummary = ninetyPresentation.popover.summary
        #expect(ninetyTrailingSummary.averageFormatted == "--")
        #if canImport(UIKit)
        let ninetyRenderedStats = try renderMacTrendPopoverStatValues(ninetyPresentation)
        #expect(ninetyRenderedStats == ["--", "--", "--"])
        #endif
    }

    @MainActor
    @Test("Sparse or scalar-only nocturnal heart rate never fabricates waveform or fake nadir timestamp")
    func sparseHeartRateDoesNotFabricateWaveformOrNadirTimestamp() {
        let t0 = Date(timeIntervalSince1970: 1_766_185_200)
        let oneSample = [SleepHeartRatePoint(date: t0, bpm: 49)]
        let twoSamples = [
            SleepHeartRatePoint(date: t0, bpm: 56),
            SleepHeartRatePoint(date: t0.addingTimeInterval(3_600), bpm: 49)
        ]
        let fourSamples = [
            SleepHeartRatePoint(date: t0, bpm: 57),
            SleepHeartRatePoint(date: t0.addingTimeInterval(3_600), bpm: 52),
            SleepHeartRatePoint(date: t0.addingTimeInterval(7_200), bpm: 47),
            SleepHeartRatePoint(date: t0.addingTimeInterval(10_800), bpm: 54)
        ]

        #expect(
            SleepDetailView.heartRateDipVisualMode(samples: [], minHeartRate: 49, avgHeartRate: 54)
                == .scalarRangeBand(minBPM: 49, avgBPM: 54)
        )
        #expect(
            SleepDetailView.heartRateDipVisualMode(samples: oneSample, minHeartRate: 49, avgHeartRate: 54)
                == .scalarRangeBand(minBPM: 49, avgBPM: 54)
        )
        #expect(
            SleepDetailView.heartRateDipVisualMode(samples: twoSamples, minHeartRate: 49, avgHeartRate: 54)
                == .scalarRangeBand(minBPM: 49, avgBPM: 54)
        )
        #expect(
            SleepDetailView.heartRateDipVisualMode(samples: [], minHeartRate: nil, avgHeartRate: nil)
                == .scalarBaseline(hasReference: false)
        )
        #expect(
            SleepDetailView.heartRateDipVisualMode(samples: fourSamples, minHeartRate: 47, avgHeartRate: 53)
                == .waveform(nadirIndex: 2)
        )
    }

    @MainActor
    @Test("SleepOverviewCard VoiceOver announces complete O3-A metrics and period switcher meets 44pt tap target")
    func sleepOverviewVoiceOverAnnouncesFullO3AMetricsAndTapTargetMeets44pt() async throws {
        #expect(SleepDetailView.periodSwitcherMinTapSize >= 44)
        #if canImport(UIKit)
        // Directly host FourLayerSummaryComponents.PlatformHealthDetailActionButton over an underlying
        // UIKit probe view and verify the real >= 44x44pt hit-test region (including empty top/bottom
        // and far-trailing areas of the .plain button label, with a control point below the button).
        let underlyingProbeView = UIView()
        underlyingProbeView.isUserInteractionEnabled = true
        let hitTestRoot = ZStack(alignment: .topLeading) {
            PassThroughHitProbeRepresentable(probeView: underlyingProbeView)
                .frame(width: 320, height: 110)
            PlatformHealthDetailActionButton(title: "Go", trend: [27_000])
                .frame(width: 320, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.theme, Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false))
        .frame(width: 320, height: 110, alignment: .topLeading)

        let hostingController = UIHostingController(rootView: hitTestRoot)
        let window = try overviewSnapshotWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 110))
        window.rootViewController = hostingController
        window.makeKeyAndVisible()
        hostingController.view.frame = window.bounds
        hostingController.view.setNeedsLayout()
        hostingController.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let standaloneButtonController = UIHostingController(
            rootView: PlatformHealthDetailActionButton(title: "Go", trend: [27_000])
                .environment(\.theme, Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false))
        )
        let buttonIntrinsicSize = standaloneButtonController.sizeThatFits(
            in: CGSize(width: 320, height: UIView.layoutFittingCompressedSize.height)
        )
        #expect(buttonIntrinsicSize.width >= 44)
        #expect(buttonIntrinsicSize.height >= 44)

        // Inside the >= 44x44pt button bounds: leading glyph area, top/bottom padding, and empty trailing area
        // must ALL be claimed by PlatformHealthDetailActionButton (never falling through to underlyingProbeView).
        for tappablePoint in [
            CGPoint(x: 20, y: 22),
            CGPoint(x: 20, y: 6),
            CGPoint(x: 20, y: 38),
            CGPoint(x: 280, y: 22),
            CGPoint(x: 280, y: 38)
        ] {
            let hitView = window.hitTest(tappablePoint, with: nil)
            #expect(hitView != nil)
            #expect(hitView !== underlyingProbeView)
        }
        // Control check below the 44pt button: hits pass through to underlyingProbeView.
        let controlHit = window.hitTest(CGPoint(x: 280, y: 95), with: nil)
        #expect(controlHit === underlyingProbeView)
        #endif

        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let night18Onset = makeDate(year: 2026, month: 12, day: 18, hour: 23, minute: 30, calendar: calendar)
        let night19Onset = makeDate(year: 2026, month: 12, day: 19, hour: 23, minute: 0, calendar: calendar)
        let points: [HealthDataPoint] = [
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: night18Onset,
                endDate: night18Onset.addingTimeInterval(7 * 3_600),
                value: 1,
                unit: "stage",
                sleepStage: .asleepCore,
                sourceName: "Watch"
            ),
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: night19Onset,
                endDate: night19Onset.addingTimeInterval(8 * 3_600),
                value: 1,
                unit: "stage",
                sleepStage: .inBed,
                sourceName: "Watch"
            ),
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: night19Onset,
                endDate: night19Onset.addingTimeInterval(7.5 * 3_600),
                value: 1,
                unit: "stage",
                sleepStage: .asleepCore,
                sourceName: "Watch"
            ),
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: night19Onset.addingTimeInterval(7.5 * 3_600),
                endDate: night19Onset.addingTimeInterval(8 * 3_600),
                value: 1,
                unit: "stage",
                sleepStage: .awake,
                sourceName: "Watch"
            )
        ]
        let provider = ControlledSleepDataProvider { type, _ in
            type == .sleepAnalysis ? points : []
        }
        let state = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        await state.load(cache: HealthDataCache(dataProvider: provider), window: .sevenDays, asOf: asOf, calendar: calendar)
        guard let analytics = state.windowAnalytics,
              let lastNight = analytics.calendarDays.last?.night else {
            Issue.record("Expected populated last night analytics")
            return
        }

        let primaryText = SleepAnalyticsFormatter.duration(lastNight.totalSleepDuration)
        let expectedWindow = SleepAnalyticsFormatter.sleepWindowText(lastNight, spaced: false, calendar: calendar)
        let expectedDelta = SleepAnalyticsFormatter.signedTrendDelta(
            current: lastNight.totalSleepDuration,
            average: analytics.averageTotalSleep,
            observedCount: analytics.observedCount
        )
        let expectedEfficiency = "\(Int((lastNight.sleepEfficiency * 100.0).rounded()))%"
        let badge = SleepAnalyticsFormatter.statusBadge(
            totalSleep: lastNight.totalSleepDuration,
            target: analytics.debt.targetDuration
        )

        let label = SleepOverviewCard.populatedAccessibilityLabel(
            analytics: analytics,
            primaryText: primaryText,
            badge: badge,
            staleRecordDateLabel: nil,
            calendar: calendar
        )
        #expect(label.contains(primaryText))
        if let expectedWindow {
            #expect(label.contains(expectedWindow))
        }
        if let expectedDelta {
            #expect(label.contains(expectedDelta))
        }
        #expect(label.contains(expectedEfficiency))
    }

    @Test("Overnight heart rate curve extraction filters strictly inside sleep window and preserves nadir")
    func overnightHeartRateCurveFiltersSleepWindowAndPreservesNadir() {
        let calendar = makeCalendar()
        let nightDate = makeDate(year: 2026, month: 12, day: 19, hour: 0, minute: 0, calendar: calendar)
        let onset = makeDate(year: 2026, month: 12, day: 19, hour: 23, minute: 0, calendar: calendar)
        let wake = onset.addingTimeInterval(8 * 3_600)

        let night = SleepNightAnalytics(
            nightDate: nightDate,
            bedtimeStart: onset.addingTimeInterval(-900),
            sleepOnset: onset,
            finalWake: wake,
            intervals: [],
            deepDuration: 1.5 * 3_600,
            coreDuration: 4.0 * 3_600,
            remDuration: 2.0 * 3_600,
            awakeDuration: 1_800,
            totalSleepDuration: 7.5 * 3_600,
            inBedDuration: 8 * 3_600 + 900,
            sleepEfficiency: 0.92,
            sleepOnsetLatency: 900,
            wakeCount: 1,
            minSleepHeartRate: 46,
            avgSleepHeartRate: 54,
            sleepHRV: 68
        )

        var hrSamples: [HealthDataPoint] = [
            HealthDataPoint(
                id: UUID(),
                sampleType: .heartRate,
                startDate: onset.addingTimeInterval(-1_800),
                endDate: onset.addingTimeInterval(-1_800),
                value: 82,
                unit: "count/min",
                sleepStage: nil,
                sourceName: "Watch"
            ),
            HealthDataPoint(
                id: UUID(),
                sampleType: .heartRate,
                startDate: wake.addingTimeInterval(1_800),
                endDate: wake.addingTimeInterval(1_800),
                value: 88,
                unit: "count/min",
                sleepStage: nil,
                sourceName: "Watch"
            )
        ]
        for step in 0..<40 {
            let sampleDate = onset.addingTimeInterval(Double(step + 1) * 600)
            let bpm = step == 17 ? 46.0 : 54.0 + Double(step % 4)
            hrSamples.append(
                HealthDataPoint(
                    id: UUID(),
                    sampleType: .heartRate,
                    startDate: sampleDate,
                    endDate: sampleDate,
                    value: bpm,
                    unit: "count/min",
                    sleepStage: nil,
                    sourceName: "Watch"
                )
            )
        }

        let curves = SleepAnalyticsState.extractOvernightHeartRateCurves(
            nights: [night],
            heartRatePoints: hrSamples,
            maxPointsPerNight: 12
        )
        let curve = curves[nightDate] ?? []
        #expect(!curve.isEmpty)
        #expect(curve.allSatisfy { $0.date >= onset && $0.date <= wake })
        #expect(curve.contains(where: { $0.bpm == 46.0 }))
        #expect(!curve.contains(where: { $0.bpm >= 80.0 }))
    }

    @MainActor
    @Test("Uncoordinated revocation synchronously scrubs health values before await and lands on .error, pending-purge checks re-verify generation/cancellation, failed-purge Retry executes, and OverviewView guards post-await reconciliation")
    func uncoordinatedScrubFailClosedPendingFenceRetryAndOverviewFence() async throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 12, day: 20, hour: 10, minute: 0, calendar: calendar)
        let sleepPoints = sampleSleepNights(days: [18, 19], calendar: calendar)
        let night19Onset = makeDate(year: 2026, month: 12, day: 19, hour: 23, minute: 0, calendar: calendar)
        let hrPoints = (0..<6).map { idx in
            HealthDataPoint(
                id: UUID(),
                sampleType: .heartRate,
                startDate: night19Onset.addingTimeInterval(Double(idx + 1) * 1_800),
                endDate: night19Onset.addingTimeInterval(Double(idx + 1) * 1_800),
                value: 49.0 + Double(idx),
                unit: "count/min",
                sleepStage: nil,
                sourceName: "Watch"
            )
        }
        let rhrPoint = HealthDataPoint(
            id: UUID(),
            sampleType: .restingHeartRate,
            startDate: asOf.addingTimeInterval(-3_600),
            endDate: asOf.addingTimeInterval(-3_600),
            value: 54,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Watch"
        )

        // 1. P0 #1 + P1 #2: Uncoordinated (`coordinator == nil`) revocation MUST synchronously scrub
        //    populated sleep health values and dismiss open sheets BEFORE suspending at `cache.purgeAllReturningSuccess()`,
        //    and MUST land fail-closed on retryable `.error` (never `.empty`).
        let uncoordinatedRevoked = RevocationFlagActor()
        let deleteGate = AsyncGateActor()
        let gatedPersistence = GatedDeletePersistenceActor(gate: deleteGate)
        let uncoordinatedCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                if await uncoordinatedRevoked.isRevoked {
                    return []
                }
                switch type {
                case .sleepAnalysis: return sleepPoints
                case .heartRate: return hrPoints
                default: return []
                }
            },
            persistence: gatedPersistence
        )
        let uncoordinatedState = SleepAnalyticsState(selectedWindow: .sevenDays)
        await uncoordinatedState.load(
            cache: uncoordinatedCache,
            coordinator: nil,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        uncoordinatedState.activeSheet = .stages
        #expect(uncoordinatedState.windowAnalytics?.observedCount == 2)
        #expect(!uncoordinatedState.overnightHeartRateByNight.isEmpty)
        #expect(uncoordinatedState.activeSheet == .stages)

        await uncoordinatedRevoked.setRevoked(true)
        await gatedPersistence.setPaused(true)
        let uncoordinatedPurgeTask = Task {
            await uncoordinatedState.revalidateOnForeground(
                cache: uncoordinatedCache,
                coordinator: nil,
                window: .sevenDays,
                asOf: asOf,
                calendar: calendar
            )
        }
        await deleteGate.waitUntilEntered()

        // While suspended inside `await cache.purgeAllReturningSuccess()`, zero health values or sheets may remain exposed:
        #expect(uncoordinatedState.windowAnalytics == nil)
        #expect(uncoordinatedState.loadState == .loading)
        #expect(uncoordinatedState.activeSheet == nil)
        #expect(uncoordinatedState.selectedNightDate == nil)
        #expect(uncoordinatedState.overnightHeartRateByNight.isEmpty)
        #expect(uncoordinatedState.isAccessVerified == false)

        await deleteGate.release()
        await uncoordinatedPurgeTask.value

        // With `coordinator == nil`, app-wide coordinated persistence cleanup cannot be confirmed -> fail-closed `.error`
        #expect(uncoordinatedState.loadState == .error)
        #expect(uncoordinatedState.windowAnalytics == nil)
        #expect(uncoordinatedState.hasUnpurgedSleepData == true)
        #expect(await gatedPersistence.deleteAttempts == 1)

        // 2. P1 #3: Pending-purge check (`await cache.isPersistencePurgePending`) re-verifies cancellation and generation
        //    BEFORE initiating purge on both `SleepAnalyticsState` and `HeartSleepCouplingState`.
        let pendingPersistence = FailingDeletePersistenceActor()
        await pendingPersistence.setShouldFailDelete(true)
        let pendingCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                switch type {
                case .sleepAnalysis: return sleepPoints
                case .restingHeartRate: return [rhrPoint]
                default: return []
                }
            },
            persistence: pendingPersistence
        )
        let pendingCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let initialPurgeOk = await pendingCoordinator.triggerRevocation(
            cache: pendingCache,
            service: nil,
            reason: "seed_pending_purge_flag"
        )
        #expect(initialPurgeOk == false)
        #expect(await pendingCache.isPersistencePurgePending == true)
        await pendingPersistence.setShouldFailDelete(false)
        let deleteAttemptsBeforeFence = await pendingPersistence.deleteAttempts
        let coordinatorEpochBeforeFence = pendingCoordinator.revocationEpoch

        let fencedSleepState = SleepAnalyticsState(selectedWindow: .sevenDays)
        let sleepCheckGate = AsyncGateActor()
        fencedSleepState.onDidCheckPendingPurgeForTesting = {
            await sleepCheckGate.enterAndWait()
        }
        let staleSleepLoad = Task {
            await fencedSleepState.load(
                cache: pendingCache,
                coordinator: pendingCoordinator,
                window: .sevenDays,
                asOf: asOf,
                calendar: calendar
            )
        }
        await sleepCheckGate.waitUntilEntered()
        staleSleepLoad.cancel()
        await sleepCheckGate.release()
        await staleSleepLoad.value
        #expect(await pendingPersistence.deleteAttempts == deleteAttemptsBeforeFence)
        #expect(pendingCoordinator.revocationEpoch == coordinatorEpochBeforeFence)
        #expect(await pendingCache.isPersistencePurgePending == true)

        let fencedCouplingState = HeartSleepCouplingState()
        let couplingCheckGate = AsyncGateActor()
        fencedCouplingState.onDidCheckPendingPurgeForTesting = {
            await couplingCheckGate.enterAndWait()
        }
        let staleCouplingLoad = Task {
            await fencedCouplingState.load(
                cache: pendingCache,
                coordinator: pendingCoordinator,
                generatedAt: asOf
            )
        }
        await couplingCheckGate.waitUntilEntered()
        fencedCouplingState.resetForSheetDismissed()
        await couplingCheckGate.release()
        await staleCouplingLoad.value
        #expect(await pendingPersistence.deleteAttempts == deleteAttemptsBeforeFence)
        #expect(pendingCoordinator.revocationEpoch == coordinatorEpochBeforeFence)
        #expect(await pendingCache.isPersistencePurgePending == true)

        // 3. P1 #4: Failed-purge Retry is wired and non-no-op across `SleepDetailView.registerRevocationHandlers`
        //    and `HeartSleepCouplingState` pending-purge retry.
        let retryPersistence = FailingDeletePersistenceActor()
        await retryPersistence.setShouldFailDelete(true)
        let retryCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                switch type {
                case .sleepAnalysis: return sleepPoints
                case .restingHeartRate: return [rhrPoint]
                default: return []
                }
            },
            persistence: retryPersistence
        )
        let retryCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let retrySleepState = SleepAnalyticsState(selectedWindow: .sevenDays)
        let retryCouplingState = HeartSleepCouplingState()
        var isPhysiologyActive = true
        let retryTokens = SleepDetailView.registerRevocationHandlers(
            state: retrySleepState,
            couplingState: retryCouplingState,
            on: retryCoordinator
        )
        defer {
            SleepDetailView.unregisterRevocationHandlers(
                willPurgeToken: retryTokens?.willPurge,
                didPurgeToken: retryTokens?.didPurge,
                from: retryCoordinator
            )
        }

        let failedPurge = await retryCoordinator.triggerRevocation(
            cache: retryCache,
            service: nil,
            reason: "test_retry_after_failed_purge"
        )
        #expect(failedPurge == false)
        #expect(retrySleepState.loadState == .error)
        #expect(retryCouplingState.loadState == .error)
        #expect(retryCouplingState.hasIncompletePurge == true)
        #expect(retryCouplingState.reloadTrigger == 0)

        // Pending-purge retry while delete still fails stays fail-closed `.error` with zero stored closure:
        await retryCouplingState.load(
            cache: retryCache,
            coordinator: retryCoordinator,
            isContextActive: { isPhysiologyActive },
            generatedAt: asOf
        )
        #expect(retryCouplingState.loadState == .error)
        #expect(retryCouplingState.reloadTrigger == 0)

        // Pure value-type retry counter increments cleanly and subsequent reload clears pending purge:
        await retryPersistence.setShouldFailDelete(false)
        retryCouplingState.requestRetry()
        #expect(retryCouplingState.reloadTrigger == 1)
        await retryCouplingState.load(
            cache: retryCache,
            coordinator: retryCoordinator,
            isContextActive: { isPhysiologyActive },
            generatedAt: asOf
        )
        #expect(await retryCache.isPersistencePurgePending == false)
        #expect(retryCouplingState.hasIncompletePurge == false)
        #expect(retryCouplingState.loadState == .populated)
        isPhysiologyActive = false

        // 4. P1 #5 + Outer-Await Ownership Fence: `OverviewView.reconcileRevokedSleepOverview` captures refresh ownership
        //    BEFORE the outer `snapshotState.load` `await` and enforces pre-scrub + post-inner-`await` fences
        //    so neither a newer authorized load completed during the outer `await` (including `coordinator == nil`
        //    and loads already in flight before capture) nor a load completed during the inner `await` is ever cleared.
        let overviewCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let overviewCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                type == .sleepAnalysis ? sleepPoints : []
            }
        )
        let overviewSleep = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)

        // 4a. Uncoordinated (`coordinator == nil`) outer-await race:
        //     Capture ownership BEFORE outer snapshot `await`; while outer `await` is suspended,
        //     a newer authorized `overviewSleep.load` completes to `.populated`. Resuming the stale
        //     outer unauthorized branch MUST NOT scrub or clear the newer verified load.
        let preOuterUncoordinatedOwnership = overviewSleep.captureRefreshOwnership(coordinator: nil)
        await overviewSleep.load(
            cache: overviewCache,
            coordinator: nil,
            window: .sevenDays,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
        #expect(overviewSleep.windowAnalytics?.observedCount == 2)
        #expect(overviewSleep.isAccessVerified == true)
        let didScrubNewerUncoordinatedLoad = await OverviewView.reconcileRevokedSleepOverview(
            sleepState: overviewSleep,
            cache: overviewCache,
            coordinator: nil,
            ownership: preOuterUncoordinatedOwnership,
            isStillUnauthorized: { true }
        )
        #expect(didScrubNewerUncoordinatedLoad == false)
        #expect(overviewSleep.windowAnalytics?.observedCount == 2)
        #expect(overviewSleep.isAccessVerified == true)

        // 4b. In-flight load started BEFORE ownership capture that commits `.populated` DURING outer `await`:
        let inFlightCommitSleep = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        let inFlightCommitGate = AsyncGateActor()
        inFlightCommitSleep.onDidReadTerminalCacheEpochForTesting = {
            await inFlightCommitGate.enterAndWait()
        }
        let inFlightAuthorizedTask = Task {
            await inFlightCommitSleep.load(
                cache: overviewCache,
                coordinator: nil,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
        }
        await inFlightCommitGate.waitUntilEntered()
        // Capture ownership while `inFlightAuthorizedTask` is already in flight (invocationID/readGen/verifyGen already set),
        // then let it commit `.populated` during the simulated outer snapshot `await`:
        let midFlightOwnership = inFlightCommitSleep.captureRefreshOwnership(coordinator: nil)
        inFlightCommitSleep.onDidReadTerminalCacheEpochForTesting = nil
        await inFlightCommitGate.release()
        await inFlightAuthorizedTask.value
        #expect(inFlightCommitSleep.windowAnalytics?.observedCount == 2)
        let didScrubCommittedInFlightLoad = await OverviewView.reconcileRevokedSleepOverview(
            sleepState: inFlightCommitSleep,
            cache: overviewCache,
            coordinator: nil,
            ownership: midFlightOwnership,
            isStillUnauthorized: { true }
        )
        #expect(didScrubCommittedInFlightLoad == false)
        #expect(inFlightCommitSleep.windowAnalytics?.observedCount == 2)
        #expect(inFlightCommitSleep.isAccessVerified == true)

        // 4c. Inner-await race (`await cache.isPersistencePurgePending`):
        let innerRaceSleep = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        let innerRaceOwnership = innerRaceSleep.captureRefreshOwnership(coordinator: overviewCoordinator)
        let overviewCheckGate = AsyncGateActor()
        var stillUnauthorized = true
        let staleOverviewReconcile = Task {
            await OverviewView.reconcileRevokedSleepOverview(
                sleepState: innerRaceSleep,
                cache: overviewCache,
                coordinator: overviewCoordinator,
                ownership: innerRaceOwnership,
                isStillUnauthorized: { stillUnauthorized },
                onDidCheckPendingPurgeForTesting: {
                    await overviewCheckGate.enterAndWait()
                }
            )
        }
        await overviewCheckGate.waitUntilEntered()

        // Simulate user re-authorizing and loading fresh sleep analytics while the older unauthorized check is suspended:
        await innerRaceSleep.load(
            cache: overviewCache,
            coordinator: overviewCoordinator,
            window: .sevenDays,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
        #expect(innerRaceSleep.windowAnalytics?.observedCount == 2)
        #expect(innerRaceSleep.isAccessVerified == true)

        await overviewCheckGate.release()
        let didApplyStaleReconcile = await staleOverviewReconcile.value
        #expect(didApplyStaleReconcile == false)
        #expect(innerRaceSleep.windowAnalytics?.observedCount == 2)
        #expect(innerRaceSleep.isAccessVerified == true)

        // 4d. Genuine uncoordinated (`coordinator == nil`) revocation with unchanged ownership scrubs and lands on `.error`:
        stillUnauthorized = true
        let uncoordinatedOverviewSleep = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        await uncoordinatedOverviewSleep.load(
            cache: overviewCache,
            coordinator: nil,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(uncoordinatedOverviewSleep.windowAnalytics?.observedCount == 2)
        let validUncoordinatedOwnership = uncoordinatedOverviewSleep.captureRefreshOwnership(coordinator: nil)
        let didApplyUncoordinated = await OverviewView.reconcileRevokedSleepOverview(
            sleepState: uncoordinatedOverviewSleep,
            cache: overviewCache,
            coordinator: nil,
            ownership: validUncoordinatedOwnership,
            isStillUnauthorized: { stillUnauthorized }
        )
        #expect(didApplyUncoordinated == true)
        #expect(uncoordinatedOverviewSleep.loadState == .error)
        #expect(uncoordinatedOverviewSleep.windowAnalytics == nil)

        // 4e. Authorized overview branch (`runAuthorizedSleepOverviewSubLoad` at L180/L387/L418) ALSO enforces
        //     pre-snapshot `RefreshOwnership`: rejects stale outer tasks when a newer sleep load already ran,
        //     and executes normally when ownership is still current.
        let singleNightPoints = sampleSleepNights(days: [19], calendar: calendar)
        let singleNightCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                type == .sleepAnalysis ? singleNightPoints : []
            }
        )
        let authorizedBranchSleep = SleepAnalyticsState(selectedWindow: .sevenDays, isOverviewMode: true)
        let staleAuthorizedOwnership = authorizedBranchSleep.captureRefreshOwnership(coordinator: overviewCoordinator)
        await authorizedBranchSleep.load(
            cache: overviewCache,
            coordinator: overviewCoordinator,
            window: .sevenDays,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
        #expect(authorizedBranchSleep.windowAnalytics?.observedCount == 2)
        var didRunStaleSubLoadBody = false
        let didExecuteStaleAuthorizedSubLoad = await OverviewView.runAuthorizedSleepOverviewSubLoad(
            sleepState: authorizedBranchSleep,
            coordinator: overviewCoordinator,
            ownership: staleAuthorizedOwnership
        ) {
            didRunStaleSubLoadBody = true
            await authorizedBranchSleep.load(
                cache: singleNightCache,
                coordinator: overviewCoordinator,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
        }
        #expect(didExecuteStaleAuthorizedSubLoad == false)
        #expect(didRunStaleSubLoadBody == false)
        #expect(authorizedBranchSleep.windowAnalytics?.observedCount == 2)

        let freshAuthorizedOwnership = authorizedBranchSleep.captureRefreshOwnership(coordinator: overviewCoordinator)
        let didExecuteCurrentAuthorizedSubLoad = await OverviewView.runAuthorizedSleepOverviewSubLoad(
            sleepState: authorizedBranchSleep,
            coordinator: overviewCoordinator,
            ownership: freshAuthorizedOwnership
        ) {
            await authorizedBranchSleep.load(
                cache: singleNightCache,
                coordinator: overviewCoordinator,
                window: .sevenDays,
                forceRefresh: true,
                asOf: asOf,
                calendar: calendar
            )
        }
        #expect(didExecuteCurrentAuthorizedSubLoad == true)
        #expect(authorizedBranchSleep.windowAnalytics?.observedCount == 1)

        // 5. Fail-closed standalone `HeartSleepCouplingDetailView()` lifecycle test:
        //    real standalone initial load -> failed purge `.error` -> real value-type `requestRetry()` counter
        //    drives `.task(id:)` retry -> unmount while on failed-purge `.error` -> `weakCouplingState == nil`.
        #if canImport(UIKit)
        let liveNow = Date()
        let liveSleepStart = liveNow.addingTimeInterval(-8 * 3_600)
        let liveCouplingPoints: [HealthDataPoint] = [
            HealthDataPoint(
                id: UUID(),
                sampleType: .restingHeartRate,
                startDate: liveNow.addingTimeInterval(-3_600),
                endDate: liveNow.addingTimeInterval(-3_600),
                value: 54,
                unit: "count/min",
                sleepStage: nil,
                sourceName: "Watch"
            ),
            HealthDataPoint(
                id: UUID(),
                sampleType: .sleepAnalysis,
                startDate: liveSleepStart,
                endDate: liveSleepStart.addingTimeInterval(7.5 * 3_600),
                value: 1,
                unit: "category",
                sleepStage: .asleepCore,
                sourceName: "Watch"
            )
        ]
        weak var weakCouplingState: HeartSleepCouplingState?
        let deallocPersistence = FailingDeletePersistenceActor()
        let deallocCache = HealthDataCache(
            dataProvider: ControlledSleepDataProvider { type, _ in
                liveCouplingPoints.filter { $0.sampleType == type }
            },
            persistence: deallocPersistence
        )
        let deallocStore = MockHealthStore()
        deallocStore.authorizationRequestStatus = .unnecessary
        let deallocDefaults = UserDefaults(suiteName: "StandaloneCouplingDealloc_\(UUID().uuidString)") ?? .standard
        let deallocAnchors = HealthKitAnchorStore(defaults: deallocDefaults, keyPrefix: "test")
        let deallocService = HealthKitService(
            healthStore: deallocStore,
            anchorStore: deallocAnchors,
            deviceIdentifier: "test"
        )
        let deallocCoordinator = HealthRevocationCoordinator(initiallyVerified: true)
        let window = try overviewSnapshotWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        do {
            let root = HeartSleepCouplingDetailView(
                onCreatedOwnedStateForTesting: { createdState in
                    weakCouplingState = createdState
                }
            )
            .environment(\.healthDataCache, deallocCache)
            .environment(\.healthKitService, deallocService)
            .environment(\.healthRevocationCoordinator, deallocCoordinator)
            .environment(\.theme, Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false))
            let controller = UIHostingController(rootView: root)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()

            let liveState = try #require(weakCouplingState)
            for _ in 0..<80 where liveState.loadState != .populated {
                try? await Task.sleep(for: .milliseconds(15))
            }
            #expect(liveState.loadState == .populated)
            #expect(liveState.hasLoaded == true)

            // Trigger failed purge -> enters fail-closed `.error` with zero retry closures:
            await deallocPersistence.setShouldFailDelete(true)
            let purgeResult = await deallocCoordinator.triggerRevocation(
                cache: deallocCache,
                service: nil,
                reason: "test_standalone_coupling_failed_purge"
            )
            #expect(purgeResult == false)
            #expect(liveState.loadState == .error)
            #expect(liveState.hasIncompletePurge == true)
            #expect(liveState.reloadTrigger == 0)

            // Trigger Retry via the pure value-type `reloadTrigger` counter (`requestRetry()`) while delete still fails ->
            // `.task(id: state.reloadTrigger)` executes pending-purge retry (`afterFailedRetryAttempts > beforeFailedRetryAttempts`)
            // and stays fail-closed `.error`:
            let beforeFailedRetryAttempts = await deallocPersistence.deleteAttempts
            liveState.requestRetry()
            #expect(liveState.reloadTrigger == 1)
            for _ in 0..<80 where await deallocPersistence.deleteAttempts <= beforeFailedRetryAttempts {
                try? await Task.sleep(for: .milliseconds(15))
            }
            let afterFailedRetryAttempts = await deallocPersistence.deleteAttempts
            try #require(afterFailedRetryAttempts > beforeFailedRetryAttempts)
            for _ in 0..<80 where liveState.isRefreshing || liveState.loadState == .loading {
                try? await Task.sleep(for: .milliseconds(15))
            }
            #expect(liveState.loadState == .error)
            #expect(liveState.hasIncompletePurge == true)

            // Allow delete to succeed and trigger `requestRetry()` again -> `.task(id: state.reloadTrigger)` recovers to `.populated`:
            await deallocPersistence.setShouldFailDelete(false)
            liveState.requestRetry()
            #expect(liveState.reloadTrigger == 2)
            for _ in 0..<80 where liveState.loadState != .populated {
                try? await Task.sleep(for: .milliseconds(15))
            }
            let afterRecoveryAttempts = await deallocPersistence.deleteAttempts
            try #require(afterRecoveryAttempts > afterFailedRetryAttempts)
            #expect(liveState.loadState == .populated)
            #expect(liveState.hasIncompletePurge == false)

            // Re-enter failed-purge `.error` and tear down standalone screen to assert clean deallocation:
            await deallocPersistence.setShouldFailDelete(true)
            let finalFailedPurge = await deallocCoordinator.triggerRevocation(
                cache: deallocCache,
                service: nil,
                reason: "test_standalone_coupling_teardown_on_error"
            )
            #expect(finalFailedPurge == false)
            #expect(liveState.loadState == .error)
            #expect(liveState.hasIncompletePurge == true)

            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
            window.isHidden = true
            window.rootViewController = nil
        }
        for _ in 0..<20 where weakCouplingState != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(weakCouplingState == nil)
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    private func renderMacTrendPopoverStatValues(
        _ presentation: MacTrendPopoverPresentationView
    ) throws -> [String] {
        var captured: [String] = []
        let root = presentation
            .environment(\.theme, Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false))
            .onPreferenceChange(MacTrendRenderedStatValuesKey.self) { values in
                captured = values
            }
        let controller = UIHostingController(rootView: root)
        let size = CGSize(
            width: MacTrendPopoverPresentationView.width,
            height: MacTrendPopoverPresentationView.height
        )
        let fitted = controller.sizeThatFits(in: size)
        #expect(abs(fitted.width - MacTrendPopoverPresentationView.width) < 1)
        #expect(abs(fitted.height - MacTrendPopoverPresentationView.height) < 1)
        let window = try overviewSnapshotWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        window.isHidden = true
        window.rootViewController = nil
        return captured
    }
    #endif
}

private actor RevocationFlagActor {
    var isRevoked = false

    func setRevoked(_ newValue: Bool) {
        isRevoked = newValue
    }
}

private actor FailingDeletePersistenceActor: HealthCachePersisting {
    private struct DeleteFailure: Error {}
    private var shouldFailDelete = false
    private(set) var deleteAttempts = 0

    func setShouldFailDelete(_ fail: Bool) {
        shouldFailDelete = fail
    }

    func loadAll() async throws -> [PersistedCacheEntry] { [] }
    func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
    func upsert(_ entry: PersistedCacheEntry) async throws {}
    func deleteAll() async throws {
        deleteAttempts += 1
        if shouldFailDelete {
            throw DeleteFailure()
        }
    }
    func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
    func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
    func deleteAvailableTypes() async throws {}
}

#if canImport(UIKit)
private struct PassThroughHitProbeRepresentable: UIViewRepresentable {
    let probeView: UIView

    func makeUIView(context: Context) -> UIView {
        probeView
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

private actor AsyncGateActor {
    private var hasEntered = false
    private var isReleased = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        hasEntered = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if hasEntered {
            return
        }
        await withCheckedContinuation { continuation in
            enterWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor GatedDeletePersistenceActor: HealthCachePersisting {
    private let gate: AsyncGateActor
    private var isPaused = false
    private(set) var deleteAttempts = 0

    init(gate: AsyncGateActor) {
        self.gate = gate
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    func loadAll() async throws -> [PersistedCacheEntry] { [] }
    func load(sampleType: String) async throws -> PersistedCacheEntry? { nil }
    func upsert(_ entry: PersistedCacheEntry) async throws {}
    func deleteAll() async throws {
        deleteAttempts += 1
        if isPaused {
            await gate.enterAndWait()
        }
    }
    func loadAvailableTypes() async throws -> PersistedAvailableTypes? { nil }
    func saveAvailableTypes(_ entry: PersistedAvailableTypes) async throws {}
    func deleteAvailableTypes() async throws {}
}
