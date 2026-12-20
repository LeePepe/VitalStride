import Foundation

public enum HeartAnalyticsWindow: Int, Sendable, Equatable, CaseIterable, Identifiable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90
    case oneYear = 365

    public var id: Int { rawValue }
    public var dayCount: Int { rawValue }
}

public enum HeartCorridorStatus: String, Sendable, Equatable, CaseIterable {
    case below
    case within
    case above
    case baselineBuilding
    case missing
}

public struct HeartBaselineCorridor: Sendable, Equatable {
    public let observedDays: Int
    public let requiredDays: Int
    public let isAvailable: Bool
    public let mean: Double?
    public let standardDeviation: Double?
    public let lowerBound: Double?
    public let upperBound: Double?
    public let windowStartDay: Date
    public let windowEndDay: Date

    public init(
        observedDays: Int,
        requiredDays: Int = HeartRecoveryAnalyticsCalculator.minimumBaselineDays,
        isAvailable: Bool,
        mean: Double?,
        standardDeviation: Double?,
        lowerBound: Double?,
        upperBound: Double?,
        windowStartDay: Date,
        windowEndDay: Date
    ) {
        self.observedDays = observedDays
        self.requiredDays = requiredDays
        self.isAvailable = isAvailable
        self.mean = mean
        self.standardDeviation = standardDeviation
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.windowStartDay = windowStartDay
        self.windowEndDay = windowEndDay
    }
}

public struct HeartDayAnalytics: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let hrvSDNN: Double?
    public let restingHeartRate: Double?
    public let minHeartRate: Double?
    public let avgHeartRate: Double?
    public let maxHeartRate: Double?
    public let vo2Max: Double?
    public let hrvCorridorStatus: HeartCorridorStatus
    public let rhrElevatedAboveBaseline: Bool

    public var hasAnyObservation: Bool {
        hrvSDNN != nil
            || restingHeartRate != nil
            || avgHeartRate != nil
            || vo2Max != nil
    }

    public init(
        dayDate: Date,
        hrvSDNN: Double?,
        restingHeartRate: Double?,
        minHeartRate: Double?,
        avgHeartRate: Double?,
        maxHeartRate: Double?,
        vo2Max: Double?,
        hrvCorridorStatus: HeartCorridorStatus,
        rhrElevatedAboveBaseline: Bool
    ) {
        self.dayDate = dayDate
        self.hrvSDNN = hrvSDNN
        self.restingHeartRate = restingHeartRate
        self.minHeartRate = minHeartRate
        self.avgHeartRate = avgHeartRate
        self.maxHeartRate = maxHeartRate
        self.vo2Max = vo2Max
        self.hrvCorridorStatus = hrvCorridorStatus
        self.rhrElevatedAboveBaseline = rhrElevatedAboveBaseline
    }
}

public struct HeartCalendarDaySlot: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let day: HeartDayAnalytics?

    public var isObserved: Bool {
        day != nil
    }

    public init(dayDate: Date, day: HeartDayAnalytics?) {
        self.dayDate = dayDate
        self.day = day
    }
}

public struct VO2MaxSamplePoint: Identifiable, Sendable, Equatable {
    public let id: String
    public let timestamp: Date
    public let value: Double

    public init(id: String, timestamp: Date, value: Double) {
        self.id = id
        self.timestamp = timestamp
        self.value = value
    }
}

public struct HeartWindowAnalytics: Sendable, Equatable {
    public let window: HeartAnalyticsWindow
    public let asOf: Date
    public let calendarDays: [HeartCalendarDaySlot]
    public let todaySlot: HeartCalendarDaySlot
    public let latestObservedHRVDay: HeartDayAnalytics?
    public let latestObservedRHRDay: HeartDayAnalytics?
    public let windowAverageHRV: Double?
    public let hrvObservedDays: Int
    public let hrvMissingDays: Int
    public let windowAverageRHR: Double?
    public let rhrObservedDays: Int
    public let rhrMissingDays: Int
    public let hrvCorridor: HeartBaselineCorridor
    public let rhrCorridor: HeartBaselineCorridor
    public let vo2MaxPoints: [VO2MaxSamplePoint]
    public let latestVO2Max: VO2MaxSamplePoint?
    public let vo2MaxWindowDelta: Double?

    public init(
        window: HeartAnalyticsWindow,
        asOf: Date,
        calendarDays: [HeartCalendarDaySlot],
        todaySlot: HeartCalendarDaySlot,
        latestObservedHRVDay: HeartDayAnalytics?,
        latestObservedRHRDay: HeartDayAnalytics?,
        windowAverageHRV: Double?,
        hrvObservedDays: Int,
        hrvMissingDays: Int,
        windowAverageRHR: Double?,
        rhrObservedDays: Int,
        rhrMissingDays: Int,
        hrvCorridor: HeartBaselineCorridor,
        rhrCorridor: HeartBaselineCorridor,
        vo2MaxPoints: [VO2MaxSamplePoint],
        latestVO2Max: VO2MaxSamplePoint?,
        vo2MaxWindowDelta: Double?
    ) {
        self.window = window
        self.asOf = asOf
        self.calendarDays = calendarDays
        self.todaySlot = todaySlot
        self.latestObservedHRVDay = latestObservedHRVDay
        self.latestObservedRHRDay = latestObservedRHRDay
        self.windowAverageHRV = windowAverageHRV
        self.hrvObservedDays = hrvObservedDays
        self.hrvMissingDays = hrvMissingDays
        self.windowAverageRHR = windowAverageRHR
        self.rhrObservedDays = rhrObservedDays
        self.rhrMissingDays = rhrMissingDays
        self.hrvCorridor = hrvCorridor
        self.rhrCorridor = rhrCorridor
        self.vo2MaxPoints = vo2MaxPoints
        self.latestVO2Max = latestVO2Max
        self.vo2MaxWindowDelta = vo2MaxWindowDelta
    }
}

/// Pure-value `Sendable` heart & recovery analytics engine for 60-day HRV/RHR baseline corridors,
/// daily heart-rate ranges, fixed-length calendar windows (`7D/30D/90D/1Y`), and sparse VO2Max series.
public struct HeartRecoveryAnalyticsCalculator: Sendable {
    public static let baselineCompletedDays: Int = 60
    public static let minimumBaselineDays: Int = 14
    public static let validHRVRange: ClosedRange<Double> = 1.0...300.0
    public static let validRHRRange: ClosedRange<Double> = 25.0...220.0
    public static let validHeartRateRange: ClosedRange<Double> = 25.0...240.0

    public init() {}

    /// Computes a 60-completed-local-day baseline corridor (`population mean ± 1 SD`) excluding today.
    public func baselineCorridor(
        from points: [HealthDataPoint],
        sampleType: HealthSampleType,
        validRange: ClosedRange<Double>,
        clampLowerBoundAtZero: Bool = false,
        asOf: Date,
        calendar: Calendar = .current
    ) -> HeartBaselineCorridor {
        let todayStart = calendar.startOfDay(for: asOf)
        let windowEndDay = Self.offsetDay(from: todayStart, by: -1, calendar: calendar)
        let windowStartDay = Self.offsetDay(from: todayStart, by: -Self.baselineCompletedDays, calendar: calendar)

        let dailyMeans = Self.dailyMeans(
            from: points,
            sampleType: sampleType,
            validRange: validRange,
            asOf: asOf,
            calendar: calendar
        )

        var baselineValues: [Double] = []
        baselineValues.reserveCapacity(Self.baselineCompletedDays)
        for dayOffset in 0..<Self.baselineCompletedDays {
            let day = Self.offsetDay(from: windowStartDay, by: dayOffset, calendar: calendar)
            if let dailyMean = dailyMeans[day] {
                baselineValues.append(dailyMean)
            }
        }

        let observedDays = baselineValues.count
        guard observedDays >= Self.minimumBaselineDays else {
            return HeartBaselineCorridor(
                observedDays: observedDays,
                requiredDays: Self.minimumBaselineDays,
                isAvailable: false,
                mean: nil,
                standardDeviation: nil,
                lowerBound: nil,
                upperBound: nil,
                windowStartDay: windowStartDay,
                windowEndDay: windowEndDay
            )
        }

        let mean = baselineValues.reduce(0.0, +) / Double(observedDays)
        let variance = baselineValues.reduce(0.0) { partial, value in
            let delta = value - mean
            return partial + (delta * delta)
        } / Double(observedDays)
        let standardDeviation = sqrt(max(0.0, variance))
        let rawLower = mean - standardDeviation
        let lowerBound = clampLowerBoundAtZero ? max(0.0, rawLower) : rawLower
        let upperBound = mean + standardDeviation

        return HeartBaselineCorridor(
            observedDays: observedDays,
            requiredDays: Self.minimumBaselineDays,
            isAvailable: true,
            mean: mean,
            standardDeviation: standardDeviation,
            lowerBound: lowerBound,
            upperBound: upperBound,
            windowStartDay: windowStartDay,
            windowEndDay: windowEndDay
        )
    }

    /// Computes the HRV 60-completed-day corridor (`lowerBound` clamped at `0`).
    public func hrvBaselineCorridor(
        from hrvPoints: [HealthDataPoint],
        asOf: Date,
        calendar: Calendar = .current
    ) -> HeartBaselineCorridor {
        baselineCorridor(
            from: hrvPoints,
            sampleType: .heartRateVariabilitySDNN,
            validRange: Self.validHRVRange,
            clampLowerBoundAtZero: true,
            asOf: asOf,
            calendar: calendar
        )
    }

    /// Computes the RHR 60-completed-day corridor (`upperBound = mean + SD` marks elevated threshold).
    public func rhrBaselineCorridor(
        from rhrPoints: [HealthDataPoint],
        asOf: Date,
        calendar: Calendar = .current
    ) -> HeartBaselineCorridor {
        baselineCorridor(
            from: rhrPoints,
            sampleType: .restingHeartRate,
            validRange: Self.validRHRRange,
            clampLowerBoundAtZero: false,
            asOf: asOf,
            calendar: calendar
        )
    }

    /// Filters and sorts sparse VO2Max samples ascending by timestamp, excluding future and non-positive/non-finite samples.
    public func vo2MaxSeries(
        from vo2MaxPoints: [HealthDataPoint],
        in dateRange: DateInterval? = nil,
        asOf: Date
    ) -> [VO2MaxSamplePoint] {
        vo2MaxPoints
            .filter { point in
                guard point.sampleType == .vo2Max,
                      point.value.isFinite,
                      point.value > 0,
                      point.startDate <= asOf else {
                    return false
                }
                if let dateRange {
                    return point.startDate >= dateRange.start && point.startDate <= dateRange.end
                }
                return true
            }
            .sorted { lhs, rhs in
                if lhs.startDate != rhs.startDate {
                    return lhs.startDate < rhs.startDate
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map { point in
                VO2MaxSamplePoint(
                    id: point.id.uuidString,
                    timestamp: point.startDate,
                    value: point.value
                )
            }
    }

    /// Computes a fixed-length calendar window (`7D/30D/90D/1Y`) anchored on `asOf`'s local calendar day.
    public func analyzeWindow(
        hrvPoints: [HealthDataPoint],
        restingHeartRatePoints: [HealthDataPoint],
        heartRatePoints: [HealthDataPoint] = [],
        vo2MaxPoints: [HealthDataPoint] = [],
        window: HeartAnalyticsWindow,
        asOf: Date,
        calendar: Calendar = .current
    ) -> HeartWindowAnalytics {
        let todayStart = calendar.startOfDay(for: asOf)
        let hrvCorridor = hrvBaselineCorridor(from: hrvPoints, asOf: asOf, calendar: calendar)
        let rhrCorridor = rhrBaselineCorridor(from: restingHeartRatePoints, asOf: asOf, calendar: calendar)

        let dailyHRV = Self.dailyMeans(
            from: hrvPoints,
            sampleType: .heartRateVariabilitySDNN,
            validRange: Self.validHRVRange,
            asOf: asOf,
            calendar: calendar
        )
        let dailyRHR = Self.dailyMeans(
            from: restingHeartRatePoints,
            sampleType: .restingHeartRate,
            validRange: Self.validRHRRange,
            asOf: asOf,
            calendar: calendar
        )
        let dailyHeartRate = Self.dailyHeartRateStats(
            from: heartRatePoints,
            asOf: asOf,
            calendar: calendar
        )
        let dailyVO2Max = Self.dailyPositiveMeans(
            from: vo2MaxPoints,
            sampleType: .vo2Max,
            asOf: asOf,
            calendar: calendar
        )

        let dayCount = window.dayCount
        let windowStartDay = Self.offsetDay(from: todayStart, by: -(dayCount - 1), calendar: calendar)

        var calendarDays: [HeartCalendarDaySlot] = []
        calendarDays.reserveCapacity(dayCount)

        var hrvWindowValues: [Double] = []
        var rhrWindowValues: [Double] = []
        var latestObservedHRVDay: HeartDayAnalytics?
        var latestObservedRHRDay: HeartDayAnalytics?

        for offset in 0..<dayCount {
            let dayDate = Self.offsetDay(from: windowStartDay, by: offset, calendar: calendar)
            let dayAnalytics = Self.makeDayAnalytics(
                dayDate: dayDate,
                hrvSDNN: dailyHRV[dayDate],
                restingHeartRate: dailyRHR[dayDate],
                heartRateStats: dailyHeartRate[dayDate],
                vo2Max: dailyVO2Max[dayDate],
                hrvCorridor: hrvCorridor,
                rhrCorridor: rhrCorridor
            )

            if let dayAnalytics {
                if let hrv = dayAnalytics.hrvSDNN {
                    hrvWindowValues.append(hrv)
                    latestObservedHRVDay = dayAnalytics
                }
                if let rhr = dayAnalytics.restingHeartRate {
                    rhrWindowValues.append(rhr)
                    latestObservedRHRDay = dayAnalytics
                }
            }

            calendarDays.append(HeartCalendarDaySlot(dayDate: dayDate, day: dayAnalytics))
        }

        let todaySlot = calendarDays.last ?? HeartCalendarDaySlot(
            dayDate: todayStart,
            day: Self.makeDayAnalytics(
                dayDate: todayStart,
                hrvSDNN: dailyHRV[todayStart],
                restingHeartRate: dailyRHR[todayStart],
                heartRateStats: dailyHeartRate[todayStart],
                vo2Max: dailyVO2Max[todayStart],
                hrvCorridor: hrvCorridor,
                rhrCorridor: rhrCorridor
            )
        )

        let windowAverageHRV: Double? = hrvWindowValues.isEmpty
            ? nil
            : hrvWindowValues.reduce(0.0, +) / Double(hrvWindowValues.count)
        let windowAverageRHR: Double? = rhrWindowValues.isEmpty
            ? nil
            : rhrWindowValues.reduce(0.0, +) / Double(rhrWindowValues.count)

        let vo2Range = DateInterval(start: windowStartDay, end: max(windowStartDay, asOf))
        let vo2Series = vo2MaxSeries(from: vo2MaxPoints, in: vo2Range, asOf: asOf)
        let latestVO2Max = vo2Series.last
        let vo2MaxWindowDelta: Double? = if vo2Series.count >= 2,
            let first = vo2Series.first,
            let last = vo2Series.last
        {
            last.value - first.value
        } else {
            nil
        }

        return HeartWindowAnalytics(
            window: window,
            asOf: asOf,
            calendarDays: calendarDays,
            todaySlot: todaySlot,
            latestObservedHRVDay: latestObservedHRVDay,
            latestObservedRHRDay: latestObservedRHRDay,
            windowAverageHRV: windowAverageHRV,
            hrvObservedDays: hrvWindowValues.count,
            hrvMissingDays: dayCount - hrvWindowValues.count,
            windowAverageRHR: windowAverageRHR,
            rhrObservedDays: rhrWindowValues.count,
            rhrMissingDays: dayCount - rhrWindowValues.count,
            hrvCorridor: hrvCorridor,
            rhrCorridor: rhrCorridor,
            vo2MaxPoints: vo2Series,
            latestVO2Max: latestVO2Max,
            vo2MaxWindowDelta: vo2MaxWindowDelta
        )
    }

    /// Computes daily heart-rate min/avg/max for a single local calendar day from raw `.heartRate` samples.
    public func dailyHeartRateSummary(
        from heartRatePoints: [HealthDataPoint],
        onLocalDay dayStart: Date,
        asOf: Date,
        calendar: Calendar = .current
    ) -> (min: Double, avg: Double, max: Double)? {
        let normalizedDay = calendar.startOfDay(for: dayStart)
        let stats = Self.dailyHeartRateStats(
            from: heartRatePoints,
            asOf: asOf,
            calendar: calendar
        )
        guard let dayStats = stats[normalizedDay] else { return nil }
        return (min: dayStats.min, avg: dayStats.avg, max: dayStats.max)
    }

    // MARK: - Private Helpers

    private struct DailyHeartRateStats {
        let min: Double
        let avg: Double
        let max: Double
    }

    private static func offsetDay(from startOfDay: Date, by days: Int, calendar: Calendar) -> Date {
        guard let shifted = calendar.date(byAdding: .day, value: days, to: startOfDay) else {
            return startOfDay
        }
        return calendar.startOfDay(for: shifted)
    }

    private static func dailyMeans(
        from points: [HealthDataPoint],
        sampleType: HealthSampleType,
        validRange: ClosedRange<Double>,
        asOf: Date,
        calendar: Calendar
    ) -> [Date: Double] {
        var buckets: [Date: (sum: Double, sampleCount: Int)] = [:]
        for point in points {
            guard point.sampleType == sampleType,
                  point.value.isFinite,
                  validRange.contains(point.value),
                  point.startDate <= asOf else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            let current = buckets[day] ?? (0.0, 0)
            buckets[day] = (current.sum + point.value, current.sampleCount + 1)
        }
        var result: [Date: Double] = [:]
        result.reserveCapacity(buckets.count)
        for (day, aggregate) in buckets where aggregate.sampleCount > 0 {
            result[day] = aggregate.sum / Double(aggregate.sampleCount)
        }
        return result
    }

    private static func dailyPositiveMeans(
        from points: [HealthDataPoint],
        sampleType: HealthSampleType,
        asOf: Date,
        calendar: Calendar
    ) -> [Date: Double] {
        var buckets: [Date: (sum: Double, sampleCount: Int)] = [:]
        for point in points {
            guard point.sampleType == sampleType,
                  point.value.isFinite,
                  point.value > 0,
                  point.startDate <= asOf else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            let current = buckets[day] ?? (0.0, 0)
            buckets[day] = (current.sum + point.value, current.sampleCount + 1)
        }
        var result: [Date: Double] = [:]
        result.reserveCapacity(buckets.count)
        for (day, aggregate) in buckets where aggregate.sampleCount > 0 {
            result[day] = aggregate.sum / Double(aggregate.sampleCount)
        }
        return result
    }

    private static func dailyHeartRateStats(
        from points: [HealthDataPoint],
        asOf: Date,
        calendar: Calendar
    ) -> [Date: DailyHeartRateStats] {
        var buckets: [Date: (min: Double, max: Double, sum: Double, sampleCount: Int)] = [:]
        for point in points {
            guard point.sampleType == .heartRate,
                  point.value.isFinite,
                  validHeartRateRange.contains(point.value),
                  point.startDate <= asOf else {
                continue
            }
            let day = calendar.startOfDay(for: point.startDate)
            if let existing = buckets[day] {
                buckets[day] = (
                    min: Swift.min(existing.min, point.value),
                    max: Swift.max(existing.max, point.value),
                    sum: existing.sum + point.value,
                    sampleCount: existing.sampleCount + 1
                )
            } else {
                buckets[day] = (
                    min: point.value,
                    max: point.value,
                    sum: point.value,
                    sampleCount: 1
                )
            }
        }
        var result: [Date: DailyHeartRateStats] = [:]
        result.reserveCapacity(buckets.count)
        for (day, aggregate) in buckets where aggregate.sampleCount > 0 {
            result[day] = DailyHeartRateStats(
                min: aggregate.min,
                avg: aggregate.sum / Double(aggregate.sampleCount),
                max: aggregate.max
            )
        }
        return result
    }

    private static func makeDayAnalytics(
        dayDate: Date,
        hrvSDNN: Double?,
        restingHeartRate: Double?,
        heartRateStats: DailyHeartRateStats?,
        vo2Max: Double?,
        hrvCorridor: HeartBaselineCorridor,
        rhrCorridor: HeartBaselineCorridor
    ) -> HeartDayAnalytics? {
        let hasAny = hrvSDNN != nil
            || restingHeartRate != nil
            || heartRateStats != nil
            || vo2Max != nil
        guard hasAny else { return nil }

        let hrvStatus: HeartCorridorStatus
        if let hrv = hrvSDNN {
            if hrvCorridor.isAvailable,
               let lower = hrvCorridor.lowerBound,
               let upper = hrvCorridor.upperBound
            {
                if hrv < lower {
                    hrvStatus = .below
                } else if hrv > upper {
                    hrvStatus = .above
                } else {
                    hrvStatus = .within
                }
            } else {
                hrvStatus = .baselineBuilding
            }
        } else {
            hrvStatus = .missing
        }

        let rhrElevated: Bool
        if let rhr = restingHeartRate,
           rhrCorridor.isAvailable,
           let upper = rhrCorridor.upperBound
        {
            rhrElevated = rhr > upper
        } else {
            rhrElevated = false
        }

        return HeartDayAnalytics(
            dayDate: dayDate,
            hrvSDNN: hrvSDNN,
            restingHeartRate: restingHeartRate,
            minHeartRate: heartRateStats?.min,
            avgHeartRate: heartRateStats?.avg,
            maxHeartRate: heartRateStats?.max,
            vo2Max: vo2Max,
            hrvCorridorStatus: hrvStatus,
            rhrElevatedAboveBaseline: rhrElevated
        )
    }
}
