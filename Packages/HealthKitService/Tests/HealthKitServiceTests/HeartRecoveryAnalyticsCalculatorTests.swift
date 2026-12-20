import Foundation
import Testing
@testable import HealthKitService

@Suite("HeartRecoveryAnalyticsCalculator")
struct HeartRecoveryAnalyticsCalculatorTests {
    private let calculator = HeartRecoveryAnalyticsCalculator()

    private func makeCalendar(identifier: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 12,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func makePoint(
        type: HealthSampleType,
        date: Date,
        value: Double,
        id: UUID = UUID()
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: id,
            sampleType: type,
            startDate: date,
            endDate: date,
            value: value,
            unit: type.unitString,
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
    }

    private func addDays(_ offset: Int, to date: Date, calendar: Calendar) throws -> Date {
        try #require(calendar.date(byAdding: .day, value: offset, to: date))
    }

    @Test("60d corridor is unavailable below 14 distinct observed days even with many same-day samples")
    func corridorRequiresFourteenDistinctDays() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 15, calendar: calendar)

        var hrvPoints: [HealthDataPoint] = []
        for dayOffset in 1...13 {
            let day = try addDays(-dayOffset, to: asOf, calendar: calendar)
            hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day, value: 50))
            hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day.addingTimeInterval(600), value: 60))
        }
        // Today's samples must NOT count toward the 60 completed-day baseline
        hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 55))

        let corridor = calculator.hrvBaselineCorridor(from: hrvPoints, asOf: asOf, calendar: calendar)
        #expect(!corridor.isAvailable)
        #expect(corridor.observedDays == 13)
        #expect(corridor.requiredDays == 14)
        #expect(corridor.mean == nil)
        #expect(corridor.standardDeviation == nil)
        #expect(corridor.lowerBound == nil)
        #expect(corridor.upperBound == nil)

        let window = calculator.analyzeWindow(
            hrvPoints: hrvPoints,
            restingHeartRatePoints: [],
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(window.todaySlot.day?.hrvCorridorStatus == .baselineBuilding)
    }

    @Test("60d corridor computes exact population mean ± SD, excludes today and >60d ago, and clamps HRV lower bound >= 0")
    func corridorExactPopulationStatsAndClamp() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 14, calendar: calendar)

        // 14 distinct days: 7 days at 10 ms, 7 days at 100 ms -> mean = 55, pop SD = 45
        // Test clamp with 14 days: 7 days at 5 ms, 7 days at 200 ms -> mean = 102.5, pop SD = 97.5 (lower = 5)
        // Better clamp test: 13 days at 10 ms, 1 day at 290 ms -> mean = 30, variance = (13*400 + 260^2)/14 = 5200, SD ≈ 72.111 -> raw lower < 0 -> clamped to 0
        var hrvPoints: [HealthDataPoint] = []
        for dayOffset in 1...13 {
            let day = try addDays(-dayOffset, to: asOf, calendar: calendar)
            hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day, value: 10))
        }
        let day14 = try addDays(-14, to: asOf, calendar: calendar)
        hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day14, value: 290))

        // Out of 60 completed-day window: 61 days ago and today
        let day61 = try addDays(-61, to: asOf, calendar: calendar)
        hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day61, value: 150))
        hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 150))

        let corridor = calculator.hrvBaselineCorridor(from: hrvPoints, asOf: asOf, calendar: calendar)
        #expect(corridor.isAvailable)
        #expect(corridor.observedDays == 14)
        #expect(abs((corridor.mean ?? 0) - 30.0) < 1e-9)
        let expectedSD = sqrt((13.0 * 400.0 + 260.0 * 260.0) / 14.0)
        #expect(abs((corridor.standardDeviation ?? 0) - expectedSD) < 1e-9)
        #expect(corridor.lowerBound == 0.0)
        #expect(abs((corridor.upperBound ?? 0) - (30.0 + expectedSD)) < 1e-9)
    }

    @Test("HRV/RHR/HR valid ranges, non-finite values, and future samples are strictly filtered")
    func filtersInvalidRangesNonFiniteAndFutureSamples() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 12, calendar: calendar)
        let future = asOf.addingTimeInterval(60)

        let hrvPoints = [
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 0.9),
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 300.1),
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: .nan),
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: .infinity),
            makePoint(type: .heartRateVariabilitySDNN, date: future, value: 80),
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 1.0),
            makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 300.0),
        ]
        let rhrPoints = [
            makePoint(type: .restingHeartRate, date: asOf, value: 24.9),
            makePoint(type: .restingHeartRate, date: asOf, value: 220.1),
            makePoint(type: .restingHeartRate, date: asOf, value: .nan),
            makePoint(type: .restingHeartRate, date: future, value: 60),
            makePoint(type: .restingHeartRate, date: asOf, value: 25.0),
            makePoint(type: .restingHeartRate, date: asOf, value: 220.0),
        ]
        let hrPoints = [
            makePoint(type: .heartRate, date: asOf, value: 24.9),
            makePoint(type: .heartRate, date: asOf, value: 240.1),
            makePoint(type: .heartRate, date: asOf, value: -.infinity),
            makePoint(type: .heartRate, date: future, value: 90),
            makePoint(type: .heartRate, date: asOf, value: 25.0),
            makePoint(type: .heartRate, date: asOf, value: 100.0),
            makePoint(type: .heartRate, date: asOf, value: 240.0),
        ]

        let result = calculator.analyzeWindow(
            hrvPoints: hrvPoints,
            restingHeartRatePoints: rhrPoints,
            heartRatePoints: hrPoints,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )

        let today = result.todaySlot.day
        #expect(today != nil)
        #expect(abs((today?.hrvSDNN ?? 0) - 150.5) < 1e-9)
        #expect(abs((today?.restingHeartRate ?? 0) - 122.5) < 1e-9)
        #expect(today?.minHeartRate == 25.0)
        #expect(today?.maxHeartRate == 240.0)
        #expect(abs((today?.avgHeartRate ?? 0) - (365.0 / 3.0)) < 1e-9)
    }

    @Test("RHR elevated flag triggers strictly above 60d mean + 1 SD and HRV status classifies below/within/above")
    func corridorStatusAndElevatedRHR() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 20, hour: 12, calendar: calendar)

        // 14 completed days alternating 40/60 for HRV (mean = 50, SD = 10 -> [40, 60])
        // 14 completed days alternating 56/60 for RHR (mean = 58, SD = 2 -> upper = 60)
        var hrvPoints: [HealthDataPoint] = []
        var rhrPoints: [HealthDataPoint] = []
        for dayOffset in 4...17 {
            let day = try addDays(-dayOffset, to: asOf, calendar: calendar)
            let hrvValue = dayOffset.isMultiple(of: 2) ? 40.0 : 60.0
            let rhrValue = dayOffset.isMultiple(of: 2) ? 56.0 : 60.0
            hrvPoints.append(makePoint(type: .heartRateVariabilitySDNN, date: day, value: hrvValue))
            rhrPoints.append(makePoint(type: .restingHeartRate, date: day, value: rhrValue))
        }

        // Add 3 test days in window: -2d below HRV / normal RHR, -1d within HRV / at boundary RHR, 0d above HRV / elevated RHR
        // Wait: -2d and -1d are completed days and would affect the 60d baseline, so instead test on today across 3 analyses
        let baseHRV = hrvPoints
        let baseRHR = rhrPoints

        let belowResult = calculator.analyzeWindow(
            hrvPoints: baseHRV + [makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 39.9)],
            restingHeartRatePoints: baseRHR + [makePoint(type: .restingHeartRate, date: asOf, value: 60.0)],
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(belowResult.todaySlot.day?.hrvCorridorStatus == .below)
        #expect(belowResult.todaySlot.day?.rhrElevatedAboveBaseline == false)

        let withinResult = calculator.analyzeWindow(
            hrvPoints: baseHRV + [makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 50.0)],
            restingHeartRatePoints: baseRHR + [makePoint(type: .restingHeartRate, date: asOf, value: 60.1)],
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(withinResult.todaySlot.day?.hrvCorridorStatus == .within)
        #expect(withinResult.todaySlot.day?.rhrElevatedAboveBaseline == true)

        let aboveResult = calculator.analyzeWindow(
            hrvPoints: baseHRV + [makePoint(type: .heartRateVariabilitySDNN, date: asOf, value: 60.1)],
            restingHeartRatePoints: baseRHR,
            window: .sevenDays,
            asOf: asOf,
            calendar: calendar
        )
        #expect(aboveResult.todaySlot.day?.hrvCorridorStatus == .above)
        #expect(aboveResult.todaySlot.day?.rhrElevatedAboveBaseline == false)
    }

    @Test("7D, 30D, 90D, and 1Y windows emit exact calendar slot counts with missing days left nil")
    func windowSlotCountsAndMissingDays() throws {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 12, calendar: calendar)
        let twoDaysAgo = try addDays(-2, to: asOf, calendar: calendar)

        let hrvPoints = [makePoint(type: .heartRateVariabilitySDNN, date: twoDaysAgo, value: 65)]

        for window in HeartAnalyticsWindow.allCases {
            let analytics = calculator.analyzeWindow(
                hrvPoints: hrvPoints,
                restingHeartRatePoints: [],
                window: window,
                asOf: asOf,
                calendar: calendar
            )
            #expect(analytics.calendarDays.count == window.dayCount)
            #expect(analytics.todaySlot.day == nil)
            #expect(analytics.hrvObservedDays == 1)
            #expect(analytics.hrvMissingDays == window.dayCount - 1)
            #expect(analytics.latestObservedHRVDay?.hrvSDNN == 65)
            #expect(analytics.windowAverageHRV == 65)
            #expect(analytics.windowAverageRHR == nil)
        }
    }

    @Test("DST spring-forward (23h) and fall-back (25h) days align strictly to local calendar day boundaries")
    func dstLocalDayBoundaries() {
        let calendar = makeCalendar(identifier: "America/New_York")
        // 2026-03-08 is US DST spring forward (23h day)
        let springAsOf = makeDate(year: 2026, month: 3, day: 8, hour: 23, minute: 30, calendar: calendar)
        let springLate = makeDate(year: 2026, month: 3, day: 8, hour: 23, minute: 15, calendar: calendar)
        let prevDayLate = makeDate(year: 2026, month: 3, day: 7, hour: 23, minute: 45, calendar: calendar)

        let springResult = calculator.analyzeWindow(
            hrvPoints: [
                makePoint(type: .heartRateVariabilitySDNN, date: prevDayLate, value: 42),
                makePoint(type: .heartRateVariabilitySDNN, date: springLate, value: 58),
            ],
            restingHeartRatePoints: [],
            window: .sevenDays,
            asOf: springAsOf,
            calendar: calendar
        )
        #expect(springResult.calendarDays.count == 7)
        #expect(springResult.todaySlot.day?.hrvSDNN == 58)
        #expect(springResult.calendarDays[5].day?.hrvSDNN == 42)

        // 2026-11-01 is US DST fall back (25h day)
        let fallAsOf = makeDate(year: 2026, month: 11, day: 1, hour: 23, minute: 30, calendar: calendar)
        let fallEarly = makeDate(year: 2026, month: 11, day: 1, hour: 0, minute: 30, calendar: calendar)
        let fallLate = makeDate(year: 2026, month: 11, day: 1, hour: 23, minute: 15, calendar: calendar)
        let fallSummary = calculator.dailyHeartRateSummary(
            from: [
                makePoint(type: .heartRate, date: fallEarly, value: 52),
                makePoint(type: .heartRate, date: fallLate, value: 88),
            ],
            onLocalDay: fallAsOf,
            asOf: fallAsOf,
            calendar: calendar
        )
        #expect(fallSummary?.min == 52)
        #expect(fallSummary?.max == 88)
        #expect(fallSummary?.avg == 70)
    }

    @Test("Sparse VO2Max series sorts ascending by timestamp, filters invalid/future samples, and computes window delta")
    func sparseVO2MaxSeriesAndDelta() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 12, calendar: calendar)
        let t1 = makeDate(year: 2026, month: 5, day: 20, hour: 8, calendar: calendar)
        let t2 = makeDate(year: 2026, month: 6, day: 1, hour: 9, calendar: calendar)
        let t3 = makeDate(year: 2026, month: 6, day: 14, hour: 10, calendar: calendar)
        let future = asOf.addingTimeInterval(3600)
        let oldOutside30d = makeDate(year: 2026, month: 4, day: 1, hour: 8, calendar: calendar)

        let vo2Points = [
            makePoint(type: .vo2Max, date: t3, value: 49.5),
            makePoint(type: .vo2Max, date: t1, value: 46.0),
            makePoint(type: .vo2Max, date: t2, value: 47.5),
            makePoint(type: .vo2Max, date: future, value: 55.0),
            makePoint(type: .vo2Max, date: t2, value: 0.0),
            makePoint(type: .vo2Max, date: t2, value: -5.0),
            makePoint(type: .vo2Max, date: t2, value: .nan),
            makePoint(type: .vo2Max, date: oldOutside30d, value: 41.0),
        ]

        let analytics = calculator.analyzeWindow(
            hrvPoints: [],
            restingHeartRatePoints: [],
            vo2MaxPoints: vo2Points,
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        #expect(analytics.vo2MaxPoints.count == 3)
        #expect(analytics.vo2MaxPoints.map(\.timestamp) == [t1, t2, t3])
        #expect(analytics.vo2MaxPoints.map(\.value) == [46.0, 47.5, 49.5])
        #expect(analytics.latestVO2Max?.value == 49.5)
        #expect(abs((analytics.vo2MaxWindowDelta ?? 0) - 3.5) < 1e-9)
    }
}
