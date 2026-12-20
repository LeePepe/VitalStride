import Foundation

public enum SleepStageKind: String, Sendable, Equatable, CaseIterable {
    case awake
    case rem
    case core
    case deep
}

public struct SleepStageInterval: Identifiable, Sendable, Equatable {
    public let id: String
    public let startDate: Date
    public let endDate: Date
    public let stage: SleepStageKind

    public var duration: TimeInterval {
        max(0, endDate.timeIntervalSince(startDate))
    }

    public init(startDate: Date, endDate: Date, stage: SleepStageKind) {
        self.startDate = startDate
        self.endDate = endDate
        self.stage = stage
        let startMillis = Int64((startDate.timeIntervalSince1970 * 1_000).rounded())
        let endMillis = Int64((endDate.timeIntervalSince1970 * 1_000).rounded())
        self.id = "\(stage.rawValue)-\(startMillis)-\(endMillis)"
    }
}

public struct SleepNightAnalytics: Identifiable, Sendable, Equatable {
    public var id: Date { nightDate }
    public let nightDate: Date
    public let bedtimeStart: Date?
    public let sleepOnset: Date?
    public let finalWake: Date?
    public let intervals: [SleepStageInterval]
    public let deepDuration: TimeInterval
    public let coreDuration: TimeInterval
    public let remDuration: TimeInterval
    public let awakeDuration: TimeInterval
    public let totalSleepDuration: TimeInterval
    public let inBedDuration: TimeInterval
    public let sleepEfficiency: Double
    public let sleepOnsetLatency: TimeInterval?
    public let wakeCount: Int
    public let minSleepHeartRate: Double?
    public let avgSleepHeartRate: Double?
    public let sleepHRV: Double?

    public init(
        nightDate: Date,
        bedtimeStart: Date?,
        sleepOnset: Date?,
        finalWake: Date?,
        intervals: [SleepStageInterval],
        deepDuration: TimeInterval,
        coreDuration: TimeInterval,
        remDuration: TimeInterval,
        awakeDuration: TimeInterval,
        totalSleepDuration: TimeInterval,
        inBedDuration: TimeInterval,
        sleepEfficiency: Double,
        sleepOnsetLatency: TimeInterval?,
        wakeCount: Int,
        minSleepHeartRate: Double?,
        avgSleepHeartRate: Double?,
        sleepHRV: Double?
    ) {
        self.nightDate = nightDate
        self.bedtimeStart = bedtimeStart
        self.sleepOnset = sleepOnset
        self.finalWake = finalWake
        self.intervals = intervals
        self.deepDuration = deepDuration
        self.coreDuration = coreDuration
        self.remDuration = remDuration
        self.awakeDuration = awakeDuration
        self.totalSleepDuration = totalSleepDuration
        self.inBedDuration = inBedDuration
        self.sleepEfficiency = sleepEfficiency
        self.sleepOnsetLatency = sleepOnsetLatency
        self.wakeCount = wakeCount
        self.minSleepHeartRate = minSleepHeartRate
        self.avgSleepHeartRate = avgSleepHeartRate
        self.sleepHRV = sleepHRV
    }
}

public struct SleepCalendarDebt: Sendable, Equatable {
    public let targetDuration: TimeInterval
    public let sevenDayDebt: TimeInterval
    public let observedNightCount7d: Int
    public let missingNightCount7d: Int
    public let fourteenDayDebt: TimeInterval
    public let observedNightCount14d: Int
    public let missingNightCount14d: Int
    public let isAvailable: Bool

    public init(
        targetDuration: TimeInterval,
        sevenDayDebt: TimeInterval,
        observedNightCount7d: Int,
        missingNightCount7d: Int,
        fourteenDayDebt: TimeInterval,
        observedNightCount14d: Int,
        missingNightCount14d: Int,
        isAvailable: Bool
    ) {
        self.targetDuration = targetDuration
        self.sevenDayDebt = sevenDayDebt
        self.observedNightCount7d = observedNightCount7d
        self.missingNightCount7d = missingNightCount7d
        self.fourteenDayDebt = fourteenDayDebt
        self.observedNightCount14d = observedNightCount14d
        self.missingNightCount14d = missingNightCount14d
        self.isAvailable = isAvailable
    }
}

public struct SleepConsistencyMetrics: Sendable, Equatable {
    public let averageBedtimeMinutesFromMidnight: Double?
    public let averageWakeMinutesFromMidnight: Double?
    public let bedtimeStdDevMinutes: Double?
    public let socialJetlagMinutes: Double?
    public let observedNightCount: Int

    public init(
        averageBedtimeMinutesFromMidnight: Double?,
        averageWakeMinutesFromMidnight: Double?,
        bedtimeStdDevMinutes: Double?,
        socialJetlagMinutes: Double?,
        observedNightCount: Int
    ) {
        self.averageBedtimeMinutesFromMidnight = averageBedtimeMinutesFromMidnight
        self.averageWakeMinutesFromMidnight = averageWakeMinutesFromMidnight
        self.bedtimeStdDevMinutes = bedtimeStdDevMinutes
        self.socialJetlagMinutes = socialJetlagMinutes
        self.observedNightCount = observedNightCount
    }
}

public struct SleepCalendarDaySlot: Identifiable, Sendable, Equatable {
    public var id: Date { nightDate }
    public let nightDate: Date
    public let night: SleepNightAnalytics?

    public var isObserved: Bool {
        night != nil
    }

    public init(nightDate: Date, night: SleepNightAnalytics?) {
        self.nightDate = nightDate
        self.night = night
    }
}

public struct SleepWindowAnalytics: Sendable, Equatable {
    public let windowDays: Int
    public let anchorEndNight: Date
    public let calendarDays: [SleepCalendarDaySlot]
    public let observedNights: [SleepNightAnalytics]
    public let averageTotalSleep: TimeInterval
    public let averageDeep: TimeInterval
    public let averageCore: TimeInterval
    public let averageREM: TimeInterval
    public let averageEfficiency: Double
    public let targetMetCount: Int
    public let observedCount: Int
    public let missingCount: Int
    public let debt: SleepCalendarDebt
    public let consistency: SleepConsistencyMetrics

    public init(
        windowDays: Int,
        anchorEndNight: Date,
        calendarDays: [SleepCalendarDaySlot],
        observedNights: [SleepNightAnalytics],
        averageTotalSleep: TimeInterval,
        averageDeep: TimeInterval,
        averageCore: TimeInterval,
        averageREM: TimeInterval,
        averageEfficiency: Double,
        targetMetCount: Int,
        observedCount: Int,
        missingCount: Int,
        debt: SleepCalendarDebt,
        consistency: SleepConsistencyMetrics
    ) {
        self.windowDays = windowDays
        self.anchorEndNight = anchorEndNight
        self.calendarDays = calendarDays
        self.observedNights = observedNights
        self.averageTotalSleep = averageTotalSleep
        self.averageDeep = averageDeep
        self.averageCore = averageCore
        self.averageREM = averageREM
        self.averageEfficiency = averageEfficiency
        self.targetMetCount = targetMetCount
        self.observedCount = observedCount
        self.missingCount = missingCount
        self.debt = debt
        self.consistency = consistency
    }
}

/// Pure-value `Sendable` sleep analytics engine for night-level hypnogram timelines,
/// calendar-anchored sleep debt, circular-mean sleep consistency, and fixed-length calendar windows.
///
/// Stage deduplication precedence within each night follows Apple Health sleep staging convention:
/// explicit `awake` takes precedence over asleep stages, followed by `deep > rem > core > unspecified`
/// (with `unspecified` folded into `core`).
///
/// Only `awake` segments inside `[sleepOnset, finalWake]` are emitted as WASO in `intervals`,
/// `awakeDuration`, and `wakeCount`, ensuring strict conservation between `intervals` and stage totals.
public struct SleepAnalyticsCalculator: Sendable {
    public static let defaultTargetSleepDuration: TimeInterval = 7.5 * 3_600
    public static let defaultCutoffHour: Int = SleepArchitectureAnalyzer.defaultNoonCutoffHour
    public static let maxSleepOnsetLatency: TimeInterval = 4 * 3_600
    private static let minutesPerDay: Double = 1_440.0
    private static let halfDayMinutes: Double = 720.0
    private static let episodeSplitGap: TimeInterval = 90 * 60
    private static let inBedContinuityTolerance: TimeInterval = 60

    public init() {}

    /// Computes the canonical night anchor date (`startOfDay` of the evening calendar day)
    /// using the local `cutoffHour` (default 18:00).
    public static func nightAnchorDate(
        for date: Date,
        calendar: Calendar = .current,
        cutoffHour: Int = defaultCutoffHour
    ) -> Date {
        SleepArchitectureAnalyzer.nightAnchorDate(
            for: date,
            calendar: calendar,
            cutoffHour: cutoffHour
        )
    }

    /// Computes the anchor date of the latest completed calendar night relative to `asOf`.
    /// On any local calendar day `T`, the sleep ending on morning `T` is anchored to `T - 1 day`.
    public static func latestCompletedNightAnchor(
        asOf: Date,
        calendar: Calendar = .current
    ) -> Date {
        let todayStart = calendar.startOfDay(for: asOf)
        guard let previousDay = calendar.date(byAdding: .day, value: -1, to: todayStart) else {
            return todayStart
        }
        return calendar.startOfDay(for: previousDay)
    }

    /// Groups `.sleepAnalysis` samples into per-night `SleepNightAnalytics`, sorted ascending by `nightDate`.
    public func analyzeByNight(
        sleepPoints: [HealthDataPoint],
        heartRatePoints: [HealthDataPoint] = [],
        hrvPoints: [HealthDataPoint] = [],
        asOf: Date? = nil,
        calendar: Calendar = .current
    ) -> [SleepNightAnalytics] {
        let validSleep = filteredSleepPoints(sleepPoints, asOf: asOf)
        guard !validSleep.isEmpty else { return [] }

        let validHR = filteredPhysiologyPoints(heartRatePoints, expectedType: .heartRate, asOf: asOf)
        let validHRV = filteredPhysiologyPoints(hrvPoints, expectedType: .heartRateVariabilitySDNN, asOf: asOf)

        var groupedByNight: [Date: [HealthDataPoint]] = [:]
        for point in validSleep {
            let anchor = Self.nightAnchorDate(for: point.startDate, calendar: calendar)
            groupedByNight[anchor, default: []].append(point)
        }

        return groupedByNight.keys.sorted().compactMap { nightDate in
            guard let nightPoints = groupedByNight[nightDate] else { return nil }
            return buildNightAnalytics(
                nightDate: nightDate,
                points: nightPoints,
                heartRatePoints: validHR,
                hrvPoints: validHRV,
                calendar: calendar
            )
        }
    }

    /// Returns the most recent night's `SleepNightAnalytics`, if any valid sleep night exists.
    public func analyzeLatestNight(
        sleepPoints: [HealthDataPoint],
        heartRatePoints: [HealthDataPoint] = [],
        hrvPoints: [HealthDataPoint] = [],
        asOf: Date? = nil,
        calendar: Calendar = .current
    ) -> SleepNightAnalytics? {
        analyzeByNight(
            sleepPoints: sleepPoints,
            heartRatePoints: heartRatePoints,
            hrvPoints: hrvPoints,
            asOf: asOf,
            calendar: calendar
        ).last
    }

    /// Computes trailing 7-day and 14-day sleep debt anchored to the latest completed calendar night
    /// relative to `asOf`, without re-anchoring to the last observed night when recent nights are missing.
    public func calendarDebt(
        nights: [SleepNightAnalytics],
        targetDuration: TimeInterval = defaultTargetSleepDuration,
        asOf: Date,
        calendar: Calendar = .current
    ) -> SleepCalendarDebt {
        let sanitizedTarget = sanitizeTargetDuration(targetDuration)
        let anchorEndNight = Self.latestCompletedNightAnchor(asOf: asOf, calendar: calendar)
        let byNight = deduplicateNightsByAnchor(nights, calendar: calendar)

        let window7 = calendarNightAnchors(endingAt: anchorEndNight, count: 7, calendar: calendar)
        let window14 = calendarNightAnchors(endingAt: anchorEndNight, count: 14, calendar: calendar)

        let observed7 = window7.compactMap { byNight[$0] }
        let observed14 = window14.compactMap { byNight[$0] }

        let sevenDayDebt = observed7.reduce(0.0) { partial, night in
            partial + max(0.0, sanitizedTarget - night.totalSleepDuration)
        }
        let fourteenDayDebt = observed14.reduce(0.0) { partial, night in
            partial + max(0.0, sanitizedTarget - night.totalSleepDuration)
        }

        return SleepCalendarDebt(
            targetDuration: sanitizedTarget,
            sevenDayDebt: sevenDayDebt,
            observedNightCount7d: observed7.count,
            missingNightCount7d: max(0, 7 - observed7.count),
            fourteenDayDebt: fourteenDayDebt,
            observedNightCount14d: observed14.count,
            missingNightCount14d: max(0, 14 - observed14.count),
            isAvailable: !observed14.isEmpty
        )
    }

    /// Computes sleep schedule consistency using wall-clock circular statistics
    /// and weekday-vs-weekend sleep midpoint social jetlag.
    public func consistencyMetrics(
        nights: [SleepNightAnalytics],
        calendar: Calendar = .current
    ) -> SleepConsistencyMetrics {
        guard !nights.isEmpty else {
            return SleepConsistencyMetrics(
                averageBedtimeMinutesFromMidnight: nil,
                averageWakeMinutesFromMidnight: nil,
                bedtimeStdDevMinutes: nil,
                socialJetlagMinutes: nil,
                observedNightCount: 0
            )
        }

        let bedtimeMinutes: [Double] = nights.compactMap { night in
            guard let onset = night.sleepOnset ?? night.bedtimeStart else { return nil }
            return Self.wallClockMinutesFromMidnight(for: onset, calendar: calendar)
        }
        let wakeMinutes: [Double] = nights.compactMap { night in
            guard let wake = night.finalWake else { return nil }
            return Self.wallClockMinutesFromMidnight(for: wake, calendar: calendar)
        }

        let averageBedtime = Self.circularMeanMinutesFromMidnight(bedtimeMinutes)
        let averageWake = Self.circularMeanMinutesFromMidnight(wakeMinutes)

        let bedtimeStdDev: Double?
        if let meanBedtime = averageBedtime, bedtimeMinutes.count >= 2 {
            let sumSquaredDiffs = bedtimeMinutes.reduce(0.0) { partial, value in
                let delta = Self.circularSignedDifferenceMinutes(value, from: meanBedtime)
                return partial + delta * delta
            }
            bedtimeStdDev = sqrt(sumSquaredDiffs / Double(bedtimeMinutes.count))
        } else {
            bedtimeStdDev = nil
        }

        var weekdayMidpoints: [Double] = []
        var weekendMidpoints: [Double] = []
        for night in nights {
            guard let onset = night.sleepOnset, let wake = night.finalWake, wake > onset else { continue }
            let midpoint = onset.addingTimeInterval(wake.timeIntervalSince(onset) / 2.0)
            let midpointMinutes = Self.wallClockMinutesFromMidnight(for: midpoint, calendar: calendar)
            let morningDate = calendar.date(byAdding: .day, value: 1, to: night.nightDate) ?? wake
            if calendar.isDateInWeekend(morningDate) {
                weekendMidpoints.append(midpointMinutes)
            } else {
                weekdayMidpoints.append(midpointMinutes)
            }
        }

        let socialJetlag: Double?
        if !weekdayMidpoints.isEmpty,
           !weekendMidpoints.isEmpty,
           let weekdayMean = Self.circularMeanMinutesFromMidnight(weekdayMidpoints),
           let weekendMean = Self.circularMeanMinutesFromMidnight(weekendMidpoints) {
            socialJetlag = abs(Self.circularSignedDifferenceMinutes(weekendMean, from: weekdayMean))
        } else {
            socialJetlag = nil
        }

        return SleepConsistencyMetrics(
            averageBedtimeMinutesFromMidnight: averageBedtime,
            averageWakeMinutesFromMidnight: averageWake,
            bedtimeStdDevMinutes: bedtimeStdDev,
            socialJetlagMinutes: socialJetlag,
            observedNightCount: nights.count
        )
    }

    /// Computes a fixed-length (`windowDays`, e.g. 7 / 30 / 90) calendar-aligned sleep window
    /// directly from raw HealthKit samples.
    public func analyzeWindow(
        windowDays: Int,
        sleepPoints: [HealthDataPoint],
        heartRatePoints: [HealthDataPoint] = [],
        hrvPoints: [HealthDataPoint] = [],
        targetDuration: TimeInterval = defaultTargetSleepDuration,
        asOf: Date,
        calendar: Calendar = .current
    ) -> SleepWindowAnalytics {
        let nights = analyzeByNight(
            sleepPoints: sleepPoints,
            heartRatePoints: heartRatePoints,
            hrvPoints: hrvPoints,
            asOf: asOf,
            calendar: calendar
        )
        return analyzeWindow(
            windowDays: windowDays,
            nights: nights,
            targetDuration: targetDuration,
            asOf: asOf,
            calendar: calendar
        )
    }

    /// Computes a fixed-length (`windowDays`, e.g. 7 / 30 / 90) calendar-aligned sleep window
    /// from pre-analyzed night analytics, preserving missing calendar nights as `night == nil`.
    public func analyzeWindow(
        windowDays: Int,
        nights: [SleepNightAnalytics],
        targetDuration: TimeInterval = defaultTargetSleepDuration,
        asOf: Date,
        calendar: Calendar = .current
    ) -> SleepWindowAnalytics {
        let clampedWindowDays = max(1, windowDays)
        let sanitizedTarget = sanitizeTargetDuration(targetDuration)
        let anchorEndNight = Self.latestCompletedNightAnchor(asOf: asOf, calendar: calendar)
        let byNight = deduplicateNightsByAnchor(nights, calendar: calendar)

        let anchors = calendarNightAnchors(
            endingAt: anchorEndNight,
            count: clampedWindowDays,
            calendar: calendar
        )
        let slots = anchors.map { nightDate in
            SleepCalendarDaySlot(nightDate: nightDate, night: byNight[nightDate])
        }
        let observed = slots.compactMap(\.night)

        let observedCount = observed.count
        let missingCount = max(0, clampedWindowDays - observedCount)

        let averageTotalSleep: TimeInterval
        let averageDeep: TimeInterval
        let averageCore: TimeInterval
        let averageREM: TimeInterval
        let averageEfficiency: Double
        if observedCount > 0 {
            let divisor = Double(observedCount)
            averageTotalSleep = observed.reduce(0.0) { $0 + $1.totalSleepDuration } / divisor
            averageDeep = observed.reduce(0.0) { $0 + $1.deepDuration } / divisor
            averageCore = observed.reduce(0.0) { $0 + $1.coreDuration } / divisor
            averageREM = observed.reduce(0.0) { $0 + $1.remDuration } / divisor
            averageEfficiency = observed.reduce(0.0) { $0 + $1.sleepEfficiency } / divisor
        } else {
            averageTotalSleep = 0
            averageDeep = 0
            averageCore = 0
            averageREM = 0
            averageEfficiency = 0
        }

        let targetMetCount = observed.reduce(0) { count, night in
            count + (night.totalSleepDuration >= sanitizedTarget ? 1 : 0)
        }
        let debt = calendarDebt(
            nights: Array(byNight.values),
            targetDuration: sanitizedTarget,
            asOf: asOf,
            calendar: calendar
        )
        let consistency = consistencyMetrics(nights: observed, calendar: calendar)

        return SleepWindowAnalytics(
            windowDays: clampedWindowDays,
            anchorEndNight: anchorEndNight,
            calendarDays: slots,
            observedNights: observed,
            averageTotalSleep: averageTotalSleep,
            averageDeep: averageDeep,
            averageCore: averageCore,
            averageREM: averageREM,
            averageEfficiency: averageEfficiency,
            targetMetCount: targetMetCount,
            observedCount: observedCount,
            missingCount: missingCount,
            debt: debt,
            consistency: consistency
        )
    }

    // MARK: - Private Helpers

    private func sanitizeTargetDuration(_ targetDuration: TimeInterval) -> TimeInterval {
        guard targetDuration.isFinite, targetDuration >= 0 else {
            return Self.defaultTargetSleepDuration
        }
        return targetDuration
    }

    private func filteredSleepPoints(
        _ points: [HealthDataPoint],
        asOf: Date?
    ) -> [HealthDataPoint] {
        points.compactMap { point -> HealthDataPoint? in
            guard point.sampleType == .sleepAnalysis else { return nil }
            guard point.value.isFinite else { return nil }
            let clippedEnd: Date
            if let asOf {
                guard point.startDate < asOf else { return nil }
                clippedEnd = min(point.endDate, asOf)
            } else {
                clippedEnd = point.endDate
            }
            guard clippedEnd > point.startDate else { return nil }
            if clippedEnd == point.endDate {
                return point
            }
            return HealthDataPoint(
                id: point.id,
                sampleType: point.sampleType,
                startDate: point.startDate,
                endDate: clippedEnd,
                value: point.value,
                unit: point.unit,
                sleepStage: point.sleepStage,
                sourceName: point.sourceName
            )
        }
    }

    private func filteredPhysiologyPoints(
        _ points: [HealthDataPoint],
        expectedType: HealthSampleType,
        asOf: Date?
    ) -> [HealthDataPoint] {
        points.filter { point in
            guard point.sampleType == expectedType else { return false }
            guard point.value.isFinite, point.value > 0 else { return false }
            guard point.endDate >= point.startDate else { return false }
            if let asOf, point.startDate > asOf {
                return false
            }
            return true
        }
    }

    private func buildNightAnalytics(
        nightDate: Date,
        points: [HealthDataPoint],
        heartRatePoints: [HealthDataPoint],
        hrvPoints: [HealthDataPoint],
        calendar: Calendar
    ) -> SleepNightAnalytics? {
        func rawIntervals(matching predicate: (SleepStage?) -> Bool) -> [(start: Date, end: Date)] {
            points.compactMap { point in
                guard predicate(point.sleepStage), point.endDate > point.startDate else { return nil }
                return (start: point.startDate, end: point.endDate)
            }
        }

        // Precedence: explicit awake > deep > rem > core > unspecified (folded into core).
        let awakeMerged = SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .awake })
        let deepMerged = SleepArchitectureAnalyzer.subtractIntervals(
            from: SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .asleepDeep }),
            subtract: awakeMerged
        )
        let remMerged = SleepArchitectureAnalyzer.subtractIntervals(
            from: SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .asleepREM }),
            subtract: SleepArchitectureAnalyzer.mergeIntervals(awakeMerged + deepMerged)
        )
        let coreOnly = SleepArchitectureAnalyzer.subtractIntervals(
            from: SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .asleepCore }),
            subtract: SleepArchitectureAnalyzer.mergeIntervals(awakeMerged + deepMerged + remMerged)
        )
        let unspecifiedRemaining = SleepArchitectureAnalyzer.subtractIntervals(
            from: SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .asleepUnspecified }),
            subtract: SleepArchitectureAnalyzer.mergeIntervals(awakeMerged + deepMerged + remMerged + coreOnly)
        )
        let coreMerged = SleepArchitectureAnalyzer.mergeIntervals(coreOnly + unspecifiedRemaining)

        let inBedMerged = SleepArchitectureAnalyzer.mergeIntervals(rawIntervals { $0 == .inBed })

        let asleepSegments = (deepMerged + remMerged + coreMerged).sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        let episodes = Self.partitionSleepEpisodes(
            from: asleepSegments,
            inBedMerged: inBedMerged,
            awakeMerged: awakeMerged,
            calendar: calendar
        )
        guard let principalIndex = Self.selectPrincipalEpisodeIndex(from: episodes) else {
            return nil
        }
        let principalEpisode = episodes[principalIndex]
        let nextEpisodeStart: Date? = principalIndex + 1 < episodes.count ? episodes[principalIndex + 1].start : nil
        let sleepOnset = principalEpisode.start
        let finalWake = principalEpisode.end
        guard finalWake > sleepOnset else {
            return nil
        }

        let principalDeep = Self.clipIntervals(deepMerged, toStart: sleepOnset, end: finalWake)
        let principalREM = Self.clipIntervals(remMerged, toStart: sleepOnset, end: finalWake)
        let principalCore = Self.clipIntervals(coreMerged, toStart: sleepOnset, end: finalWake)

        // Only awake segments strictly within the principal episode [sleepOnset, finalWake] count as WASO.
        let wasoAwakeMerged = Self.clipIntervals(
            awakeMerged,
            toStart: sleepOnset,
            end: finalWake
        )

        let combinedIntervals = Self.buildCanonicalTimeline(
            deep: principalDeep,
            rem: principalREM,
            core: principalCore,
            awake: wasoAwakeMerged
        )

        let deepDuration = combinedIntervals
            .filter { $0.stage == .deep }
            .reduce(0.0) { $0 + $1.duration }
        let remDuration = combinedIntervals
            .filter { $0.stage == .rem }
            .reduce(0.0) { $0 + $1.duration }
        let coreDuration = combinedIntervals
            .filter { $0.stage == .core }
            .reduce(0.0) { $0 + $1.duration }
        let awakeDuration = combinedIntervals
            .filter { $0.stage == .awake }
            .reduce(0.0) { $0 + $1.duration }
        let totalSleepDuration = deepDuration + coreDuration + remDuration
        guard totalSleepDuration > 0 else { return nil }

        let sleepOnsetLatency = computeSleepOnsetLatency(
            points: points,
            sleepOnset: sleepOnset
        )
        let episodeBedStart = sleepOnsetLatency.map { sleepOnset.addingTimeInterval(-$0) } ?? sleepOnset
        let episodeBedEnd = Self.episodeBedEnd(
            inBedMerged: inBedMerged,
            sleepOnset: sleepOnset,
            finalWake: finalWake,
            nextEpisodeStart: nextEpisodeStart
        )
        let episodeOccupiedIntervals = SleepArchitectureAnalyzer.mergeIntervals(
            Self.clipIntervals(
                points.map { (start: $0.startDate, end: $0.endDate) },
                toStart: episodeBedStart,
                end: episodeBedEnd
            )
        )
        let inBedDuration = max(
            totalSleepDuration,
            SleepArchitectureAnalyzer.totalDuration(of: episodeOccupiedIntervals)
        )
        let sleepEfficiency = inBedDuration > 0
            ? min(1.0, max(0.0, totalSleepDuration / inBedDuration))
            : 0.0

        let bedtimeStart = episodeBedStart
        let wakeCount = combinedIntervals.filter { $0.stage == .awake }.count

        let nightHRValues = heartRatePoints
            .filter { $0.startDate >= sleepOnset && $0.endDate <= finalWake }
            .map(\.value)
        let minSleepHeartRate = nightHRValues.min()
        let avgSleepHeartRate: Double? = nightHRValues.isEmpty
            ? nil
            : nightHRValues.reduce(0.0, +) / Double(nightHRValues.count)

        let nightHRVValues = hrvPoints
            .filter { $0.startDate >= sleepOnset && $0.endDate <= finalWake }
            .map(\.value)
        let sleepHRV: Double? = nightHRVValues.isEmpty
            ? nil
            : nightHRVValues.reduce(0.0, +) / Double(nightHRVValues.count)

        return SleepNightAnalytics(
            nightDate: nightDate,
            bedtimeStart: bedtimeStart,
            sleepOnset: sleepOnset,
            finalWake: finalWake,
            intervals: combinedIntervals,
            deepDuration: deepDuration,
            coreDuration: coreDuration,
            remDuration: remDuration,
            awakeDuration: awakeDuration,
            totalSleepDuration: totalSleepDuration,
            inBedDuration: inBedDuration,
            sleepEfficiency: sleepEfficiency,
            sleepOnsetLatency: sleepOnsetLatency,
            wakeCount: wakeCount,
            minSleepHeartRate: minSleepHeartRate,
            avgSleepHeartRate: avgSleepHeartRate,
            sleepHRV: sleepHRV
        )
    }

    private func computeSleepOnsetLatency(
        points: [HealthDataPoint],
        sleepOnset: Date
    ) -> TimeInterval? {
        let rawInBed = points.compactMap { point -> (start: Date, end: Date)? in
            guard point.sleepStage == .inBed else { return nil }
            return (start: point.startDate, end: point.endDate)
        }
        guard !rawInBed.isEmpty else { return nil }
        let mergedInBed = SleepArchitectureAnalyzer.mergeIntervals(rawInBed)
        let matching = mergedInBed.filter { interval in
            interval.start <= sleepOnset
                && interval.end >= sleepOnset
        }
        guard let episodeInBed = matching.max(by: { $0.start < $1.start }) else {
            return nil
        }
        let latency = sleepOnset.timeIntervalSince(episodeInBed.start)
        guard latency >= 0, latency <= Self.maxSleepOnsetLatency else {
            return nil
        }
        return latency
    }

    /// Extends the episode's `inBed` end to include post-wake lying-in-bed (`inBed`) intervals
    /// that are continuous with `finalWake`, while excluding daytime awake gaps and any separate
    /// later nap episodes.
    private static func episodeBedEnd(
        inBedMerged: [(start: Date, end: Date)],
        sleepOnset: Date,
        finalWake: Date,
        nextEpisodeStart: Date?
    ) -> Date {
        let continuousTailEnd = inBedMerged
            .filter { interval in
                interval.start <= finalWake
                    && interval.end >= finalWake
                    && interval.end.timeIntervalSince(finalWake) <= maxSleepOnsetLatency
                    && (nextEpisodeStart.map { interval.end <= $0 } ?? true)
            }
            .map(\.end)
            .max()
        return max(finalWake, continuousTailEnd ?? finalWake)
    }

    /// Groups asleep segments into contiguous episodes. A gap `>= episodeSplitGap` splits into
    /// a new episode unless:
    /// 1. The entire gap is continuously bridged by a merged `inBed` interval (prolonged mid-night
    ///    awakening while staying in bed); OR
    /// 2. When no `inBed` covers the gap, explicit continuous `awake` samples bridge a gap `< 3h`
    ///    that resumes into overnight sleep (next segment starts before 09:00 local time, or lasts
    ///    `>= 2h` outside the afternoon 11:00–18:00 window), distinguishing mid-night awakenings
    ///    recorded without `inBed` from daytime out-of-bed awake periods before an afternoon nap.
    private static func partitionSleepEpisodes(
        from sortedAsleepSegments: [(start: Date, end: Date)],
        inBedMerged: [(start: Date, end: Date)],
        awakeMerged: [(start: Date, end: Date)],
        calendar: Calendar
    ) -> [(start: Date, end: Date, asleepDuration: TimeInterval)] {
        guard !sortedAsleepSegments.isEmpty else { return [] }
        let merged = SleepArchitectureAnalyzer.mergeIntervals(sortedAsleepSegments)
        guard let first = merged.first else { return [] }

        var episodes: [(start: Date, end: Date, asleepDuration: TimeInterval)] = []
        var currentStart = first.start
        var currentEnd = first.end
        var currentDuration = first.end.timeIntervalSince(first.start)

        for segment in merged.dropFirst() {
            let gap = segment.start.timeIntervalSince(currentEnd)
            let bridgedByInBed = inBedMerged.contains { interval in
                interval.start <= currentEnd && interval.end >= segment.start
            }
            let bridgedByOvernightAwake: Bool
            if !bridgedByInBed && gap < (3 * 3_600) {
                let coveredByAwake = awakeMerged.contains { interval in
                    interval.start <= currentEnd && interval.end >= segment.start
                }
                if coveredByAwake {
                    let nextHour = calendar.component(.hour, from: segment.start)
                    let nextDuration = segment.end.timeIntervalSince(segment.start)
                    let isEarlyMorningReturn = nextHour < 9
                    let isSubstantialNonAfternoonSleep = nextDuration >= (2 * 3_600) && !(11..<18).contains(nextHour)
                    bridgedByOvernightAwake = isEarlyMorningReturn || isSubstantialNonAfternoonSleep
                } else {
                    bridgedByOvernightAwake = false
                }
            } else {
                bridgedByOvernightAwake = false
            }
            if gap >= episodeSplitGap && !bridgedByInBed && !bridgedByOvernightAwake {
                episodes.append((start: currentStart, end: currentEnd, asleepDuration: currentDuration))
                currentStart = segment.start
                currentEnd = segment.end
                currentDuration = segment.end.timeIntervalSince(segment.start)
            } else {
                currentEnd = max(currentEnd, segment.end)
                currentDuration += segment.end.timeIntervalSince(segment.start)
            }
        }
        episodes.append((start: currentStart, end: currentEnd, asleepDuration: currentDuration))
        return episodes
    }

    /// Selects the episode with the greatest total asleep duration (tie-breaking on earliest start).
    private static func selectPrincipalEpisodeIndex(
        from episodes: [(start: Date, end: Date, asleepDuration: TimeInterval)]
    ) -> Int? {
        guard !episodes.isEmpty else { return nil }
        return episodes.indices.max { lhsIndex, rhsIndex in
            let lhs = episodes[lhsIndex]
            let rhs = episodes[rhsIndex]
            if abs(lhs.asleepDuration - rhs.asleepDuration) > 1e-6 {
                return lhs.asleepDuration < rhs.asleepDuration
            }
            return lhs.start > rhs.start
        }
    }

    private func deduplicateNightsByAnchor(
        _ nights: [SleepNightAnalytics],
        calendar: Calendar
    ) -> [Date: SleepNightAnalytics] {
        var byNight: [Date: SleepNightAnalytics] = [:]
        for night in nights {
            let anchor = calendar.startOfDay(for: night.nightDate)
            if let existing = byNight[anchor] {
                if night.totalSleepDuration >= existing.totalSleepDuration {
                    byNight[anchor] = night
                }
            } else {
                byNight[anchor] = night
            }
        }
        return byNight
    }

    private func calendarNightAnchors(
        endingAt anchorEndNight: Date,
        count: Int,
        calendar: Calendar
    ) -> [Date] {
        guard count > 0 else { return [] }
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: anchorEndNight) else {
                return nil
            }
            return calendar.startOfDay(for: date)
        }
    }

    private static func clipIntervals(
        _ intervals: [(start: Date, end: Date)],
        toStart lowerBound: Date,
        end upperBound: Date
    ) -> [(start: Date, end: Date)] {
        guard upperBound > lowerBound else { return [] }
        let clipped = intervals.compactMap { segment -> (start: Date, end: Date)? in
            let clippedStart = max(segment.start, lowerBound)
            let clippedEnd = min(segment.end, upperBound)
            guard clippedEnd > clippedStart else { return nil }
            return (start: clippedStart, end: clippedEnd)
        }
        return SleepArchitectureAnalyzer.mergeIntervals(clipped)
    }

    private static func buildCanonicalTimeline(
        deep: [(start: Date, end: Date)],
        rem: [(start: Date, end: Date)],
        core: [(start: Date, end: Date)],
        awake: [(start: Date, end: Date)]
    ) -> [SleepStageInterval] {
        var raw: [(start: Date, end: Date, stage: SleepStageKind)] = []
        raw.reserveCapacity(deep.count + rem.count + core.count + awake.count)
        for segment in deep { raw.append((segment.start, segment.end, .deep)) }
        for segment in rem { raw.append((segment.start, segment.end, .rem)) }
        for segment in core { raw.append((segment.start, segment.end, .core)) }
        for segment in awake { raw.append((segment.start, segment.end, .awake)) }

        raw.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }

        var merged: [(start: Date, end: Date, stage: SleepStageKind)] = []
        for segment in raw {
            guard segment.end > segment.start else { continue }
            if let last = merged.last,
               last.stage == segment.stage,
               segment.start <= last.end {
                merged[merged.count - 1].end = max(last.end, segment.end)
            } else {
                merged.append(segment)
            }
        }

        return merged.map { SleepStageInterval(startDate: $0.start, endDate: $0.end, stage: $0.stage) }
    }

    private static func wallClockMinutesFromMidnight(
        for date: Date,
        calendar: Calendar
    ) -> Double {
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hours = Double(components.hour ?? 0)
        let minutes = Double(components.minute ?? 0)
        let seconds = Double(components.second ?? 0)
        return hours * 60.0 + minutes + seconds / 60.0
    }

    private static func circularMeanMinutesFromMidnight(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        var sumSin = 0.0
        var sumCos = 0.0
        for value in values {
            let radians = (value / minutesPerDay) * (2.0 * .pi)
            sumSin += sin(radians)
            sumCos += cos(radians)
        }
        let meanSin = sumSin / Double(values.count)
        let meanCos = sumCos / Double(values.count)
        guard hypot(meanSin, meanCos) > 1e-9 else { return nil }

        let meanRadians = atan2(meanSin, meanCos)
        var minutes = (meanRadians / (2.0 * .pi)) * minutesPerDay
        if minutes >= halfDayMinutes {
            minutes -= minutesPerDay
        } else if minutes < -halfDayMinutes {
            minutes += minutesPerDay
        }
        return abs(minutes) < 1e-9 ? 0.0 : minutes
    }

    private static func circularSignedDifferenceMinutes(
        _ value: Double,
        from reference: Double
    ) -> Double {
        var diff = (value - reference).truncatingRemainder(dividingBy: minutesPerDay)
        if diff >= halfDayMinutes {
            diff -= minutesPerDay
        } else if diff < -halfDayMinutes {
            diff += minutesPerDay
        }
        return diff
    }
}
