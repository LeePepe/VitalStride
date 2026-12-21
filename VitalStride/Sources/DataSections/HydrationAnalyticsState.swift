import Foundation
import HealthKitService
import Observation
import OSLog

enum HydrationLoadState: Equatable, Sendable {
    case loading
    case empty(HydrationSummary)
    case error
    case populated(HydrationSummary)

    var summary: HydrationSummary? {
        switch self {
        case .empty(let summary), .populated(let summary):
            return summary
        case .loading, .error:
            return nil
        }
    }
}

enum HydrationMutationStatus: Equatable, Sendable {
    case idle
    case saving
    case deleting(UUID)
    case writeDenied
    case writeUnavailable
    case actionFailed
}

@MainActor
@Observable
final class HydrationAnalyticsState {
    private(set) var loadState: HydrationLoadState = .loading
    private(set) var isRefreshing = false
    private(set) var mutationStatus: HydrationMutationStatus = .idle
    private(set) var writeAuthorizationState: HydrationWriteAuthorizationState = .notDetermined
    private(set) var stepMilliliters: Double
    private(set) var goalMilliliters: Double

    private var loadGeneration: UInt64 = 0
    private var revocationEpoch: UInt64 = 0

    private let calculator = HydrationAnalyticsCalculator()
    private let preferencesDefaults: UserDefaults
    private let currentBundleIdentifier: String?
    private let logger = Logger(subsystem: "com.vitalstride", category: "HydrationAnalytics")

    init(
        preferencesDefaults: UserDefaults = HydrationPreferences.sharedDefaults,
        currentBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        self.preferencesDefaults = preferencesDefaults
        self.currentBundleIdentifier = currentBundleIdentifier
        self.stepMilliliters = HydrationPreferences.stepMilliliters(in: preferencesDefaults)
        self.goalMilliliters = HydrationPreferences.goalMilliliters(in: preferencesDefaults)
    }

    var summary: HydrationSummary {
        if let existing = loadState.summary {
            return existing
        }
        return calculator.summarize(
            from: [],
            goalMilliliters: goalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
    }

    var previewProgressRatio: Double? {
        guard goalMilliliters > 0 else { return nil }
        let projected = summary.todayTotalMilliliters + stepMilliliters
        return min(1, max(0, projected / goalMilliliters))
    }

    var canWriteHydration: Bool {
        #if os(iOS) || os(watchOS)
        writeAuthorizationState != .unavailable
        #else
        false
        #endif
    }

    func syncPreferencesFromDefaults() {
        stepMilliliters = HydrationPreferences.stepMilliliters(in: preferencesDefaults)
        goalMilliliters = HydrationPreferences.goalMilliliters(in: preferencesDefaults)
    }

    func incrementStep() {
        stepMilliliters = HydrationPreferences.adjustStep(
            by: HydrationPreferences.stepIncrementMilliliters,
            in: preferencesDefaults
        )
    }

    func decrementStep() {
        stepMilliliters = HydrationPreferences.adjustStep(
            by: -HydrationPreferences.stepIncrementMilliliters,
            in: preferencesDefaults
        )
    }

    func updateGoalMilliliters(
        _ newGoal: Double,
        cache: HealthDataCache,
        service: HealthKitService
    ) async {
        goalMilliliters = HydrationPreferences.setGoalMilliliters(newGoal, in: preferencesDefaults)
        await load(cache: cache, service: service, forceRefresh: false)
    }

    func resetForRevocation() {
        revocationEpoch &+= 1
        loadGeneration &+= 1
        isRefreshing = false
        mutationStatus = .idle
        let emptySummary = calculator.summarize(
            from: [],
            goalMilliliters: goalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
        loadState = .empty(emptySummary)
    }

    func load(
        cache: HealthDataCache,
        service: HealthKitService,
        forceRefresh: Bool = false,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        syncPreferencesFromDefaults()
        writeAuthorizationState = service.hydrationWriteAuthorizationStatus()

        loadGeneration &+= 1
        let generation = loadGeneration
        let epoch = revocationEpoch

        if loadState.summary == nil {
            loadState = .loading
        } else {
            isRefreshing = true
        }
        defer {
            if loadGeneration == generation {
                isRefreshing = false
            }
        }

        let range = Self.sevenDayDateInterval(asOf: asOf, calendar: calendar)
        do {
            let points: [HealthDataPoint]
            if forceRefresh {
                points = try await cache.refresh(for: .dietaryWater, dateRange: range)
            } else {
                points = try await cache.data(for: .dietaryWater, dateRange: range)
            }

            guard loadGeneration == generation, revocationEpoch == epoch else { return }
            let computed = calculator.summarize(
                from: points,
                goalMilliliters: goalMilliliters,
                currentBundleIdentifier: currentBundleIdentifier,
                asOf: asOf,
                calendar: calendar
            )
            let hasAnyEntry = computed.sevenDaySlots.contains { $0.entryCount > 0 }
            loadState = hasAnyEntry ? .populated(computed) : .empty(computed)
            logger.info("hydration_load status=ok slots=\(computed.sevenDaySlots.count)")
        } catch {
            guard loadGeneration == generation, revocationEpoch == epoch else { return }
            logger.error("hydration_load status=failed")
            if loadState.summary == nil {
                loadState = .error
            }
        }
    }

    @discardableResult
    func logWater(
        milliliters: Double? = nil,
        date: Date = Date(),
        cache: HealthDataCache,
        service: HealthKitService
    ) async -> Bool {
        let amount = milliliters ?? stepMilliliters
        guard HealthKitService.isValidHydrationAmount(amount) else {
            mutationStatus = .actionFailed
            return false
        }

        mutationStatus = .saving
        var authStatus = service.hydrationWriteAuthorizationStatus()
        writeAuthorizationState = authStatus

        if authStatus == .notDetermined {
            do {
                try await service.requestHydrationAuthorization()
            } catch {
                logger.error("hydration_auth status=failed")
                mutationStatus = .actionFailed
                return false
            }
            authStatus = service.hydrationWriteAuthorizationStatus()
            writeAuthorizationState = authStatus
        }

        switch authStatus {
        case .authorized:
            break
        case .denied:
            mutationStatus = .writeDenied
            return false
        case .unavailable, .notDetermined:
            mutationStatus = .writeUnavailable
            return false
        }

        do {
            _ = try await service.saveWaterIntake(
                milliliters: amount,
                date: date,
                clientCommandID: UUID()
            )
            mutationStatus = .idle
            await load(cache: cache, service: service, forceRefresh: true)
            return true
        } catch {
            logger.error("hydration_log status=failed")
            mutationStatus = .actionFailed
            return false
        }
    }

    @discardableResult
    func deleteOwnedEntry(
        _ entry: HydrationEntry,
        cache: HealthDataCache,
        service: HealthKitService
    ) async -> Bool {
        guard entry.isOwnedByCurrentApp else { return false }
        mutationStatus = .deleting(entry.id)
        do {
            let deleted = try await service.deleteOwnedWaterSample(
                id: entry.id,
                currentBundleIdentifier: currentBundleIdentifier
            )
            mutationStatus = .idle
            if deleted {
                await load(cache: cache, service: service, forceRefresh: true)
            }
            return deleted
        } catch {
            logger.error("hydration_delete status=failed")
            mutationStatus = .actionFailed
            return false
        }
    }

    @discardableResult
    func undoLastOwnedTodayEntry(
        cache: HealthDataCache,
        service: HealthKitService
    ) async -> Bool {
        guard let entry = summary.lastOwnedTodayEntry else { return false }
        return await deleteOwnedEntry(entry, cache: cache, service: service)
    }

    static func sevenDayDateInterval(asOf: Date, calendar: Calendar = .current) -> DateInterval {
        let todayStart = calendar.startOfDay(for: asOf)
        let start = calendar.date(byAdding: .day, value: -(HydrationAnalyticsCalculator.windowDayCount - 1), to: todayStart)
            ?? todayStart.addingTimeInterval(-6 * 86_400)
        let end = max(asOf, start.addingTimeInterval(1))
        return DateInterval(start: start, end: end)
    }
}

enum HydrationFormatting {
    static func litersText(_ milliliters: Double) -> String {
        let liters = max(0, milliliters) / 1_000.0
        return String(format: "%.2f L", liters)
    }

    static func compactLitersValue(_ milliliters: Double) -> String {
        let liters = max(0, milliliters) / 1_000.0
        return String(format: "%.2f", liters)
    }

    static func millilitersText(_ milliliters: Double) -> String {
        let rounded = Int(max(0, milliliters).rounded())
        return "\(rounded) mL"
    }

    static func percentText(_ ratio: Double) -> String {
        let clamped = min(1, max(0, ratio.isFinite ? ratio : 0))
        let percent = Int((clamped * 100).rounded())
        return "\(percent)%"
    }
}
