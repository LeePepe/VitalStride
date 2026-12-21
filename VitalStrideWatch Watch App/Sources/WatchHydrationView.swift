import DesignKit
import HealthKitService
import OSLog
import SwiftUI
#if os(watchOS)
import WatchKit
#endif

@MainActor
final class WatchHydrationViewModel: ObservableObject {
    @Published private(set) var summary: HydrationSummary
    @Published var stepMilliliters: Double = 250
    @Published private(set) var isBusy = false
    @Published private(set) var writeAuthorizationState: HydrationWriteAuthorizationState = .notDetermined

    static let minStepMilliliters: Double = 50
    static let maxStepMilliliters: Double = 1_000
    static let stepIncrementMilliliters: Double = 50
    static let defaultGoalMilliliters: Double = 2_000

    private static let stepStorageKey = "watch_hydration_step_milliliters"
    private let service: HealthKitService
    private let calculator = HydrationAnalyticsCalculator()
    private let defaults: UserDefaults
    private let currentBundleIdentifier: String?
    private let logger = Logger(subsystem: "com.vitalstride", category: "WatchHydration")

    init(
        service: HealthKitService = HealthKitService(deviceIdentifier: "watch"),
        defaults: UserDefaults = .standard,
        currentBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        self.service = service
        self.defaults = defaults
        self.currentBundleIdentifier = currentBundleIdentifier
        let storedStep = defaults.object(forKey: Self.stepStorageKey) != nil
            ? defaults.double(forKey: Self.stepStorageKey)
            : 250
        self.stepMilliliters = Self.clampStep(storedStep)
        self.summary = HydrationAnalyticsCalculator().summarize(
            from: [],
            goalMilliliters: Self.defaultGoalMilliliters,
            currentBundleIdentifier: currentBundleIdentifier
        )
    }

    var previewFillRatio: Double? {
        guard summary.goalMilliliters > 0 else { return nil }
        let projected = summary.todayTotalMilliliters + Self.clampStep(stepMilliliters)
        return min(1, max(0, projected / summary.goalMilliliters))
    }

    var snappedStepMilliliters: Double {
        Self.clampStep(stepMilliliters)
    }

    var canUndoToday: Bool {
        summary.lastOwnedTodayEntry != nil && !isBusy
    }

    func persistStep(_ rawValue: Double) {
        let snapped = Self.clampStep(rawValue)
        if stepMilliliters != snapped {
            stepMilliliters = snapped
        }
        defaults.set(snapped, forKey: Self.stepStorageKey)
    }

    func refresh(asOf: Date = Date(), calendar: Calendar = .current) async {
        writeAuthorizationState = service.hydrationWriteAuthorizationStatus()
        let todayStart = calendar.startOfDay(for: asOf)
        let windowStart = calendar.date(byAdding: .day, value: -6, to: todayStart)
            ?? todayStart.addingTimeInterval(-6 * 86_400)
        let range = DateInterval(start: windowStart, end: max(asOf, windowStart.addingTimeInterval(1)))

        do {
            let result = try await service.fetchData(for: .dietaryWater, dateRange: range)
            summary = calculator.summarize(
                from: result.dataPoints,
                goalMilliliters: Self.defaultGoalMilliliters,
                currentBundleIdentifier: currentBundleIdentifier,
                asOf: asOf,
                calendar: calendar
            )
        } catch {
            logger.info("watch_hydration_refresh status=skipped_or_failed")
        }
    }

    func logSelectedVolume() async {
        guard !isBusy else { return }
        let amount = snappedStepMilliliters
        isBusy = true
        defer { isBusy = false }

        var status = service.hydrationWriteAuthorizationStatus()
        writeAuthorizationState = status
        if status == .notDetermined {
            do {
                try await service.requestHydrationAuthorization()
            } catch {
                logger.error("watch_hydration_auth status=failed")
                playFailureHaptic()
                return
            }
            status = service.hydrationWriteAuthorizationStatus()
            writeAuthorizationState = status
        }

        guard status == .authorized else {
            playFailureHaptic()
            return
        }

        do {
            _ = try await service.saveWaterIntake(
                milliliters: amount,
                date: Date(),
                clientCommandID: UUID()
            )
            playSuccessHaptic()
            await refresh()
        } catch {
            logger.error("watch_hydration_log status=failed")
            playFailureHaptic()
        }
    }

    func undoLastOwnedEntry() async {
        guard !isBusy, let lastOwned = summary.lastOwnedTodayEntry else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            let deleted = try await service.deleteOwnedWaterSample(
                id: lastOwned.id,
                currentBundleIdentifier: currentBundleIdentifier
            )
            if deleted {
                playClickHaptic()
                await refresh()
            }
        } catch {
            logger.error("watch_hydration_undo status=failed")
            playFailureHaptic()
        }
    }

    static func clampStep(_ value: Double) -> Double {
        guard value.isFinite else { return 250 }
        let snapped = (value / stepIncrementMilliliters).rounded() * stepIncrementMilliliters
        return min(maxStepMilliliters, max(minStepMilliliters, snapped))
    }

    private func playSuccessHaptic() {
        #if os(watchOS)
        WKInterfaceDevice.current().play(.success)
        #endif
    }

    private func playClickHaptic() {
        #if os(watchOS)
        WKInterfaceDevice.current().play(.click)
        #endif
    }

    private func playFailureHaptic() {
        #if os(watchOS)
        WKInterfaceDevice.current().play(.failure)
        #endif
    }
}

/// OLED dual-layer basalt minimalist liquid-level hydration quick-log screen (ADR-0025).
/// Zero mid-screen clutter: top header (`Hydration` + `%`), center total liters over rising
/// liquid + dashed preview line, bottom `+<step> ml` primary capsule + same-device `↺` undo.
struct WatchHydrationView: View {
    @Environment(\.theme) private var theme
    @StateObject private var viewModel: WatchHydrationViewModel
    @State private var crownValue: Double

    init(viewModel: WatchHydrationViewModel = WatchHydrationViewModel()) {
        _viewModel = StateObject(wrappedValue: viewModel)
        _crownValue = State(initialValue: viewModel.snappedStepMilliliters)
    }

    var body: some View {
        let summary = viewModel.summary
        let percent = Int((min(1, max(0, summary.todayProgressRatio)) * 100).rounded())
        let liters = String(format: "%.2f", max(0, summary.todayTotalMilliliters) / 1_000.0)
        let stepInt = Int(viewModel.snappedStepMilliliters.rounded())

        ZStack {
            WatchHydrationVesselLayer(
                fillRatio: summary.todayProgressRatio,
                previewFillRatio: viewModel.previewFillRatio,
                waterColor: theme.watchAccent,
                canvasColor: theme.watchCanvas,
                cardColor: theme.watchCard
            )

            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Label(
                        String(
                            localized: "watch.hydration.title",
                            defaultValue: "Hydration",
                            comment: "Watch hydration screen header title"
                        ),
                        systemImage: "drop.fill"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.watchText2)

                    Spacer(minLength: 4)

                    Text("\(percent)%")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(theme.watchAccent)
                }

                Spacer(minLength: 4)

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(liters)
                        .font(.system(size: 38, weight: .bold).monospacedDigit())
                        .foregroundStyle(theme.watchText1)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                    Text("L")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.watchText2)
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Button {
                        Task {
                            await viewModel.logSelectedVolume()
                        }
                    } label: {
                        Group {
                            if viewModel.isBusy {
                                ProgressView()
                                    .tint(theme.watchCanvas)
                            } else {
                                Text("+\(stepInt) ml")
                                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                            }
                        }
                        .foregroundStyle(theme.watchCanvas)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(theme.watchAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isBusy)
                    .accessibilityLabel(
                        String(
                            localized: "watch.hydration.log_a11y",
                            defaultValue: "Log water intake",
                            comment: "Watch hydration primary log button accessibility label"
                        )
                    )

                    Button {
                        Task {
                            await viewModel.undoLastOwnedEntry()
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(viewModel.canUndoToday ? theme.watchText1 : theme.watchText3)
                            .frame(width: 38, height: 38)
                            .background(theme.watchSlot, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canUndoToday)
                    .accessibilityLabel(
                        String(
                            localized: "watch.hydration.undo_a11y",
                            defaultValue: "Undo last water entry",
                            comment: "Watch hydration same-device undo button accessibility label"
                        )
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .focusable(true)
        #if os(watchOS)
        .digitalCrownRotation(
            $crownValue,
            from: WatchHydrationViewModel.minStepMilliliters,
            through: WatchHydrationViewModel.maxStepMilliliters,
            by: WatchHydrationViewModel.stepIncrementMilliliters,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        #endif
        .onChange(of: crownValue) { _, newValue in
            viewModel.persistStep(newValue)
        }
        .task {
            await viewModel.refresh()
        }
    }
}

private struct WatchHydrationVesselLayer: View {
    let fillRatio: Double
    let previewFillRatio: Double?
    let waterColor: Color
    let canvasColor: Color
    let cardColor: Color

    private var clampedFill: Double {
        guard fillRatio.isFinite else { return 0 }
        return min(1, max(0, fillRatio))
    }

    private var clampedPreview: Double? {
        guard let previewFillRatio, previewFillRatio.isFinite else { return nil }
        let clamped = min(1, max(0, previewFillRatio))
        return clamped > clampedFill + 0.005 ? clamped : nil
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height

            ZStack(alignment: .bottom) {
                canvasColor

                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(cardColor)
                    .padding(2)

                ZStack(alignment: .bottom) {
                    if let preview = clampedPreview {
                        let previewHeight = height * preview
                        let previewTopY = max(1, height - previewHeight)

                        Rectangle()
                            .fill(waterColor.opacity(0.08))
                            .frame(width: width, height: previewHeight)

                        WatchDashedLevelLine()
                            .stroke(
                                waterColor.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                            )
                            .frame(width: width, height: 1.5)
                            .position(x: width / 2, y: previewTopY)
                    }

                    if clampedFill > 0.001 {
                        LinearGradient(
                            colors: [
                                waterColor.opacity(0.28),
                                waterColor.opacity(0.12),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(width: width, height: height * clampedFill)
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(waterColor.opacity(0.55))
                                .frame(height: 1.5)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(2)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: clampedFill)
        .animation(.easeOut(duration: 0.16), value: clampedPreview)
        .accessibilityHidden(true)
    }
}

private struct WatchDashedLevelLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

#Preview("WatchHydrationView — Default") {
    WatchHydrationView()
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}

#Preview("WatchHydrationView — High Step") {
    let vm = WatchHydrationViewModel()
    vm.stepMilliliters = 500
    return WatchHydrationView(viewModel: vm)
        .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
}
