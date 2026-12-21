import Foundation
import HealthKitService
import Observation
import OSLog
import VitalModels

enum BodyCompositionLoadState: Equatable, Sendable {
    case loading
    case empty
    case error
    case populated(BodyCompositionAnalytics)

    var analytics: BodyCompositionAnalytics? {
        if case .populated(let value) = self {
            return value
        }
        return nil
    }
}

extension BodyCompositionWindow {
    var localizedShortLabel: String {
        switch self {
        case .thirtyDays:
            String(localized: "body_comp_window_30d", defaultValue: "30D", comment: "30-day body composition window")
        case .ninetyDays:
            String(localized: "body_comp_window_90d", defaultValue: "90D", comment: "90-day body composition window")
        case .sixMonths:
            String(localized: "body_comp_window_6m", defaultValue: "6M", comment: "6-month body composition window")
        case .oneYear:
            String(localized: "body_comp_window_1y", defaultValue: "1Y", comment: "1-year body composition window")
        }
    }
}

enum BodyCompositionFormatter {
    private static let kgToLbFactor: Double = 2.20462

    static func convertedWeight(_ kg: Double, unit: WeightUnit) -> Double {
        unit == .lb ? kg * kgToLbFactor : kg
    }

    static func weightString(_ kg: Double?, unit: WeightUnit) -> String {
        guard let kg, kg.isFinite else { return "--" }
        let value = convertedWeight(kg, unit: unit)
        return "\(value.formatted(.number.precision(.fractionLength(1)))) \(unit.rawValue)"
    }

    static func signedWeightDeltaString(_ deltaKg: Double?, unit: WeightUnit) -> String {
        guard let deltaKg, deltaKg.isFinite else { return "--" }
        let converted = convertedWeight(deltaKg, unit: unit)
        let prefix = converted > 0.05 ? "+" : ""
        return "\(prefix)\(converted.formatted(.number.precision(.fractionLength(1)))) \(unit.rawValue)"
    }

    static func bodyFatPercentString(_ percent: Double?) -> String {
        guard let percent,
              let normalized = BodyCompositionAnalyticsCalculator.normalizedBodyFatPercent(from: percent) else {
            return "--"
        }
        return "\(normalized.formatted(.number.precision(.fractionLength(1))))%"
    }

    static func signedBodyFatDeltaString(_ deltaPercent: Double?) -> String {
        guard let deltaPercent, deltaPercent.isFinite else { return "--" }
        let prefix = deltaPercent > 0.05 ? "+" : ""
        return "\(prefix)\(deltaPercent.formatted(.number.precision(.fractionLength(1))))%"
    }

    static func bmiString(_ bmi: Double?) -> String {
        guard let bmi, bmi.isFinite else { return "--" }
        return bmi.formatted(.number.precision(.fractionLength(1)))
    }

    static func shortMonthDay(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.month, .day], from: date)
        guard let month = components.month, let day = components.day else {
            return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        }
        return String(format: "%02d/%02d", month, day)
    }

    static func sharePercentString(_ share: Double) -> String {
        let clamped = min(1.0, max(0.0, share)) * 100.0
        return "\(clamped.formatted(.number.precision(.fractionLength(0))))%"
    }
}

@MainActor
@Observable
final class BodyCompositionAnalyticsState {
    private(set) var loadState: BodyCompositionLoadState = .loading
    var selectedWindow: BodyCompositionWindow
    private(set) var loadedWindow: BodyCompositionWindow
    var selectedDayDate: Date?
    private(set) var failedWindow: BodyCompositionWindow?
    private(set) var isRefreshing = false
    private(set) var revocationEpoch: UInt64 = 0
    private(set) var isAccessVerified = false

    private var readGeneration: UInt64 = 0
    private var verificationGeneration: UInt64 = 0
    private var activeVerificationGeneration: UInt64?
    private var verifiedCoordinatorEpoch: UInt64?

    private var isVerificationInFlight: Bool {
        activeVerificationGeneration == verificationGeneration
    }

    private let calculator = BodyCompositionAnalyticsCalculator()
    private let logger = Logger(subsystem: "com.vitalstride", category: "BodyCompositionAnalytics")

    init(selectedWindow: BodyCompositionWindow = .thirtyDays) {
        self.selectedWindow = selectedWindow
        self.loadedWindow = selectedWindow
    }

    var analytics: BodyCompositionAnalytics? {
        loadState.analytics
    }

    /// Resolves the single authoritative observed `BodyCompositionDayPoint` for a given target date.
    /// Both `BodyWeightSmoothChart` highlight and `BodyCompositionDetailView` snapshot consume this
    /// helper so dragging onto sparse gap days always highlights and displays the exact same day.
    static func nearestDayPoint(
        to targetDate: Date?,
        in points: [BodyCompositionDayPoint]
    ) -> BodyCompositionDayPoint? {
        guard !points.isEmpty else { return nil }
        guard let targetDate else { return points.last }
        return points.min { lhs, rhs in
            abs(lhs.dayDate.timeIntervalSince(targetDate)) < abs(rhs.dayDate.timeIntervalSince(targetDate))
        }
    }

    var selectedDayPoint: BodyCompositionDayPoint? {
        guard let analytics else { return nil }
        if !analytics.weightPoints.isEmpty {
            return Self.nearestDayPoint(to: selectedDayDate, in: analytics.weightPoints)
                ?? analytics.latestWeightPoint
        }
        return Self.nearestDayPoint(to: selectedDayDate, in: analytics.bodyFatPoints)
            ?? analytics.bodyFatPoints.last
    }

    /// Synchronously clears all in-memory HealthKit-derived body composition state
    /// when a global revocation epoch starts (`willPurge`) or completes (`didPurge`).
    func resetForRevocation(newEpoch: UInt64) {
        revocationEpoch = max(revocationEpoch, newEpoch)
        readGeneration &+= 1
        verificationGeneration &+= 1
        activeVerificationGeneration = nil
        isAccessVerified = false
        verifiedCoordinatorEpoch = nil
        isRefreshing = false
        failedWindow = nil
        selectedDayDate = nil
        loadState = .empty
    }

    /// Hides stale in-memory state on `.indeterminate` verification without deleting disk caches.
    func hideStaleDataForIndeterminate() {
        readGeneration &+= 1
        isAccessVerified = false
        verifiedCoordinatorEpoch = nil
        isRefreshing = false
        failedWindow = nil
        selectedDayDate = nil
        loadState = .loading
    }

    /// Verifies HealthKit authorization and per-type comparable observation evidence before
    /// loading fresh bounded body composition history.
    @discardableResult
    func verifyAndLoad(
        window: BodyCompositionWindow? = nil,
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async -> Bool {
        let targetWindow = window ?? selectedWindow
        let previousWindow = loadState.analytics?.window ?? loadedWindow
        let previousAnalytics = loadState.analytics

        verificationGeneration &+= 1
        let verifyGen = verificationGeneration
        activeVerificationGeneration = verifyGen
        defer {
            if activeVerificationGeneration == verifyGen {
                activeVerificationGeneration = nil
            }
        }

        let capturedEpoch = coordinator?.revocationEpoch ?? revocationEpoch
        if coordinator?.isPurgeInFlight == true {
            hideStaleDataForIndeterminate()
            return false
        }

        let outcome: HealthRevocationCoordinator.VerificationOutcome
        if let coordinator {
            outcome = await coordinator.verifyComparableAccess(
                cache: cache,
                service: service,
                types: HealthKitService.bodyCompositionSampleTypes,
                fallbackProbeTypes: [.bodyMass],
                calendar: calendar
            )
        } else {
            do {
                let status = try await service.authorizationStatus()
                outcome = status == .unnecessary ? .verified : .revoked
            } catch is CancellationError {
                outcome = .indeterminate
            } catch {
                outcome = .indeterminate
            }
        }

        guard !Task.isCancelled,
              verifyGen == verificationGeneration,
              capturedEpoch == (coordinator?.revocationEpoch ?? revocationEpoch),
              coordinator?.isPurgeInFlight != true else {
            return false
        }
        activeVerificationGeneration = nil

        switch outcome {
        case .verified:
            isAccessVerified = true
            verifiedCoordinatorEpoch = capturedEpoch
            return await loadFresh(
                window: targetWindow,
                previousWindow: previousWindow,
                previousAnalytics: previousAnalytics,
                cache: cache,
                service: service,
                coordinator: coordinator,
                asOf: asOf,
                calendar: calendar
            )
        case .revoked:
            isAccessVerified = false
            verifiedCoordinatorEpoch = nil
            if let coordinator {
                let confirmedDisappearance = await hasConfirmedComparableDisappearance(
                    cache: cache,
                    coordinator: coordinator,
                    calendar: calendar
                )
                guard !Task.isCancelled,
                      verifyGen == verificationGeneration,
                      capturedEpoch == coordinator.revocationEpoch,
                      !coordinator.isPurgeInFlight else {
                    return false
                }
                if confirmedDisappearance {
                    _ = await coordinator.triggerRevocation(
                        cache: cache,
                        service: service,
                        reason: "body_composition_comparable_disappearance"
                    )
                } else {
                    selectedWindow = previousWindow
                    hideStaleDataForIndeterminate()
                }
            } else {
                selectedWindow = previousWindow
                resetForRevocation(newEpoch: revocationEpoch &+ 1)
            }
            return false
        case .indeterminate:
            selectedWindow = previousWindow
            if let previousAnalytics {
                loadedWindow = previousAnalytics.window
            }
            hideStaleDataForIndeterminate()
            failedWindow = targetWindow
            return false
        }
    }

    /// Loads fresh bounded history for `window` directly from `HealthKitService` (zero L2 cache writes)
    /// and updates per-type comparable observation evidence only for sample types with real observations.
    @discardableResult
    func loadFresh(
        window: BodyCompositionWindow? = nil,
        previousWindow: BodyCompositionWindow? = nil,
        previousAnalytics: BodyCompositionAnalytics? = nil,
        cache: HealthDataCache,
        service: HealthKitService,
        coordinator: HealthRevocationCoordinator?,
        asOf: Date = Date(),
        calendar: Calendar = .current
    ) async -> Bool {
        let targetWindow = window ?? selectedWindow
        let rollbackWindow = previousWindow ?? loadState.analytics?.window ?? loadedWindow
        let priorAnalytics = previousAnalytics ?? loadState.analytics

        let capturedEpoch = coordinator?.revocationEpoch ?? revocationEpoch
        let capturedCacheEpoch = await cache.currentPurgeEpoch
        let capturedVerificationGen = verificationGeneration
        guard isAccessVerified,
              verifiedCoordinatorEpoch == capturedEpoch,
              coordinator?.isPurgeInFlight != true,
              !isVerificationInFlight else {
            return false
        }

        readGeneration &+= 1
        let readGen = readGeneration
        isRefreshing = true
        if priorAnalytics == nil {
            loadState = .loading
        }
        defer {
            if readGen == readGeneration {
                isRefreshing = false
            }
        }

        let todayStart = calendar.startOfDay(for: asOf)
        // Include 6-day warmup before the window start for true 7-day calendar smoothing on day 1,
        // plus 7 additional days so 7-day trend delta has a comparable baseline at the window boundary.
        let lookbackDays = targetWindow.dayCount + BodyCompositionAnalyticsCalculator.defaultSmoothingWindowDays * 2
        let fetchStart = calendar.date(byAdding: .day, value: -lookbackDays, to: todayStart)
            ?? todayStart.addingTimeInterval(TimeInterval(-lookbackDays * 86_400))
        let fetchInterval = DateInterval(start: fetchStart, end: max(fetchStart, asOf))

        let bundle: [HealthSampleType: [HealthDataPoint]]
        do {
            bundle = try await service.fetchBodyCompositionBundle(in: fetchInterval)
        } catch is CancellationError {
            return false
        } catch HealthKitServiceError.authorizationNotDetermined {
            guard isReadStillCurrent(
                readGen: readGen,
                capturedVerificationGen: capturedVerificationGen,
                capturedEpoch: capturedEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            // Never trigger a global purge solely from an authorization-status error branch;
            // only a confirmed comparable full-day empty query for a previously observed type
            // may trigger global revocation.
            selectedWindow = rollbackWindow
            hideStaleDataForIndeterminate()
            return false
        } catch {
            guard isReadStillCurrentAndVerified(
                readGen: readGen,
                capturedVerificationGen: capturedVerificationGen,
                capturedEpoch: capturedEpoch,
                coordinator: coordinator
            ) else {
                return false
            }
            logger.error("body_comp_load status=failed")
            if let priorAnalytics {
                selectedWindow = rollbackWindow
                loadedWindow = priorAnalytics.window
                failedWindow = targetWindow
                loadState = .populated(priorAnalytics)
            } else {
                selectedWindow = rollbackWindow
                failedWindow = targetWindow
                loadState = .error
            }
            return false
        }

        guard isReadStillCurrentAndVerified(
            readGen: readGen,
            capturedVerificationGen: capturedVerificationGen,
            capturedEpoch: capturedEpoch,
            coordinator: coordinator
        ) else {
            return false
        }

        // Per-type comparable disappearance check: only check sample types that previously had
        // recorded real observations AND whose entire local calendar day `[dayStart, dayEnd)` is
        // strictly covered by `fetchInterval` (`fetchInterval.start <= dayStart && fetchInterval.end >= dayEnd`).
        // A partial today interval or an unobserved sample type must never trigger a false purge.
        let previouslyObservedDays = await cache.allObservedDays()
        guard isReadStillCurrentAndVerified(
            readGen: readGen,
            capturedVerificationGen: capturedVerificationGen,
            capturedEpoch: capturedEpoch,
            coordinator: coordinator
        ) else {
            return false
        }
        let currentCacheEpochBeforePurgeCheck = await cache.currentPurgeEpoch
        guard currentCacheEpochBeforePurgeCheck == capturedCacheEpoch,
              isReadStillCurrentAndVerified(
                  readGen: readGen,
                  capturedVerificationGen: capturedVerificationGen,
                  capturedEpoch: capturedEpoch,
                  coordinator: coordinator
              ) else {
            return false
        }
        for sampleType in HealthKitService.bodyCompositionSampleTypes {
            guard let priorObservedDay = previouslyObservedDays[sampleType] else {
                continue
            }
            let observedDayStart = calendar.startOfDay(for: priorObservedDay)
            guard let observedDayEnd = calendar.date(byAdding: .day, value: 1, to: observedDayStart) else {
                continue
            }
            guard fetchInterval.start <= observedDayStart && fetchInterval.end >= observedDayEnd else {
                continue
            }
            let fetchedForType = bundle[sampleType] ?? []
            if fetchedForType.isEmpty {
                guard isReadStillCurrentAndVerified(
                    readGen: readGen,
                    capturedVerificationGen: capturedVerificationGen,
                    capturedEpoch: capturedEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                if let coordinator {
                    _ = await coordinator.triggerRevocation(
                        cache: cache,
                        service: service,
                        reason: "body_composition_type_disappeared_\(sampleType.rawValue)"
                    )
                } else {
                    resetForRevocation(newEpoch: revocationEpoch &+ 1)
                }
                return false
            }
        }

        // Record observed days strictly per sample type when real samples exist, bound to
        // `capturedCacheEpoch` so a concurrent revocation purge can never be repopulated.
        for sampleType in HealthKitService.bodyCompositionSampleTypes {
            let typePoints = bundle[sampleType] ?? []
            if let latestObserved = typePoints.filter({ $0.startDate <= asOf }).max(by: { $0.startDate < $1.startDate }) {
                guard isReadStillCurrentAndVerified(
                    readGen: readGen,
                    capturedVerificationGen: capturedVerificationGen,
                    capturedEpoch: capturedEpoch,
                    coordinator: coordinator
                ) else {
                    return false
                }
                await cache.recordObservedDay(
                    calendar.startOfDay(for: latestObserved.startDate),
                    for: sampleType,
                    expectedPurgeEpoch: capturedCacheEpoch,
                    calendar: calendar
                )
            }
        }

        let finalCacheEpoch = await cache.currentPurgeEpoch
        guard finalCacheEpoch == capturedCacheEpoch,
              isReadStillCurrentAndVerified(
                  readGen: readGen,
                  capturedVerificationGen: capturedVerificationGen,
                  capturedEpoch: capturedEpoch,
                  coordinator: coordinator
              ) else {
            return false
        }

        let computed = calculator.analyze(
            bodyMassPoints: bundle[.bodyMass] ?? [],
            bodyFatPoints: bundle[.bodyFatPercentage] ?? [],
            leanBodyMassPoints: bundle[.leanBodyMass] ?? [],
            bmiPoints: bundle[.bodyMassIndex] ?? [],
            window: targetWindow,
            asOf: asOf,
            calendar: calendar
        )

        selectedWindow = targetWindow
        loadedWindow = targetWindow
        failedWindow = nil

        if computed.weightPoints.isEmpty && computed.bodyFatPoints.isEmpty {
            selectedDayDate = nil
            loadState = .empty
        } else {
            selectedDayDate = computed.latestWeightPoint?.dayDate ?? computed.bodyFatPoints.last?.dayDate
            loadState = .populated(computed)
        }
        return true
    }

    private func hasConfirmedComparableDisappearance(
        cache: HealthDataCache,
        coordinator: HealthRevocationCoordinator,
        calendar: Calendar
    ) async -> Bool {
        let observedDays = await cache.allObservedDays()
        for sampleType in HealthKitService.bodyCompositionSampleTypes {
            guard let observedDayStart = observedDays[sampleType] else { continue }
            let probe = await coordinator.probeObservedDay(
                for: sampleType,
                observedDayStart: observedDayStart,
                cache: cache,
                calendar: calendar
            )
            if probe == .comparableEmpty {
                return true
            }
        }
        return false
    }

    private func isReadStillCurrent(
        readGen: UInt64,
        capturedVerificationGen: UInt64,
        capturedEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        !Task.isCancelled
            && readGen == readGeneration
            && capturedVerificationGen == verificationGeneration
            && activeVerificationGeneration == nil
            && capturedEpoch == (coordinator?.revocationEpoch ?? revocationEpoch)
            && coordinator?.isPurgeInFlight != true
    }

    private func isReadStillCurrentAndVerified(
        readGen: UInt64,
        capturedVerificationGen: UInt64,
        capturedEpoch: UInt64,
        coordinator: HealthRevocationCoordinator?
    ) -> Bool {
        isReadStillCurrent(
            readGen: readGen,
            capturedVerificationGen: capturedVerificationGen,
            capturedEpoch: capturedEpoch,
            coordinator: coordinator
        )
            && isAccessVerified
            && verifiedCoordinatorEpoch == capturedEpoch
    }

    // MARK: - Preview Fixtures

    static func previewPopulated(window: BodyCompositionWindow = .thirtyDays) -> BodyCompositionAnalyticsState {
        let state = BodyCompositionAnalyticsState(selectedWindow: window)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 0)) ?? Date()
        let dayOffsets = [-28, -24, -20, -16, -13, -10, -7, -5, -3, -1]
        let weights = [74.6, 74.4, 74.1, 74.2, 73.9, 73.8, 73.6, 73.5, 73.4, 73.3]
        let bodyFats: [Int: Double] = [-28: 0.168, -20: 0.165, -13: 0.162, -7: 0.160, -1: 0.158]
        let leanMasses: [Int: Double] = [-28: 62.0, -13: 61.9, -1: 61.7]
        let bmis: [Int: Double] = [-1: 22.4]

        var weightPoints: [HealthDataPoint] = []
        var fatPoints: [HealthDataPoint] = []
        var leanPoints: [HealthDataPoint] = []
        var bmiPoints: [HealthDataPoint] = []

        for (offset, kg) in zip(dayOffsets, weights) {
            let date = calendar.date(byAdding: .day, value: offset, to: asOf) ?? asOf
            weightPoints.append(
                HealthDataPoint(id: UUID(), sampleType: .bodyMass, startDate: date, endDate: date, value: kg, unit: "kg", sleepStage: nil, sourceName: "Preview")
            )
            if let bf = bodyFats[offset] {
                fatPoints.append(
                    HealthDataPoint(id: UUID(), sampleType: .bodyFatPercentage, startDate: date, endDate: date, value: bf, unit: "%", sleepStage: nil, sourceName: "Preview")
                )
            }
            if let lean = leanMasses[offset] {
                leanPoints.append(
                    HealthDataPoint(id: UUID(), sampleType: .leanBodyMass, startDate: date, endDate: date, value: lean, unit: "kg", sleepStage: nil, sourceName: "Preview")
                )
            }
            if let bmi = bmis[offset] {
                bmiPoints.append(
                    HealthDataPoint(id: UUID(), sampleType: .bodyMassIndex, startDate: date, endDate: date, value: bmi, unit: "count", sleepStage: nil, sourceName: "Preview")
                )
            }
        }

        let computed = BodyCompositionAnalyticsCalculator.analyze(
            bodyMassPoints: weightPoints,
            bodyFatPoints: fatPoints,
            leanBodyMassPoints: leanPoints,
            bmiPoints: bmiPoints,
            window: window,
            asOf: asOf,
            calendar: calendar
        )
        state.isAccessVerified = true
        state.loadState = .populated(computed)
        state.selectedDayDate = computed.latestWeightPoint?.dayDate
        return state
    }

    static func previewEmpty(window: BodyCompositionWindow = .thirtyDays) -> BodyCompositionAnalyticsState {
        let state = BodyCompositionAnalyticsState(selectedWindow: window)
        state.isAccessVerified = true
        state.loadState = .empty
        return state
    }
}
