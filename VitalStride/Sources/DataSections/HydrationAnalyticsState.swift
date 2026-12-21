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

    private var readGeneration: UInt64 = 0
    private var mutationGeneration: UInt64 = 0
    private var verificationGeneration: UInt64 = 0
    private var activeVerificationGeneration: UInt64?
    private(set) var isAccessVerified = false
    private var verifiedCoordinatorEpoch: UInt64?
    private var inFlightCommandTasks: [UUID: (token: UUID, task: Task<Bool, Never>)] = [:]
    private var completedCommandIDs: Set<UUID> = []

    private var isVerificationInFlight: Bool {
        activeVerificationGeneration == verificationGeneration
    }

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
        reloadWidgets()
    }

    func decrementStep() {
        stepMilliliters = HydrationPreferences.adjustStep(
            by: -HydrationPreferences.stepIncrementMilliliters,
            in: preferencesDefaults
        )
        reloadWidgets()
    }

    func applySuggestedStep(_ milliliters: Double) {
        stepMilliliters = HydrationPreferences.setStepMilliliters(milliliters, in: preferencesDefaults)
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
        await refreshThroughVerificationGate(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: false
        )
    }

    func clearDeepLinkFeedback() {
        deepLinkFeedback = nil
        isDeepLinkFeedbackPresented = false
    }

    /// Hides in-memory health data and feedback without purging persisted caches when foreground
    /// access verification returns `.indeterminate` (transient failure, not confirmed revocation).
    func hideUnverifiedData() {
        isAccessVerified = false
        verifiedCoordinatorEpoch = nil
        readGeneration &+= 1
        isRefreshing = false
        clearDeepLinkFeedback()
        let emptySummary = calculator.summarize(
            from: [],
            goalMilliliters: goalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
        loadState = .empty(emptySummary)
    }

    func resetForRevocation(newEpoch: UInt64? = nil) {
        if let newEpoch {
            revocationEpoch = max(revocationEpoch, newEpoch)
        } else {
            revocationEpoch &+= 1
        }
        isAccessVerified = false
        verifiedCoordinatorEpoch = nil
        verificationGeneration &+= 1
        activeVerificationGeneration = nil
        readGeneration &+= 1
        mutationGeneration &+= 1
        isRefreshing = false
        mutationStatus = .idle
        clearDeepLinkFeedback()
        for entry in inFlightCommandTasks.values {
            entry.task.cancel()
        }
        inFlightCommandTasks.removeAll()
        completedCommandIDs.removeAll()
        let emptySummary = calculator.summarize(
            from: [],
            goalMilliliters: goalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
        loadState = .empty(emptySummary)
    }

    private func hasVerifiedAccess(for coordinator: HealthRevocationCoordinator?) -> Bool {
        guard let coordinator else { return true }
        guard !coordinator.isPurgeInFlight, !isVerificationInFlight else { return false }
        return isAccessVerified && verifiedCoordinatorEpoch == coordinator.revocationEpoch
    }

    private func refreshThroughVerificationGate(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?,
        forceRefresh: Bool,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        if coordinator == nil {
            await load(
                cache: cache,
                service: service,
                coordinator: nil,
                forceRefresh: forceRefresh,
                asOf: asOf,
                calendar: calendar
            )
        } else if isVerificationInFlight {
            return
        } else if hasVerifiedAccess(for: coordinator) {
            await load(
                cache: cache,
                service: service,
                coordinator: coordinator,
                forceRefresh: forceRefresh,
                asOf: asOf,
                calendar: calendar
            )
        } else {
            await revalidateOnForeground(
                cache: cache,
                service: service,
                coordinator: coordinator,
                forceRefresh: forceRefresh,
                asOf: asOf,
                calendar: calendar
            )
        }
    }

    private func isReadContextValid(
        capturedReadGeneration: UInt64,
        capturedStateEpoch: UInt64,
        capturedCoordinatorEpoch: UInt64?,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard readGeneration == capturedReadGeneration else { return false }
        guard revocationEpoch == capturedStateEpoch else { return false }
        if let coordinator {
            guard !coordinator.isPurgeInFlight else { return false }
            if let capturedCoordinatorEpoch, coordinator.revocationEpoch != capturedCoordinatorEpoch {
                return false
            }
        }
        return true
    }

    private func isMutationContextValid(
        capturedMutationGeneration: UInt64,
        capturedStateEpoch: UInt64,
        capturedCoordinatorEpoch: UInt64?,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard mutationGeneration == capturedMutationGeneration else { return false }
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
        forceRefresh: Bool = true,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async {
        if let coordinator, coordinator.isPurgeInFlight {
            return
        }
        if let coordinator {
            let verified = await verifyCoordinatorAccess(
                cache: cache,
                service: service,
                coordinator: coordinator,
                calendar: calendar
            )
            guard verified else {
                return
            }
        }
        guard !Task.isCancelled, hasVerifiedAccess(for: coordinator) else {
            return
        }
        await load(
            cache: cache,
            service: service,
            coordinator: coordinator,
            forceRefresh: forceRefresh,
            asOf: asOf,
            calendar: calendar
        )
    }

    private func verifyCoordinatorAccess(
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator,
        calendar: Calendar
    ) async -> Bool {
        verificationGeneration &+= 1
        let capturedVerificationGeneration = verificationGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator.revocationEpoch
        activeVerificationGeneration = capturedVerificationGeneration
        defer {
            if activeVerificationGeneration == capturedVerificationGeneration {
                activeVerificationGeneration = nil
            }
        }

        let outcome = await coordinator.verifyComparableAccess(
            cache: cache,
            service: service,
            types: [.dietaryWater],
            calendar: calendar
        )
        guard !Task.isCancelled,
              verificationGeneration == capturedVerificationGeneration,
              revocationEpoch == capturedStateEpoch,
              !coordinator.isPurgeInFlight,
              coordinator.revocationEpoch == capturedCoordinatorEpoch
        else {
            return false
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
            return false
        case .indeterminate:
            logger.info("hydration_revalidate status=indeterminate")
            hideUnverifiedData()
            return false
        case .verified:
            isAccessVerified = true
            verifiedCoordinatorEpoch = coordinator.revocationEpoch
            return true
        }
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
        if coordinator != nil, isVerificationInFlight {
            return
        }
        if let coordinator, !hasVerifiedAccess(for: coordinator) {
            await revalidateOnForeground(
                cache: cache,
                service: service,
                coordinator: coordinator,
                forceRefresh: forceRefresh,
                asOf: asOf,
                calendar: calendar
            )
            return
        }
        syncPreferencesFromDefaults()
        writeAuthorizationState = service.hydrationWriteAuthorizationStatus()

        readGeneration &+= 1
        let generation = readGeneration
        let epoch = revocationEpoch
        let coordinatorEpoch = coordinator?.revocationEpoch

        if loadState.summary == nil {
            loadState = .loading
        } else {
            isRefreshing = true
        }
        defer {
            if readGeneration == generation {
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

            guard isReadContextValid(
                capturedReadGeneration: generation,
                capturedStateEpoch: epoch,
                capturedCoordinatorEpoch: coordinatorEpoch,
                coordinator: coordinator
            ), hasVerifiedAccess(for: coordinator) else {
                return
            }
            let computed = calculator.summarize(
                from: points,
                goalMilliliters: goalMilliliters,
                currentBundleIdentifier: currentBundleIdentifier,
                asOf: asOf,
                calendar: calendar
            )
            if let latestObservedSampleStart = points
                .filter({ $0.sampleType == .dietaryWater && $0.startDate <= asOf })
                .map(\.startDate)
                .max() {
                await cache.recordObservedDay(
                    latestObservedSampleStart,
                    for: .dietaryWater,
                    calendar: calendar
                )
                guard isReadContextValid(
                    capturedReadGeneration: generation,
                    capturedStateEpoch: epoch,
                    capturedCoordinatorEpoch: coordinatorEpoch,
                    coordinator: coordinator
                ), hasVerifiedAccess(for: coordinator) else {
                    return
                }
            }
            let hasAnyEntry = computed.sevenDaySlots.contains { $0.entryCount > 0 }
            loadState = hasAnyEntry ? .populated(computed) : .empty(computed)
            logger.info("hydration_load status=ok slots=\(computed.sevenDaySlots.count)")
        } catch {
            guard isReadContextValid(
                capturedReadGeneration: generation,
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

        if completedCommandIDs.contains(clientCommandID) {
            return true
        }
        if let existing = inFlightCommandTasks[clientCommandID] {
            return await existing.task.value
        }

        let taskToken = UUID()
        let capturedMutationGeneration = mutationGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch
        let saveTask = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            self.mutationStatus = .saving
            var terminalStatus: HydrationMutationStatus = .idle
            defer {
                if self.inFlightCommandTasks[clientCommandID]?.token == taskToken {
                    self.inFlightCommandTasks.removeValue(forKey: clientCommandID)
                }
                if self.mutationGeneration == capturedMutationGeneration {
                    self.mutationStatus = terminalStatus
                }
            }

            var authStatus = service.hydrationWriteAuthorizationStatus()
            self.writeAuthorizationState = authStatus

            if authStatus == .notDetermined {
                do {
                    try await service.requestHydrationAuthorization()
                } catch {
                    guard self.isMutationContextValid(
                        capturedMutationGeneration: capturedMutationGeneration,
                        capturedStateEpoch: capturedStateEpoch,
                        capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                        coordinator: coordinator
                    ) else {
                        return false
                    }
                    self.logger.error("hydration_auth status=failed")
                    terminalStatus = .actionFailed
                    return false
                }
                guard self.isMutationContextValid(
                    capturedMutationGeneration: capturedMutationGeneration,
                    capturedStateEpoch: capturedStateEpoch,
                    capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                authStatus = service.hydrationWriteAuthorizationStatus()
                self.writeAuthorizationState = authStatus
            }

            switch authStatus {
            case .authorized:
                break
            case .denied:
                terminalStatus = .writeDenied
                return false
            case .unavailable, .notDetermined:
                terminalStatus = .writeUnavailable
                return false
            }

            do {
                _ = try await service.saveWaterIntake(
                    milliliters: amount,
                    date: date,
                    clientCommandID: clientCommandID
                )
                self.completedCommandIDs.insert(clientCommandID)

                guard self.isMutationContextValid(
                    capturedMutationGeneration: capturedMutationGeneration,
                    capturedStateEpoch: capturedStateEpoch,
                    capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                terminalStatus = .idle
                self.reloadWidgets()
                await self.refreshThroughVerificationGate(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    forceRefresh: true
                )
                return true
            } catch {
                guard self.isMutationContextValid(
                    capturedMutationGeneration: capturedMutationGeneration,
                    capturedStateEpoch: capturedStateEpoch,
                    capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                self.logger.error("hydration_log status=failed")
                terminalStatus = .actionFailed
                return false
            }
        }
        inFlightCommandTasks[clientCommandID] = (token: taskToken, task: saveTask)
        return await saveTask.value
    }

    /// Executes a trusted in-process quick-log command issued by VitalStride's own
    /// `QuickLogHydrationIntent`. Never invoked from untrusted external URLs.
    func handleTrustedQuickLog(
        _ command: HydrationQuickLogCommand,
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

        let succeeded = await logWater(
            milliliters: command.milliliters,
            date: date,
            clientCommandID: command.commandID,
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
            guard hasVerifiedAccess(for: coordinator) else {
                clearDeepLinkFeedback()
                return nil
            }
            feedback = .logged(milliliters: command.milliliters)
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
        let capturedMutationGeneration = mutationGeneration
        let capturedStateEpoch = revocationEpoch
        let capturedCoordinatorEpoch = coordinator?.revocationEpoch
        mutationStatus = .deleting(entry.id)
        var terminalStatus: HydrationMutationStatus = .idle
        defer {
            if mutationGeneration == capturedMutationGeneration {
                mutationStatus = terminalStatus
            }
        }
        do {
            let deleted = try await service.deleteOwnedWaterSample(id: entry.id)
            guard isMutationContextValid(
                capturedMutationGeneration: capturedMutationGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            terminalStatus = .idle
            if deleted {
                reloadWidgets()
                await refreshThroughVerificationGate(
                    cache: cache,
                    service: service,
                    coordinator: coordinator,
                    forceRefresh: true
                )
            }
            return deleted
        } catch {
            guard isMutationContextValid(
                capturedMutationGeneration: capturedMutationGeneration,
                capturedStateEpoch: capturedStateEpoch,
                capturedCoordinatorEpoch: capturedCoordinatorEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            logger.error("hydration_delete status=failed")
            terminalStatus = .actionFailed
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
