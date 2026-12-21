import Foundation
#if canImport(AppIntents) && os(iOS)
import AppIntents
#endif

enum HydrationDeepLinkAction: Equatable, Sendable {
    /// Navigates to Hydration Detail. An optional `suggestedMilliliters` only pre-selects
    /// the step amount for explicit user confirmation — external URLs NEVER auto-write HealthKit.
    case openDetail(suggestedMilliliters: Double? = nil)
}

/// Trusted in-process quick-log command issued by VitalStride's own `QuickLogHydrationIntent`.
/// Carries a fresh per-tap `commandID` generated at tap execution time (never frozen in a
/// WidgetKit `TimelineEntry`) and never persists health values to disk.
struct HydrationQuickLogCommand: Equatable, Sendable {
    let milliliters: Double
    let commandID: UUID
}

extension Notification.Name {
    static let vitalStrideQuickLogHydrationRequested = Notification.Name(
        "com.vitalstride.hydration.quickLogRequested"
    )
}

enum HydrationQuickLogNotificationKey {
    static let milliliters = "milliliters"
    static let commandID = "commandID"
}

/// In-process trusted FIFO bridge between `QuickLogHydrationIntent` (which runs in the main iOS app
/// process via `openAppWhenRun = true`) and the root SwiftUI view hierarchy (`ContentView`).
/// Holds pending commands strictly in memory (never persisted to `UserDefaults`) so rapid consecutive
/// widget taps are queued in FIFO order without overwriting prior commands.
@MainActor
final class HydrationQuickLogBridge {
    static let shared = HydrationQuickLogBridge()

    private(set) var pendingCommands: [HydrationQuickLogCommand] = []

    private init() {}

    func enqueue(_ command: HydrationQuickLogCommand) {
        pendingCommands.append(command)
        NotificationCenter.default.post(
            name: .vitalStrideQuickLogHydrationRequested,
            object: nil,
            userInfo: [
                HydrationQuickLogNotificationKey.milliliters: command.milliliters,
                HydrationQuickLogNotificationKey.commandID: command.commandID.uuidString,
            ]
        )
    }

    func dequeueNextCommand() -> HydrationQuickLogCommand? {
        guard !pendingCommands.isEmpty else { return nil }
        return pendingCommands.removeFirst()
    }

    func drainPendingCommands() -> [HydrationQuickLogCommand] {
        let drained = pendingCommands
        pendingCommands.removeAll()
        return drained
    }

    func clearPendingCommands() {
        pendingCommands.removeAll()
    }
}

#if canImport(AppIntents) && os(iOS)
/// Trusted widget quick-log intent (`openAppWhenRun = true`).
/// Runs in the main iOS app process when the user taps the widget's `+<step> mL` button,
/// generating a fresh per-tap `UUID()` at execution time so consecutive taps are never
/// collapsed by a frozen TimelineEntry UUID, while preventing external URLs from forging writes.
struct QuickLogHydrationIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick Log Water"
    static let description = IntentDescription(
        "Opens VitalStride and logs the selected water volume to Apple Health."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Volume (mL)")
    var milliliters: Int

    init() {
        self.milliliters = Int(HydrationPreferences.defaultStepMilliliters)
    }

    init(milliliters: Int) {
        self.milliliters = Int(HydrationPreferences.clampStep(Double(milliliters)).rounded())
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let clamped = HydrationPreferences.clampStep(Double(milliliters))
        let command = HydrationQuickLogCommand(milliliters: clamped, commandID: UUID())
        HydrationQuickLogBridge.shared.enqueue(command)
        return .result()
    }
}
#endif

/// Non-health user preferences for hydration tracking (`stepMilliliters` and `goalMilliliters`).
///
/// Privacy (Constitution §I): This store holds ONLY user-configured UI step and daily goal
/// preferences. It MUST NEVER store actual intake amounts, daily totals, progress percentages,
/// or sample histories.
enum HydrationPreferences {
    static let appGroupIdentifier = "group.com.leepepe.vitalstride"

    static let defaultStepMilliliters: Double = 250
    static let minStepMilliliters: Double = 50
    static let maxStepMilliliters: Double = 1_000
    static let stepIncrementMilliliters: Double = 50

    static let defaultGoalMilliliters: Double = 2_000
    static let minGoalMilliliters: Double = 500
    static let maxGoalMilliliters: Double = 6_000
    static let goalIncrementMilliliters: Double = 100

    static let stepStorageKey = "hydration_step_milliliters"
    static let goalStorageKey = "hydration_goal_milliliters"

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    static func stepMilliliters(in defaults: UserDefaults = sharedDefaults) -> Double {
        guard defaults.object(forKey: stepStorageKey) != nil else {
            return defaultStepMilliliters
        }
        let raw = defaults.double(forKey: stepStorageKey)
        return clampStep(raw)
    }

    @discardableResult
    static func setStepMilliliters(_ value: Double, in defaults: UserDefaults = sharedDefaults) -> Double {
        let clamped = clampStep(value)
        defaults.set(clamped, forKey: stepStorageKey)
        return clamped
    }

    @discardableResult
    static func adjustStep(by deltaMilliliters: Double, in defaults: UserDefaults = sharedDefaults) -> Double {
        let current = stepMilliliters(in: defaults)
        return setStepMilliliters(current + deltaMilliliters, in: defaults)
    }

    static func goalMilliliters(in defaults: UserDefaults = sharedDefaults) -> Double {
        guard defaults.object(forKey: goalStorageKey) != nil else {
            return defaultGoalMilliliters
        }
        let raw = defaults.double(forKey: goalStorageKey)
        return clampGoal(raw)
    }

    @discardableResult
    static func setGoalMilliliters(_ value: Double, in defaults: UserDefaults = sharedDefaults) -> Double {
        let clamped = clampGoal(value)
        defaults.set(clamped, forKey: goalStorageKey)
        return clamped
    }

    static func clampStep(_ value: Double) -> Double {
        guard value.isFinite else { return defaultStepMilliliters }
        let snapped = (value / stepIncrementMilliliters).rounded() * stepIncrementMilliliters
        return min(maxStepMilliliters, max(minStepMilliliters, snapped))
    }

    static func clampGoal(_ value: Double) -> Double {
        guard value.isFinite else { return defaultGoalMilliliters }
        let snapped = (value / goalIncrementMilliliters).rounded() * goalIncrementMilliliters
        return min(maxGoalMilliliters, max(minGoalMilliliters, snapped))
    }

    static func detailDeepLinkURL() -> URL? {
        var components = URLComponents()
        components.scheme = "vitalstride"
        components.host = "hydration"
        return components.url
    }

    /// Parses `vitalstride://hydration` and `vitalstride://hydration/log?ml=<50...1000>[&cmd=<UUID>]`.
    ///
    /// Security: External URLs NEVER trigger an automatic HealthKit write. Both forms resolve to
    /// `.openDetail(...)`, where a valid `ml` only pre-selects the step amount for explicit user
    /// confirmation inside `HydrationDetailView`.
    ///
    /// Parameter contract:
    /// - `openDetail` accepts no query items;
    /// - `/log` requires exactly one ASCII integer `ml` parameter within `50...1000`, allows at most
    ///   one optional valid UUID `cmd` parameter, and rejects duplicate, unknown, non-integer, or
    ///   out-of-range query parameters.
    static func parseDeepLink(_ url: URL) -> HydrationDeepLinkAction? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "vitalstride",
              components.host?.lowercased() == "hydration"
        else {
            return nil
        }

        let normalizedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if normalizedPath.isEmpty {
            guard (components.queryItems ?? []).isEmpty else {
                return nil
            }
            return .openDetail(suggestedMilliliters: nil)
        }
        guard normalizedPath == "log" else {
            return nil
        }
        guard let queryItems = components.queryItems, !queryItems.isEmpty else {
            return nil
        }

        var mlValues: [String] = []
        var cmdValues: [String] = []
        for item in queryItems {
            switch item.name.lowercased() {
            case "ml":
                guard let value = item.value, !value.isEmpty else { return nil }
                mlValues.append(value)
            case "cmd":
                guard let value = item.value, !value.isEmpty else { return nil }
                cmdValues.append(value)
            default:
                return nil
            }
        }

        guard mlValues.count == 1, cmdValues.count <= 1 else {
            return nil
        }
        let mlText = mlValues[0]
        guard mlText.allSatisfy(\.isASCII),
              mlText.allSatisfy(\.isNumber),
              let intAmount = Int(mlText),
              intAmount >= Int(minStepMilliliters),
              intAmount <= Int(maxStepMilliliters)
        else {
            return nil
        }

        if let cmdText = cmdValues.first {
            guard UUID(uuidString: cmdText) != nil else {
                return nil
            }
        }

        return .openDetail(suggestedMilliliters: clampStep(Double(intAmount)))
    }
}
