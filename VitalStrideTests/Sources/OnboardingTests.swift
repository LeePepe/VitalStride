import Foundation
import HealthKit
import Testing

@testable import VitalStride

@Suite("Onboarding Tests")
struct OnboardingTests {
    @Test("hasCompletedOnboarding defaults to false")
    func defaultOnboardingState() throws {
        let defaults = try #require(UserDefaults(suiteName: "OnboardingTests-\(UUID().uuidString)"))
        let value = defaults.bool(forKey: "hasCompletedOnboarding")
        #expect(value == false)
    }

    @Test("hasCompletedOnboarding persists true after completion")
    func onboardingCompletionPersists() throws {
        let defaults = try #require(UserDefaults(suiteName: "OnboardingTests-\(UUID().uuidString)"))
        defaults.set(true, forKey: "hasCompletedOnboarding")
        #expect(defaults.bool(forKey: "hasCompletedOnboarding") == true)
    }

    @MainActor
    @Test("OnboardingView permission scope includes workoutType in shareTypes on iOS")
    func shareTypesIncludeWorkout() {
        let shareTypes = OnboardingView.shareTypes
        #if os(iOS)
        #expect(shareTypes.count == 1)
        #expect(shareTypes.contains(.workoutType()))
        #else
        #expect(shareTypes.isEmpty)
        #endif
    }

    @MainActor
    @Test("OnboardingView permission scope reads all required health types")
    func readTypesIncludeAllHealthData() throws {
        let readTypes = OnboardingView.readTypes
        #expect(readTypes.count == 25)
        #expect(readTypes.contains(HKObjectType.workoutType()))
        #expect(readTypes.contains(try #require(HKObjectType.characteristicType(forIdentifier: .dateOfBirth))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .heartRate))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .stepCount))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .activeEnergyBurned))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .bodyMass))))
        #expect(readTypes.contains(try #require(HKObjectType.categoryType(forIdentifier: .sleepAnalysis))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .basalEnergyBurned))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .distanceCycling))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .appleExerciseTime))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .appleStandTime))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .flightsClimbed))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .bodyFatPercentage))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .leanBodyMass))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .height))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .bodyMassIndex))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .restingHeartRate))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .vo2Max))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .dietaryEnergyConsumed))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .dietaryProtein))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .dietaryCarbohydrates))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .dietaryFatTotal))))
        #expect(readTypes.contains(try #require(HKObjectType.quantityType(forIdentifier: .dietaryWater))))
    }
}
