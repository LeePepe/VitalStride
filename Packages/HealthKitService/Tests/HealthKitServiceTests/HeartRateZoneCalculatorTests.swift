import Foundation
import HealthKit
import Testing
@testable import HealthKitService

@Suite("HeartRateZoneCalculator")
struct HeartRateZoneCalculatorTests {

    @Test("maxHeartRate computes 220 - age for valid physiological ages and clamps bounds")
    func maxHeartRateValidAges() {
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 30) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 40) == 180)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 25) == 195)
        // Lower bound of validAgeRange (10) -> 220 - 10 = 210
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 10) == 210)
        // Upper bound of validAgeRange (110) -> 220 - 110 = 110
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 110) == 110)
    }

    @Test("maxHeartRate falls back to 190 for nil or out-of-bounds ages")
    func maxHeartRateFallbackAges() {
        #expect(HeartRateZoneCalculator.defaultFallbackMaxHR == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: nil) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: -5) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 0) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 5) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 9) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 111) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(ageYears: 120) == 190)
    }

    @Test("maxHeartRate(birthYear:currentYear:) derives age and falls back safely")
    func maxHeartRateFromBirthYear() {
        #expect(HeartRateZoneCalculator.maxHeartRate(birthYear: 1996, currentYear: 2026) == 190)
        #expect(HeartRateZoneCalculator.maxHeartRate(birthYear: 1986, currentYear: 2026) == 180)
        #expect(HeartRateZoneCalculator.maxHeartRate(birthYear: nil, currentYear: 2026) == 190)
        // Future birth year (negative age) -> fallback 190
        #expect(HeartRateZoneCalculator.maxHeartRate(birthYear: 2030, currentYear: 2026) == 190)
        // Very old birth year (age 126) -> fallback 190
        #expect(HeartRateZoneCalculator.maxHeartRate(birthYear: 1900, currentYear: 2026) == 190)
    }

    @Test("zone(forBPM:maxHeartRate:) enforces exact Z1-Z5 boundaries for Int BPM")
    func zoneBoundariesInt() {
        // Using maxHR = 200 for exact integer percentage boundaries:
        // 60% = 120, 70% = 140, 80% = 160, 90% = 180
        #expect(HeartRateZoneCalculator.zone(forBPM: 0, maxHeartRate: 200) == .z1)
        #expect(HeartRateZoneCalculator.zone(forBPM: 119, maxHeartRate: 200) == .z1)
        #expect(HeartRateZoneCalculator.zone(forBPM: 120, maxHeartRate: 200) == .z2)
        #expect(HeartRateZoneCalculator.zone(forBPM: 139, maxHeartRate: 200) == .z2)
        #expect(HeartRateZoneCalculator.zone(forBPM: 140, maxHeartRate: 200) == .z3)
        #expect(HeartRateZoneCalculator.zone(forBPM: 159, maxHeartRate: 200) == .z3)
        #expect(HeartRateZoneCalculator.zone(forBPM: 160, maxHeartRate: 200) == .z4)
        #expect(HeartRateZoneCalculator.zone(forBPM: 179, maxHeartRate: 200) == .z4)
        #expect(HeartRateZoneCalculator.zone(forBPM: 180, maxHeartRate: 200) == .z5)
        #expect(HeartRateZoneCalculator.zone(forBPM: 210, maxHeartRate: 200) == .z5)
    }

    @Test("zone(forBPM:maxHeartRate:) enforces exact Z1-Z5 boundaries for Double BPM and default maxHR=190")
    func zoneBoundariesDoubleAndDefault() {
        // Default maxHR = 190:
        // 60% = 114.0, 70% = 133.0, 80% = 152.0, 90% = 171.0
        #expect(HeartRateZoneCalculator.zone(forBPM: 113.9) == .z1)
        #expect(HeartRateZoneCalculator.zone(forBPM: 114.0) == .z2)
        #expect(HeartRateZoneCalculator.zone(forBPM: 132.9) == .z2)
        #expect(HeartRateZoneCalculator.zone(forBPM: 133.0) == .z3)
        #expect(HeartRateZoneCalculator.zone(forBPM: 151.9) == .z3)
        #expect(HeartRateZoneCalculator.zone(forBPM: 152.0) == .z4)
        #expect(HeartRateZoneCalculator.zone(forBPM: 170.9) == .z4)
        #expect(HeartRateZoneCalculator.zone(forBPM: 171.0) == .z5)
        #expect(HeartRateZoneCalculator.zone(forBPM: Double.nan) == .z1)
        #expect(HeartRateZoneCalculator.zone(forBPM: Double.infinity) == .z1)

        // Spot check canonical values from spec §4 Obsolete Test Manifest (maxHR=190):
        #expect(HeartRateZoneCalculator.zone(forBPM: 80) == .z1)
        #expect(HeartRateZoneCalculator.zone(forBPM: 128) == .z2)
        #expect(HeartRateZoneCalculator.zone(forBPM: 130) == .z2)
    }

    @Test("zone raw values map 1...5 and cover all cases")
    func zoneRawValues() {
        #expect(HeartRateZone.allCases.map(\.rawValue) == [1, 2, 3, 4, 5])
    }
}

@Suite("HealthKitService.resolveUserMaxHeartRate")
struct ResolveUserMaxHeartRateTests {

    @Test("Returns 220 - age when store returns valid birth year")
    func resolvesFromBirthYear() throws {
        let store = BirthYearMockStore(birthYear: 1986)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-device")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let refDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))

        #expect(service.resolveUserMaxHeartRate(referenceDate: refDate, calendar: calendar) == 180)
        #expect(service.resolveUserMaxHeartRate(now: refDate, calendar: calendar) == 180)
    }

    @Test("Falls back to 190 when store returns nil birth year")
    func fallsBackWhenBirthYearNil() throws {
        let store = BirthYearMockStore(birthYear: nil)
        let service = HealthKitService(healthStore: store, deviceIdentifier: "test-device")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let refDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))

        #expect(service.resolveUserMaxHeartRate(referenceDate: refDate, calendar: calendar) == 190)
        #expect(service.resolveUserMaxHeartRate() == 190)
    }

    @Test("HealthKitService.readTypes includes dateOfBirth characteristic type")
    func readTypesIncludesDateOfBirth() {
        let dobType = HKObjectType.characteristicType(forIdentifier: .dateOfBirth)
        #expect(dobType != nil)
        if let dobType {
            #expect(HealthKitService.readTypes.contains(dobType))
        }
    }
}

private final class BirthYearMockStore: HealthStoreProviding, @unchecked Sendable {
    nonisolated(unsafe) static var isHealthDataAvailable: Bool = true
    private let birthYear: Int?

    init(birthYear: Int?) {
        self.birthYear = birthYear
    }

    func fetchBirthYear() -> Int? {
        birthYear
    }

    func requestAuthorization(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws {}

    func statusForAuthorizationRequest(
        toShare typesToShare: Set<HKSampleType>,
        read typesToRead: Set<HKObjectType>
    ) async throws -> HKAuthorizationRequestStatus {
        .unnecessary
    }

    func executeAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) async throws -> AnchoredQueryResult {
        AnchoredQueryResult(samples: [], deletedObjectUUIDs: [], newAnchor: nil)
    }

    func executeObserverAnchoredQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        anchor: HKQueryAnchor?,
        limit: Int
    ) -> AsyncStream<AnchoredQueryResult> {
        AsyncStream { $0.finish() }
    }

    func stopQuery(_ query: HKQuery) {}

    func executeSampleQuery(
        type: HKSampleType,
        predicate: NSPredicate?,
        limit: Int
    ) async throws -> [HKSample] { [] }

    func delete(_ objects: [HKObject]) async throws {}
}
