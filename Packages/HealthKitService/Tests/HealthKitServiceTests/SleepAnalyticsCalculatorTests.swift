import Foundation
import Testing
@testable import HealthKitService

@Suite("SleepAnalyticsCalculator Tests")
struct SleepAnalyticsCalculatorTests {
    private let calculator = SleepAnalyticsCalculator()

    private func makeCalendar(identifier: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? TimeZone.gmt
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int = 0,
        second: Int = 0,
        calendar: Calendar
    ) -> Date {
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func sleepPoint(
        start: Date,
        end: Date,
        stage: SleepStage,
        value: Double = 1,
        sourceName: String? = "Apple Watch"
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: UUID(),
            sampleType: .sleepAnalysis,
            startDate: start,
            endDate: end,
            value: value,
            unit: "stage",
            sleepStage: stage,
            sourceName: sourceName
        )
    }

    private func hrPoint(
        at date: Date,
        bpm: Double,
        duration: TimeInterval = 0
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: UUID(),
            sampleType: .heartRate,
            startDate: date,
            endDate: date.addingTimeInterval(duration),
            value: bpm,
            unit: "count/min",
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
    }

    private func hrvPoint(
        at date: Date,
        milliseconds: Double,
        duration: TimeInterval = 60
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: UUID(),
            sampleType: .heartRateVariabilitySDNN,
            startDate: date,
            endDate: date.addingTimeInterval(duration),
            value: milliseconds,
            unit: "ms",
            sleepStage: nil,
            sourceName: "Apple Watch"
        )
    }

    @Test("Multi-source overlaps deduplicate with strict conservation between intervals and durations")
    func overlapDeduplicationAndConservation() throws {
        let calendar = makeCalendar()
        let start = makeDate(year: 2026, month: 6, day: 10, hour: 23, minute: 0, calendar: calendar)

        // Overlapping multi-source samples:
        // 23:00-01:00 core (source A)
        // 23:30-00:30 deep (source B) -> beats core
        // 00:15-00:30 awake (source A) -> beats deep (explicit awake priority)
        // 01:00-02:00 rem (source A)
        // 01:30-02:30 unspecified (source B) -> 01:30-02:00 loses to rem; 02:00-02:30 folds into core
        // 02:30-03:00 core (source A) -> adjacent to 02:00-02:30 core, should merge into single 02:00-03:00 core
        let points = [
            sleepPoint(start: start, end: start.addingTimeInterval(7_200), stage: .asleepCore, sourceName: "Watch"),
            sleepPoint(start: start.addingTimeInterval(1_800), end: start.addingTimeInterval(5_400), stage: .asleepDeep, sourceName: "Ring"),
            sleepPoint(start: start.addingTimeInterval(4_500), end: start.addingTimeInterval(5_400), stage: .awake, sourceName: "Watch"),
            sleepPoint(start: start.addingTimeInterval(7_200), end: start.addingTimeInterval(10_800), stage: .asleepREM, sourceName: "Watch"),
            sleepPoint(start: start.addingTimeInterval(9_000), end: start.addingTimeInterval(12_600), stage: .asleepUnspecified, sourceName: "Phone"),
            sleepPoint(start: start.addingTimeInterval(12_600), end: start.addingTimeInterval(14_400), stage: .asleepCore, sourceName: "Watch")
        ]

        let night = try #require(calculator.analyzeLatestNight(sleepPoints: points, calendar: calendar))

        // Expected deduplicated breakdown:
        // 23:00-23:30 core (1800s)
        // 23:30-00:15 deep (2700s)
        // 00:15-00:30 awake (900s)
        // 00:30-01:00 core (1800s)
        // 01:00-02:00 rem (3600s)
        // 02:00-03:00 core (3600s, merged from unspecified + core)
        #expect(abs(night.deepDuration - 2_700) < 1e-6)
        #expect(abs(night.remDuration - 3_600) < 1e-6)
        #expect(abs(night.coreDuration - 7_200) < 1e-6)
        #expect(abs(night.awakeDuration - 900) < 1e-6)
        #expect(abs(night.totalSleepDuration - (night.deepDuration + night.coreDuration + night.remDuration)) < 1e-6)
        #expect(abs(night.totalSleepDuration - 13_500) < 1e-6)

        let nonAwakeSum = night.intervals.filter { $0.stage != .awake }.reduce(0.0) { $0 + $1.duration }
        let awakeSum = night.intervals.filter { $0.stage == .awake }.reduce(0.0) { $0 + $1.duration }
        #expect(abs(nonAwakeSum - night.totalSleepDuration) < 1e-6)
        #expect(abs(awakeSum - night.awakeDuration) < 1e-6)

        // Intervals are sorted, non-overlapping, and adjacent same-stage merged (6 segments total).
        #expect(night.intervals.count == 6)
        for index in 1..<night.intervals.count {
            let previous = night.intervals[index - 1]
            let current = night.intervals[index]
            #expect(previous.endDate <= current.startDate)
            if previous.endDate == current.startDate {
                #expect(previous.stage != current.stage)
            }
        }
    }

    @Test("WASO excludes pre-sleep latency and post-wake rest, counting only mid-sleep awakenings")
    func wasoBoundariesAndSleepOnsetLatency() throws {
        let calendar = makeCalendar()
        let bedStart = makeDate(year: 2026, month: 6, day: 11, hour: 22, minute: 40, calendar: calendar)
        let sleepOnset = makeDate(year: 2026, month: 6, day: 11, hour: 23, minute: 0, calendar: calendar)
        let midWakeStart = makeDate(year: 2026, month: 6, day: 12, hour: 2, minute: 0, calendar: calendar)
        let midWakeEnd = makeDate(year: 2026, month: 6, day: 12, hour: 2, minute: 15, calendar: calendar)
        let finalWake = makeDate(year: 2026, month: 6, day: 12, hour: 6, minute: 30, calendar: calendar)
        let bedEnd = makeDate(year: 2026, month: 6, day: 12, hour: 7, minute: 0, calendar: calendar)

        let points = [
            sleepPoint(start: bedStart, end: bedEnd, stage: .inBed),
            sleepPoint(start: bedStart, end: sleepOnset, stage: .awake), // pre-sleep awake
            sleepPoint(start: sleepOnset, end: midWakeStart, stage: .asleepCore),
            sleepPoint(start: midWakeStart, end: midWakeEnd, stage: .awake), // true WASO
            sleepPoint(start: midWakeEnd, end: finalWake, stage: .asleepDeep),
            sleepPoint(start: finalWake, end: bedEnd, stage: .awake) // post-wake awake in bed
        ]

        let night = try #require(calculator.analyzeLatestNight(sleepPoints: points, calendar: calendar))

        #expect(night.bedtimeStart == bedStart)
        #expect(night.sleepOnset == sleepOnset)
        #expect(night.finalWake == finalWake)
        #expect(night.wakeCount == 1)
        #expect(abs(night.awakeDuration - 900) < 1e-6)
        #expect(abs((night.sleepOnsetLatency ?? -1) - 1_200) < 1e-6)
        #expect(night.inBedDuration >= night.totalSleepDuration)
        #expect(abs(night.inBedDuration - bedEnd.timeIntervalSince(bedStart)) < 1e-6)
        #expect(abs(night.sleepEfficiency - (night.totalSleepDuration / night.inBedDuration)) < 1e-6)
    }

    @Test("Missing inBed/HR/HRV return nil and daytime HR/HRV outside sleep window are excluded")
    func nilPreservationAndPhysiologyWindowFiltering() throws {
        let calendar = makeCalendar()
        let sleepOnset = makeDate(year: 2026, month: 6, day: 12, hour: 23, minute: 0, calendar: calendar)
        let finalWake = makeDate(year: 2026, month: 6, day: 13, hour: 6, minute: 0, calendar: calendar)

        let sleepOnly = [
            sleepPoint(start: sleepOnset, end: finalWake, stage: .asleepCore)
        ]

        // Without inBed, HR, or HRV samples -> all optional metrics must be nil (never 0).
        let bareNight = try #require(calculator.analyzeLatestNight(sleepPoints: sleepOnly, calendar: calendar))
        #expect(bareNight.sleepOnsetLatency == nil)
        #expect(bareNight.minSleepHeartRate == nil)
        #expect(bareNight.avgSleepHeartRate == nil)
        #expect(bareNight.sleepHRV == nil)

        // With mixed daytime + nocturnal HR/HRV and invalid values (NaN / <=0).
        let hrSamples = [
            hrPoint(at: sleepOnset.addingTimeInterval(-1_800), bpm: 92), // daytime before sleep
            hrPoint(at: sleepOnset.addingTimeInterval(3_600), bpm: 50),  // inside sleep
            hrPoint(at: sleepOnset.addingTimeInterval(7_200), bpm: 58),  // inside sleep
            hrPoint(at: sleepOnset.addingTimeInterval(9_000), bpm: .nan),
            hrPoint(at: sleepOnset.addingTimeInterval(9_600), bpm: -10),
            hrPoint(at: finalWake.addingTimeInterval(600), bpm: 88)      // daytime after wake
        ]
        let hrvSamples = [
            hrvPoint(at: sleepOnset.addingTimeInterval(-3_600), milliseconds: 30), // daytime before sleep
            hrvPoint(at: sleepOnset.addingTimeInterval(7_200), milliseconds: 64),  // inside sleep
            hrvPoint(at: sleepOnset.addingTimeInterval(14_400), milliseconds: 76), // inside sleep
            hrvPoint(at: sleepOnset.addingTimeInterval(15_000), milliseconds: .infinity),
            hrvPoint(at: finalWake.addingTimeInterval(3_600), milliseconds: 25)    // daytime after wake
        ]

        let enrichedNight = try #require(
            calculator.analyzeLatestNight(
                sleepPoints: sleepOnly,
                heartRatePoints: hrSamples,
                hrvPoints: hrvSamples,
                calendar: calendar
            )
        )
        #expect(enrichedNight.sleepOnsetLatency == nil)
        #expect(enrichedNight.minSleepHeartRate == 50)
        #expect(abs((enrichedNight.avgSleepHeartRate ?? 0) - 54) < 1e-6)
        #expect(abs((enrichedNight.sleepHRV ?? 0) - 70) < 1e-6)
    }

    @Test("Cross-midnight circular mean bedtime, standard deviation, and weekend social jetlag")
    func circularMeanAndSocialJetlag() throws {
        let calendar = makeCalendar()

        // Night 1 (Thu night -> Fri morning, weekday): 23:30 - 06:30 (midpoint 03:00)
        let thuOnset = makeDate(year: 2026, month: 6, day: 11, hour: 23, minute: 30, calendar: calendar)
        let friWake = makeDate(year: 2026, month: 6, day: 12, hour: 6, minute: 30, calendar: calendar)

        // Night 2 (Fri night -> Sat morning, weekend): 00:30 - 08:30 (midpoint 04:30)
        let friOnset = makeDate(year: 2026, month: 6, day: 13, hour: 0, minute: 30, calendar: calendar)
        let satWake = makeDate(year: 2026, month: 6, day: 13, hour: 8, minute: 30, calendar: calendar)

        let points = [
            sleepPoint(start: thuOnset, end: friWake, stage: .asleepCore),
            sleepPoint(start: friOnset, end: satWake, stage: .asleepCore)
        ]
        let nights = calculator.analyzeByNight(sleepPoints: points, calendar: calendar)
        #expect(nights.count == 2)

        let consistency = calculator.consistencyMetrics(nights: nights, calendar: calendar)
        #expect(consistency.observedNightCount == 2)

        // 23:30 (-30 min) and 00:30 (+30 min) -> circular mean = 00:00 (0 min), std dev = 30 min.
        let avgBedtime = try #require(consistency.averageBedtimeMinutesFromMidnight)
        #expect(abs(avgBedtime - 0.0) < 1.0)

        let stdDev = try #require(consistency.bedtimeStdDevMinutes)
        #expect(abs(stdDev - 30.0) < 0.5)

        // Wake times 06:30 (390) and 08:30 (510) -> mean 07:30 (450).
        let avgWake = try #require(consistency.averageWakeMinutesFromMidnight)
        #expect(abs(avgWake - 450.0) < 1.0)

        // Weekday midpoint 03:00 vs weekend midpoint 04:30 -> social jetlag = 90 min.
        let jetlag = try #require(consistency.socialJetlagMinutes)
        #expect(abs(jetlag - 90.0) < 1.0)

        // Single-night input -> std dev and social jetlag must be nil.
        let singleNightConsistency = calculator.consistencyMetrics(nights: [nights[0]], calendar: calendar)
        #expect(singleNightConsistency.bedtimeStdDevMinutes == nil)
        #expect(singleNightConsistency.socialJetlagMinutes == nil)
    }

    @Test("DST spring-forward (23h day) and fall-back (25h day) preserve exact durations and wall-clock times")
    func dstTransitionNights() throws {
        let calendar = makeCalendar(identifier: "America/New_York")

        // Spring forward: 2026-03-08 02:00 jumps to 03:00 -> 23:00 to 07:00 wall clock is 7 elapsed hours.
        let springOnset = makeDate(year: 2026, month: 3, day: 7, hour: 23, minute: 0, calendar: calendar)
        let springWake = makeDate(year: 2026, month: 3, day: 8, hour: 7, minute: 0, calendar: calendar)
        let springNight = try #require(
            calculator.analyzeLatestNight(
                sleepPoints: [sleepPoint(start: springOnset, end: springWake, stage: .asleepCore)],
                calendar: calendar
            )
        )
        #expect(abs(springNight.totalSleepDuration - 7 * 3_600) < 1e-6)
        let springConsistency = calculator.consistencyMetrics(nights: [springNight], calendar: calendar)
        #expect(abs((springConsistency.averageBedtimeMinutesFromMidnight ?? 999) - (-60.0)) < 1.0)
        #expect(abs((springConsistency.averageWakeMinutesFromMidnight ?? 999) - 420.0) < 1.0)

        // Fall back: 2026-11-01 02:00 repeats -> 23:00 to 07:00 wall clock is 9 elapsed hours.
        let fallOnset = makeDate(year: 2026, month: 10, day: 31, hour: 23, minute: 0, calendar: calendar)
        let fallWake = makeDate(year: 2026, month: 11, day: 1, hour: 7, minute: 0, calendar: calendar)
        let fallNight = try #require(
            calculator.analyzeLatestNight(
                sleepPoints: [sleepPoint(start: fallOnset, end: fallWake, stage: .asleepCore)],
                calendar: calendar
            )
        )
        #expect(abs(fallNight.totalSleepDuration - 9 * 3_600) < 1e-6)
        let fallConsistency = calculator.consistencyMetrics(nights: [fallNight], calendar: calendar)
        #expect(abs((fallConsistency.averageBedtimeMinutesFromMidnight ?? 999) - (-60.0)) < 1.0)
        #expect(abs((fallConsistency.averageWakeMinutesFromMidnight ?? 999) - 420.0) < 1.0)
    }

    @Test("Calendar-anchored sleep debt counts recent missing nights without re-anchoring backward")
    func calendarDebtMissingRecentNights() {
        let calendar = makeCalendar()
        // asOf = June 15 10:00 -> latest completed night anchor is June 14.
        // Trailing 7d nights: June 8, 9, 10, 11, 12, 13, 14.
        // Leave June 13 and June 14 missing (last 2 nights unrecorded).
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 10, minute: 0, calendar: calendar)
        var points: [HealthDataPoint] = []
        for day in 8...12 {
            let onset = makeDate(year: 2026, month: 6, day: day, hour: 23, minute: 0, calendar: calendar)
            // 6.5h sleep vs 7.5h target -> 1h debt per observed night.
            points.append(sleepPoint(start: onset, end: onset.addingTimeInterval(6.5 * 3_600), stage: .asleepCore))
        }

        let nights = calculator.analyzeByNight(sleepPoints: points, asOf: asOf, calendar: calendar)
        let debt = calculator.calendarDebt(nights: nights, asOf: asOf, calendar: calendar)

        #expect(debt.isAvailable == true)
        #expect(abs(debt.targetDuration - 7.5 * 3_600) < 1e-6)
        #expect(debt.observedNightCount7d == 5)
        #expect(debt.missingNightCount7d == 2)
        #expect(abs(debt.sevenDayDebt - 5 * 3_600) < 1e-6)
        #expect(debt.observedNightCount14d == 5)
        #expect(debt.missingNightCount14d == 9)
        #expect(abs(debt.fourteenDayDebt - 5 * 3_600) < 1e-6)
    }

    @Test("7D, 30D, and 90D windows emit exact calendar slot lengths preserving missing gaps")
    func calendarWindowsPreserveExactLengthAndMissingHoles() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 20, hour: 9, minute: 0, calendar: calendar)

        // Record 4 nights inside the trailing 7 days (June 13..19): June 13, 15, 16, 18.
        let recordedDays = [13, 15, 16, 18]
        let points = recordedDays.map { day -> HealthDataPoint in
            let onset = makeDate(year: 2026, month: 6, day: day, hour: 23, minute: 0, calendar: calendar)
            let duration: TimeInterval = (day == 15 || day == 18) ? 8 * 3_600 : 7 * 3_600
            return sleepPoint(start: onset, end: onset.addingTimeInterval(duration), stage: .asleepCore)
        }

        let window7 = calculator.analyzeWindow(windowDays: 7, sleepPoints: points, asOf: asOf, calendar: calendar)
        let window30 = calculator.analyzeWindow(windowDays: 30, sleepPoints: points, asOf: asOf, calendar: calendar)
        let window90 = calculator.analyzeWindow(windowDays: 90, sleepPoints: points, asOf: asOf, calendar: calendar)

        #expect(window7.calendarDays.count == 7)
        #expect(window7.observedCount == 4)
        #expect(window7.missingCount == 3)
        #expect(window7.calendarDays.filter { $0.night == nil }.count == 3)
        #expect(window7.targetMetCount == 2)
        #expect(abs(window7.averageTotalSleep - 7.5 * 3_600) < 1e-6)

        #expect(window30.calendarDays.count == 30)
        #expect(window30.observedCount == 4)
        #expect(window30.missingCount == 26)

        #expect(window90.calendarDays.count == 90)
        #expect(window90.observedCount == 4)
        #expect(window90.missingCount == 86)
    }

    @Test("Empty input, future samples, invalid intervals, and non-finite values are handled safely")
    func defensiveEdgeCases() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 20, hour: 12, minute: 0, calendar: calendar)

        // Empty input
        let emptyWindow = calculator.analyzeWindow(windowDays: 7, sleepPoints: [], asOf: asOf, calendar: calendar)
        #expect(emptyWindow.calendarDays.count == 7)
        #expect(emptyWindow.observedCount == 0)
        #expect(emptyWindow.missingCount == 7)
        #expect(emptyWindow.debt.isAvailable == false)
        #expect(emptyWindow.debt.missingNightCount7d == 7)
        #expect(emptyWindow.debt.missingNightCount14d == 14)
        #expect(emptyWindow.consistency.observedNightCount == 0)
        #expect(emptyWindow.consistency.averageBedtimeMinutesFromMidnight == nil)

        // Future sample, inverted interval, zero-length interval, NaN/Inf value
        let validStart = makeDate(year: 2026, month: 6, day: 19, hour: 23, minute: 0, calendar: calendar)
        let badPoints = [
            sleepPoint(start: asOf.addingTimeInterval(3_600), end: asOf.addingTimeInterval(7_200), stage: .asleepCore),
            sleepPoint(start: validStart, end: validStart.addingTimeInterval(-600), stage: .asleepCore),
            sleepPoint(start: validStart, end: validStart, stage: .asleepCore),
            sleepPoint(start: validStart, end: validStart.addingTimeInterval(3_600), stage: .asleepDeep, value: .nan),
            sleepPoint(start: validStart, end: validStart.addingTimeInterval(3_600), stage: .asleepREM, value: .infinity)
        ]
        let badNights = calculator.analyzeByNight(sleepPoints: badPoints, asOf: asOf, calendar: calendar)
        #expect(badNights.isEmpty)
    }

    @Test("Principal overnight episode excludes afternoon nap from WASO and daytime HR/HRV")
    func principalEpisodeExcludesAfternoonNap() {
        let calendar = makeCalendar()
        let onset = makeDate(year: 2026, month: 6, day: 19, hour: 23, minute: 0, calendar: calendar)
        let wake = makeDate(year: 2026, month: 6, day: 20, hour: 7, minute: 0, calendar: calendar)
        let daytimeAwakeStart = makeDate(year: 2026, month: 6, day: 20, hour: 9, minute: 0, calendar: calendar)
        let daytimeAwakeEnd = makeDate(year: 2026, month: 6, day: 20, hour: 10, minute: 0, calendar: calendar)
        let napStart = makeDate(year: 2026, month: 6, day: 20, hour: 13, minute: 30, calendar: calendar)
        let napEnd = makeDate(year: 2026, month: 6, day: 20, hour: 14, minute: 15, calendar: calendar)

        let sleepPoints = [
            sleepPoint(start: onset, end: wake, stage: .asleepCore),
            sleepPoint(start: daytimeAwakeStart, end: daytimeAwakeEnd, stage: .awake),
            sleepPoint(start: napStart, end: napEnd, stage: .asleepCore)
        ]
        let hrPoints = [
            hrPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 2, minute: 0, calendar: calendar),
                bpm: 52
            ),
            hrPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 11, minute: 0, calendar: calendar),
                bpm: 145
            )
        ]
        let hrvPoints = [
            hrvPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 3, minute: 0, calendar: calendar),
                milliseconds: 68
            ),
            hrvPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 11, minute: 30, calendar: calendar),
                milliseconds: 20
            )
        ]

        let nights = calculator.analyzeByNight(
            sleepPoints: sleepPoints,
            heartRatePoints: hrPoints,
            hrvPoints: hrvPoints,
            asOf: makeDate(year: 2026, month: 6, day: 20, hour: 16, minute: 0, calendar: calendar),
            calendar: calendar
        )
        #expect(nights.count == 1)
        guard let night = nights.first else { return }

        #expect(night.sleepOnset == onset)
        #expect(night.finalWake == wake)
        #expect(abs(night.totalSleepDuration - 8 * 3_600) < 1e-6)
        #expect(abs(night.awakeDuration) < 1e-6)
        #expect(night.wakeCount == 0)
        #expect(night.minSleepHeartRate == 52)
        #expect(night.avgSleepHeartRate == 52)
        #expect(night.sleepHRV == 68)
    }

    @Test("Sleep onset latency allows zero when inBed starts at sleepOnset and ignores disconnected earlier inBed")
    func onsetLatencyZeroAndDisconnectedInBed() {
        let calendar = makeCalendar()
        let onset = makeDate(year: 2026, month: 6, day: 19, hour: 23, minute: 0, calendar: calendar)
        let wake = makeDate(year: 2026, month: 6, day: 20, hour: 7, minute: 0, calendar: calendar)

        // Case 1: inBed starts exactly at sleepOnset -> 0s latency
        let zeroLatencyPoints = [
            sleepPoint(start: onset, end: wake, stage: .inBed),
            sleepPoint(start: onset, end: wake, stage: .asleepCore)
        ]
        let zeroNight = calculator.analyzeLatestNight(
            sleepPoints: zeroLatencyPoints,
            asOf: wake.addingTimeInterval(3_600),
            calendar: calendar
        )
        #expect(zeroNight?.sleepOnsetLatency == 0)

        // Case 2: disconnected earlier inBed (21:00-21:30) does not reach sleepOnset (23:00) -> nil latency
        let earlyInBedStart = makeDate(year: 2026, month: 6, day: 19, hour: 21, minute: 0, calendar: calendar)
        let earlyInBedEnd = makeDate(year: 2026, month: 6, day: 19, hour: 21, minute: 30, calendar: calendar)
        let disconnectedPoints = [
            sleepPoint(start: earlyInBedStart, end: earlyInBedEnd, stage: .inBed),
            sleepPoint(start: onset, end: wake, stage: .asleepCore)
        ]
        let disconnectedNight = calculator.analyzeLatestNight(
            sleepPoints: disconnectedPoints,
            asOf: wake.addingTimeInterval(3_600),
            calendar: calendar
        )
        #expect(disconnectedNight?.sleepOnsetLatency == nil)

        // Case 3: inBed ending 30s before sleepOnset is disconnected and must return nil
        let nearMissInBedStart = onset.addingTimeInterval(-15 * 60)
        let nearMissInBedEnd = onset.addingTimeInterval(-30)
        let nearMissPoints = [
            sleepPoint(start: nearMissInBedStart, end: nearMissInBedEnd, stage: .inBed),
            sleepPoint(start: onset, end: wake, stage: .asleepCore)
        ]
        let nearMissNight = calculator.analyzeLatestNight(
            sleepPoints: nearMissPoints,
            asOf: wake.addingTimeInterval(3_600),
            calendar: calendar
        )
        #expect(nearMissNight?.sleepOnsetLatency == nil)
    }

    @Test("Late-riser principal sleep (03:00-11:15) excludes 13:30 afternoon nap separated by 2h15m")
    func lateRiserPrincipalEpisodeExcludesShortGapNap() {
        let calendar = makeCalendar()
        let onset = makeDate(year: 2026, month: 6, day: 20, hour: 3, minute: 0, calendar: calendar)
        let wake = makeDate(year: 2026, month: 6, day: 20, hour: 11, minute: 15, calendar: calendar)
        let napStart = makeDate(year: 2026, month: 6, day: 20, hour: 13, minute: 30, calendar: calendar)
        let napEnd = makeDate(year: 2026, month: 6, day: 20, hour: 14, minute: 15, calendar: calendar)

        let sleepPoints = [
            sleepPoint(start: onset, end: wake, stage: .asleepCore),
            sleepPoint(start: wake, end: napStart, stage: .awake),
            sleepPoint(start: napStart, end: napEnd, stage: .asleepCore)
        ]
        let hrPoints = [
            hrPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 6, minute: 0, calendar: calendar),
                bpm: 50
            ),
            hrPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 12, minute: 15, calendar: calendar),
                bpm: 115
            )
        ]
        let hrvPoints = [
            hrvPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 6, minute: 0, calendar: calendar),
                milliseconds: 72
            ),
            hrvPoint(
                at: makeDate(year: 2026, month: 6, day: 20, hour: 12, minute: 15, calendar: calendar),
                milliseconds: 18
            )
        ]

        let nights = calculator.analyzeByNight(
            sleepPoints: sleepPoints,
            heartRatePoints: hrPoints,
            hrvPoints: hrvPoints,
            asOf: makeDate(year: 2026, month: 6, day: 20, hour: 16, minute: 0, calendar: calendar),
            calendar: calendar
        )
        #expect(nights.count == 1)
        guard let night = nights.first else { return }
        #expect(night.sleepOnset == onset)
        #expect(night.finalWake == wake)
        #expect(abs(night.totalSleepDuration - (8.25 * 3_600)) < 1e-6)
        #expect(abs(night.inBedDuration - (8.25 * 3_600)) < 1e-6)
        #expect(abs(night.sleepEfficiency - 1.0) < 1e-6)
        #expect(abs(night.awakeDuration) < 1e-6)
        #expect(night.wakeCount == 0)
        #expect(night.minSleepHeartRate == 50)
        #expect(night.sleepHRV == 72)
    }

    @Test("Continuous inBed bridges prolonged 2h mid-night awakening into single principal episode")
    func continuousInBedBridgesProlongedMidNightAwakening() {
        let calendar = makeCalendar()
        let bedStart = makeDate(year: 2026, month: 6, day: 19, hour: 22, minute: 30, calendar: calendar)
        let sleep1Start = makeDate(year: 2026, month: 6, day: 19, hour: 23, minute: 0, calendar: calendar)
        let sleep1End = makeDate(year: 2026, month: 6, day: 20, hour: 2, minute: 0, calendar: calendar)
        let sleep2Start = makeDate(year: 2026, month: 6, day: 20, hour: 4, minute: 0, calendar: calendar)
        let sleep2End = makeDate(year: 2026, month: 6, day: 20, hour: 7, minute: 0, calendar: calendar)

        let sleepPoints = [
            sleepPoint(start: bedStart, end: sleep2End, stage: .inBed),
            sleepPoint(start: sleep1Start, end: sleep1End, stage: .asleepCore),
            sleepPoint(start: sleep1End, end: sleep2Start, stage: .awake),
            sleepPoint(start: sleep2Start, end: sleep2End, stage: .asleepDeep)
        ]

        let nights = calculator.analyzeByNight(
            sleepPoints: sleepPoints,
            asOf: makeDate(year: 2026, month: 6, day: 20, hour: 10, minute: 0, calendar: calendar),
            calendar: calendar
        )
        #expect(nights.count == 1)
        guard let night = nights.first else { return }
        #expect(night.sleepOnset == sleep1Start)
        #expect(night.finalWake == sleep2End)
        #expect(abs(night.totalSleepDuration - (6 * 3_600)) < 1e-6)
        #expect(abs(night.awakeDuration - (2 * 3_600)) < 1e-6)
        #expect(night.wakeCount == 1)
        #expect(abs(night.inBedDuration - (8.5 * 3_600)) < 1e-6)
        #expect(abs((night.sleepOnsetLatency ?? -1) - (30 * 60)) < 1e-6)
    }

    @Test("Explicit continuous awake without inBed bridges prolonged 2h mid-night awakening into single episode")
    func continuousAwakeWithoutInBedBridgesProlongedMidNightAwakening() {
        let calendar = makeCalendar()
        let sleep1Start = makeDate(year: 2026, month: 6, day: 19, hour: 23, minute: 0, calendar: calendar)
        let sleep1End = makeDate(year: 2026, month: 6, day: 20, hour: 2, minute: 0, calendar: calendar)
        let sleep2Start = makeDate(year: 2026, month: 6, day: 20, hour: 4, minute: 0, calendar: calendar)
        let sleep2End = makeDate(year: 2026, month: 6, day: 20, hour: 7, minute: 0, calendar: calendar)

        let sleepPoints = [
            sleepPoint(start: sleep1Start, end: sleep1End, stage: .asleepCore),
            sleepPoint(start: sleep1End, end: sleep2Start, stage: .awake),
            sleepPoint(start: sleep2Start, end: sleep2End, stage: .asleepDeep)
        ]

        let nights = calculator.analyzeByNight(
            sleepPoints: sleepPoints,
            asOf: makeDate(year: 2026, month: 6, day: 20, hour: 10, minute: 0, calendar: calendar),
            calendar: calendar
        )
        #expect(nights.count == 1)
        guard let night = nights.first else { return }
        #expect(night.sleepOnset == sleep1Start)
        #expect(night.finalWake == sleep2End)
        #expect(abs(night.totalSleepDuration - (6 * 3_600)) < 1e-6)
        #expect(abs(night.awakeDuration - (2 * 3_600)) < 1e-6)
        #expect(night.wakeCount == 1)
        #expect(night.sleepOnsetLatency == nil)
    }
}
