import Foundation

public struct HydrationEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let milliliters: Double
    public let sourceName: String?
    public let sourceBundleIdentifier: String?
    public let isOwnedByCurrentApp: Bool

    public init(
        id: UUID,
        timestamp: Date,
        milliliters: Double,
        sourceName: String?,
        sourceBundleIdentifier: String?,
        isOwnedByCurrentApp: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.milliliters = milliliters
        self.sourceName = sourceName
        self.sourceBundleIdentifier = sourceBundleIdentifier
        self.isOwnedByCurrentApp = isOwnedByCurrentApp
    }
}

public struct HydrationDaySlot: Identifiable, Sendable, Equatable {
    public var id: Date { dayDate }
    public let dayDate: Date
    public let totalMilliliters: Double
    public let entryCount: Int
    public let goalMet: Bool
    public let entries: [HydrationEntry]

    public init(
        dayDate: Date,
        totalMilliliters: Double,
        entryCount: Int,
        goalMet: Bool,
        entries: [HydrationEntry]
    ) {
        self.dayDate = dayDate
        self.totalMilliliters = totalMilliliters
        self.entryCount = entryCount
        self.goalMet = goalMet
        self.entries = entries
    }
}

public struct HydrationSummary: Sendable, Equatable {
    public let goalMilliliters: Double
    public let todayTotalMilliliters: Double
    public let todayRemainingMilliliters: Double
    public let todayProgressRatio: Double
    public let todayEntries: [HydrationEntry]
    public let lastOwnedTodayEntry: HydrationEntry?
    public let sevenDaySlots: [HydrationDaySlot]
    /// Average daily intake across the 7-day calendar window (total intake divided by 7 days,
    /// where unlogged days contribute 0 mL).
    public let sevenDayAverageMilliliters: Double
    public let sevenDayGoalMetCount: Int

    public init(
        goalMilliliters: Double,
        todayTotalMilliliters: Double,
        todayRemainingMilliliters: Double,
        todayProgressRatio: Double,
        todayEntries: [HydrationEntry],
        lastOwnedTodayEntry: HydrationEntry?,
        sevenDaySlots: [HydrationDaySlot],
        sevenDayAverageMilliliters: Double,
        sevenDayGoalMetCount: Int
    ) {
        self.goalMilliliters = goalMilliliters
        self.todayTotalMilliliters = todayTotalMilliliters
        self.todayRemainingMilliliters = todayRemainingMilliliters
        self.todayProgressRatio = todayProgressRatio
        self.todayEntries = todayEntries
        self.lastOwnedTodayEntry = lastOwnedTodayEntry
        self.sevenDaySlots = sevenDaySlots
        self.sevenDayAverageMilliliters = sevenDayAverageMilliliters
        self.sevenDayGoalMetCount = sevenDayGoalMetCount
    }
}

public struct HydrationAnalyticsCalculator: Sendable {
    public static let defaultGoalMilliliters: Double = 2_000
    public static let windowDayCount: Int = 7

    public init() {}

    public func summarize(
        from dataPoints: [HealthDataPoint],
        goalMilliliters: Double = defaultGoalMilliliters,
        currentBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) -> HydrationSummary {
        let sanitizedGoal = (goalMilliliters.isFinite && goalMilliliters > 0) ? goalMilliliters : 0
        let normalizedCurrentBundle = normalizedBundleIdentifier(currentBundleIdentifier)
        let todayStart = calendar.startOfDay(for: asOf)

        var slotDates: [Date] = []
        slotDates.reserveCapacity(Self.windowDayCount)
        for offset in stride(from: -(Self.windowDayCount - 1), through: 0, by: 1) {
            if let dayDate = calendar.date(byAdding: .day, value: offset, to: todayStart) {
                slotDates.append(calendar.startOfDay(for: dayDate))
            }
        }

        let windowStart = slotDates.first ?? todayStart
        var entriesByDay: [Date: [HydrationEntry]] = [:]

        for point in dataPoints {
            guard point.sampleType == .dietaryWater else { continue }
            guard point.startDate <= asOf else { continue }
            guard point.value.isFinite, point.value > 0 else { continue }

            let dayStart = calendar.startOfDay(for: point.startDate)
            guard dayStart >= windowStart, dayStart <= todayStart else { continue }

            let pointBundle = normalizedBundleIdentifier(point.sourceBundleIdentifier)
            let isOwned = normalizedCurrentBundle != nil && pointBundle == normalizedCurrentBundle

            let entry = HydrationEntry(
                id: point.id,
                timestamp: point.startDate,
                milliliters: point.value,
                sourceName: point.sourceName,
                sourceBundleIdentifier: point.sourceBundleIdentifier,
                isOwnedByCurrentApp: isOwned
            )
            entriesByDay[dayStart, default: []].append(entry)
        }

        var slots: [HydrationDaySlot] = []
        slots.reserveCapacity(slotDates.count)
        var sevenDayTotal: Double = 0
        var goalMetCount = 0

        for dayDate in slotDates {
            let sortedEntries = (entriesByDay[dayDate] ?? []).sorted { lhs, rhs in
                if lhs.timestamp != rhs.timestamp {
                    return lhs.timestamp > rhs.timestamp
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }
            let total = sortedEntries.reduce(0.0) { $0 + $1.milliliters }
            let goalMet = sanitizedGoal > 0 && total >= sanitizedGoal
            if goalMet {
                goalMetCount += 1
            }
            sevenDayTotal += total

            slots.append(
                HydrationDaySlot(
                    dayDate: dayDate,
                    totalMilliliters: total,
                    entryCount: sortedEntries.count,
                    goalMet: goalMet,
                    entries: sortedEntries
                )
            )
        }

        let todaySlot = slots.last
        let todayTotal = todaySlot?.totalMilliliters ?? 0
        let todayEntries = todaySlot?.entries ?? []
        let todayRemaining = max(0, sanitizedGoal - todayTotal)
        let todayProgressRatio: Double = if sanitizedGoal > 0 {
            min(1, max(0, todayTotal / sanitizedGoal))
        } else {
            0
        }
        let lastOwnedTodayEntry = todayEntries.first(where: \.isOwnedByCurrentApp)
        let sevenDayAverage = slots.isEmpty ? 0 : sevenDayTotal / Double(slots.count)

        return HydrationSummary(
            goalMilliliters: sanitizedGoal,
            todayTotalMilliliters: todayTotal,
            todayRemainingMilliliters: todayRemaining,
            todayProgressRatio: todayProgressRatio,
            todayEntries: todayEntries,
            lastOwnedTodayEntry: lastOwnedTodayEntry,
            sevenDaySlots: slots,
            sevenDayAverageMilliliters: sevenDayAverage,
            sevenDayGoalMetCount: goalMetCount
        )
    }

    private func normalizedBundleIdentifier(_ identifier: String?) -> String? {
        guard let trimmed = identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
