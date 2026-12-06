import Foundation

// MARK: - HeartRateZone

/// Five-tier `%MaxHR` training intensity zone (`Z1`–`Z5`).
///
/// Shared across watchOS and iOS active workout views so both devices present
/// consistent zone classification without duplicating threshold math.
///
/// Privacy (Constitution §I): This enum represents an intensity bucket only.
/// Callers must never log raw `bpm`, birth year, age, or personal `maxHeartRate`.
public enum HeartRateZone: Int, CaseIterable, Sendable, Codable, Equatable {
    case z1 = 1
    case z2 = 2
    case z3 = 3
    case z4 = 4
    case z5 = 5
}

// MARK: - HeartRateZoneCalculator

/// Pure, stateless `%MaxHR` heart-rate zone calculator (`Z1`–`Z5`).
///
/// Uses the classic `220 - age` estimate (clamped to `[110, 210]` BPM for ages
/// in `10...110`), falling back cleanly to `defaultFallbackMaxHR` (`190` BPM)
/// whenever age/date-of-birth is unavailable, unauthorized, or outside valid
/// physiological bounds.
public struct HeartRateZoneCalculator: Sendable {
    /// Default fallback maximum heart rate when user age is unavailable or out
    /// of physiological bounds.
    public static let defaultFallbackMaxHR: Int = 190

    /// Accepted physiological age range (inclusive) for deriving `220 - age`.
    public static let validAgeRange: ClosedRange<Int> = 10...110

    /// Lower and upper bounds applied to age-derived maximum heart rate.
    public static let maxHeartRateRange: ClosedRange<Int> = 110...210

    public init() {}

    /// Compute estimated maximum heart rate from an optional age in years.
    ///
    /// - Parameter ageYears: User age in whole years. Values outside `10...110`
    ///   or `nil` fall back to `defaultFallbackMaxHR` (`190`).
    /// - Returns: `min(210, max(110, 220 - age))` for valid ages, else `190`.
    public static func maxHeartRate(ageYears: Int?) -> Int {
        guard let ageYears, validAgeRange.contains(ageYears) else {
            return defaultFallbackMaxHR
        }
        return min(maxHeartRateRange.upperBound, max(maxHeartRateRange.lowerBound, 220 - ageYears))
    }

    /// Compute estimated maximum heart rate from an optional birth year and
    /// reference calendar year.
    public static func maxHeartRate(birthYear: Int?, currentYear: Int) -> Int {
        guard let birthYear else {
            return defaultFallbackMaxHR
        }
        return maxHeartRate(ageYears: currentYear - birthYear)
    }

    /// Classify an integer heart rate (`bpm`) into `Z1`–`Z5` given `maxHeartRate`.
    ///
    /// Thresholds by ratio `Double(bpm) / Double(max(1, maxHeartRate))`:
    /// - `< 0.60` → `.z1`
    /// - `0.60 ..< 0.70` → `.z2`
    /// - `0.70 ..< 0.80` → `.z3`
    /// - `0.80 ..< 0.90` → `.z4`
    /// - `>= 0.90` → `.z5`
    public static func zone(
        forBPM bpm: Int,
        maxHeartRate: Int = defaultFallbackMaxHR
    ) -> HeartRateZone {
        zone(forBPM: Double(bpm), maxHeartRate: maxHeartRate)
    }

    /// Classify a floating-point heart rate (`bpm`) into `Z1`–`Z5` given `maxHeartRate`.
    public static func zone(
        forBPM bpm: Double,
        maxHeartRate: Int = defaultFallbackMaxHR
    ) -> HeartRateZone {
        guard bpm.isFinite else { return .z1 }
        let denominator = Double(max(1, maxHeartRate))
        let ratio = bpm / denominator
        switch ratio {
        case ..<0.60:
            return .z1
        case 0.60..<0.70:
            return .z2
        case 0.70..<0.80:
            return .z3
        case 0.80..<0.90:
            return .z4
        default:
            return .z5
        }
    }
}
