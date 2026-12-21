import Foundation
import HealthKit
import Testing
@testable import HealthKitService

@Suite("BodyCompositionAnalyticsCalculator")
struct BodyCompositionAnalyticsCalculatorTests {
    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private static func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 8,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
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

    private static func makePoint(
        sampleType: HealthSampleType,
        date: Date,
        value: Double,
        unit: String
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: UUID(),
            sampleType: sampleType,
            startDate: date,
            endDate: date,
            value: value,
            unit: unit,
            sleepStage: nil,
            sourceName: "TestScale"
        )
    }

    // MARK: - Body Fat Normalization & Filtering

    @Test("normalizedBodyFatPercent converts HealthKit 0...1 ratios and prevents double scaling")
    func bodyFatNormalizationAndAntiDoubleScaling() {
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.158) == 15.8)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 15.8) == 15.8)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.02) == 2.0)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.75) == 75.0)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 75.0) == 75.0)

        // Filtering invalid, non-finite, and out-of-physiological-range values
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.0) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: -0.15) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.01) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 0.80) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 75.1) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: 158.0) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: .nan) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: .infinity) == nil)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: -.infinity) == nil)
    }

    @Test("filters future samples, non-finite values, and out-of-range physiological outliers")
    func filtersFutureAndOutOfRangeSamples() {
        let calendar = Self.utcCalendar()
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)
        let validDay = Self.date(year: 2026, month: 5, day: 18, hour: 8, calendar: calendar)
        let futureDay = Self.date(year: 2026, month: 5, day: 21, hour: 8, calendar: calendar)

        let weightPoints = [
            Self.makePoint(sampleType: .bodyMass, date: validDay, value: 72.4, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: validDay, value: 15.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: validDay, value: 400.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: validDay, value: .nan, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: futureDay, value: 70.0, unit: "kg")
        ]
        let bodyFatPoints = [
            Self.makePoint(sampleType: .bodyFatPercentage, date: validDay, value: 0.158, unit: "%"),
            Self.makePoint(sampleType: .bodyFatPercentage, date: validDay, value: 0.90, unit: "%"),
            Self.makePoint(sampleType: .bodyFatPercentage, date: validDay, value: 0.0, unit: "%"),
            Self.makePoint(sampleType: .bodyFatPercentage, date: validDay, value: .infinity, unit: "%"),
            Self.makePoint(sampleType: .bodyFatPercentage, date: futureDay, value: 0.14, unit: "%")
        ]
        let leanPoints = [
            Self.makePoint(sampleType: .leanBodyMass, date: validDay, value: 60.5, unit: "kg"),
            Self.makePoint(sampleType: .leanBodyMass, date: validDay, value: 5.0, unit: "kg"),
            Self.makePoint(sampleType: .leanBodyMass, date: validDay, value: 300.0, unit: "kg"),
            Self.makePoint(sampleType: .leanBodyMass, date: futureDay, value: 61.0, unit: "kg")
        ]
        let bmiPoints = [
            Self.makePoint(sampleType: .bodyMassIndex, date: validDay, value: 22.8, unit: "count"),
            Self.makePoint(sampleType: .bodyMassIndex, date: validDay, value: 8.5, unit: "count"),
            Self.makePoint(sampleType: .bodyMassIndex, date: validDay, value: 90.0, unit: "count"),
            Self.makePoint(sampleType: .bodyMassIndex, date: futureDay, value: 22.0, unit: "count")
        ]

        let result = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: weightPoints,
            bodyFatPoints: bodyFatPoints,
            leanBodyMassPoints: leanPoints,
            bmiPoints: bmiPoints,
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        #expect(result.observedWeightDays == 1)
        #expect(result.observedBodyFatDays == 1)
        #expect(result.latestWeightPoint?.rawWeightKg == 72.4)
        #expect(result.latestBodyFatPercent == 15.8)
        #expect(result.latestBMI == 22.8)
        #expect(result.massSplit?.leanMassKg == 60.5)
        #expect(result.massSplit?.isDerivedFromBodyFat == false)
    }

    // MARK: - True 7-Day Calendar Smoothing vs Sample-Index Moving Average

    @Test("7-day calendar smoothing only includes weigh-ins inside [day - 6d, day] and excludes 15-day-old samples")
    func trueCalendarSmoothingVsIndexMovingAverage() {
        let calendar = Self.utcCalendar()
        let day1 = Self.date(year: 2026, month: 4, day: 1, hour: 8, calendar: calendar)
        let day6 = Self.date(year: 2026, month: 4, day: 6, hour: 8, calendar: calendar)
        let day11 = Self.date(year: 2026, month: 4, day: 11, hour: 8, calendar: calendar)
        let day16 = Self.date(year: 2026, month: 4, day: 16, hour: 8, calendar: calendar)

        let series = BodyCompositionAnalyticsCalculator.calendarSmoothedWeightSeries(
            dailyWeights: [
                (day: day1, weightKg: 80.0),
                (day: day6, weightKg: 76.0),
                (day: day11, weightKg: 72.0),
                (day: day16, weightKg: 70.0)
            ],
            windowDays: 7,
            calendar: calendar
        )

        #expect(series.count == 4)
        // Day 1: [Mar 26, Apr 1] -> {80}
        #expect(abs(series[0].smoothedWeightKg - 80.0) < 0.0001)
        // Day 6: [Mar 31, Apr 6] -> {80, 76} = 78
        #expect(abs(series[1].smoothedWeightKg - 78.0) < 0.0001)
        // Day 11: [Apr 5, Apr 11] -> {76, 72} = 74 (excludes Day 1!)
        #expect(abs(series[2].smoothedWeightKg - 74.0) < 0.0001)
        // Day 16: [Apr 10, Apr 16] -> {72, 70} = 71 (excludes Day 1 and Day 6; index-based MA would be 74.5!)
        #expect(abs(series[3].smoothedWeightKg - 71.0) < 0.0001)
    }

    @Test("pre-window 6-day warmup history participates in smoothing the first day inside the window")
    func preWindowWarmupParticipatesInFirstWindowDaySmoothing() {
        let calendar = Self.utcCalendar()
        // 30-day window ending May 30 starts on May 1 (30 days inclusive: May 1...May 30)
        let asOf = Self.date(year: 2026, month: 5, day: 30, hour: 18, calendar: calendar)
        let apr27 = Self.date(year: 2026, month: 4, day: 27, hour: 8, calendar: calendar)
        let apr29 = Self.date(year: 2026, month: 4, day: 29, hour: 8, calendar: calendar)
        let may1 = Self.date(year: 2026, month: 5, day: 1, hour: 8, calendar: calendar)
        let may15 = Self.date(year: 2026, month: 5, day: 15, hour: 8, calendar: calendar)

        let points = [
            Self.makePoint(sampleType: .bodyMass, date: apr27, value: 76.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: apr29, value: 74.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: may1, value: 72.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: may15, value: 70.0, unit: "kg")
        ]

        let result = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: points,
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        #expect(result.observedWeightDays == 2)
        #expect(result.weightPoints.first?.dayDate == calendar.startOfDay(for: may1))
        #expect(result.weightPoints.first?.rawWeightKg == 72.0)
        // [Apr 25, May 1] includes Apr 27 (76), Apr 29 (74), May 1 (72) -> average = 74.0
        #expect(abs((result.weightPoints.first?.smoothedWeightKg ?? 0) - 74.0) < 0.0001)
        // Window delta: May 15 smoothed (70.0) - May 1 smoothed (74.0) = -4.0
        #expect(abs((result.windowWeightDeltaKg ?? 0) - (-4.0)) < 0.0001)
    }

    // MARK: - DST Spring-Forward (23h) & Fall-Back (25h) Transitions

    @Test("DST spring-forward 23h and fall-back 25h days bucket accurately by local calendar day")
    func dstSpringAndFallCalendarDayBucketing() throws {
        var calendar = Calendar(identifier: .gregorian)
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        calendar.timeZone = newYork

        // 2026-03-08 is US Spring Forward (23h day)
        let springBefore = Self.date(year: 2026, month: 3, day: 7, hour: 23, minute: 30, calendar: calendar)
        let springMorning = Self.date(year: 2026, month: 3, day: 8, hour: 7, minute: 0, calendar: calendar)
        let springEvening = Self.date(year: 2026, month: 3, day: 8, hour: 22, minute: 0, calendar: calendar)
        let springAfter = Self.date(year: 2026, month: 3, day: 9, hour: 7, minute: 0, calendar: calendar)

        let springSeries = BodyCompositionAnalyticsCalculator.calendarSmoothedWeightSeries(
            dailyWeights: [
                (day: springBefore, weightKg: 75.0),
                (day: springMorning, weightKg: 74.0),
                (day: springEvening, weightKg: 76.0),
                (day: springAfter, weightKg: 72.0)
            ],
            windowDays: 7,
            calendar: calendar
        )

        #expect(springSeries.count == 3)
        #expect(springSeries[0].day == calendar.startOfDay(for: springBefore))
        #expect(springSeries[1].day == calendar.startOfDay(for: springMorning))
        #expect(springSeries[2].day == calendar.startOfDay(for: springAfter))
        #expect(abs(springSeries[1].smoothedWeightKg - 75.0) < 0.0001)
        #expect(abs(springSeries[2].smoothedWeightKg - 74.0) < 0.0001)

        // 2026-11-01 is US Fall Back (25h day)
        let fallDayStart = Self.date(year: 2026, month: 11, day: 1, hour: 0, minute: 30, calendar: calendar)
        let fallDayLate = Self.date(year: 2026, month: 11, day: 1, hour: 23, minute: 30, calendar: calendar)
        let fallSevenDaysLater = Self.date(year: 2026, month: 11, day: 8, hour: 8, minute: 0, calendar: calendar)

        let fallSeries = BodyCompositionAnalyticsCalculator.calendarSmoothedWeightSeries(
            dailyWeights: [
                (day: fallDayStart, weightKg: 80.0),
                (day: fallDayLate, weightKg: 78.0),
                (day: fallSevenDaysLater, weightKg: 75.0)
            ],
            windowDays: 7,
            calendar: calendar
        )

        #expect(fallSeries.count == 2)
        #expect(abs(fallSeries[0].smoothedWeightKg - 79.0) < 0.0001)
        #expect(abs(fallSeries[1].smoothedWeightKg - 75.0) < 0.0001)
    }

    // MARK: - Lean Mass vs Fat Mass Split

    @Test("massSplit prefers direct leanBodyMass, falls back to bodyFatPercent derivation, and returns nil without either")
    func massSplitPrecedenceAndFallback() {
        let calendar = Self.utcCalendar()
        let day = Self.date(year: 2026, month: 5, day: 10, hour: 8, calendar: calendar)

        // a) Prefer direct leanBodyMass when valid and <= totalWeightKg
        let direct = BodyCompositionAnalyticsCalculator.massSplit(
            totalWeightKg: 80.0,
            leanBodyMassKg: 66.0,
            bodyFatPercent: 20.0,
            observedDate: day
        )
        #expect(direct != nil)
        #expect(direct?.isDerivedFromBodyFat == false)
        #expect(direct?.leanMassKg == 66.0)
        #expect(direct?.fatMassKg == 14.0)
        #expect(abs((direct?.leanMassShare ?? 0) - 0.825) < 0.0001)
        #expect(abs((direct?.fatMassShare ?? 0) - 0.175) < 0.0001)

        // b) No direct leanBodyMass (or invalid direct > total) -> derive from bodyFatPercent
        let derived = BodyCompositionAnalyticsCalculator.massSplit(
            totalWeightKg: 80.0,
            leanBodyMassKg: nil,
            bodyFatPercent: 20.0,
            observedDate: day
        )
        #expect(derived != nil)
        #expect(derived?.isDerivedFromBodyFat == true)
        #expect(abs((derived?.leanMassKg ?? 0) - 64.0) < 0.0001)
        #expect(abs((derived?.fatMassKg ?? 0) - 16.0) < 0.0001)
        #expect(abs((derived?.leanMassShare ?? 0) - 0.80) < 0.0001)
        #expect(abs((derived?.fatMassShare ?? 0) - 0.20) < 0.0001)

        let derivedWhenDirectExceedsTotal = BodyCompositionAnalyticsCalculator.massSplit(
            totalWeightKg: 70.0,
            leanBodyMassKg: 75.0,
            bodyFatPercent: 15.0,
            observedDate: day
        )
        #expect(derivedWhenDirectExceedsTotal?.isDerivedFromBodyFat == true)
        #expect(abs((derivedWhenDirectExceedsTotal?.leanMassKg ?? 0) - 59.5) < 0.0001)

        // c) Weight only -> nil
        let weightOnly = BodyCompositionAnalyticsCalculator.massSplit(
            totalWeightKg: 80.0,
            leanBodyMassKg: nil,
            bodyFatPercent: nil,
            observedDate: day
        )
        #expect(weightOnly == nil)
    }

    // MARK: - Sparse Body Fat, Honest Latest Date, and Empty Input

    @Test("sparse body fat does not zero-fill and latestWeightPoint preserves honest observed date")
    func sparseBodyFatAndHonestLatestWeightDate() {
        let calendar = Self.utcCalendar()
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 18, calendar: calendar)
        let may10 = Self.date(year: 2026, month: 5, day: 10, hour: 7, calendar: calendar)
        let may14 = Self.date(year: 2026, month: 5, day: 14, hour: 7, calendar: calendar)
        let may17 = Self.date(year: 2026, month: 5, day: 17, hour: 7, calendar: calendar)

        let weightPoints = [
            Self.makePoint(sampleType: .bodyMass, date: may10, value: 75.0, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: may14, value: 74.5, unit: "kg"),
            Self.makePoint(sampleType: .bodyMass, date: may17, value: 74.0, unit: "kg")
        ]
        // Only weighed body fat on May 10 and May 17 (not on May 14 or May 20)
        let bodyFatPoints = [
            Self.makePoint(sampleType: .bodyFatPercentage, date: may10, value: 0.170, unit: "%"),
            Self.makePoint(sampleType: .bodyFatPercentage, date: may17, value: 0.162, unit: "%")
        ]

        let result = BodyCompositionAnalyticsCalculator().analyze(
            bodyMassPoints: weightPoints,
            bodyFatPoints: bodyFatPoints,
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        #expect(result.observedWeightDays == 3)
        #expect(result.observedBodyFatDays == 2)
        #expect(result.bodyFatPoints.count == 2)
        #expect(result.bodyFatPoints.allSatisfy { ($0.bodyFatPercent ?? 0) > 0 })
        #expect(result.weightPoints[1].bodyFatPercent == nil)
        #expect(result.latestWeightPoint?.dayDate == calendar.startOfDay(for: may17))
        #expect(result.latestWeightPoint?.rawWeightKg == 74.0)
        #expect(result.latestBodyFatDate == calendar.startOfDay(for: may17))
        #expect(abs((result.latestBodyFatPercent ?? 0) - 16.2) < 0.0001)
        #expect(abs((result.windowBodyFatDeltaPercent ?? 0) - (-0.8)) < 0.0001)
        // 7-day trend delta: latest smoothed on May 17 ([May 11, May 17] -> avg(74.5, 74.0) = 74.25)
        // minus comparable smoothed on May 10 ([May 4, May 10] -> 75.0) = -0.75
        #expect(abs((result.sevenDayTrendDeltaKg ?? 0) - (-0.75)) < 0.0001)
        #expect(result.massSplit?.isDerivedFromBodyFat == true)
        #expect(result.massSplit?.observedDate == calendar.startOfDay(for: may17))
    }

    @Test("empty input returns safe empty analytics without NaN or fabricated zeros")
    func emptyInputReturnsSafeEmptyAnalytics() {
        let calendar = Self.utcCalendar()
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let result = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: [],
            bodyFatPoints: [],
            leanBodyMassPoints: [],
            bmiPoints: [],
            window: .ninetyDays,
            asOf: asOf,
            calendar: calendar
        )

        #expect(result.window == .ninetyDays)
        #expect(result.asOf == asOf)
        #expect(result.weightPoints.isEmpty)
        #expect(result.bodyFatPoints.isEmpty)
        #expect(result.latestWeightPoint == nil)
        #expect(result.latestSmoothedWeightKg == nil)
        #expect(result.sevenDayTrendDeltaKg == nil)
        #expect(result.windowWeightDeltaKg == nil)
        #expect(result.latestBodyFatPercent == nil)
        #expect(result.latestBodyFatDate == nil)
        #expect(result.windowBodyFatDeltaPercent == nil)
        #expect(result.latestBMI == nil)
        #expect(result.massSplit == nil)
        #expect(result.observedWeightDays == 0)
        #expect(result.observedBodyFatDays == 0)
        #expect(result.latestSingleWeightSample == nil)
    }

    @Test("latestSingleWeightSample preserves latest single weigh-in on same day instead of daily mean")
    func latestSingleWeightSampleUsesLastRawWeighIn() {
        let calendar = Self.utcCalendar()
        let morning = Self.date(year: 2026, month: 5, day: 20, hour: 7, calendar: calendar)
        let evening = Self.date(year: 2026, month: 5, day: 20, hour: 21, calendar: calendar)
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 22, calendar: calendar)

        let result = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: evening, value: 73.7, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: morning, value: 73.1, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        // Daily mean is 73.4, while latest single weigh-in is the evening 73.7 sample
        #expect(abs((result.latestWeightPoint?.rawWeightKg ?? 0) - 73.4) < 0.0001)
        #expect(result.latestSingleWeightSample?.timestamp == evening)
        #expect(abs((result.latestSingleWeightSample?.weightKg ?? 0) - 73.7) < 0.0001)
    }

    @Test("sevenDayTrendDeltaKg returns nil when only distant observations exist (May 1 and May 25)")
    func sevenDayTrendDeltaNilWithoutComparableSevenDayBaseline() {
        let calendar = Self.utcCalendar()
        let may1 = Self.date(year: 2026, month: 5, day: 1, hour: 8, calendar: calendar)
        let may25 = Self.date(year: 2026, month: 5, day: 25, hour: 8, calendar: calendar)
        let asOf = Self.date(year: 2026, month: 5, day: 25, hour: 12, calendar: calendar)

        let result = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: may1, value: 76.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may25, value: 74.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        // 24-day span must NOT be labeled as a 7-day trend delta, while window delta remains -2.0
        #expect(result.sevenDayTrendDeltaKg == nil)
        #expect(abs((result.windowWeightDeltaKg ?? 0) - (-2.0)) < 0.0001)
    }

    // MARK: - HealthKitService Fresh Bounded Seam

    @Test("sevenDayTrendDeltaKg picks baseline day closest to latestDay - 7d within [latestDay - 10d, latestDay - 5d]")
    func sevenDayTrendDeltaPicksNearestComparableBaseline() {
        let calendar = Self.utcCalendar()
        let may10 = Self.date(year: 2026, month: 5, day: 10, hour: 8, calendar: calendar) // latest - 10d
        let may14 = Self.date(year: 2026, month: 5, day: 14, hour: 8, calendar: calendar) // latest - 6d (closest to -7d)
        let may20 = Self.date(year: 2026, month: 5, day: 20, hour: 8, calendar: calendar) // latest
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)

        let analytics = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: may10, value: 80.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may14, value: 76.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may20, value: 74.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: asOf,
            calendar: calendar
        )

        // Latest smoothed on May 20 covers [May 14, May 20] => (76 + 74) / 2 = 75.0
        // Baseline candidate closest to May 13 is May 14 (distance 1d vs May 10 distance 3d).
        // Smoothed on May 14 covers [May 8, May 14] => (80 + 76) / 2 = 78.0.
        // Delta = 75.0 - 78.0 = -3.0 (not 75.0 - 80.0 = -5.0).
        #expect(abs((analytics.latestSmoothedWeightKg ?? 0) - 75.0) < 0.0001)
        #expect(abs((analytics.sevenDayTrendDeltaKg ?? 0) - (-3.0)) < 0.0001)
    }

    @Test("HealthKitService body composition queries return ordered bounded samples and latest sample without touching anchors")
    func freshBoundedAndLatestSeam() async throws {
        let calendar = Self.utcCalendar()
        let tooEarlyDay = Self.date(year: 2026, month: 4, day: 20, hour: 8, calendar: calendar)
        let day1 = Self.date(year: 2026, month: 5, day: 1, hour: 8, calendar: calendar)
        let day10 = Self.date(year: 2026, month: 5, day: 10, hour: 8, calendar: calendar)
        let day15 = Self.date(year: 2026, month: 5, day: 15, hour: 8, calendar: calendar)
        let asOf = Self.date(year: 2026, month: 5, day: 20, hour: 12, calendar: calendar)
        let futureDay = Self.date(year: 2026, month: 5, day: 25, hour: 8, calendar: calendar)

        let weightSamples: [HKSample] = [
            HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 79.0), start: tooEarlyDay, end: tooEarlyDay),
            HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 75.0), start: day1, end: day1),
            HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 73.5), start: day15, end: day15),
            HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 74.2), start: day10, end: day10),
            HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 71.0), start: futureDay, end: futureDay),
        ]
        let bodyFatSamples: [HKSample] = [
            HKQuantitySample(type: HKQuantityType(.bodyFatPercentage), quantity: HKQuantity(unit: .percent(), doubleValue: 0.210), start: tooEarlyDay, end: tooEarlyDay),
            HKQuantitySample(type: HKQuantityType(.bodyFatPercentage), quantity: HKQuantity(unit: .percent(), doubleValue: 0.158), start: day15, end: day15),
            HKQuantitySample(type: HKQuantityType(.bodyFatPercentage), quantity: HKQuantity(unit: .percent(), doubleValue: 0.120), start: futureDay, end: futureDay),
        ]

        let store = BodyCompositionMockHealthStore(samplesByType: [
            HKQuantityType(.bodyMass): weightSamples,
            HKQuantityType(.bodyFatPercentage): bodyFatSamples,
        ])
        let suiteName = "body-comp-seam-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let anchorStore = HealthKitAnchorStore(defaults: defaults)
        let service = HealthKitService(healthStore: store, anchorStore: anchorStore, deviceIdentifier: "test-device")

        let range = DateInterval(start: day1, end: asOf)
        let bundle = try await service.fetchBodyCompositionBundle(in: range)
        let fetchedWeights = bundle[.bodyMass] ?? []
        #expect(fetchedWeights.count == 3)
        #expect(fetchedWeights.map { $0.value } == [75.0, 74.2, 73.5])

        // Raw storage contract for .bodyFatPercentage remains 0...1 ratio
        let fetchedFat = bundle[.bodyFatPercentage] ?? []
        #expect(fetchedFat.count == 1)
        #expect(abs((fetchedFat.first?.value ?? 0) - 0.158) < 0.0001)
        #expect(BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: fetchedFat[0].value) == 15.8)

        let bundleQueries = await store.recordedSortedQueries()
        let weightBundleQuery = try #require(bundleQueries.first { $0.type == HKQuantityType(.bodyMass) })
        #expect(weightBundleQuery.ascending == true)
        #expect(weightBundleQuery.limit == HKObjectQueryNoLimit)
        #expect(weightBundleQuery.hasPredicate == true)
        #expect(weightBundleQuery.matchedTooEarly == false)
        #expect(weightBundleQuery.matchedInWindow == true)
        #expect(weightBundleQuery.matchedFuture == false)

        // Latest sample uses descending order and returns day15 (73.5 kg), not arbitrary first sample
        let latest = try await service.fetchLatestBodyCompositionSample(for: .bodyMass, upTo: asOf)
        #expect(latest?.startDate == day15)
        #expect(latest?.value == 73.5)

        let allQueries = await store.recordedSortedQueries()
        let latestQuery = try #require(allQueries.last)
        #expect(latestQuery.type == HKQuantityType(.bodyMass))
        #expect(latestQuery.ascending == false)
        #expect(latestQuery.limit == 1)
        #expect(latestQuery.hasPredicate == true)
        #expect(latestQuery.matchedInWindow == true)
        #expect(latestQuery.matchedFuture == false)

        // Anchors remain untouched
        #expect(anchorStore.anchor(for: .bodyMass, deviceIdentifier: "test-device") == nil)
    }

    @Test("sevenDayTrendDeltaKg breaks DST ±1 calendar day ties toward the later day and honors -10d/-5d endpoints")
    func sevenDayTrendDeltaHonorsCalendarDayDistanceAcrossDSTAndEndpoints() {
        let calculator = BodyCompositionAnalyticsCalculator()
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

        // 2026-03-08 is US spring-forward (23h day).
        // Latest = Mar 16 -> targetComparisonDay = Mar 9 (latest - 7d).
        // Candidates: Mar 8 (-1 calendar day, 23h before Mar 9) vs Mar 10 (+1 calendar day, 24h after Mar 9).
        // Calendar-day distance is 1 for both; tie-breaker MUST pick the later day (Mar 10).
        let mar8 = Self.date(year: 2026, month: 3, day: 8, hour: 9, calendar: pacific)
        let mar10 = Self.date(year: 2026, month: 3, day: 10, hour: 9, calendar: pacific)
        let mar16 = Self.date(year: 2026, month: 3, day: 16, hour: 9, calendar: pacific)

        let springAnalytics = calculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: mar8, value: 80.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: mar10, value: 76.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: mar16, value: 75.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: mar16,
            calendar: pacific
        )
        // Mar 10 smoothed = (80 + 76) / 2 = 78.0; Mar 16 smoothed = (76 + 75) / 2 = 75.5.
        // If Mar 8 were wrongly chosen via 23h seconds distance, baseline would be 80.0 (delta -4.5).
        // With calendar-day tie-breaker choosing Mar 10, delta = 75.5 - 78.0 = -2.5.
        #expect(abs((springAnalytics.sevenDayTrendDeltaKg ?? 0) - (-2.5)) < 0.001)

        // 2026-11-01 is US fall-back (25h day).
        // Latest = Nov 9 -> targetComparisonDay = Nov 2.
        // Candidates: Nov 1 (-1 calendar day, 25h before Nov 2) vs Nov 3 (+1 calendar day, 24h after Nov 2).
        // Tie-breaker MUST pick Nov 3.
        let nov1 = Self.date(year: 2026, month: 11, day: 1, hour: 9, calendar: pacific)
        let nov3 = Self.date(year: 2026, month: 11, day: 3, hour: 9, calendar: pacific)
        let nov9 = Self.date(year: 2026, month: 11, day: 9, hour: 9, calendar: pacific)

        let fallAnalytics = calculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: nov1, value: 80.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: nov3, value: 76.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: nov9, value: 75.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: nov9,
            calendar: pacific
        )
        #expect(abs((fallAnalytics.sevenDayTrendDeltaKg ?? 0) - (-2.5)) < 0.001)

        // Exact inclusive endpoints: -10d and -5d are accepted; -11d and -4d are excluded.
        let utc = Self.utcCalendar()
        let may20 = Self.date(year: 2026, month: 5, day: 20, hour: 9, calendar: utc)
        let may10 = Self.date(year: 2026, month: 5, day: 10, hour: 9, calendar: utc) // -10d
        let may15 = Self.date(year: 2026, month: 5, day: 15, hour: 9, calendar: utc) // -5d
        let may9 = Self.date(year: 2026, month: 5, day: 9, hour: 9, calendar: utc) // -11d
        let may16 = Self.date(year: 2026, month: 5, day: 16, hour: 9, calendar: utc) // -4d

        let atMinus10 = calculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: may10, value: 74.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may20, value: 73.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: may20,
            calendar: utc
        )
        #expect(abs((atMinus10.sevenDayTrendDeltaKg ?? 0) - (-1.0)) < 0.001)

        let atMinus5 = calculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: may15, value: 74.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may20, value: 73.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: may20,
            calendar: utc
        )
        // May 20 smoothed = (74 + 73)/2 = 73.5; May 15 smoothed = 74.0 -> delta = -0.5
        #expect(abs((atMinus5.sevenDayTrendDeltaKg ?? 0) - (-0.5)) < 0.001)

        let outsideBounds = calculator.analyze(
            bodyMassPoints: [
                Self.makePoint(sampleType: .bodyMass, date: may9, value: 75.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may16, value: 74.0, unit: "kg"),
                Self.makePoint(sampleType: .bodyMass, date: may20, value: 73.0, unit: "kg")
            ],
            window: .thirtyDays,
            asOf: may20,
            calendar: utc
        )
        #expect(outsideBounds.sevenDayTrendDeltaKg == nil)
    }
}

private actor BodyCompositionMockHealthStore: HealthStoreProviding {
    struct RecordedSortedQuery: Sendable {
        let type: HKSampleType
        let limit: Int
        let ascending: Bool
        let hasPredicate: Bool
        let matchedTooEarly: Bool
        let matchedInWindow: Bool
        let matchedFuture: Bool
    }

    nonisolated static var isHealthDataAvailable: Bool { true }

    private nonisolated let samplesByType: [HKSampleType: [HKSample]]
    private var sortedQueries: [RecordedSortedQuery] = []

    init(samplesByType: [HKSampleType: [HKSample]]) {
        self.samplesByType = samplesByType
    }

    func recordedSortedQueries() -> [RecordedSortedQuery] {
        sortedQueries
    }

    func requestAuthorization(toShare typesToShare: Set<HKSampleType>, read typesToRead: Set<HKObjectType>) async throws {}

    func statusForAuthorizationRequest(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws -> HKAuthorizationRequestStatus {
        .unnecessary
    }

    nonisolated func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        let samples = filteredSamples(type: type, predicate: predicate)
        return AnchoredQueryResult(samples: samples, deletedObjectUUIDs: [], newAnchor: nil)
    }

    nonisolated func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult> {
        AsyncStream { $0.finish() }
    }

    nonisolated func stopQuery(_ query: HKQuery) {}

    nonisolated func executeSampleQuery(type: HKSampleType, predicate: NSPredicate?, limit: Int) async throws -> [HKSample] {
        filteredSamples(type: type, predicate: predicate)
    }

    nonisolated func executeSortedSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int,
        ascending: Bool
    ) async throws -> [HKSample] {
        let rawSamples = samplesByType[type] ?? []
        let sortedRaw = rawSamples.sorted { $0.startDate < $1.startDate }
        let earliest = sortedRaw.first
        let latest = sortedRaw.last
        let middle = sortedRaw.count >= 3 ? sortedRaw[1] : nil

        let matchedTooEarly = earliest.map { sample in predicate.map { pred in Self.sample(sample, matches: pred) } ?? true } ?? false
        let matchedInWindow = middle.map { sample in predicate.map { pred in Self.sample(sample, matches: pred) } ?? true } ?? false
        let matchedFuture = latest.map { sample in predicate.map { pred in Self.sample(sample, matches: pred) } ?? true } ?? false

        await recordSortedQuery(
            RecordedSortedQuery(
                type: type,
                limit: limit,
                ascending: ascending,
                hasPredicate: predicate != nil,
                matchedTooEarly: matchedTooEarly,
                matchedInWindow: matchedInWindow,
                matchedFuture: matchedFuture
            )
        )

        let filtered = filteredSamples(type: type, predicate: predicate)
        let sorted = filtered.sorted { ascending ? $0.startDate < $1.startDate : $0.startDate > $1.startDate }
        if limit == HKObjectQueryNoLimit || limit <= 0 || sorted.count <= limit {
            return sorted
        }
        return Array(sorted.prefix(limit))
    }

    func delete(_ objects: [HKObject]) async throws {}

    private func recordSortedQuery(_ query: RecordedSortedQuery) {
        sortedQueries.append(query)
    }

    private nonisolated func filteredSamples(type: HKSampleType, predicate: NSPredicate?) -> [HKSample] {
        let samples = samplesByType[type] ?? []
        guard let predicate else { return samples }
        return samples.filter { Self.sample($0, matches: predicate) }
    }

    private static func sample(_ sample: HKSample, matches predicate: NSPredicate) -> Bool {
        if let compound = predicate as? NSCompoundPredicate {
            switch compound.compoundPredicateType {
            case .and:
                return compound.subpredicates.allSatisfy { sub in
                    guard let subPredicate = sub as? NSPredicate else { return true }
                    return Self.sample(sample, matches: subPredicate)
                }
            case .or:
                return compound.subpredicates.contains { sub in
                    guard let subPredicate = sub as? NSPredicate else { return false }
                    return Self.sample(sample, matches: subPredicate)
                }
            case .not:
                guard let first = compound.subpredicates.first as? NSPredicate else { return true }
                return !Self.sample(sample, matches: first)
            @unknown default:
                return true
            }
        }
        if let comparison = predicate as? NSComparisonPredicate,
           comparison.rightExpression.expressionType == .constantValue,
           let bound = comparison.rightExpression.constantValue as? Date {
            let keyPath = comparison.leftExpression.keyPath
            let sampleDate = keyPath == "endDate" ? sample.endDate : sample.startDate
            switch comparison.predicateOperatorType {
            case .greaterThanOrEqualTo:
                return sampleDate >= bound
            case .greaterThan:
                return sampleDate > bound
            case .lessThanOrEqualTo:
                return sampleDate <= bound
            case .lessThan:
                return sampleDate < bound
            default:
                return true
            }
        }
        return predicate.evaluate(with: sample)
    }
}
