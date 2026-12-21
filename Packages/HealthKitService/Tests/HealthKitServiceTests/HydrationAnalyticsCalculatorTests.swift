import Foundation
import HealthKit
import Testing
@testable import HealthKitService

@Suite("HydrationAnalyticsCalculator & Hydration HealthKit Service")
struct HydrationAnalyticsCalculatorTests {
    private let calculator = HydrationAnalyticsCalculator()
    private let appBundleID = "com.vitalstride.app"
    private let externalBundleID = "com.apple.Health"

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

    private func makeWaterPoint(
        date: Date,
        milliliters: Double,
        id: UUID = UUID(),
        sourceName: String? = "VitalStride",
        sourceBundleIdentifier: String? = "com.vitalstride.app",
        sampleType: HealthSampleType = .dietaryWater
    ) -> HealthDataPoint {
        HealthDataPoint(
            id: id,
            sampleType: sampleType,
            startDate: date,
            endDate: date,
            value: milliliters,
            unit: sampleType.unitString,
            sleepStage: nil,
            sourceName: sourceName,
            sourceBundleIdentifier: sourceBundleIdentifier
        )
    }

    // MARK: - Backward-Compatible Codable Round-Trip

    @Test("Legacy HealthDataPoint JSON without sourceBundleIdentifier decodes losslessly and round-trips")
    func legacyHealthDataPointCodableRoundTrip() throws {
        let sampleID = try #require(UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"))
        let legacyJSON = Data("""
        {
            "id": "\(sampleID.uuidString)",
            "sampleType": "dietaryWater",
            "startDate": 1700000000,
            "endDate": 1700000000,
            "value": 350.0,
            "unit": "mL",
            "sleepStage": null,
            "sourceName": "Health"
        }
        """.utf8)

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let decoded = try decoder.decode(HealthDataPoint.self, from: legacyJSON)
        #expect(decoded.id == sampleID)
        #expect(decoded.sampleType == .dietaryWater)
        #expect(decoded.value == 350.0)
        #expect(decoded.unit == "mL")
        #expect(decoded.sourceName == "Health")
        #expect(decoded.sourceBundleIdentifier == nil)

        let reEncoded = try encoder.encode(decoded)
        let roundTripped = try decoder.decode(HealthDataPoint.self, from: reEncoded)
        #expect(roundTripped.id == decoded.id)
        #expect(roundTripped.sampleType == decoded.sampleType)
        #expect(roundTripped.value == decoded.value)
        #expect(roundTripped.sourceBundleIdentifier == nil)
    }

    @Test("HealthDataPoint with sourceBundleIdentifier preserves bundle ID across Codable round-trip")
    func healthDataPointWithBundleIdentifierRoundTrip() throws {
        let point = HealthDataPoint(
            id: UUID(),
            sampleType: .dietaryWater,
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_000_000),
            value: 250,
            unit: "mL",
            sleepStage: nil,
            sourceName: "VitalStride",
            sourceBundleIdentifier: appBundleID
        )

        let data = try JSONEncoder().encode(point)
        let decoded = try JSONDecoder().decode(HealthDataPoint.self, from: data)
        #expect(decoded.sourceBundleIdentifier == appBundleID)
    }

    // MARK: - Source Ownership & Undo Target

    @Test("Owned vs external Apple Health sources are distinguished and lastOwnedTodayEntry skips external samples")
    func ownedVsExternalSourceAndUndoTarget() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, minute: 0, calendar: calendar)

        let ownedEarlierID = UUID()
        let ownedLaterID = UUID()
        let externalNewestID = UUID()
        let yesterdayOwnedID = UUID()

        let points = [
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 14, hour: 21, calendar: calendar),
                milliliters: 500,
                id: yesterdayOwnedID,
                sourceName: "VitalStride",
                sourceBundleIdentifier: appBundleID
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
                milliliters: 250,
                id: ownedEarlierID,
                sourceName: "VitalStride",
                sourceBundleIdentifier: appBundleID
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 13, calendar: calendar),
                milliliters: 400,
                id: ownedLaterID,
                sourceName: "VitalStride",
                sourceBundleIdentifier: appBundleID
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 16, calendar: calendar),
                milliliters: 600,
                id: externalNewestID,
                sourceName: "Health",
                sourceBundleIdentifier: externalBundleID
            ),
        ]

        let summary = calculator.summarize(
            from: points,
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: asOf,
            calendar: calendar
        )

        #expect(summary.todayTotalMilliliters == 1_250)
        #expect(summary.todayRemainingMilliliters == 750)
        #expect(abs(summary.todayProgressRatio - 0.625) < 0.0001)
        #expect(summary.todayEntries.map(\.id) == [externalNewestID, ownedLaterID, ownedEarlierID])
        #expect(summary.todayEntries[0].isOwnedByCurrentApp == false)
        #expect(summary.todayEntries[1].isOwnedByCurrentApp == true)
        #expect(summary.todayEntries[2].isOwnedByCurrentApp == true)
        #expect(summary.lastOwnedTodayEntry?.id == ownedLaterID)
    }

    @Test("lastOwnedTodayEntry is nil when today only has external samples even if yesterday has owned samples")
    func lastOwnedTodayEntryIsNilWithoutOwnedTodaySample() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 18, calendar: calendar)

        let points = [
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 14, hour: 20, calendar: calendar),
                milliliters: 500,
                sourceBundleIdentifier: appBundleID
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 11, calendar: calendar),
                milliliters: 300,
                sourceName: "Health",
                sourceBundleIdentifier: externalBundleID
            ),
        ]

        let summary = calculator.summarize(
            from: points,
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: asOf,
            calendar: calendar
        )

        #expect(summary.todayEntries.count == 1)
        #expect(summary.lastOwnedTodayEntry == nil)
    }

    // MARK: - 7-Day Window, DST & Invalid Sample Filtering

    @Test("Empty input yields exact 7 zero-filled slots and zero metrics")
    func emptyInput() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar)

        let summary = calculator.summarize(
            from: [],
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: asOf,
            calendar: calendar
        )

        #expect(summary.goalMilliliters == 2_000)
        #expect(summary.todayTotalMilliliters == 0)
        #expect(summary.todayRemainingMilliliters == 2_000)
        #expect(summary.todayProgressRatio == 0)
        #expect(summary.todayEntries.isEmpty)
        #expect(summary.lastOwnedTodayEntry == nil)
        #expect(summary.sevenDaySlots.count == 7)
        #expect(summary.sevenDaySlots.allSatisfy { $0.totalMilliliters == 0 && $0.entryCount == 0 && !$0.goalMet })
        #expect(summary.sevenDayAverageMilliliters == 0)
        #expect(summary.sevenDayGoalMetCount == 0)
    }

    @Test("Filters non-water, future, NaN, infinite, zero, negative, and out-of-window samples")
    func filtersInvalidAndFutureSamples() {
        let calendar = makeCalendar()
        let asOf = makeDate(year: 2026, month: 6, day: 15, hour: 12, minute: 0, calendar: calendar)

        let points = [
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 9, calendar: calendar),
                milliliters: 2_200
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 12, minute: 1, calendar: calendar),
                milliliters: 500
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar),
                milliliters: .nan
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar),
                milliliters: .infinity
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar),
                milliliters: 0
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar),
                milliliters: -250
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 15, hour: 10, calendar: calendar),
                milliliters: 1_000,
                sampleType: .stepCount
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 8, hour: 23, minute: 59, calendar: calendar),
                milliliters: 900
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 6, day: 9, hour: 8, calendar: calendar),
                milliliters: 2_000
            ),
        ]

        let summary = calculator.summarize(
            from: points,
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: asOf,
            calendar: calendar
        )

        #expect(summary.sevenDaySlots.count == 7)
        #expect(summary.todayTotalMilliliters == 2_200)
        #expect(summary.todayRemainingMilliliters == 0)
        #expect(summary.todayProgressRatio == 1.0)
        #expect(summary.sevenDayGoalMetCount == 2)
        #expect(summary.sevenDaySlots.first?.totalMilliliters == 2_000)
        #expect(summary.sevenDaySlots.last?.totalMilliliters == 2_200)
        #expect(abs(summary.sevenDayAverageMilliliters - (4_200.0 / 7.0)) < 0.0001)
    }

    @Test("DST spring-forward 23h and fall-back 25h transitions bucket accurately across 7 local calendar days")
    func dstSpringAndFallBucketing() {
        let nyCalendar = makeCalendar(identifier: "America/New_York")

        // Spring forward in 2026: March 8 (23-hour day)
        let springAsOf = makeDate(year: 2026, month: 3, day: 10, hour: 20, calendar: nyCalendar)
        let springPoints = [
            makeWaterPoint(
                date: makeDate(year: 2026, month: 3, day: 8, hour: 0, minute: 30, calendar: nyCalendar),
                milliliters: 300
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 3, day: 8, hour: 23, minute: 30, calendar: nyCalendar),
                milliliters: 450
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 3, day: 9, hour: 0, minute: 15, calendar: nyCalendar),
                milliliters: 200
            ),
        ]
        let springSummary = calculator.summarize(
            from: springPoints,
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: springAsOf,
            calendar: nyCalendar
        )
        #expect(springSummary.sevenDaySlots.count == 7)
        // Window is Mar 4..Mar 10 -> Mar 8 is index 4, Mar 9 is index 5
        #expect(springSummary.sevenDaySlots[4].totalMilliliters == 750)
        #expect(springSummary.sevenDaySlots[4].entryCount == 2)
        #expect(springSummary.sevenDaySlots[5].totalMilliliters == 200)
        #expect(springSummary.sevenDaySlots[5].entryCount == 1)

        // Fall back in 2026: November 1 (25-hour day)
        let fallAsOf = makeDate(year: 2026, month: 11, day: 3, hour: 19, calendar: nyCalendar)
        let fallPoints = [
            makeWaterPoint(
                date: makeDate(year: 2026, month: 11, day: 1, hour: 0, minute: 15, calendar: nyCalendar),
                milliliters: 500
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 11, day: 1, hour: 23, minute: 45, calendar: nyCalendar),
                milliliters: 600
            ),
            makeWaterPoint(
                date: makeDate(year: 2026, month: 11, day: 2, hour: 0, minute: 10, calendar: nyCalendar),
                milliliters: 250
            ),
        ]
        let fallSummary = calculator.summarize(
            from: fallPoints,
            goalMilliliters: 2_000,
            currentBundleIdentifier: appBundleID,
            asOf: fallAsOf,
            calendar: nyCalendar
        )
        #expect(fallSummary.sevenDaySlots.count == 7)
        // Window is Oct 28..Nov 3 -> Nov 1 is index 4, Nov 2 is index 5
        #expect(fallSummary.sevenDaySlots[4].totalMilliliters == 1_100)
        #expect(fallSummary.sevenDaySlots[4].entryCount == 2)
        #expect(fallSummary.sevenDaySlots[5].totalMilliliters == 250)
        #expect(fallSummary.sevenDaySlots[5].entryCount == 1)
    }

    // MARK: - saveWaterIntake Boundary Validation & Idempotent Sync Metadata

    @Test("saveWaterIntake rejects non-positive, non-finite, and > 5000 mL values")
    func saveWaterIntakeRejectsInvalidAmounts() async {
        let mockStore = MockHealthStore()
        let service = HealthKitService(healthStore: mockStore, deviceIdentifier: "test-hydration")
        let invalidAmounts: [Double] = [0, -1, -250, .nan, .infinity, -.infinity, 5_000.01, 10_000]

        for amount in invalidAmounts {
            await #expect(throws: HealthKitServiceError.self) {
                _ = try await service.saveWaterIntake(milliliters: amount)
            }
        }
    }

    @Test("makeWaterIntakeSample attaches deterministic HKMetadataKeySyncIdentifier and sync version")
    func makeWaterIntakeSampleIdempotencyMetadata() throws {
        let commandID = try #require(UUID(uuidString: "A1B2C3D4-E5F6-4789-ABCD-EF0123456789"))
        let timestamp = Date(timeIntervalSince1970: 1_750_000_000)

        let sample = try HealthKitService.makeWaterIntakeSample(
            milliliters: 350,
            date: timestamp,
            clientCommandID: commandID,
            syncVersion: 3
        )

        #expect(sample.quantityType == HKQuantityType(.dietaryWater))
        #expect(sample.quantity.doubleValue(for: .literUnit(with: .milli)) == 350)
        #expect(sample.startDate == timestamp)
        #expect(sample.endDate == timestamp)
        #expect(
            sample.metadata?[HKMetadataKeySyncIdentifier] as? String
                == "com.vitalstride.hydration.a1b2c3d4-e5f6-4789-abcd-ef0123456789"
        )
        #expect(sample.metadata?[HKMetadataKeySyncVersion] as? Int == 3)
    }

    @Test("Global writeTypes remains unchanged and excludes dietaryWater")
    func globalWriteTypesUnchanged() {
        #expect(!HealthKitService.writeTypes.contains(HKQuantityType(.dietaryWater)))
        #expect(HealthKitService.writeTypes == [HKWorkoutType.workoutType()])
        #expect(HealthKitService.hydrationWriteTypes == [HKQuantityType(.dietaryWater)])
        #expect(HealthKitService.hydrationReadTypes == [HKQuantityType(.dietaryWater)])
    }
}
