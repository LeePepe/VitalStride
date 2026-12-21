import Charts
import DesignKit
import HealthKitService
import SwiftUI

struct HydrationDetailView: View {
    @Environment(\.theme) private var theme
    @Environment(\.healthDataCache) private var healthDataCache
    @Environment(\.healthKitService) private var healthKitService
    @Environment(\.healthRevocationCoordinator) private var revocationCoordinator
    @Environment(\.scenePhase) private var scenePhase

    @State private var state: HydrationAnalyticsState
    @State private var isShowingGoalSheet = false
    @State private var authCheckRevision: UInt64 = 0

    init(state: HydrationAnalyticsState = HydrationAnalyticsState()) {
        _state = State(initialValue: state)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.md) {
                vesselHeroCard
                mutationBanner
                sevenDayTrendCard
                todayEntriesCard
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
        }
        .background(theme.canvas)
        .navigationTitle(
            String(
                localized: "hydration_title",
                defaultValue: "Hydration",
                comment: "Hydration detail navigation title"
            )
        )
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    isShowingGoalSheet = true
                } label: {
                    Label(
                        String(
                            localized: "hydration_goal_button",
                            defaultValue: "Goal",
                            comment: "Hydration daily goal settings button"
                        ),
                        systemImage: "slider.horizontal.3"
                    )
                }
            }
        }
        .refreshable {
            await state.revalidateOnForeground(
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                forceRefresh: true
            )
        }
        .task {
            await state.revalidateOnForeground(
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                forceRefresh: false
            )
        }
        .task(id: authCheckRevision) {
            guard authCheckRevision > 0 else { return }
            await state.revalidateOnForeground(
                cache: healthDataCache,
                service: healthKitService,
                coordinator: revocationCoordinator,
                forceRefresh: true
            )
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                authCheckRevision &+= 1
            }
        }
        .sheet(isPresented: $isShowingGoalSheet) {
            HydrationGoalSheet(
                currentGoalMilliliters: state.goalMilliliters,
                onSave: { newGoal in
                    Task {
                        await state.updateGoalMilliliters(
                            newGoal,
                            cache: healthDataCache,
                            service: healthKitService,
                            coordinator: revocationCoordinator
                        )
                    }
                }
            )
        }
    }

    // MARK: - Top Minimalist Liquid Vessel Hero (v4)

    private var vesselHeroCard: some View {
        let summary = state.summary

        return ZStack {
            HydrationVesselBackground(
                fillRatio: summary.todayProgressRatio,
                previewFillRatio: state.canWriteHydration ? state.previewProgressRatio : nil,
                waterColor: theme.accent,
                surfaceColor: theme.surface,
                cornerRadius: Radius.card
            )

            VStack(spacing: Space.lg) {
                HStack(alignment: .center) {
                    Label(
                        String(
                            localized: "hydration_today_label",
                            defaultValue: "Today",
                            comment: "Hydration today header label"
                        ),
                        systemImage: "drop.fill"
                    )
                    .font(TypeScale.title)
                    .foregroundStyle(theme.foreground)

                    Spacer(minLength: Space.xs)

                    StatusPill(
                        HydrationFormatting.percentText(summary.todayProgressRatio),
                        tone: summary.todayProgressRatio >= 1 ? .success : .primary
                    )
                }

                VStack(spacing: Space.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xxs) {
                        Text(HydrationFormatting.compactLitersValue(summary.todayTotalMilliliters))
                            .font(TypeScale.metricXXL)
                            .foregroundStyle(theme.foreground)
                            .contentTransition(.numericText())
                        Text("L")
                            .font(TypeScale.title)
                            .foregroundStyle(theme.secondaryForeground)
                    }

                    Text(goalRemainingSummary(summary))
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.secondaryForeground)
                }

                if state.canWriteHydration {
                    tripleCapsuleControls
                } else {
                    Text(
                        String(
                            localized: "hydration_readonly_platform_hint",
                            defaultValue: "Read-only on this device. Log water on iPhone or Apple Watch.",
                            comment: "Hint shown on platforms where HealthKit write is unavailable"
                        )
                    )
                    .font(TypeScale.meta)
                    .foregroundStyle(theme.secondaryForeground)
                    .multilineTextAlignment(.center)
                }
            }
            .padding(Space.lg)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(theme.border, lineWidth: 1)
        )
    }

    private var tripleCapsuleControls: some View {
        let isSaving = state.mutationStatus == .saving
        let stepLabel = "+\(HydrationFormatting.millilitersText(state.stepMilliliters))"

        return HStack(spacing: Space.sm) {
            Button {
                state.decrementStep()
            } label: {
                Image(systemName: "minus")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.foreground)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .background(theme.surfaceSubtle, in: Circle())
                    .overlay(Circle().stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(isSaving || state.stepMilliliters <= HydrationPreferences.minStepMilliliters)
            .accessibilityLabel(
                String(
                    localized: "hydration_step_decrease_a11y",
                    defaultValue: "Decrease water amount",
                    comment: "Decrease hydration step amount accessibility label"
                )
            )

            Button {
                Task {
                    await state.logWater(
                        cache: healthDataCache,
                        service: healthKitService,
                        coordinator: revocationCoordinator
                    )
                }
            } label: {
                HStack(spacing: Space.xs) {
                    if isSaving {
                        ProgressView()
                            .tint(theme.onInteractiveFill)
                    } else {
                        Image(systemName: "drop.fill")
                            .accessibilityHidden(true)
                    }
                    Text(stepLabel)
                        .font(TypeScale.title.monospacedDigit())
                }
                .foregroundStyle(theme.onInteractiveFill)
                .frame(maxWidth: .infinity, minHeight: Space.minTapTarget)
                .background(theme.interactiveFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isSaving)
            .accessibilityLabel(
                String(
                    localized: "hydration_log_water_a11y",
                    defaultValue: "Log water intake",
                    comment: "Primary add water button accessibility label"
                )
            )

            Button {
                state.incrementStep()
            } label: {
                Image(systemName: "plus")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(theme.foreground)
                    .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    .background(theme.surfaceSubtle, in: Circle())
                    .overlay(Circle().stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(isSaving || state.stepMilliliters >= HydrationPreferences.maxStepMilliliters)
            .accessibilityLabel(
                String(
                    localized: "hydration_step_increase_a11y",
                    defaultValue: "Increase water amount",
                    comment: "Increase hydration step amount accessibility label"
                )
            )
        }
    }

    @ViewBuilder
    private var mutationBanner: some View {
        switch state.mutationStatus {
        case .writeDenied:
            statusBanner(
                message: String(
                    localized: "hydration_write_denied_banner",
                    defaultValue: "Enable Water write access in Apple Health to log drinks.",
                    comment: "Banner when HealthKit water write access is denied"
                ),
                tone: theme.warning
            )
        case .actionFailed:
            statusBanner(
                message: String(
                    localized: "hydration_action_failed_banner",
                    defaultValue: "Could not update Apple Health. Please try again.",
                    comment: "Banner when saving or deleting water sample fails"
                ),
                tone: theme.danger
            )
        case .idle, .saving, .deleting, .writeUnavailable:
            EmptyView()
        }
    }

    private func statusBanner(message: String, tone: Color) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(tone)
                .accessibilityHidden(true)
            Text(message)
                .font(TypeScale.meta)
                .foregroundStyle(theme.foreground)
            Spacer(minLength: 0)
        }
        .padding(Space.sm)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.inner, style: .continuous)
                .stroke(tone.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - 7-Day Trend Card

    private var sevenDayTrendCard: some View {
        let summary = state.summary

        return Card {
            HStack(alignment: .center) {
                SectionHeader(
                    String(
                        localized: "hydration_seven_day_trend_title",
                        defaultValue: "7-Day Trend",
                        comment: "Hydration 7-day trend section title"
                    ),
                    icon: "chart.bar.fill"
                )
                Spacer(minLength: Space.xs)
                Text(
                    String(
                        localized: "hydration_seven_day_avg_label",
                        defaultValue: "Avg \(HydrationFormatting.litersText(summary.sevenDayAverageMilliliters))",
                        comment: "7-day hydration average label"
                    )
                )
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(theme.secondaryForeground)
            }

            Chart {
                if summary.goalMilliliters > 0 {
                    RuleMark(y: .value("Goal", summary.goalMilliliters / 1_000.0))
                        .foregroundStyle(theme.tertiaryForeground.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }

                ForEach(summary.sevenDaySlots) { slot in
                    BarMark(
                        x: .value("Day", slot.dayDate, unit: .day),
                        y: .value("Liters", slot.totalMilliliters / 1_000.0)
                    )
                    .foregroundStyle(slot.goalMet ? theme.accent : theme.accent.opacity(0.45))
                    .cornerRadius(4)
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { value in
                    AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                        .font(TypeScale.meta)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let liters = value.as(Double.self) {
                            Text(String(format: "%.1fL", liters))
                                .font(TypeScale.meta.monospacedDigit())
                        }
                    }
                }
            }
            .frame(height: 150)

            HStack {
                Text(
                    String(
                        localized: "hydration_goal_met_days_label",
                        defaultValue: "Goal met \(summary.sevenDayGoalMetCount)/7 days",
                        comment: "Number of days hydration goal was met in last 7 days"
                    )
                )
                .font(TypeScale.meta.monospacedDigit())
                .foregroundStyle(theme.secondaryForeground)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Today Entries Card (Owned vs External Apple Health)

    private var todayEntriesCard: some View {
        let entries = state.summary.todayEntries

        return Card {
            HStack(alignment: .center) {
                SectionHeader(
                    String(
                        localized: "hydration_today_entries_title",
                        defaultValue: "Today's Entries",
                        comment: "Today's water entries list header"
                    ),
                    icon: "list.bullet"
                )
                Spacer(minLength: Space.xs)
                if let lastOwned = state.summary.lastOwnedTodayEntry, state.canWriteHydration {
                    Button {
                        Task {
                            await state.deleteOwnedEntry(
                                lastOwned,
                                cache: healthDataCache,
                                service: healthKitService,
                                coordinator: revocationCoordinator
                            )
                        }
                    } label: {
                        Label(
                            String(
                                localized: "hydration_undo_last_button",
                                defaultValue: "Undo last",
                                comment: "Undo last owned hydration entry button"
                            ),
                            systemImage: "arrow.uturn.backward"
                        )
                        .font(TypeScale.meta.weight(.semibold))
                        .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if entries.isEmpty {
                Text(
                    String(
                        localized: "hydration_today_entries_empty",
                        defaultValue: "No water logged yet today.",
                        comment: "Empty state for today's hydration entries"
                    )
                )
                .font(TypeScale.body)
                .foregroundStyle(theme.secondaryForeground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.xs)
            } else {
                VStack(spacing: Space.xs) {
                    ForEach(entries) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
    }

    private func entryRow(_ entry: HydrationEntry) -> some View {
        let isDeleting = state.mutationStatus == .deleting(entry.id)

        return HStack(spacing: Space.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(HydrationFormatting.millilitersText(entry.milliliters))
                    .font(TypeScale.num.weight(.semibold))
                    .foregroundStyle(theme.foreground)

                HStack(spacing: Space.xs) {
                    Text(entry.timestamp, format: .dateTime.hour().minute())
                        .font(TypeScale.meta.monospacedDigit())
                        .foregroundStyle(theme.secondaryForeground)

                    if let sourceName = entry.sourceName, !sourceName.isEmpty {
                        Text(sourceName)
                            .font(TypeScale.meta)
                            .foregroundStyle(theme.tertiaryForeground)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: Space.xs)

            if entry.isOwnedByCurrentApp && state.canWriteHydration {
                Button(role: .destructive) {
                    Task {
                        await state.deleteOwnedEntry(
                            entry,
                            cache: healthDataCache,
                            service: healthKitService,
                            coordinator: revocationCoordinator
                        )
                    }
                } label: {
                    if isDeleting {
                        ProgressView()
                            .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    } else {
                        Image(systemName: "trash")
                            .font(.subheadline)
                            .foregroundStyle(theme.danger)
                            .frame(width: Space.minTapTarget, height: Space.minTapTarget)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isDeleting)
                .accessibilityLabel(
                    String(
                        localized: "hydration_delete_entry_a11y",
                        defaultValue: "Delete water entry",
                        comment: "Delete owned hydration entry accessibility label"
                    )
                )
            } else {
                StatusPill(
                    String(
                        localized: "hydration_external_source_badge",
                        defaultValue: "Apple Health",
                        comment: "Read-only badge for water entries created by external apps"
                    ),
                    tone: .neutral
                )
            }
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .background(theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
    }

    private func goalRemainingSummary(_ summary: HydrationSummary) -> String {
        let goalText = HydrationFormatting.litersText(summary.goalMilliliters)
        if summary.todayRemainingMilliliters <= 0 {
            return String(
                localized: "hydration_goal_reached_subtitle",
                defaultValue: "Goal \(goalText) reached",
                comment: "Subtitle shown when daily hydration goal is reached"
            )
        }
        let remainingText = HydrationFormatting.millilitersText(summary.todayRemainingMilliliters)
        return String(
            localized: "hydration_remaining_subtitle",
            defaultValue: "Goal \(goalText) · \(remainingText) left",
            comment: "Subtitle showing daily hydration goal and remaining milliliters"
        )
    }
}

// MARK: - Daily Goal Sheet

private struct HydrationGoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    @State private var draftGoal: Double
    let onSave: (Double) -> Void

    init(currentGoalMilliliters: Double, onSave: @escaping (Double) -> Void) {
        _draftGoal = State(initialValue: HydrationPreferences.clampGoal(currentGoalMilliliters))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.lg) {
                Text(HydrationFormatting.litersText(draftGoal))
                    .font(TypeScale.metricXL)
                    .foregroundStyle(theme.foreground)

                Stepper(
                    String(
                        localized: "hydration_goal_stepper_label",
                        defaultValue: "Daily Goal (\(HydrationFormatting.millilitersText(draftGoal)))",
                        comment: "Stepper label for adjusting daily hydration goal"
                    ),
                    value: $draftGoal,
                    in: HydrationPreferences.minGoalMilliliters...HydrationPreferences.maxGoalMilliliters,
                    step: HydrationPreferences.goalIncrementMilliliters
                )
                .padding(Space.md)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(Space.md)
            .background(theme.canvas)
            .navigationTitle(
                String(
                    localized: "hydration_goal_sheet_title",
                    defaultValue: "Daily Water Goal",
                    comment: "Daily water goal sheet title"
                )
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(
                        String(
                            localized: "hydration_goal_cancel",
                            defaultValue: "Cancel",
                            comment: "Cancel hydration goal edit"
                        )
                    ) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        String(
                            localized: "hydration_goal_save",
                            defaultValue: "Save",
                            comment: "Save hydration goal edit"
                        )
                    ) {
                        onSave(draftGoal)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

#Preview("HydrationDetailView — Light") {
    NavigationStack {
        HydrationDetailView()
    }
    .designThemePreview(seed: .ocean, neutral: .slate)
}

#Preview("HydrationDetailView — Dark") {
    NavigationStack {
        HydrationDetailView()
    }
    .designThemePreview(seed: .ocean, neutral: .slate)
    .preferredColorScheme(.dark)
}
