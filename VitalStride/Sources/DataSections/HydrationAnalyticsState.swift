import Foundation
import HealthKitService
import Observation
import OSLog
#if canImport(WidgetKit)
import WidgetKit
#endif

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

enum HydrationDeepLinkFeedback: Equatable, Sendable {
    case logged(milliliters: Double)
    case authorizationRequired
    case failed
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
    private(set) var revocationEpoch: UInt64 = 0
    private(set) var deepLinkFeedback: HydrationDeepLinkFeedback?
    var isDeepLinkFeedbackPresented = false
    var onSilentRevocationPurged: (@MainActor () async -> Void)?

    private var loadGeneration: UInt64 = 0
    private var processedDeepLinkCommandIDs: Set<UUID> = []
    private var lastAnonymousDeepLink: (milliliters: Int, timestamp: Date, commandID: UUID)?

    private let calculator = HydrationAnalyticsCalculator()
    private let preferencesDefaults: UserDefaults
    private let currentBundleIdentifier: String?
    private let logger = Logger(subsystem: "com.vitalstride", category: "HydrationAnalytics")
    private static let anonymousDeepLinkDedupWindow: TimeInterval = 5.0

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
        reloadWidgets()
    }

    func decrementStep() {
        stepMilliliters = HydrationPreferences.adjustStep(
            by: -HydrationPreferences.stepIncrementMilliliters,
            in: preferencesDefaults
        )
        reloadWidgets()
    }

    func updateGoalMilliliters(
        _ newGoal: Double,
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil
    ) async {
        goalMilliliters = HydrationPreferences.setGoalMilliliters(newGoal, in: preferencesDefaults)
        reloadWidgets()
        await load(cache: cache, service: service, coordinator: coordinator, forceRefresh: false)
    }

    func clearDeepLinkFeedback() {
        deepLinkFeedback = nil
        isDeepLinkFeedbackPresented = false
    }

    func resetForRevocation(newEpoch: UInt64? = nil) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        } else {
            revocationEpoch &+= 1
        }
        loadGeneration &+= 1
        isRefreshing = false
        mutationStatus = .idle
        clearDeepLinkFeedback()
        processedDeepLinkCommandIDs.removeAll()
        lastAnonymousDeepLink = nil
        let emptySummary = calculator.summarize(
            from: [],
            goalMilliliters: goalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
        loadState = .empty(emptySummary)
    }

    private func isContextValid(
        capturedGeneration: UInt64,
        capturedStateEpoch: UInt64,
        capturedCoordinatorEpoch: UInt64?,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard loadGeneration == capturedGeneration else { return false }
        guard revocationEpoch == capturedStateEpoch else { return false }
        if let coordinator {
            guard !coordinator.isPurgeInFlight else { return false }
            if let capturedCoordinatorEpoch, coordinator.revocationEpoch != capturedCoordinatorEpoch {
                return false
            }
        }
        return true
    }

    func revalidateOnForeground(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        if let coordinator, coordinator.isPurgeInFlight {
            return
        }
        loadGeneration &+= 1
        let capturedGeneration = loadGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch

        if let coordinator {
            let outcome = await coordinator.verifyComparableAccess(
                cache: cache,
                service: service,
                types: [.dietaryWater],
                calendar: calendar
            )
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return
            }
            switch outcome {
            case .revoked:
                _ = await coordinator.triggerRevocation(
                    cache: cache,
                    service: service,
                    reason: "hydration_foreground_revocation"
                )
                resetForRevocation(newEpoch: coordinator.revocationEpoch)
                await onSilentRevocationPurged?()
                return
            case .indeterminate:
                logger.info("hydration_revalidate status=indeterminate")
                return
            case .verified:
                break
            }
        }
        guard isContextValid(
            capturedGeneration: capturedGeneration,
            capturedStateEpoch: capturedStateEpoch,
            capturedCoordinatorEpoch: capturedCoordinatorEpoch,
            coordinator: coordinator
        ) else {
            return
        }
        await load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: true,
            asOf: asOf,
            calendar: calendar
        )
    }

    func load(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil,
        forceRefresh: Bool = false,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        guard !Task.isCancelled else { return }
        if let coordinator, coordinator.isPurgeInFlight {
            return
        }
        syncPreferencesFromDefaults()
        writeAuthorizationState = service.hydrationWriteAuthorizationStatus()

        loadGeneration &+= 1
        let generation = loadGeneration
        let epoch = revocationEpoch
        let coordinatorEpoch = coordinator?.revocationEpoch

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
                points = try await cache.refresh(.dietaryWater, in: range)
            } else {
                points = try await cache.data(for: .dietaryWater, in: range)
            }

            guard isContextValid(
                capturedGeneration: generation,
                capturedStateEpoch: epoch,
                capturedCoordinatorEpoch: coordinatorEpoch,
                coordinator: coordinator
            ) else {
                return
            }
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
            guard isContextValid(
                capturedGeneration: generation,
                capturedStateEpoch: epoch,
                capturedCoordinatorEpoch: coordinatorEpoch,
                coordinator: coordinator
            ) else {
                return
            }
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
        clientCommandID: UUID = UUID(),
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let coordinator, coordinator.isPurgeInFlight {
            return false
        }
        let amount = milliliters ?? stepMilliliters
        guard HealthKitService.isValidHydrationAmount(amount) else {
            mutationStatus = .actionFailed
            return false
        }

        let capturedGeneration = loadGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch
        mutationStatus = .saving
        var authStatus = service.hydrationWriteAuthorizationStatus()
        writeAuthorizationState = authStatus

        if authStatus == .notDetermined {
            do {
                try await service.requestHydrationAuthorization()
            } catch {
                guard isContextValid(
                    capturedGeneration: capturedGeneration,
                    capturedStateEpoch: capturedStateEpoch,
                    capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                logger.error("hydration_auth status=failed")
                mutationStatus = .actionFailed
                return false
            }
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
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
                clientCommandID: clientCommandID
            )
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            mutationStatus = .idle
            reloadWidgets()
            await load(cache: cache, service: service, coordinator: coordinator, forceRefresh: true)
            return true
        } catch {
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            logger.error("hydration_log status=failed")
            mutationStatus = .actionFailed
            return false
        }
    }

    func handleDeepLinkLog(
        milliliters: Double,
        commandID: UUID? = nil,
        date: Date = Date(),
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil
    ) async -> HydrationDeepLinkFeedback? {
        guard !Task.isCancelled else { return nil }
        if let coordinator, coordinator.isPurgeInFlight {
            return nil
        }
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch

        let resolvedCommandID: UUID
        if let commandID {
            if processedDeepLinkCommandIDs.contains(commandID) {
                let feedback = HydrationDeepLinkFeedback.logged(milliliters: milliliters)
                deepLinkFeedback = feedback
                isDeepLinkFeedbackPresented = true
                return feedback
            }
            resolvedCommandID = commandID
        } else {
            let intAmount = Int(milliliters.rounded())
            if let last = lastAnonymousDeepLink,
               last.milliliters == intAmount,
               abs(date.timeIntervalSince(last.timestamp)) <= Self.anonymousDeepLinkDedupWindow
            {
                let feedback = HydrationDeepLinkFeedback.logged(milliliters: milliliters)
                deepLinkFeedback = feedback
                isDeepLinkFeedbackPresented = true
                return feedback
            }
            let generated = UUID()
            resolvedCommandID = generated
        }

        let succeeded = await logWater(
            milliliters: milliliters,
            date: date,
            clientCommandID: resolvedCommandID,
            cache: cache,
            service: service,
            coordinator: coordinator
        )
        guard !Task.isCancelled,
              revocationEpoch == capturedStateEpoch,
              coordinator?.isPurgeInFlight != true,
              capturedCoordinatorEpoch == nil || coordinator?.revocationEpoch == capturedCoordinatorEpoch
        else {
            clearDeepLinkFeedback()
            return nil
        }

        let feedback: HydrationDeepLinkFeedback
        if succeeded {
            if let commandID {
                processedDeepLinkCommandIDs.insert(commandID)
            } else {
                lastAnonymousDeepLink = (
                    milliliters: Int(milliliters.rounded()),
                    timestamp: date,
                    commandID: resolvedCommandID
                )
            }
            feedback = .logged(milliliters: milliliters)
        } else if mutationStatus == .writeDenied || mutationStatus == .writeUnavailable {
            feedback = .authorizationRequired
        } else {
            feedback = .failed
        }
        deepLinkFeedback = feedback
        isDeepLinkFeedbackPresented = true
        return feedback
    }

    @discardableResult
    func deleteOwnedEntry(
        _ entry: HydrationEntry,
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let coordinator, coordinator.isPurgeInFlight {
            return false
        }
        guard entry.isOwnedByCurrentApp else { return false }
        let capturedGeneration = loadGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch
        mutationStatus = .deleting(entry.id)
        do {
            let deleted = try await service.deleteOwnedWaterSample(id: entry.id)
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            mutationStatus = .idle
            if deleted {
                reloadWidgets()
                await load(cache: cache, service: service, coordinator: coordinator, forceRefresh: true)
            }
            return deleted
        } catch {
            guard isContextValid(
                capturedGeneration: capturedGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            logger.error("hydration_delete status=failed")
            mutationStatus = .actionFailed
            return false
        }
    }

    private func reloadWidgets() {
        #if canImport(WidgetKit) && !os(watchOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    @discardableResult
    func undoLastOwnedTodayEntry(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator? = nil
    ) async -> Bool {
        guard let entry = summary.lastOwnedTodayEntry else { return false }
        return await deleteOwnedEntry(entry, cache: cache, service: service, coordinator: coordinator)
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
