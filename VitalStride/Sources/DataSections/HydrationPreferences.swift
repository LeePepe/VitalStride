import Foundation

enum HydrationDeepLinkAction: Equatable, Sendable {
    case openDetail
    case logWater(milliliters: Double, commandID: UUID?)
}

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

    static func logDeepLinkURL(milliliters: Double, commandID: UUID = UUID()) -> URL? {
        let clamped = Int(clampStep(milliliters).rounded())
        var components = URLComponents()
        components.scheme = "vitalstride"
        components.host = "hydration"
        components.path = "/log"
        components.queryItems = [
            URLQueryItem(name: "ml", value: String(clamped)),
            URLQueryItem(name: "cmd", value: commandID.uuidString.lowercased()),
        ]
        return components.url
    }

    static func detailDeepLinkURL() -> URL? {
        var components = URLComponents()
        components.scheme = "vitalstride"
        components.host = "hydration"
        return components.url
    }

    /// Parses `vitalstride://hydration` and `vitalstride://hydration/log?ml=<50...1000>[&cmd=<UUID>]`.
    /// Strictly enforces exact parameter contracts:
    /// - `openDetail` accepts no query items;
    /// - `log` requires exactly one integer `ml` parameter within `50...1000`, allows at most one
    ///   optional valid UUID `cmd` parameter, and rejects duplicate, unknown, non-integer, or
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
            return .openDetail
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

        var commandID: UUID?
        if let cmdText = cmdValues.first {
            guard let parsedUUID = UUID(uuidString: cmdText) else {
                return nil
            }
            commandID = parsedUUID
        }

        return .logWater(milliliters: Double(intAmount), commandID: commandID)
    }
}
