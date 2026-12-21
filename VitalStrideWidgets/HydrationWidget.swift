import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Privacy-Safe Shared Preferences (Non-Health Only, Constitution §I)
//
// This widget extension stores and reads ONLY user-configured UI step/goal
// preferences (`stepMilliliters`, `goalMilliliters`). It NEVER stores, caches,
// or archives actual water intake amounts, daily totals, percentages, or sample
// histories in App Group UserDefaults or WidgetKit timeline snapshots.

private enum HydrationWidgetPreferences {
    static let appGroupIdentifier = "group.com.leepepe.vitalstride"
    static let stepStorageKey = "hydration_step_milliliters"
    static let goalStorageKey = "hydration_goal_milliliters"

    static let defaultStepMilliliters: Double = 250
    static let minStepMilliliters: Double = 50
    static let maxStepMilliliters: Double = 1_000
    static let stepIncrementMilliliters: Double = 50

    static let defaultGoalMilliliters: Double = 2_000

    private static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    static func stepMilliliters() -> Double {
        guard sharedDefaults.object(forKey: stepStorageKey) != nil else {
            return defaultStepMilliliters
        }
        return clampStep(sharedDefaults.double(forKey: stepStorageKey))
    }

    @discardableResult
    static func adjustStep(by deltaMilliliters: Double) -> Double {
        let next = clampStep(stepMilliliters() + deltaMilliliters)
        sharedDefaults.set(next, forKey: stepStorageKey)
        return next
    }

    static func goalMilliliters() -> Double {
        guard sharedDefaults.object(forKey: goalStorageKey) != nil else {
            return defaultGoalMilliliters
        }
        let raw = sharedDefaults.double(forKey: goalStorageKey)
        guard raw.isFinite, raw >= 500, raw <= 6_000 else { return defaultGoalMilliliters }
        return raw
    }

    static func clampStep(_ value: Double) -> Double {
        guard value.isFinite else { return defaultStepMilliliters }
        let snapped = (value / stepIncrementMilliliters).rounded() * stepIncrementMilliliters
        return min(maxStepMilliliters, max(minStepMilliliters, snapped))
    }

    static func logDeepLinkURL(stepMilliliters: Double) -> URL? {
        let clamped = Int(clampStep(stepMilliliters).rounded())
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

// MARK: - AppIntents (Step Adjustment Only — Zero Health Data Written Here)

struct AdjustHydrationStepIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Hydration Step"
    static let description = IntentDescription(
        "Adjusts the quick-log cup volume preference without accessing HealthKit data."
    )

    @Parameter(title: "Delta (mL)")
    var deltaMilliliters: Int

    init() {
        self.deltaMilliliters = 50
    }

    init(deltaMilliliters: Int) {
        self.deltaMilliliters = deltaMilliliters
    }

    func perform() async throws -> some IntentResult {
        _ = HydrationWidgetPreferences.adjustStep(by: Double(deltaMilliliters))
        WidgetCenter.shared.reloadTimelines(ofKind: HydrationWidget.kind)
        return .result()
    }
}

// MARK: - Timeline Entry & Provider

struct HydrationWidgetEntry: TimelineEntry {
    let date: Date
    let stepMilliliters: Double
    let goalMilliliters: Double

    var previewFillRatio: Double {
        guard goalMilliliters > 0 else { return 0.15 }
        return min(1, max(0.08, stepMilliliters / goalMilliliters))
    }
}

struct HydrationWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> HydrationWidgetEntry {
        HydrationWidgetEntry(
            date: Date(),
            stepMilliliters: HydrationWidgetPreferences.defaultStepMilliliters,
            goalMilliliters: HydrationWidgetPreferences.defaultGoalMilliliters
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (HydrationWidgetEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HydrationWidgetEntry>) -> Void) {
        let entry = currentEntry()
        completion(Timeline(entries: [entry], policy: .never))
    }

    private func currentEntry() -> HydrationWidgetEntry {
        HydrationWidgetEntry(
            date: Date(),
            stepMilliliters: HydrationWidgetPreferences.stepMilliliters(),
            goalMilliliters: HydrationWidgetPreferences.goalMilliliters()
        )
    }
}

// MARK: - Widget Views

private struct HydrationWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HydrationWidgetEntry

    private let waterTint = Color(red: 0.14, green: 0.62, blue: 0.78)

    var body: some View {
        switch family {
        case .systemMedium:
            mediumView
        case .systemSmall:
            smallView
        case .accessoryCircular:
            accessoryCircularView
        case .accessoryRectangular:
            accessoryRectangularView
        default:
            smallView
        }
    }

    private var stepInt: Int {
        Int(entry.stepMilliliters.rounded())
    }

    private var goalLitersText: String {
        String(format: "%.1f L", entry.goalMilliliters / 1_000.0)
    }

    private var logURL: URL? {
        HydrationWidgetPreferences.logDeepLinkURL(stepMilliliters: entry.stepMilliliters)
    }

    private var detailURL: URL? {
        HydrationWidgetPreferences.detailDeepLinkURL()
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Label(
                    String(
                        localized: "widget.hydration.title",
                        defaultValue: "Hydration",
                        comment: "Hydration widget title"
                    ),
                    systemImage: "drop.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(waterTint)

                Spacer(minLength: 8)

                Text(
                    String(
                        localized: "widget.hydration.goal_label",
                        defaultValue: "Goal \(goalLitersText)",
                        comment: "Hydration widget configured daily goal label"
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button(intent: AdjustHydrationStepIntent(deltaMilliliters: -50)) {
                    Image(systemName: "minus")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    String(
                        localized: "widget.hydration.decrease_step_a11y",
                        defaultValue: "Decrease water step",
                        comment: "Decrease widget hydration step button"
                    )
                )

                if let logURL {
                    Link(destination: logURL) {
                        HStack(spacing: 6) {
                            Image(systemName: "drop.fill")
                                .accessibilityHidden(true)
                            Text("+\(stepInt) mL")
                                .font(.headline.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(waterTint, in: Capsule())
                    }
                    .accessibilityLabel(
                        String(
                            localized: "widget.hydration.quick_log_a11y",
                            defaultValue: "Open VitalStride and log water",
                            comment: "Widget quick log button accessibility label"
                        )
                    )
                }

                Button(intent: AdjustHydrationStepIntent(deltaMilliliters: 50)) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    String(
                        localized: "widget.hydration.increase_step_a11y",
                        defaultValue: "Increase water step",
                        comment: "Increase widget hydration step button"
                    )
                )
            }
        }
        .widgetURL(detailURL)
        .containerBackground(for: .widget) {
            HydrationWidgetVesselBackground(
                previewFillRatio: entry.previewFillRatio,
                waterTint: waterTint
            )
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "drop.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(waterTint)
                    .accessibilityHidden(true)
                Text(
                    String(
                        localized: "widget.hydration.title",
                        defaultValue: "Hydration",
                        comment: "Hydration small widget title"
                    )
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Text(goalLitersText)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let logURL {
                Link(destination: logURL) {
                    Text("+\(stepInt) mL")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(waterTint, in: Capsule())
                }
                .accessibilityLabel(
                    String(
                        localized: "widget.hydration.quick_log_a11y",
                        defaultValue: "Open VitalStride and log water",
                        comment: "Small widget quick log button accessibility label"
                    )
                )
            }
        }
        .widgetURL(detailURL)
        .containerBackground(for: .widget) {
            HydrationWidgetVesselBackground(
                previewFillRatio: entry.previewFillRatio,
                waterTint: waterTint
            )
        }
    }

    private var accessoryCircularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: "drop.fill")
                    .font(.body.weight(.semibold))
                Text("+\(stepInt)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
        }
        .widgetURL(detailURL)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(
                String(
                    localized: "widget.hydration.title",
                    defaultValue: "Hydration",
                    comment: "Lock screen hydration widget title"
                ),
                systemImage: "drop.fill"
            )
            .font(.headline)
            Text(
                String(
                    localized: "widget.hydration.lockscreen_prompt",
                    defaultValue: "Tap to log +\(stepInt) mL",
                    comment: "Lock screen hydration widget action prompt"
                )
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(detailURL)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

private struct HydrationWidgetVesselBackground: View {
    let previewFillRatio: Double
    let waterTint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(1, max(0.08, previewFillRatio))
            let fillHeight = proxy.size.height * clamped

            ZStack(alignment: .bottom) {
                Color(.systemBackground)

                LinearGradient(
                    colors: [
                        waterTint.opacity(0.22),
                        waterTint.opacity(0.08),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: fillHeight)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(waterTint.opacity(0.42))
                        .frame(height: 1.5)
                }
            }
        }
    }
}

// MARK: - Widget Definition

struct HydrationWidget: Widget {
    static let kind = "HydrationWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: HydrationWidgetProvider()) { entry in
            HydrationWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(
            String(
                localized: "widget.hydration.display_name",
                defaultValue: "Hydration",
                comment: "Hydration widget gallery display name"
            )
        )
        .description(
            String(
                localized: "widget.hydration.description",
                defaultValue: "Quickly adjust your cup size and open VitalStride to log water.",
                comment: "Hydration widget gallery description"
            )
        )
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
        ])
    }
}

#Preview("HydrationWidget — Medium", as: .systemMedium) {
    HydrationWidget()
} timeline: {
    HydrationWidgetEntry(date: .now, stepMilliliters: 250, goalMilliliters: 2_000)
    HydrationWidgetEntry(date: .now, stepMilliliters: 500, goalMilliliters: 2_000)
}

#Preview("HydrationWidget — Small", as: .systemSmall) {
    HydrationWidget()
} timeline: {
    HydrationWidgetEntry(date: .now, stepMilliliters: 250, goalMilliliters: 2_000)
}
