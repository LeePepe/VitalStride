import Foundation

public enum BodyCompositionWindow: String, CaseIterable, Identifiable, Sendable, Equatable {
    case thirtyDays = "30D"
    case ninetyDays = "90D"
    case sixMonths = "6M"
    case oneYear = "1Y"

    public var id: String { rawValue }

    public var dayCount: Int {
        switch self {
        case .thirtyDays: 30
        case .ninetyDays: 90
        case .sixMonths: 180
        case .oneYear: 365
        }
    }
}

public struct BodyCompositionDayPoint: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let rawWeightKg: Double?
    public let smoothedWeightKg: Double?
    public let bodyFatPercent: Double?
    public let leanBodyMassKg: Double?
    public let bmi: Double?

    public init(
        dayDate: Date,
        rawWeightKg: Double?,
        smoothedWeightKg: Double?,
        bodyFatPercent: Double?,
        leanBodyMassKg: Double?,
        bmi: Double?
    ) {
        self.dayDate = dayDate
        self.rawWeightKg = rawWeightKg
        self.smoothedWeightKg = smoothedWeightKg
        self.bodyFatPercent = bodyFatPercent
        self.leanBodyMassKg = leanBodyMassKg
        self.bmi = bmi
    }
}

public struct BodyMassSplit: Sendable, Equatable {
    public let totalWeightKg: Double
    public let leanMassKg: Double
    public let fatMassKg: Double
    public let leanMassShare: Double
    public let fatMassShare: Double
    public let isDerivedFromBodyFat: Bool
    public let observedDate: Date

    public init(
        totalWeightKg: Double,
        leanMassKg: Double,
        fatMassKg: Double,
        leanMassShare: Double,
        fatMassShare: Double,
        isDerivedFromBodyFat: Bool,
        observedDate: Date
    ) {
        self.totalWeightKg = totalWeightKg
        self.leanMassKg = leanMassKg
        self.fatMassKg = fatMassKg
        self.leanMassShare = leanMassShare
        self.fatMassShare = fatMassShare
        self.isDerivedFromBodyFat = isDerivedFromBodyFat
        self.observedDate = observedDate
    }
}

public struct BodyWeightSample: Sendable, Equatable {
    public let timestamp: Date
    public let weightKg: Double

    public init(timestamp: Date, weightKg: Double) {
        self.timestamp = timestamp
        self.weightKg = weightKg
    }
}

public struct BodyCompositionAnalytics: Sendable, Equatable {
    public let window: BodyCompositionWindow
    public let asOf: Date
    public let weightPoints: [BodyCompositionDayPoint]
    public let bodyFatPoints: [BodyCompositionDayPoint]
    public let latestWeightPoint: BodyCompositionDayPoint?
    public let latestSingleWeightSample: BodyWeightSample?
    public let latestSmoothedWeightKg: Double?
    public let sevenDayTrendDeltaKg: Double?
    public let windowWeightDeltaKg: Double?
    public let latestBodyFatPercent: Double?
    public let latestBodyFatDate: Date?
    public let windowBodyFatDeltaPercent: Double?
    public let latestBMI: Double?
    public let massSplit: BodyMassSplit?
    public let observedWeightDays: Int
    public let observedBodyFatDays: Int

    public init(
        window: BodyCompositionWindow,
        asOf: Date,
        weightPoints: [BodyCompositionDayPoint],
        bodyFatPoints: [BodyCompositionDayPoint],
        latestWeightPoint: BodyCompositionDayPoint?,
        latestSingleWeightSample: BodyWeightSample? = nil,
        latestSmoothedWeightKg: Double?,
        sevenDayTrendDeltaKg: Double?,
        windowWeightDeltaKg: Double?,
        latestBodyFatPercent: Double?,
        latestBodyFatDate: Date?,
        windowBodyFatDeltaPercent: Double?,
        latestBMI: Double?,
        massSplit: BodyMassSplit?,
        observedWeightDays: Int,
        observedBodyFatDays: Int
    ) {
        self.window = window
        self.asOf = asOf
        self.weightPoints = weightPoints
        self.bodyFatPoints = bodyFatPoints
        self.latestWeightPoint = latestWeightPoint
        self.latestSingleWeightSample = latestSingleWeightSample
        self.latestSmoothedWeightKg = latestSmoothedWeightKg
        self.sevenDayTrendDeltaKg = sevenDayTrendDeltaKg
        self.windowWeightDeltaKg = windowWeightDeltaKg
        self.latestBodyFatPercent = latestBodyFatPercent
        self.latestBodyFatDate = latestBodyFatDate
        self.windowBodyFatDeltaPercent = windowBodyFatDeltaPercent
        self.latestBMI = latestBMI
        self.massSplit = massSplit
        self.observedWeightDays = observedWeightDays
        self.observedBodyFatDays = observedBodyFatDays
    }
}

public struct BodyCompositionAnalyticsCalculator: Sendable {
    public static let defaultSmoothingWindowDays: Int = 7
    public static let validBodyMassRangeKg: ClosedRange<Double> = 20.0...350.0
    public static let validLeanBodyMassRangeKg: ClosedRange<Double> = 10.0...250.0
    public static let validBMIRange: ClosedRange<Double> = 10.0...80.0
    public static let validBodyFatPercentRange: ClosedRange<Double> = 2.0...75.0

    private static let poundsToKilograms: Double = 0.45359237
    private static let gramsPerKilogram: Double = 1000.0

    public init() {}

    /// Normalizes a raw body fat value into percentage (`0...100`) without double scaling.
    ///
    /// HealthKit `.bodyFatPercentage` uses `HKUnit.percent()` which returns a `0...1` ratio
    /// (for example `0.158` for `15.8%`). Values in `(1.0, 100.0]` are preserved as percentages.
    /// Out-of-range physiological values outside `2.0...75.0` or non-finite values return `nil`.
    public static func normalizedBodyFatPercent(from rawValue: Double) -> Double? {
        guard rawValue.isFinite, rawValue > 0 else { return nil }
        let percentValue: Double
        if rawValue <= 1.0 {
            percentValue = rawValue * 100.0
        } else if rawValue <= 100.0 {
            percentValue = rawValue
        } else {
            return nil
        }
        guard validBodyFatPercentRange.contains(percentValue) else { return nil }
        return percentValue
    }

    /// Computes a true calendar-window smoothed weight series (`[day - (windowDays - 1), day]`).
    ///
    /// Multiple weigh-ins on the same local calendar day are averaged first. Each output day's
    /// smoothed value is the arithmetic mean of daily averages falling inside its local calendar
    /// window, never crossing arbitrary multi-week gaps by sample index.
    public static func calendarSmoothedWeightSeries(
        dailyWeights: [(day: Date, weightKg: Double)],
        windowDays: Int = defaultSmoothingWindowDays,
        calendar: Calendar = .current
    ) -> [(day: Date, smoothedWeightKg: Double)] {
        guard !dailyWeights.isEmpty, windowDays > 0 else { return [] }

        var buckets: [Date: (sum: Double, count: Int)] = [:]
        for entry in dailyWeights {
            guard entry.weightKg.isFinite, validBodyMassRangeKg.contains(entry.weightKg) else {
                continue
            }
            let normalizedDay = calendar.startOfDay(for: entry.day)
            let existing = buckets[normalizedDay] ?? (sum: 0.0, count: 0)
            buckets[normalizedDay] = (sum: existing.sum + entry.weightKg, count: existing.count + 1)
        }

        let sortedDailyMeans: [(day: Date, weightKg: Double)] = buckets
            .map { (day: $0.key, weightKg: $0.value.sum / Double($0.value.count)) }
            .sorted { $0.day < $1.day }

        guard !sortedDailyMeans.isEmpty else { return [] }

        var result: [(day: Date, smoothedWeightKg: Double)] = []
        result.reserveCapacity(sortedDailyMeans.count)

        var leftIndex = 0
        var rollingSum = 0.0

        for rightIndex in sortedDailyMeans.indices {
            let targetDay = sortedDailyMeans[rightIndex].day
            rollingSum += sortedDailyMeans[rightIndex].weightKg
            let windowStartDay = offsetDay(from: targetDay, by: -(windowDays - 1), calendar: calendar)

            while leftIndex <= rightIndex && sortedDailyMeans[leftIndex].day < windowStartDay {
                rollingSum -= sortedDailyMeans[leftIndex].weightKg
                leftIndex += 1
            }

            let countInWindow = rightIndex - leftIndex + 1
            if countInWindow > 0 {
                result.append((day: targetDay, smoothedWeightKg: rollingSum / Double(countInWindow)))
            }
        }

        return result
    }

    /// Computes lean mass vs fat mass split, preferring direct `.leanBodyMass` (`<= totalWeightKg`)
    /// and falling back to derivation from `bodyFatPercent`.
    public static func massSplit(
        totalWeightKg: Double,
        leanBodyMassKg: Double?,
        bodyFatPercent: Double?,
        observedDate: Date
    ) -> BodyMassSplit? {
        guard totalWeightKg.isFinite, validBodyMassRangeKg.contains(totalWeightKg), totalWeightKg > 0 else {
            return nil
        }

        if let directLean = leanBodyMassKg,
           directLean.isFinite,
           validLeanBodyMassRangeKg.contains(directLean),
           directLean <= totalWeightKg {
            let fatMass = max(0.0, totalWeightKg - directLean)
            let leanShare = clampUnit(directLean / totalWeightKg)
            let fatShare = clampUnit(fatMass / totalWeightKg)
            return BodyMassSplit(
                totalWeightKg: totalWeightKg,
                leanMassKg: directLean,
                fatMassKg: fatMass,
                leanMassShare: leanShare,
                fatMassShare: fatShare,
                isDerivedFromBodyFat: false,
                observedDate: observedDate
            )
        }

        if let bodyFat = bodyFatPercent,
           bodyFat.isFinite,
           validBodyFatPercentRange.contains(bodyFat) {
            let derivedLean = totalWeightKg * (1.0 - bodyFat / 100.0)
            let fatMass = max(0.0, totalWeightKg - derivedLean)
            let leanShare = clampUnit(derivedLean / totalWeightKg)
            let fatShare = clampUnit(fatMass / totalWeightKg)
            return BodyMassSplit(
                totalWeightKg: totalWeightKg,
                leanMassKg: derivedLean,
                fatMassKg: fatMass,
                leanMassShare: leanShare,
                fatMassShare: fatShare,
                isDerivedFromBodyFat: true,
                observedDate: observedDate
            )
        }

        return nil
    }

    public func analyze(
        bodyMassPoints: [HealthDataPoint],
        bodyFatPoints: [HealthDataPoint] = [],
        leanBodyMassPoints: [HealthDataPoint] = [],
        bmiPoints: [HealthDataPoint] = [],
        window: BodyCompositionWindow = .thirtyDays,
        asOf: Date,
        calendar: Calendar = .current
    ) -> BodyCompositionAnalytics {
        Self.analyze(
            bodyMassPoints: bodyMassPoints,
            bodyFatPoints: bodyFatPoints,
            leanBodyMassPoints: leanBodyMassPoints,
            bmiPoints: bmiPoints,
            window: window,
            asOf: asOf,
            calendar: calendar
        )
    }

    public static func analyze(
        bodyMassPoints: [HealthDataPoint],
        bodyFatPoints: [HealthDataPoint] = [],
        leanBodyMassPoints: [HealthDataPoint] = [],
        bmiPoints: [HealthDataPoint] = [],
        window: BodyCompositionWindow = .thirtyDays,
        asOf: Date,
        calendar: Calendar = .current
    ) -> BodyCompositionAnalytics {
        let todayStart = calendar.startOfDay(for: asOf)
        let windowStartDay = offsetDay(from: todayStart, by: -(window.dayCount - 1), calendar: calendar)

        let dailyWeights = dailyMassMeans(
            from: bodyMassPoints,
            sampleType: .bodyMass,
            validRangeKg: validBodyMassRangeKg,
            asOf: asOf,
            calendar: calendar
        )
        let dailyBodyFat = dailyBodyFatMeans(
            from: bodyFatPoints,
            asOf: asOf,
            calendar: calendar
        )
        let dailyLeanMass = dailyMassMeans(
            from: leanBodyMassPoints,
            sampleType: .leanBodyMass,
            validRangeKg: validLeanBodyMassRangeKg,
            asOf: asOf,
            calendar: calendar
        )
        let dailyBMI = dailyBMIMeans(
            from: bmiPoints,
            asOf: asOf,
            calendar: calendar
        )

        let sortedAllWeightPairs: [(day: Date, weightKg: Double)] = dailyWeights
            .map { (day: $0.key, weightKg: $0.value) }
            .sorted { $0.day < $1.day }

        let smoothedSeries = calendarSmoothedWeightSeries(
            dailyWeights: sortedAllWeightPairs,
            windowDays: defaultSmoothingWindowDays,
            calendar: calendar
        )
        let smoothedByDay: [Date: Double] = Dictionary(
            uniqueKeysWithValues: smoothedSeries.map { ($0.day, $0.smoothedWeightKg) }
        )

        let windowWeightDays = sortedAllWeightPairs
            .map(\.day)
            .filter { $0 >= windowStartDay && $0 <= todayStart }

        let windowWeightPoints: [BodyCompositionDayPoint] = windowWeightDays.map { day in
            BodyCompositionDayPoint(
                dayDate: day,
                rawWeightKg: dailyWeights[day],
                smoothedWeightKg: smoothedByDay[day],
                bodyFatPercent: dailyBodyFat[day],
                leanBodyMassKg: dailyLeanMass[day],
                bmi: dailyBMI[day]
            )
        }

        let windowBodyFatDays = dailyBodyFat.keys
            .filter { $0 >= windowStartDay && $0 <= todayStart }
            .sorted()

        let windowBodyFatPoints: [BodyCompositionDayPoint] = windowBodyFatDays.map { day in
            let smoothedForDay = smoothedByDay[day] ?? calendarSmoothedWeight(
                on: day,
                sortedDailyWeights: sortedAllWeightPairs,
                windowDays: defaultSmoothingWindowDays,
                calendar: calendar
            )
            return BodyCompositionDayPoint(
                dayDate: day,
                rawWeightKg: dailyWeights[day],
                smoothedWeightKg: smoothedForDay,
                bodyFatPercent: dailyBodyFat[day],
                leanBodyMassKg: dailyLeanMass[day],
                bmi: dailyBMI[day]
            )
        }

        let latestWeightPoint = windowWeightPoints.last
        let latestSingleWeightSample = latestValidSingleWeightSample(
            from: bodyMassPoints,
            windowStartDay: windowStartDay,
            asOf: asOf,
            calendar: calendar
        )
        let latestSmoothedWeightKg = latestWeightPoint?.smoothedWeightKg

        let sevenDayTrendDeltaKg = computeSevenDayTrendDelta(
            latestWeightPoint: latestWeightPoint,
            sortedAllWeightPairs: sortedAllWeightPairs,
            calendar: calendar
        )

        let windowWeightDeltaKg: Double?
        if windowWeightPoints.count >= 2,
           let firstSmoothed = windowWeightPoints.first?.smoothedWeightKg,
           let lastSmoothed = windowWeightPoints.last?.smoothedWeightKg {
            windowWeightDeltaKg = lastSmoothed - firstSmoothed
        } else {
            windowWeightDeltaKg = nil
        }

        let latestBodyFatPoint = windowBodyFatPoints.last
        let latestBodyFatPercent = latestBodyFatPoint?.bodyFatPercent
        let latestBodyFatDate = latestBodyFatPoint?.dayDate

        let windowBodyFatDeltaPercent: Double?
        if windowBodyFatPoints.count >= 2,
           let firstBodyFat = windowBodyFatPoints.first?.bodyFatPercent,
           let lastBodyFat = windowBodyFatPoints.last?.bodyFatPercent {
            windowBodyFatDeltaPercent = lastBodyFat - firstBodyFat
        } else {
            windowBodyFatDeltaPercent = nil
        }

        let latestBMI = dailyBMI.keys
            .filter { $0 >= windowStartDay && $0 <= todayStart }
            .max()
            .flatMap { dailyBMI[$0] }

        let split = latestMassSplit(
            in: windowWeightPoints
        )

        return BodyCompositionAnalytics(
            window: window,
            asOf: asOf,
            weightPoints: windowWeightPoints,
            bodyFatPoints: windowBodyFatPoints,
            latestWeightPoint: latestWeightPoint,
            latestSingleWeightSample: latestSingleWeightSample,
            latestSmoothedWeightKg: latestSmoothedWeightKg,
            sevenDayTrendDeltaKg: sevenDayTrendDeltaKg,
            windowWeightDeltaKg: windowWeightDeltaKg,
            latestBodyFatPercent: latestBodyFatPercent,
            latestBodyFatDate: latestBodyFatDate,
            windowBodyFatDeltaPercent: windowBodyFatDeltaPercent,
            latestBMI: latestBMI,
            massSplit: split,
            observedWeightDays: windowWeightPoints.count,
            observedBodyFatDays: windowBodyFatPoints.count
        )
    }

    // MARK: - Private Helpers

    private static func offsetDay(from startOfDay: Date, by days: Int, calendar: Calendar) -> Date {
        guard let shifted = calendar.date(byAdding: .day, value: days, to: startOfDay) else {
            return startOfDay
        }
        return calendar.startOfDay(for: shifted)
    }

    private static func clampUnit(_ value: Double) -> Double {
        min(1.0, max(0.0, value))
    }

    private static func convertMassToKilograms(value: Double, unit: String) -> Double? {
        guard value.isFinite else { return nil }
        let normalizedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedUnit {
        case "", "kg", "kilogram", "kilograms":
            return value
        case "g", "gram", "grams":
            return value / gramsPerKilogram
        case "lb", "lbs", "pound", "pounds":
            return value * poundsToKilograms
        default:
            return nil
        }
    }

    private static func dailyMassMeans(
        from points: [HealthDataPoint],
        sampleType: HealthSampleType,
        validRangeKg: ClosedRange<Double>,
        asOf: Date,
        calendar: Calendar
    ) -> [Date: Double] {
        var buckets: [Date: (sum: Double, count: Int)] = [:]
        for point in points {
            guard point.sampleType == sampleType,
                  point.startDate <= asOf,
                  let kilograms = convertMassToKilograms(value: point.value, unit: point.unit),
                  validRangeKg.contains(kilograms) else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            let existing = buckets[day] ?? (sum: 0.0, count: 0)
            buckets[day] = (sum: existing.sum + kilograms, count: existing.count + 1)
        }
        return buckets.mapValues { $0.sum / Double($0.count) }
    }

    private static func latestValidSingleWeightSample(
        from points: [HealthDataPoint],
        windowStartDay: Date,
        asOf: Date,
        calendar: Calendar
    ) -> BodyWeightSample? {
        var latest: BodyWeightSample?
        for point in points {
            guard point.sampleType == .bodyMass,
                  point.startDate <= asOf,
                  calendar.startOfDay(for: point.startDate) >= windowStartDay,
                  let kilograms = convertMassToKilograms(value: point.value, unit: point.unit),
                  validBodyMassRangeKg.contains(kilograms) else {
                continue
            }
            if let current = latest {
                if point.startDate >= current.timestamp {
                    latest = BodyWeightSample(timestamp: point.startDate, weightKg: kilograms)
                }
            } else {
                latest = BodyWeightSample(timestamp: point.startDate, weightKg: kilograms)
            }
        }
        return latest
    }

    private static func dailyBodyFatMeans(
        from points: [HealthDataPoint],
        asOf: Date,
        calendar: Calendar
    ) -> [Date: Double] {
        var buckets: [Date: (sum: Double, count: Int)] = [:]
        for point in points {
            guard point.sampleType == .bodyFatPercentage,
                  point.startDate <= asOf,
                  let normalizedPercent = normalizedBodyFatPercent(from: point.value) else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            let existing = buckets[day] ?? (sum: 0.0, count: 0)
            buckets[day] = (sum: existing.sum + normalizedPercent, count: existing.count + 1)
        }
        return buckets.mapValues { $0.sum / Double($0.count) }
    }

    private static func dailyBMIMeans(
        from points: [HealthDataPoint],
        asOf: Date,
        calendar: Calendar
    ) -> [Date: Double] {
        var buckets: [Date: (sum: Double, count: Int)] = [:]
        for point in points {
            guard point.sampleType == .bodyMassIndex,
                  point.startDate <= asOf,
                  point.value.isFinite,
                  validBMIRange.contains(point.value) else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            let existing = buckets[day] ?? (sum: 0.0, count: 0)
            buckets[day] = (sum: existing.sum + point.value, count: existing.count + 1)
        }
        return buckets.mapValues { $0.sum / Double($0.count) }
    }

    private static func calendarSmoothedWeight(
        on targetDay: Date,
        sortedDailyWeights: [(day: Date, weightKg: Double)],
        windowDays: Int,
        calendar: Calendar
    ) -> Double? {
        guard !sortedDailyWeights.isEmpty, windowDays > 0 else { return nil }
        let normalizedTarget = calendar.startOfDay(for: targetDay)
        let windowStart = offsetDay(from: normalizedTarget, by: -(windowDays - 1), calendar: calendar)

        var sum = 0.0
        var count = 0
        for entry in sortedDailyWeights {
            if entry.day > normalizedTarget {
                break
            }
            if entry.day >= windowStart {
                sum += entry.weightKg
                count += 1
            }
        }
        guard count > 0 else { return nil }
        return sum / Double(count)
    }

    private static func computeSevenDayTrendDelta(
        latestWeightPoint: BodyCompositionDayPoint?,
        sortedAllWeightPairs: [(day: Date, weightKg: Double)],
        calendar: Calendar
    ) -> Double? {
        guard let latestPoint = latestWeightPoint,
              let latestSmoothed = latestPoint.smoothedWeightKg else {
            return nil
        }

        let comparableRangeStart = offsetDay(
            from: latestPoint.dayDate,
            by: -10,
            calendar: calendar
        )
        let comparableRangeEnd = offsetDay(
            from: latestPoint.dayDate,
            by: -5,
            calendar: calendar
        )
        let targetComparisonDay = offsetDay(
            from: latestPoint.dayDate,
            by: -defaultSmoothingWindowDays,
            calendar: calendar
        )
        let comparableCandidates = sortedAllWeightPairs.filter {
            $0.day >= comparableRangeStart && $0.day <= comparableRangeEnd
        }
        guard let baselineCandidate = comparableCandidates.min(by: { lhs, rhs in
            let lhsDistance = abs(calendar.dateComponents([.day], from: targetComparisonDay, to: lhs.day).day ?? Int.max)
            let rhsDistance = abs(calendar.dateComponents([.day], from: targetComparisonDay, to: rhs.day).day ?? Int.max)
            if lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }
            return lhs.day > rhs.day
        }) else {
            return nil
        }

        if let comparableSmoothed = calendarSmoothedWeight(
            on: baselineCandidate.day,
            sortedDailyWeights: sortedAllWeightPairs,
            windowDays: defaultSmoothingWindowDays,
            calendar: calendar
        ) {
            return latestSmoothed - comparableSmoothed
        }

        return nil
    }

    private static func latestMassSplit(
        in windowWeightPoints: [BodyCompositionDayPoint]
    ) -> BodyMassSplit? {
        for point in windowWeightPoints.reversed() {
            guard let totalWeight = point.rawWeightKg else { continue }
            if let split = massSplit(
                totalWeightKg: totalWeight,
                leanBodyMassKg: point.leanBodyMassKg,
                bodyFatPercent: point.bodyFatPercent,
                observedDate: point.dayDate
            ) {
                return split
            }
        }
        return nil
    }
}
