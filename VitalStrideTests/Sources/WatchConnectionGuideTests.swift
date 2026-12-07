import DesignKit
import Foundation
import HealthKitService
import SwiftUI
import Testing

@testable import VitalStride

@Suite("Pantone Scheme C, Z1–Z5 Zone Badges & WatchConnectionGuide")
@MainActor
struct WatchConnectionGuideTests {

    // MARK: - Non-Intrusive Redline

    @Test("Non-intrusive invariant: WatchConnectionGuide initial presentation state is strictly false on workout entry")
    func nonIntrusiveDefaultPresentationIsFalse() throws {
        #expect(WatchConnectionGuideModel.initialPresentationState == false)

        // Tap-to-present is enabled ONLY when disconnected or awaiting — never when live HR is flowing.
        #expect(WatchConnectionGuideModel.shouldAllowTapToPresentGuide(for: .disconnected) == true)
        #expect(WatchConnectionGuideModel.shouldAllowTapToPresentGuide(for: .awaiting) == true)
        #expect(WatchConnectionGuideModel.shouldAllowTapToPresentGuide(for: .value(136)) == false)

        // Verify ActiveWorkoutView wires @State showingWatchConnectionGuide to initialPresentationState (false)
        // and never flips showingWatchConnectionGuide = true inside setupWorkout() / runWatchWorkoutObservers().
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let activeWorkoutSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/ActiveWorkout/ActiveWorkoutView.swift"),
            encoding: .utf8
        )
        #expect(
            activeWorkoutSource.contains(
                "showingWatchConnectionGuide: Bool = WatchConnectionGuideModel.initialPresentationState"
            )
        )
        let assignSites = activeWorkoutSource
            .components(separatedBy: .newlines)
            .filter { $0.contains("showingWatchConnectionGuide = true") }
        // Exactly two explicit user-initiated tap closures (top bar compactHeartRateItem + FocusStageHeader pass-through).
        #expect(assignSites.count == 2)
    }

    // MARK: - Timer Clipping Regression Guard

    @Test("ActiveWorkoutView compactDurationItem removes .numericText() clipping transition while preserving .monospacedDigit()")
    func compactDurationItemRemovesNumericTextClipping() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/ActiveWorkout/ActiveWorkoutView.swift"),
            encoding: .utf8
        )
        let startRange = try #require(source.range(of: "private var compactDurationItem: some View"))
        let endRange = try #require(source.range(of: "private var compactHeartRateItem: some View"))
        let snippet = String(source[startRange.lowerBound..<endRange.lowerBound])

        #expect(snippet.contains(".monospacedDigit()"))
        #expect(snippet.contains(".fixedSize(horizontal: true, vertical: false)"))
        #expect(!snippet.contains(".numericText"))
    }

    // MARK: - WatchConnectionGuideModel 5-State Resolution

    @Test("WatchConnectionGuideModel resolves 4 checklist statuses and guidance across all 5 WatchConnectionState cases")
    func guideModelResolvesAllFiveConnectionStates() {
        // 1. .unsupported
        let unsupported = WatchConnectionGuideModel(connectionState: .unsupported)
        #expect(unsupported.checklist.count == 4)
        #expect(unsupported.checklist.map(\.status) == [.error, .error, .error, .error])
        #expect(unsupported.guidanceCategory == .unsupportedDevice)
        #expect(unsupported.statusBadgeStatus == .error)

        // 2. .notPaired
        let notPaired = WatchConnectionGuideModel(connectionState: .notPaired)
        #expect(notPaired.checklist.count == 4)
        #expect(notPaired.checklist.map(\.status) == [.ok, .error, .error, .error])
        #expect(notPaired.guidanceCategory == .pairAppleWatch)
        #expect(notPaired.statusBadgeStatus == .error)
        #expect(!notPaired.guidanceSteps.isEmpty)

        // 3. .notInstalled (TestFlight / Watch app install guidance)
        let notInstalled = WatchConnectionGuideModel(connectionState: .notInstalled)
        #expect(notInstalled.checklist.count == 4)
        #expect(notInstalled.checklist.map(\.status) == [.ok, .ok, .warning, .warning])
        #expect(notInstalled.guidanceCategory == .installWatchApp)
        #expect(notInstalled.statusBadgeStatus == .error)
        let installText = ([notInstalled.guidanceBody] + notInstalled.guidanceSteps).joined(separator: " ")
        #expect(installText.contains("TestFlight") || installText.contains("Watch"))

        // 4. .unreachable (wake Apple Watch / Start Workout guidance)
        let unreachable = WatchConnectionGuideModel(connectionState: .unreachable)
        #expect(unreachable.checklist.count == 4)
        #expect(unreachable.checklist.map(\.status) == [.ok, .ok, .ok, .warning])
        #expect(unreachable.guidanceCategory == .wakeWatchOrStartWorkout)
        #expect(unreachable.statusBadgeStatus == .warning)
        #expect(unreachable.guidanceSteps.count == 3)

        // 5. .reachable
        let reachable = WatchConnectionGuideModel(connectionState: .reachable)
        #expect(reachable.checklist.count == 4)
        #expect(reachable.checklist.map(\.status) == [.ok, .ok, .ok, .ok])
        #expect(reachable.guidanceCategory == .ready)
        #expect(reachable.statusBadgeStatus == .ok)
    }

    @Test("WatchConnectionGuideModel honors explicit WatchConnectivityDiagnostics when paired && !isWatchAppInstalled")
    func guideModelHonorsExplicitDiagnosticsOverride() {
        let diag = WatchConnectivityDiagnostics(
            isSupported: true,
            isPaired: true,
            isWatchAppInstalled: false,
            isReachable: false
        )
        let model = WatchConnectionGuideModel(
            connectionState: .unreachable,
            diagnostics: diag
        )
        #expect(model.guidanceCategory == .installWatchApp)
        #expect(model.checklist.map(\.status) == [.ok, .ok, .warning, .warning])
    }

    // MARK: - Live Z1–Z5 Zone Mapping & Labels

    @Test("HeartRateZoneDisplay maps Z1–Z5 accurately and returns nil when no live HR sample is present")
    func heartRateZoneDisplayResolutionAndLabels() {
        // Never fabricate a zone when disconnected or awaiting
        #expect(HeartRateZoneDisplay.resolveZone(from: .disconnected, maxHeartRate: 190) == nil)
        #expect(HeartRateZoneDisplay.resolveZone(from: .awaiting, maxHeartRate: 190) == nil)
        #expect(HeartRateZoneDisplay.resolveZone(forBPM: nil, maxHeartRate: 190) == nil)
        #expect(HeartRateZoneDisplay.resolveZone(forBPM: 0, maxHeartRate: 190) == nil)

        // Z1 (<60%), Z2 (60..<70%), Z3 (70..<80%), Z4 (80..<90%), Z5 (>=90%) for maxHR = 200
        #expect(HeartRateZoneDisplay.resolveZone(from: .value(110), maxHeartRate: 200) == .z1)
        #expect(HeartRateZoneDisplay.resolveZone(from: .value(125), maxHeartRate: 200) == .z2)
        #expect(HeartRateZoneDisplay.resolveZone(from: .value(148), maxHeartRate: 200) == .z3)
        #expect(HeartRateZoneDisplay.resolveZone(from: .value(168), maxHeartRate: 200) == .z4)
        #expect(HeartRateZoneDisplay.resolveZone(from: .value(185), maxHeartRate: 200) == .z5)

        // Focus stage resolver returns nil for non-numeric status strings ("No Watch" / "…" / "未连接")
        #expect(
            HeartRateCadenceResolver.resolvedLiveZone(
                liveZone: nil,
                liveText: HeartRateFormatter.displayText(.disconnected),
                maxHeartRate: 190
            ) == nil
        )
        #expect(
            HeartRateCadenceResolver.resolvedLiveZone(
                liveZone: nil,
                liveText: HeartRateFormatter.displayText(.awaiting),
                maxHeartRate: 190
            ) == nil
        )
        #expect(
            HeartRateCadenceResolver.resolvedLiveZone(
                liveZone: nil,
                liveText: "136",
                maxHeartRate: 190
            ) == .z3
        )
        #expect(
            HeartRateCadenceResolver.resolvedLiveZone(
                liveZone: .z4,
                liveText: "136",
                maxHeartRate: 190
            ) == .z4
        )

        // Short & full labels are non-empty and carry Z1..Z5 identifiers
        for zone in WorkoutHeartRateZone.allCases {
            let short = HeartRateZoneDisplay.shortLabel(for: zone)
            let full = HeartRateZoneDisplay.fullLabel(for: zone)
            #expect(short == "Z\(zone.rawValue)")
            #expect(full.contains("Z\(zone.rawValue)"))
        }
    }

    @Test("Pantone Scheme C root theme wiring and privacy guard for WatchConnectionGuideSheet")
    func pantoneSchemeCThemeAndPrivacyGuard() throws {
        let lightTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false)
        let darkTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)
        #expect(lightTheme.seed == .poolsidePlay)
        #expect(lightTheme.neutral == .warmBasalt)
        #expect(darkTheme.seed == .poolsidePlay)
        #expect(darkTheme.neutral == .warmBasalt)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let appSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/App/VitalStrideApp.swift"),
            encoding: .utf8
        )
        #expect(appSource.contains(".designTheme(seed: .poolsidePlay, neutral: .warmBasalt)"))

        let guideSource = try String(
            contentsOf: repoRoot.appendingPathComponent("VitalStride/Sources/ActiveWorkout/WatchConnectionGuideSheet.swift"),
            encoding: .utf8
        )
        #expect(HeartRatePrivacyLoggingTests.logCallSites(in: guideSource).isEmpty)
    }
}
