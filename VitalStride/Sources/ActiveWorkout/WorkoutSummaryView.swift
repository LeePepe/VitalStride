import DesignKit
import Foundation
import SwiftData
import SwiftUI
import VitalModels

// MARK: - Pure Formatting & Template Save State

enum WorkoutSummaryFormatter {
    private static let tableName = "WorkoutSummary"
    private static let poundsPerKilogram = 2.20462

    static func localized(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: tableName)
    }

    static func autoDerivedTitle(for dominantMuscleGroups: [MuscleGroup]) -> String {
        switch dominantMuscleGroups.count {
        case 0:
            return localized("workout_summary.hero.title.fallback")
        case 1:
            let first = shortMuscleName(dominantMuscleGroups[0])
            return String(
                format: localized("workout_summary.hero.title.one_muscle"),
                locale: .current,
                first
            )
        default:
            let first = shortMuscleName(dominantMuscleGroups[0])
            let second = shortMuscleName(dominantMuscleGroups[1])
            return String(
                format: localized("workout_summary.hero.title.two_muscles"),
                locale: .current,
                first,
                second
            )
        }
    }

    static func shortMuscleName(_ group: MuscleGroup) -> String {
        switch group {
        case .chest: return localized("workout_summary.muscle.short.chest")
        case .back: return localized("workout_summary.muscle.short.back")
        case .shoulders: return localized("workout_summary.muscle.short.shoulders")
        case .legs: return localized("workout_summary.muscle.short.legs")
        case .arms: return localized("workout_summary.muscle.short.arms")
        case .core: return localized("workout_summary.muscle.short.core")
        case .fullBody: return localized("workout_summary.muscle.short.full_body")
        }
    }

    static func convertWeight(_ kg: Double, unit: WeightUnit) -> Double {
        guard kg.isFinite else { return 0 }
        return unit == .lb ? kg * poundsPerKilogram : kg
    }

    static func formattedVolume(_ volumeKg: Double, unit: WeightUnit) -> String {
        let converted = max(0, convertWeight(volumeKg, unit: unit))
        let rounded = Int(converted.rounded())
        let formattedNumber = rounded.formatted(.number.grouping(.automatic))
        return "\(formattedNumber) \(unit.rawValue)"
    }

    static func formattedWeight(_ weightKg: Double, unit: WeightUnit, alwaysShowDecimal: Bool = false) -> String {
        let converted = max(0, convertWeight(weightKg, unit: unit))
        let numberText: String
        if alwaysShowDecimal || abs(converted.rounded() - converted) >= 0.05 {
            numberText = String(format: "%.1f", converted)
        } else {
            numberText = String(format: "%.0f", converted.rounded())
        }
        return "\(numberText) \(unit.rawValue)"
    }

    static func formattedVolumeDelta(
        _ delta: WorkoutSummaryVolumeDelta,
        unit: WeightUnit
    ) -> String {
        let converted = convertWeight(delta.deltaKg, unit: unit)
        let roundedMagnitude = Int(abs(converted).rounded())
        if roundedMagnitude == 0 {
            return localized("workout_summary.hero.volume_delta.even")
        }
        let magnitudeText = "\(roundedMagnitude.formatted(.number.grouping(.automatic))) \(unit.rawValue)"
        if converted > 0 {
            return String(
                format: localized("workout_summary.hero.volume_delta.up"),
                locale: .current,
                magnitudeText
            )
        }
        return String(
            format: localized("workout_summary.hero.volume_delta.down"),
            locale: .current,
            magnitudeText
        )
    }

    static func formattedDuration(_ durationSeconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(durationSeconds.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func formattedSessionTimeRange(
        startDate: Date,
        endDate: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.calendar = calendar
        timeFormatter.dateFormat = "HH:mm"
        let startText = timeFormatter.string(from: startDate)
        let endText = timeFormatter.string(from: max(startDate, endDate))

        if calendar.isDate(startDate, inSameDayAs: now) {
            return String(
                format: localized("workout_summary.time_range.today"),
                locale: .current,
                startText,
                endText
            )
        }

        let dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.setLocalizedDateFormatFromTemplate("MMMd")
        let dateText = dateFormatter.string(from: startDate)
        return String(
            format: localized("workout_summary.time_range.with_date"),
            locale: .current,
            dateText,
            startText,
            endText
        )
    }

    static func formattedExerciseRecapSummary(
        _ recap: WorkoutSummaryExerciseRecap,
        unit: WeightUnit
    ) -> String {
        guard let reps = recap.bestSetReps, reps > 0 else {
            return String(
                format: localized("workout_summary.recap.sets_only"),
                locale: .current,
                recap.completedWorkingSets
            )
        }
        if recap.isBodyweightOnly || (recap.bestSetWeightKg ?? 0) <= 0 {
            return String(
                format: localized("workout_summary.recap.bodyweight_row"),
                locale: .current,
                recap.completedWorkingSets,
                reps
            )
        }
        let weightText = formattedWeight(recap.bestSetWeightKg ?? 0, unit: unit)
        return String(
            format: localized("workout_summary.recap.weighted_row"),
            locale: .current,
            recap.completedWorkingSets,
            weightText,
            reps
        )
    }

    static func formattedHeartRatePeakDetail(
        maxHeartRate: Int,
        activeCaloriesKcal: Int?
    ) -> String {
        if let calories = activeCaloriesKcal, calories > 0 {
            return String(
                format: localized("workout_summary.hr.peak_with_calories"),
                locale: .current,
                maxHeartRate,
                calories
            )
        }
        return String(
            format: localized("workout_summary.hr.peak_only"),
            locale: .current,
            maxHeartRate
        )
    }
}

@MainActor
@Observable
final class WorkoutSummaryTemplateSaveController {
    var isSheetPresented: Bool = false
    var draftName: String
    private(set) var isSaved: Bool = false
    private(set) var isSaving: Bool = false
    private(set) var errorMessage: String?

    init(defaultName: String) {
        self.draftName = defaultName
    }

    var trimmedDraftName: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canConfirmSave: Bool {
        !isSaved && !isSaving && !trimmedDraftName.isEmpty
    }

    func presentSheet(prefillName: String) {
        guard !isSaved else { return }
        if trimmedDraftName.isEmpty {
            draftName = prefillName
        }
        errorMessage = nil
        isSheetPresented = true
    }

    func cancelSheet() {
        errorMessage = nil
        isSheetPresented = false
    }

    @discardableResult
    func confirmSave(
        performSave: (String) throws -> Void
    ) -> Bool {
        guard canConfirmSave else { return false }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            try performSave(trimmedDraftName)
            isSaved = true
            isSheetPresented = false
            return true
        } catch {
            errorMessage = WorkoutSummaryFormatter.localized("workout_summary.template_sheet.error_retry")
            return false
        }
    }
}

// MARK: - Palette Projection (Warm Basalt + Poolside Play)

private struct WorkoutSummaryPalette {
    let theme: Theme

    var canvas: Color { theme.canvas }
    var card: Color { theme.surface }
    var inner: Color { theme.inner }
    var border: Color { theme.border }
    var primaryInk: Color { theme.foreground }
    var secondaryInk: Color {
        theme.isDark ? theme.secondaryForeground : Color(hex: "#5C574F")
    }
    var accent: Color { theme.accent }
    var interactiveFill: Color { theme.interactiveFill }
    var onInteractiveFill: Color { theme.onInteractiveFill }
    var emerald: Color {
        Color(hex: theme.isDark ? "#34D399" : "#15803D")
    }
    var watchHRCoral: Color {
        Color(hex: theme.isDark ? "#F87171" : "#DC2626")
    }

    var anatomyPalette: WorkoutAnatomyHeatmapPalette {
        WorkoutAnatomyHeatmapPalette.resolve(for: theme)
    }
}

// MARK: - WorkoutSummaryView (v01 Production)

struct WorkoutSummaryView: View {
    @Environment(\.theme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .kg

    let snapshot: WorkoutSummarySnapshot
    let workout: Workout?
    let activeCaloriesKcal: Int?
    let onSaveTemplate: ((String) throws -> Void)?
    let onDone: () -> Void

    @State private var templateSaveController: WorkoutSummaryTemplateSaveController

    private static let bottomDockScrollInset: CGFloat = 112
    private static let accessibilityBottomDockScrollInset: CGFloat = 168
    private static let prCardRadius: CGFloat = 18

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init(
        snapshot: WorkoutSummarySnapshot,
        workout: Workout? = nil,
        activeCaloriesKcal: Int? = nil,
        onSaveTemplate: ((String) throws -> Void)? = nil,
        onDone: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.workout = workout
        self.activeCaloriesKcal = activeCaloriesKcal
        self.onSaveTemplate = onSaveTemplate
        self.onDone = onDone
        let derivedTitle = WorkoutSummaryFormatter.autoDerivedTitle(
            for: snapshot.dominantMuscleGroups
        )
        self._templateSaveController = State(
            initialValue: WorkoutSummaryTemplateSaveController(defaultName: derivedTitle)
        )
    }

    private var palette: WorkoutSummaryPalette {
        WorkoutSummaryPalette(theme: theme)
    }

    private var derivedTitle: String {
        WorkoutSummaryFormatter.autoDerivedTitle(for: snapshot.dominantMuscleGroups)
    }

    private var muscleHighlights: [WorkoutAnatomyMuscleHighlight] {
        WorkoutAnatomyHeatmapMapper.highlights(from: snapshot.muscleShares)
    }

    private var canSaveAsTemplate: Bool {
        onSaveTemplate != nil || workout != nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: false) {
                summaryScrollContent
            }
            .background(palette.canvas.ignoresSafeArea())

            floatingBottomDualActionCapsule
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.canvas.ignoresSafeArea())
        .sheet(isPresented: $templateSaveController.isSheetPresented) {
            templateNamingSheet
                .presentationDetents(
                    dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large]
                )
                .presentationDragIndicator(.visible)
        }
    }

    private var summaryScrollContent: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            topStatusBarRow
            heroCompletionCard
            if !snapshot.newPRs.isEmpty {
                emeraldPRHighlightCard
            }
            if !snapshot.muscleShares.isEmpty || snapshot.heartRateStats != nil {
                unifiedMuscleAndWatchHRCard
            }
            if !snapshot.exerciseRecaps.isEmpty {
                exerciseRecapCard
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.top, Space.md)
        .padding(
            .bottom,
            dynamicTypeSize.isAccessibilitySize
                ? Self.accessibilityBottomDockScrollInset
                : Self.bottomDockScrollInset
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 1. Top Status Bar Row

    private var topStatusBarRow: some View {
        let timeRangeText = WorkoutSummaryFormatter.formattedSessionTimeRange(
            startDate: snapshot.startDate,
            endDate: snapshot.endDate
        )
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.xs) {
                autoSavedBadge
                Spacer(minLength: Space.xs)
                Text(timeRangeText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }

            VStack(alignment: .leading, spacing: 6) {
                autoSavedBadge
                Text(timeRangeText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(.bottom, 2)
    }

    private var autoSavedBadge: some View {
        Text(WorkoutSummaryFormatter.localized("workout_summary.auto_saved_pill"))
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.emerald)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                palette.emerald.opacity(theme.isDark ? 0.16 : 0.10),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(palette.emerald.opacity(theme.isDark ? 0.34 : 0.24), lineWidth: 1)
            )
    }

    // MARK: 2. Hero Completion Card

    private var heroCompletionCard: some View {
        let kpis: [(label: String, value: String)] = [
            (
                WorkoutSummaryFormatter.localized("workout_summary.kpi.volume"),
                WorkoutSummaryFormatter.formattedVolume(snapshot.totalWorkingVolumeKg, unit: weightUnit)
            ),
            (
                WorkoutSummaryFormatter.localized("workout_summary.kpi.duration"),
                WorkoutSummaryFormatter.formattedDuration(snapshot.durationSeconds)
            ),
            (
                WorkoutSummaryFormatter.localized("workout_summary.kpi.sets"),
                String(
                    format: WorkoutSummaryFormatter.localized("workout_summary.kpi.sets_value"),
                    locale: .current,
                    snapshot.workingSetCount
                )
            ),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(derivedTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                if let volumeDelta = snapshot.volumeDelta {
                    let deltaColor = volumeDelta.deltaKg >= 0 ? palette.emerald : palette.secondaryInk
                    Text(WorkoutSummaryFormatter.formattedVolumeDelta(volumeDelta, unit: weightUnit))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(deltaColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            hairlineDivider(color: palette.border)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(kpis.enumerated()), id: \.offset) { index, kpi in
                        if index > 0 {
                            hairlineDivider(color: palette.border)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kpi.label)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                            Text(kpi.value)
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.primaryInk)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(kpis.enumerated()), id: \.offset) { index, kpi in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(kpi.label)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                            Text(kpi.value)
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, index == 0 ? 0 : 12)
                        .overlay(alignment: .leading) {
                            if index > 0 {
                                Rectangle()
                                    .fill(palette.border)
                                    .frame(width: 1)
                            }
                        }
                    }
                }
            }
        }
        .padding(Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }

    // MARK: 3. Conditional Emerald PR Highlight Card

    private var emeraldPRHighlightCard: some View {
        let prCountText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.pr_card.count_badge"),
            locale: .current,
            snapshot.newPRs.count
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: Space.xs) {
                HStack(spacing: 6) {
                    Image(systemName: "trophy.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.emerald)
                        .accessibilityHidden(true)
                    Text(WorkoutSummaryFormatter.localized("workout_summary.pr_card.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.emerald)
                }

                Spacer(minLength: Space.xs)

                Text(prCountText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        palette.emerald.opacity(theme.isDark ? 0.18 : 0.12),
                        in: Capsule()
                    )
            }

            VStack(spacing: 0) {
                ForEach(Array(snapshot.newPRs.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        hairlineDivider(color: palette.emerald.opacity(theme.isDark ? 0.20 : 0.16))
                            .padding(.vertical, 7)
                    }
                    prRow(item)
                }
            }
        }
        .padding(.horizontal, Space.cardPadding)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: Self.prCardRadius, style: .continuous)
                .fill(palette.card)
                .overlay(
                    RoundedRectangle(cornerRadius: Self.prCardRadius, style: .continuous)
                        .fill(palette.emerald.opacity(theme.isDark ? 0.10 : 0.06))
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: Self.prCardRadius, style: .continuous)
                .strokeBorder(palette.emerald.opacity(theme.isDark ? 0.36 : 0.28), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func prRow(_ item: WorkoutSummaryPR) -> some View {
        let oneRMText = WorkoutSummaryFormatter.formattedWeight(
            item.currentBest1RM,
            unit: weightUnit,
            alwaysShowDecimal: true
        )
        let deltaWeightText = WorkoutSummaryFormatter.formattedWeight(
            item.deltaKg,
            unit: weightUnit,
            alwaysShowDecimal: true
        )
        let deltaText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.pr_card.delta"),
            locale: .current,
            deltaWeightText
        )

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.exerciseName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
                HStack(spacing: 8) {
                    Text(oneRMText)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryInk)
                    Text(deltaText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.emerald)
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(item.exerciseName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)

                Spacer(minLength: Space.xs)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(oneRMText)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)

                    Text(deltaText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.emerald)
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: 4. Unified Muscle Heatmap + Optional Watch HR Card

    private var unifiedMuscleAndWatchHRCard: some View {
        let subtitleText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.muscle_card.subtitle"),
            locale: .current,
            snapshot.workingSetCount,
            snapshot.muscleShares.count
        )
        let highlights = muscleHighlights
        let maxShare = snapshot.muscleShares.map(\.share).max() ?? 1.0

        return VStack(alignment: .leading, spacing: 10) {
            if !snapshot.muscleShares.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(WorkoutSummaryFormatter.localized("workout_summary.muscle_card.title"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                        Spacer(minLength: Space.xs)
                        Text(subtitleText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(WorkoutSummaryFormatter.localized("workout_summary.muscle_card.title"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                        Text(subtitleText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        WorkoutAnatomyHeatmapView(highlights: highlights)
                            .frame(height: 148)
                            .frame(maxWidth: .infinity)
                        muscleBreakdownList(maxShare: maxShare)
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        WorkoutAnatomyHeatmapView(highlights: highlights)
                            .frame(width: 150, height: 134)
                        muscleBreakdownList(maxShare: maxShare)
                    }
                }
            }

            if let heartRateStats = snapshot.heartRateStats {
                if !snapshot.muscleShares.isEmpty {
                    hairlineDivider(color: palette.border)
                        .padding(.top, 2)
                }
                watchHeartRateStrip(heartRateStats)
            }
        }
        .padding(Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }

    private func muscleBreakdownList(maxShare: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(snapshot.muscleShares.enumerated()), id: \.element.id) { index, share in
                if index > 0 {
                    hairlineDivider(color: palette.border)
                }
                let intensity = WorkoutAnatomyHeatmapMapper.intensity(for: share, maxShare: maxShare)
                let percentage = Int((share.share * 100.0).rounded())
                let detailText = String(
                    format: WorkoutSummaryFormatter.localized("workout_summary.muscle_card.sets_and_share"),
                    locale: .current,
                    share.workingSetCount,
                    percentage
                )

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(palette.anatomyPalette.color(forIntensity: intensity))
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                            Text(share.muscleGroup.localizedName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                        }
                        Text(detailText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.vertical, 8)
                } else {
                    HStack(alignment: .center, spacing: 7) {
                        Circle()
                            .fill(palette.anatomyPalette.color(forIntensity: intensity))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)

                        Text(share.muscleGroup.localizedName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Spacer(minLength: 4)

                        Text(detailText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.vertical, 9)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func watchHeartRateStrip(_ stats: WorkoutHeartRateStats) -> some View {
        let averageText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.hr.average_pill"),
            locale: .current,
            stats.averageHeartRate
        )
        let peakDetailText = WorkoutSummaryFormatter.formattedHeartRatePeakDetail(
            maxHeartRate: stats.maxHeartRate,
            activeCaloriesKcal: activeCaloriesKcal
        )

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                watchHRAveragePill(averageText)
                Spacer(minLength: 4)
                Text(peakDetailText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            VStack(alignment: .leading, spacing: 6) {
                watchHRAveragePill(averageText)
                Text(peakDetailText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private func watchHRAveragePill(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(palette.watchHRCoral)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                palette.watchHRCoral.opacity(theme.isDark ? 0.16 : 0.10),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        palette.watchHRCoral.opacity(theme.isDark ? 0.32 : 0.22),
                        lineWidth: 1
                    )
            )
            .fixedSize(horizontal: true, vertical: true)
    }

    // MARK: 5. Exercise Recap Card

    private var exerciseRecapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text(WorkoutSummaryFormatter.localized("workout_summary.recap.title"))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)

                    Spacer(minLength: Space.xs)

                    Text(WorkoutSummaryFormatter.localized("workout_summary.recap.subtitle"))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(WorkoutSummaryFormatter.localized("workout_summary.recap.title"))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(WorkoutSummaryFormatter.localized("workout_summary.recap.subtitle"))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(snapshot.exerciseRecaps.enumerated()), id: \.element.id) { index, recap in
                    if index > 0 {
                        hairlineDivider(color: palette.border)
                    }
                    let summaryText = WorkoutSummaryFormatter.formattedExerciseRecapSummary(
                        recap,
                        unit: weightUnit
                    )
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recap.exerciseName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(summaryText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 9)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                            Text(recap.exerciseName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(1)

                            Spacer(minLength: Space.xs)

                            Text(summaryText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 9)
                    }
                }
            }
        }
        .padding(Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }

    // MARK: 6. Floating Centered Bottom Liquid Glass Dual-Action Capsule

    private var floatingBottomDualActionCapsule: some View {
        let useVerticalDock = dynamicTypeSize.isAccessibilitySize
        return Group {
            if useVerticalDock {
                VStack(spacing: 8) {
                    saveTemplateDockButton(allowWrapping: true)
                    doneDockButton(allowWrapping: true)
                }
                .padding(8)
                .frame(maxWidth: 360)
                .modifier(
                    SummaryDockGlassModifier(
                        theme: theme,
                        reduceTransparency: reduceTransparency,
                        isRunningUnderXCTest: Self.isRunningUnderXCTest,
                        usesRoundedRect: true
                    )
                )
            } else {
                HStack(spacing: 8) {
                    saveTemplateDockButton(allowWrapping: false)
                    doneDockButton(allowWrapping: false)
                }
                .padding(6)
                .frame(maxWidth: 342)
                .modifier(
                    SummaryDockGlassModifier(
                        theme: theme,
                        reduceTransparency: reduceTransparency,
                        isRunningUnderXCTest: Self.isRunningUnderXCTest,
                        usesRoundedRect: false
                    )
                )
            }
        }
    }

    @ViewBuilder
    private func saveTemplateDockButton(allowWrapping: Bool) -> some View {
        let isSaved = templateSaveController.isSaved
        if canSaveAsTemplate {
            Button {
                templateSaveController.presentSheet(prefillName: derivedTitle)
            } label: {
                HStack(spacing: 6) {
                    if !isSaved {
                        Image(systemName: "bookmark")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Text(
                        WorkoutSummaryFormatter.localized(
                            isSaved
                                ? "workout_summary.action.saved_template"
                                : "workout_summary.action.save_template"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(allowWrapping ? nil : 1)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(allowWrapping ? 1.0 : 0.8)
                    .fixedSize(horizontal: false, vertical: allowWrapping)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 14)
                .padding(.vertical, allowWrapping ? 8 : 0)
                .foregroundStyle(isSaved ? palette.emerald : palette.primaryInk)
                .background(
                    isSaved
                        ? palette.emerald.opacity(theme.isDark ? 0.16 : 0.10)
                        : palette.inner.opacity(theme.isDark ? 0.92 : 0.88),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isSaved
                                ? palette.emerald.opacity(theme.isDark ? 0.34 : 0.24)
                                : palette.border,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(isSaved)
            .accessibilityIdentifier("workout_summary_save_template_button")
        }
    }

    private func doneDockButton(allowWrapping: Bool) -> some View {
        Button(action: onDone) {
            Text(WorkoutSummaryFormatter.localized("workout_summary.action.done"))
                .font(.subheadline.weight(.semibold))
                .lineLimit(allowWrapping ? nil : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: allowWrapping)
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 18)
                .padding(.vertical, allowWrapping ? 8 : 0)
                .foregroundStyle(palette.onInteractiveFill)
                .background(palette.interactiveFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workout_summary_done_button")
    }

    // MARK: 7. Save-as-Template Sheet

    private var templateNamingSheet: some View {
        let metaText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.template_sheet.meta"),
            locale: .current,
            snapshot.exerciseCount,
            snapshot.workingSetCount
        )
        let subtitleText = String(
            format: WorkoutSummaryFormatter.localized("workout_summary.template_sheet.subtitle"),
            locale: .current,
            snapshot.exerciseCount
        )

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(WorkoutSummaryFormatter.localized("workout_summary.template_sheet.title"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                        Spacer(minLength: Space.xs)
                        Text(metaText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.accent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(WorkoutSummaryFormatter.localized("workout_summary.template_sheet.title"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                        Text(metaText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.accent)
                    }
                }

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(WorkoutSummaryFormatter.localized("workout_summary.template_sheet.field_label"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)

                HStack(spacing: 8) {
                    TextField(
                        WorkoutSummaryFormatter.localized("workout_summary.template_sheet.field_placeholder"),
                        text: $templateSaveController.draftName
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .onSubmit {
                        performTemplateSave()
                    }

                    if !templateSaveController.draftName.isEmpty {
                        Button {
                            templateSaveController.draftName = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryInk)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            WorkoutSummaryFormatter.localized("workout_summary.template_sheet.clear_a11y")
                        )
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 4)
                .frame(minHeight: 48)
                .background(
                    palette.inner,
                    in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(palette.accent, lineWidth: 1)
                )

                if let errorMessage = templateSaveController.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(palette.watchHRCoral)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    templateSheetConfirmButton
                    templateSheetCancelButton
                }
            } else {
                HStack(spacing: 10) {
                    templateSheetCancelButton
                    templateSheetConfirmButton
                }
            }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.card.ignoresSafeArea())
    }

    private var templateSheetCancelButton: some View {
        Button {
            templateSaveController.cancelSheet()
        } label: {
            Text(WorkoutSummaryFormatter.localized("workout_summary.template_sheet.cancel"))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(palette.primaryInk)
                .background(palette.inner, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(palette.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var templateSheetConfirmButton: some View {
        Button {
            performTemplateSave()
        } label: {
            Text(WorkoutSummaryFormatter.localized("workout_summary.template_sheet.confirm"))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(palette.onInteractiveFill)
                .background(
                    templateSaveController.canConfirmSave
                        ? palette.interactiveFill
                        : palette.interactiveFill.opacity(0.45),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .disabled(!templateSaveController.canConfirmSave)
    }

    private func performTemplateSave() {
        templateSaveController.confirmSave { trimmedName in
            if let onSaveTemplate {
                try onSaveTemplate(trimmedName)
            } else if let workout {
                _ = try WorkoutTemplateBuilder.saveAsTemplate(
                    from: workout,
                    name: trimmedName,
                    context: modelContext
                )
            }
        }
    }

    private func hairlineDivider(color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(height: 1)
    }
}

// MARK: - Floating Capsule Glass Surface Modifier

private struct SummaryDockGlassModifier: ViewModifier {
    let theme: Theme
    let reduceTransparency: Bool
    let isRunningUnderXCTest: Bool
    let usesRoundedRect: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesRoundedRect {
            let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
            if reduceTransparency {
                content
                    .background(theme.surface, in: shape)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(theme.border, lineWidth: 1))
            } else if #available(iOS 26.0, macOS 26.0, *), !isRunningUnderXCTest {
                content
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.strokeBorder(theme.border, lineWidth: 1))
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(theme.surface.opacity(0.84), in: shape)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(theme.border, lineWidth: 1))
            }
        } else {
            if reduceTransparency {
                content
                    .background(theme.surface, in: Capsule())
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
            } else if #available(iOS 26.0, macOS 26.0, *), !isRunningUnderXCTest {
                content
                    .glassEffect(.regular, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
            } else {
                content
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(theme.surface.opacity(0.84), in: Capsule())
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
            }
        }
    }
}

// MARK: - Previews

private enum WorkoutSummaryPreviewFixtures {
    static let fullSnapshot: WorkoutSummarySnapshot = {
        let now = Date()
        let start = now.addingTimeInterval(-3134)
        return WorkoutSummarySnapshot(
            startDate: start,
            endDate: now,
            durationSeconds: 3134,
            totalWorkingVolumeKg: 8420,
            workingSetCount: 18,
            exerciseCount: 4,
            dominantMuscleGroups: [.chest, .shoulders],
            muscleShares: [
                WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 9, volumeKg: 4200, share: 0.50),
                WorkoutSummaryMuscleShare(muscleGroup: .shoulders, workingSetCount: 5, volumeKg: 2300, share: 0.28),
                WorkoutSummaryMuscleShare(muscleGroup: .arms, workingSetCount: 4, volumeKg: 1920, share: 0.22),
            ],
            newPRs: [
                WorkoutSummaryPR(
                    exerciseID: "preset:bench_press",
                    exerciseName: "Barbell Bench Press",
                    primaryMuscle: .chest,
                    currentBest1RM: 102.5,
                    previousBest1RM: 100.0,
                    deltaKg: 2.5
                ),
                WorkoutSummaryPR(
                    exerciseID: "preset:incline_db_press",
                    exerciseName: "Incline DB Press",
                    primaryMuscle: .chest,
                    currentBest1RM: 40.0,
                    previousBest1RM: 37.5,
                    deltaKg: 2.5
                ),
            ],
            volumeDelta: WorkoutSummaryVolumeDelta(
                comparableMuscleGroup: .chest,
                previousWorkoutStartDate: now.addingTimeInterval(-86_400 * 5),
                previousVolumeKg: 7780,
                deltaKg: 640
            ),
            exerciseRecaps: [
                WorkoutSummaryExerciseRecap(
                    order: 0,
                    exerciseID: "preset:bench_press",
                    exerciseName: "Barbell Bench Press",
                    primaryMuscle: .chest,
                    completedWorkingSets: 5,
                    bestSetWeightKg: 82.5,
                    bestSetReps: 8,
                    bestEstimatedOneRepMax: 102.5,
                    isBodyweightOnly: false,
                    prDeltaKg: 2.5
                ),
                WorkoutSummaryExerciseRecap(
                    order: 1,
                    exerciseID: "preset:incline_db_press",
                    exerciseName: "Incline DB Press",
                    primaryMuscle: .chest,
                    completedWorkingSets: 4,
                    bestSetWeightKg: 30,
                    bestSetReps: 10,
                    bestEstimatedOneRepMax: 40.0,
                    isBodyweightOnly: false,
                    prDeltaKg: 2.5
                ),
                WorkoutSummaryExerciseRecap(
                    order: 2,
                    exerciseID: "preset:face_pull",
                    exerciseName: "Cable Face Pull",
                    primaryMuscle: .shoulders,
                    completedWorkingSets: 5,
                    bestSetWeightKg: 27.5,
                    bestSetReps: 15,
                    bestEstimatedOneRepMax: nil,
                    isBodyweightOnly: false,
                    prDeltaKg: nil
                ),
                WorkoutSummaryExerciseRecap(
                    order: 3,
                    exerciseID: "preset:dip",
                    exerciseName: "Parallel Bar Dip",
                    primaryMuscle: .arms,
                    completedWorkingSets: 4,
                    bestSetWeightKg: nil,
                    bestSetReps: 12,
                    bestEstimatedOneRepMax: nil,
                    isBodyweightOnly: true,
                    prDeltaKg: nil
                ),
            ],
            heartRateStats: WorkoutHeartRateStats(
                averageHeartRate: 128,
                maxHeartRate: 162,
                zoneDistribution: nil
            )
        )
    }()

    static let minimalSnapshot: WorkoutSummarySnapshot = {
        let now = Date()
        let start = now.addingTimeInterval(-2900)
        return WorkoutSummarySnapshot(
            startDate: start,
            endDate: now,
            durationSeconds: 2900,
            totalWorkingVolumeKg: 7960,
            workingSetCount: 16,
            exerciseCount: 2,
            dominantMuscleGroups: [.back, .chest],
            muscleShares: [
                WorkoutSummaryMuscleShare(muscleGroup: .back, workingSetCount: 9, volumeKg: 4600, share: 0.56),
                WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 7, volumeKg: 3360, share: 0.44),
            ],
            newPRs: [],
            volumeDelta: nil,
            exerciseRecaps: [
                WorkoutSummaryExerciseRecap(
                    order: 0,
                    exerciseID: "preset:pull_up",
                    exerciseName: "Pull-Up",
                    primaryMuscle: .back,
                    completedWorkingSets: 4,
                    bestSetWeightKg: nil,
                    bestSetReps: 10,
                    bestEstimatedOneRepMax: nil,
                    isBodyweightOnly: true,
                    prDeltaKg: nil
                ),
                WorkoutSummaryExerciseRecap(
                    order: 1,
                    exerciseID: "preset:bench_press",
                    exerciseName: "Barbell Bench Press",
                    primaryMuscle: .chest,
                    completedWorkingSets: 4,
                    bestSetWeightKg: 80,
                    bestSetReps: 8,
                    bestEstimatedOneRepMax: 99.4,
                    isBodyweightOnly: false,
                    prDeltaKg: nil
                ),
            ],
            heartRateStats: nil
        )
    }()
}

#Preview("WorkoutSummaryView · PR + Watch HR · Light") {
    WorkoutSummaryView(
        snapshot: WorkoutSummaryPreviewFixtures.fullSnapshot,
        activeCaloriesKcal: 342,
        onSaveTemplate: { _ in },
        onDone: {}
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("WorkoutSummaryView · PR + Watch HR · Dark") {
    WorkoutSummaryView(
        snapshot: WorkoutSummaryPreviewFixtures.fullSnapshot,
        activeCaloriesKcal: 342,
        onSaveTemplate: { _ in },
        onDone: {}
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}

#Preview("WorkoutSummaryView · Minimal · Light") {
    WorkoutSummaryView(
        snapshot: WorkoutSummaryPreviewFixtures.minimalSnapshot,
        onSaveTemplate: { _ in },
        onDone: {}
    )
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}
