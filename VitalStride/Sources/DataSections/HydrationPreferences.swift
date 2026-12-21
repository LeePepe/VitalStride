import Foundation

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

    static func logDeepLinkURL(milliliters: Double) -> URL? {
        let clamped = Int(clampStep(milliliters).rounded())
        var components = URLComponents()
        components.scheme = "vitalstride"
        components.host = "hydration"
        components.path = "/log"
        components.queryItems = [
            URLQueryItem(name: "ml", value: String(clamped)),
        ]
        return components.url
    }

    static func detailDeepLinkURL() -> URL? {
        var components = URLComponents()
        components.scheme = "vitalstride"
        components.host = "hydration"
        return components.url
    }
}
