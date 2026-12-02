import Foundation
import HealthKitService
import Testing
@testable import VitalStride

@Suite("HeartRateStateResolver & HeartRateStreamAdapter")
@MainActor
struct HeartRateStateResolverTests {
    @Test("Default heart-rate freshness limit is 90s for passive and live Watch samples")
    func defaultFreshnessLimitIs90Seconds() {
        #expect(HeartRateStateResolver.defaultFreshnessLimit == 90)

        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let within90s = now.addingTimeInterval(-89)
        let at90s = now.addingTimeInterval(-90)
        let over90s = now.addingTimeInterval(-91)

        #expect(
            HeartRateStateResolver.resolve(
                connection: .unreachable,
                lastValue: 136.2,
                lastTimestamp: within90s,
                now: now
            ) == .value(136)
        )
        #expect(
            HeartRateStateResolver.resolve(
                connection: .reachable,
                lastValue: 136.2,
                lastTimestamp: at90s,
                now: now
            ) == .value(136)
        )
        #expect(
            HeartRateStateResolver.resolve(
                connection: .reachable,
                lastValue: 136.2,
                lastTimestamp: over90s,
                now: now
            ) == .awaiting
        )
        #expect(
            HeartRateStateResolver.resolve(
                connection: .unreachable,
                lastValue: 136.2,
                lastTimestamp: over90s,
                now: now
            ) == .awaiting
        )
    }

    @Test("Fresh heart-rate sample renders .value across all connection states including passive HealthKit")
    func freshSampleRendersValueRegardlessOfConnection() {
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let recent = now.addingTimeInterval(-45)

        for state in [
            WatchConnectionState.reachable,
            .unreachable,
            .notInstalled,
            .notPaired,
            .unsupported
        ] {
            let resolved = HeartRateStateResolver.resolve(
                connection: state,
                lastValue: 138.4,
                lastTimestamp: recent,
                now: now
            )
            #expect(resolved == .value(138))
        }
    }

    @Test("Future-skewed timestamp within freshness window still renders .value")
    func futureSkewedTimestampRendersValue() {
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let skewedFuture = now.addingTimeInterval(3)
        let resolved = HeartRateStateResolver.resolve(
            connection: .unreachable,
            lastValue: 151.6,
            lastTimestamp: skewedFuture,
            now: now
        )
        #expect(resolved == .value(152))
    }

    @Test("Stale or missing samples resolve to .awaiting for paired+installed Watch (.reachable/.unreachable) and .disconnected otherwise")
    func staleOrMissingSampleFallback() {
        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let stale = now.addingTimeInterval(-95)

        for pairedInstalled in [
            WatchConnectionState.reachable,
            .unreachable
        ] {
            #expect(
                HeartRateStateResolver.resolve(
                    connection: pairedInstalled,
                    lastValue: nil,
                    lastTimestamp: nil,
                    now: now
                ) == .awaiting
            )
            #expect(
                HeartRateStateResolver.resolve(
                    connection: pairedInstalled,
                    lastValue: 140,
                    lastTimestamp: stale,
                    now: now
                ) == .awaiting
            )
        }

        for disconnectedState in [
            WatchConnectionState.notInstalled,
            .notPaired,
            .unsupported
        ] {
            #expect(
                HeartRateStateResolver.resolve(
                    connection: disconnectedState,
                    lastValue: nil,
                    lastTimestamp: nil,
                    now: now
                ) == .disconnected
            )
            #expect(
                HeartRateStateResolver.resolve(
                    connection: disconnectedState,
                    lastValue: 140,
                    lastTimestamp: stale,
                    now: now
                ) == .disconnected
            )
        }
    }

    @Test("HeartRateStreamAdapter preserves fresh sample on .unreachable and clears on .notPaired/.notInstalled/.unsupported")
    func streamAdapterConnectionTransitions() {
        let sampleTime = Date(timeIntervalSince1970: 1_700_010_000)
        var connection: WatchConnectionState = .reachable
        var heldValue: Double? = 144
        var heldTimestamp: Date? = sampleTime

        HeartRateStreamAdapter.applyConnectionState(
            .unreachable,
            setConnection: { connection = $0 },
            setValue: { heldValue = $0 },
            setTimestamp: { heldTimestamp = $0 }
        )
        #expect(connection == .unreachable)
        #expect(heldValue == 144)
        #expect(heldTimestamp == sampleTime)

        for clearingState in [
            WatchConnectionState.notInstalled,
            .notPaired,
            .unsupported
        ] {
            heldValue = 144
            heldTimestamp = sampleTime
            HeartRateStreamAdapter.applyConnectionState(
                clearingState,
                setConnection: { connection = $0 },
                setValue: { heldValue = $0 },
                setTimestamp: { heldTimestamp = $0 }
            )
            #expect(connection == clearingState)
            #expect(heldValue == nil)
            #expect(heldTimestamp == nil)
        }
    }
}
