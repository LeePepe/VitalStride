import Foundation
import os

#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

// MARK: - WatchToPhoneSending
//
// Watch → iPhone sender abstraction (MY-1282). Injected into `WorkoutSessionManager`
// on watchOS so it can push realtime `LiveHeartRatePayload` samples (and, in
// future, `SetCompletedEvent`s) to the paired iPhone via the ADR-0010 Addendum
// WatchConnectivity contract owned by this package (`WatchConnectivityPayload`).
//
// Privacy §I: implementations MUST NOT log the HR bpm value — only sample type
// counts / delivery status. HR arrives as an opaque `WatchConnectivityMessage`
// after encoding, so the sender itself never has to look inside the payload.
//
// Concurrency:
//   * Protocol is Sendable — safe to hand into the actor/watchOS class.
//   * Default watchOS implementation uses **checked** `Sendable` with a
//     narrow, per-property `nonisolated(unsafe) let` escape hatch, mirroring
//     `DefaultWatchConnectivitySessionProvider` on iOS (§Constitution II).
//     Class-wide `@unchecked Sendable` is forbidden on production types.

public protocol WatchToPhoneSending: Sendable {
    /// True when a live message can be delivered right now (counterpart
    /// awake + in-range). Time-critical HR samples are dropped when false;
    /// non-time-critical payloads may fall back to
    /// `updateApplicationContext` in the concrete impl.
    var isReachable: Bool { get }

    /// Encode + transport `message`. Throws `WatchConnectivityBridgeError`
    /// (`.notSupported` when WCSession unavailable / `.notReachable` when
    /// counterpart offline and message is time-critical).
    func send(_ message: WatchConnectivityMessage) throws
}

// MARK: - WatchInboundReceiving
//
// Watch-side counterpart to the phone's `WatchConnectivitySessionDelegateHandling`.
// The Watch's WCSession delegate forwards `didReceiveApplicationContext` and
// `didReceiveMessage` here so that inbound iPhone → watch payloads
// (`WorkoutStateSnapshot`, `WatchScreenConfig`) can be decoded off the actor
// and routed into typed AsyncStreams.
//
// Contract (matches phone-side pattern):
//   * Both methods are `nonisolated` so they can be invoked from the WCSession
//     delegate's private serial queue (or from tests) without an actor hop.
//   * Implementations MUST decode the `[String: Any]` synchronously in the
//     nonisolated method; only Sendable values may cross into any owned
//     actor.
//   * Decode failures MUST be swallowed with a privacy-safe log — the
//     delegate never crashes and never fans out garbage.
public protocol WatchInboundReceiving: AnyObject, Sendable {
    /// Called with the raw `applicationContext` dictionary from WCSession.
    /// Latest-wins channel — carries `WorkoutStateSnapshot` and
    /// `WatchScreenConfig`.
    nonisolated func inboundDidReceiveApplicationContext(_ dictionary: [String: Any])

    /// Called with the raw `didReceiveMessage` dictionary from WCSession.
    /// Wrong-channel HR / SetCompleted arriving here are dropped (contract
    /// enforces the direction), but we still hand them in so the receiver
    /// can log the violation instead of the shim guessing.
    nonisolated func inboundDidReceiveMessage(_ dictionary: [String: Any])
}

// MARK: - NoopWatchToPhoneSender

/// Used on platforms without WatchConnectivity (macOS, tests) and by
/// `WorkoutSessionManager` when no sender was injected. Every `send` throws
/// so the caller can distinguish "we tried but had no transport" from
/// "delivered".
public struct NoopWatchToPhoneSender: WatchToPhoneSending {
    public init() {}
    public var isReachable: Bool { false }
    public func send(_ message: WatchConnectivityMessage) throws {
        throw WatchConnectivityBridgeError.notSupported
    }
}

// MARK: - DefaultWatchToPhoneSender (watchOS)

#if canImport(WatchConnectivity) && os(watchOS)

/// Default watchOS-side WCSession-backed sender.
///
/// Concurrency (§Constitution II — checked isolation only on production types):
///   * `DefaultWatchToPhoneSender` conforms to **checked** `Sendable` via an
///     extension. Its ONLY stored properties are compile-time immutable and
///     either genuinely Sendable (`Logger`) or wrapped behind a
///     `nonisolated(unsafe) let` escape (`shim`).
///   * The `NSObject`-subclass `WCDelegateShim` — required by the `@objc`
///     `WCSessionDelegate` protocol — is the ONLY `@unchecked Sendable`
///     surface, kept as small as possible (≈30 lines, no mutable
///     WCSession-owned state).
///
/// Activation:
///   * `WCSession.default` is activated on init and the shim is installed as
///     its delegate. Apple retains the delegate; we hold it via
///     `nonisolated(unsafe) let` following the same pattern as
///     `DefaultWatchConnectivitySessionProvider` on iOS.
///
/// Transport routing:
///   * `.liveHeartRate` uses `sendMessage` (time-critical, dropped when
///     unreachable — HR must never queue and replay stale values §I).
///   * `.setCompleted` uses `sendMessage` if reachable, else falls back to
///     `updateApplicationContext` (latest-wins) so the event isn't lost.
///   * `.workoutState` / `.watchScreenConfig` are reverse-direction on this
///     watchOS sender (iPhone is the SENDER of those). We still route them
///     via `updateApplicationContext` for forward-compatibility, but they
///     should not be posted from watch code paths in this task's scope.
public final class DefaultWatchToPhoneSender: WatchToPhoneSending {
    public static let shared = DefaultWatchToPhoneSender()

    private let logger: Logger

    // `WCDelegateShim` is a non-Sendable NSObject subclass (required by the
    // `@objc WCSessionDelegate` protocol). We store it via
    // `nonisolated(unsafe) let` — a per-property, Swift 6-blessed narrow
    // escape hatch (SE-0412 / SE-0414) rather than class-wide
    // `@unchecked Sendable`. The shim is:
    //   * assigned once, at init time, on the initializing thread;
    //   * handed to `WCSession.default.delegate` inside `activate()`; after
    //     that Apple retains it and dispatches to it on WCSession's private
    //     serial queue;
    //   * never mutated by us after init.
    // These invariants make it safe to share across concurrency domains.
    private static let sharedShim = WCDelegateShim(
        logger: Logger(subsystem: "com.vitalstride", category: "WatchToPhoneSender.Shim")
    )
    private let shim: WCDelegateShim

    public init(inboundReceiver: (any WatchInboundReceiving)? = nil) {
        self.logger = Logger(subsystem: "com.vitalstride", category: "WatchToPhoneSender")
        self.shim = Self.sharedShim
        if let inboundReceiver {
            self.shim.setReceiver(inboundReceiver)
        }
        activate()
    }

    private func activate() {
        guard WCSession.isSupported() else {
            logger.info("watch_wcsession_unsupported")
            return
        }
        if WCSession.default.delegate !== shim {
            WCSession.default.delegate = shim
        }
        if WCSession.default.activationState != .activated {
            WCSession.default.activate()
        }
    }

    /// Install or replace the inbound receiver after init. Safe to call at
    /// any time — the shim serializes access via the WCSession delegate queue.
    public func setInboundReceiver(_ receiver: any WatchInboundReceiving) {
        shim.setReceiver(receiver)
    }

    public var isReachable: Bool {
        guard WCSession.isSupported() else { return false }
        if WCSession.default.activationState != .activated {
            activate()
        }
        return WCSession.default.isReachable
    }

    public func send(_ message: WatchConnectivityMessage) throws {
        guard WCSession.isSupported() else {
            throw WatchConnectivityBridgeError.notSupported
        }
        if WCSession.default.activationState != .activated {
            activate()
        }
        let dict = try WatchConnectivityCodec.encodeDictionary(message)
        let reachable = WCSession.default.isReachable

        switch message {
        case .liveHeartRate:
            // Time-critical + no persistence value: drop when unreachable
            // (never log the value §I; kind counter only).
            guard reachable else {
                logger.info("watch_send_dropped kind=liveHeartRate reason=unreachable")
                throw WatchConnectivityBridgeError.notReachable
            }
            WCSession.default.sendMessage(dict, replyHandler: nil, errorHandler: nil)
            logger.info("watch_send_ok kind=liveHeartRate transport=message")

        case .setCompleted:
            if reachable {
                WCSession.default.sendMessage(dict, replyHandler: nil, errorHandler: nil)
                logger.info("watch_send_ok kind=setCompleted transport=message")
            } else {
                do {
                    try WCSession.default.updateApplicationContext(dict)
                    logger.info("watch_send_ok kind=setCompleted transport=applicationContext")
                } catch {
                    logger.error(
                        "watch_send_failed kind=setCompleted error=\(error.localizedDescription, privacy: .private)"
                    )
                    throw error
                }
            }

        case .workoutState, .watchScreenConfig:
            // Reverse direction from the watch's perspective, but keep a
            // safe fallback so future callers don't crash.
            do {
                try WCSession.default.updateApplicationContext(dict)
                logger.info("watch_send_ok kind=reverseDirection transport=applicationContext")
            } catch {
                logger.error(
                    "watch_send_failed kind=reverseDirection error=\(error.localizedDescription, privacy: .private)"
                )
                throw error
            }
        }
    }
}

extension DefaultWatchToPhoneSender: Sendable {}

// MARK: - WCDelegateShim (private NSObject bridge)
//
// The only place `@unchecked Sendable` remains is on this private nested type.
// Rationale (documented per §Constitution II):
//   * `WCSessionDelegate` is an `@objc` protocol; conforming types MUST
//     inherit from `NSObject`. NSObject subclasses cannot express checked
//     `Sendable` conformance in Swift 6 — that's a language/ObjC-runtime
//     boundary, not our choice.
//   * Mutable state is limited to a single weak `receiver` reference guarded
//     by `OSAllocatedUnfairLock`. Every callback path reads the receiver
//     through the lock. Payload dictionaries are handed to the receiver
//     synchronously on the delegate queue; the receiver is responsible for
//     decoding + actor-hopping (mirrors the phone-side pattern).
// This keeps the unchecked surface to the smallest possible slice.

private final class WCDelegateShim: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let logger: Logger
    private let receiverBox = OSAllocatedUnfairLock<ReceiverBox>(initialState: ReceiverBox())

    private struct ReceiverBox: Sendable {
        weak var receiver: (any WatchInboundReceiving)?
    }

    init(logger: Logger, receiver: (any WatchInboundReceiving)? = nil) {
        self.logger = logger
        super.init()
        if let receiver {
            receiverBox.withLock { $0.receiver = receiver }
        }
    }

    func setReceiver(_ receiver: any WatchInboundReceiving) {
        receiverBox.withLock { $0.receiver = receiver }
    }

    private func currentReceiver() -> (any WatchInboundReceiving)? {
        receiverBox.withLock { $0.receiver }
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        if let error {
            logger.error(
                "watch_wcsession_activation_failed error=\(error.localizedDescription, privacy: .private)"
            )
        } else {
            logger.info("watch_wcsession_activated state=\(activationState.rawValue, privacy: .public)")
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        logger.info("watch_wcsession_reachability_changed reachable=\(session.isReachable, privacy: .public)")
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        currentReceiver()?.inboundDidReceiveApplicationContext(applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        currentReceiver()?.inboundDidReceiveMessage(message)
    }
}

#endif // canImport(WatchConnectivity) && os(watchOS)
