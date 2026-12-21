import Foundation
import HealthKit
import HealthKitService
import XCTest
@testable import VitalStrideWatch_Watch_App

@MainActor
final class WatchHydrationViewModelTests: XCTestCase {
    func test_crownStepClampingAndPersistence() {
        let suiteName = "com.vitalstride.watchtests.hydration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = WatchHydrationViewModel(
            defaults: defaults,
            currentBundleIdentifier: "com.leepepe.vitalstride.watchos"
        )
        XCTAssertEqual(vm.snappedStepMilliliters, 250)

        vm.persistStep(12)
        XCTAssertEqual(vm.snappedStepMilliliters, 50)

        vm.persistStep(376)
        XCTAssertEqual(vm.snappedStepMilliliters, 400)

        vm.persistStep(1_500)
        XCTAssertEqual(vm.snappedStepMilliliters, 1_000)

        vm.persistStep(.nan)
        XCTAssertEqual(vm.snappedStepMilliliters, 250)
    }

    func test_previewFillRatioClampsWithinZeroToOne() {
        let vm = WatchHydrationViewModel(currentBundleIdentifier: "com.leepepe.vitalstride.watchos")
        vm.stepMilliliters = 500
        XCTAssertEqual(vm.previewFillRatio ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertFalse(vm.canUndoToday)
    }
}
