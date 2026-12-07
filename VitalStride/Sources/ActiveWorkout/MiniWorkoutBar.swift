import DesignKit
import SwiftUI
import VitalModels

/// Floating Pantone 2027 Scheme C mini-bar mounted above the bottom capsule
/// navigation bar whenever an active workout is minimized.
struct MiniWorkoutBar: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let coordinator: ActiveWorkoutCoordinator
    let onExpand: () -> Void

    @State private var isPulsing = false

    private var surfaceShadowColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.34 : 0.10)
    }

    var body: some View {
        Button(action: onExpand) {
            TimelineView(.periodic(from: coordinator.startTime, by: 1)) { context in
                let elapsedSeconds = max(0, Int(context.date.timeIntervalSince(coordinator.startTime)))
                let elapsedText = Self.formatElapsed(seconds: elapsedSeconds)
                let restRemainingSeconds: Int? = {
                    guard coordinator.restTimer.phase == .resting,
                          let restEnd = coordinator.restTimer.restEndDate else {
                        return nil
                    }
                    return max(0, Int(ceil(restEnd.timeIntervalSince(context.date))))
                }()

                HStack(spacing: 12) {
                    liveIndicatorDot

                    VStack(alignment: .leading, spacing: 3) {
                        Text(coordinator.miniBarDisplayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.foreground)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        HStack(spacing: 8) {
                            Text(elapsedText)
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(theme.secondaryForeground)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            if let restRemainingSeconds {
                                restCountdownPill(remainingSeconds: restRemainingSeconds)
                            } else if coordinator.restTimer.phase == .completed
                                || coordinator.restCompletedPresenter.isBuffered {
                                restCompletedPill
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    resumePillBadge
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(
                    theme.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 0.75)
                }
                .shadow(color: surfaceShadowColor, radius: 12, y: 4)
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilitySummary(elapsedText: elapsedText, restRemaining: restRemainingSeconds))
                .accessibilityHint(
                    String(
                        localized: "mini_workout_bar.a11y_hint",
                        defaultValue: "Double-tap to return to active workout",
                        comment: "VoiceOver hint for floating mini workout bar"
                    )
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("miniWorkoutBar.container")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }

    private var liveIndicatorDot: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(theme.accent.opacity(isPulsing ? 0.14 : 0.30))
                    .frame(width: 18, height: 18)
                    .scaleEffect(isPulsing ? 1.15 : 0.92)
            }
            Circle()
                .fill(theme.accent)
                .frame(width: 9, height: 9)
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    private func restCountdownPill(remainingSeconds: Int) -> some View {
        let restLabel = String(
            localized: "mini_workout_bar.rest_prefix",
            defaultValue: "Rest",
            comment: "Short rest countdown prefix inside mini workout bar"
        )
        let countdownText = Self.formatRestCountdown(remainingSeconds: remainingSeconds)
        return HStack(spacing: 4) {
            Image(systemName: "timer")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text("\(restLabel) \(countdownText)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(theme.primary.onPrimarySubtle)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(theme.accentSubtle, in: Capsule())
        .overlay {
            Capsule().strokeBorder(theme.primary.primaryBorder.opacity(0.6), lineWidth: 0.75)
        }
        .accessibilityIdentifier("miniWorkoutBar.restBadge")
    }

    private var restCompletedPill: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(
                String(
                    localized: "mini_workout_bar.rest_completed",
                    defaultValue: "Rest Done",
                    comment: "Short rest-completed badge inside mini workout bar"
                )
            )
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(theme.success)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(theme.success.opacity(0.14), in: Capsule())
        .accessibilityIdentifier("miniWorkoutBar.restCompletedBadge")
    }

    private var resumePillBadge: some View {
        HStack(spacing: 4) {
            Text(
                String(
                    localized: "mini_workout_bar.resume",
                    defaultValue: "Resume",
                    comment: "Resume button text on floating mini workout bar"
                )
            )
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "chevron.up")
                .font(.caption2.weight(.bold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(theme.onInteractiveFill)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(theme.interactiveFill, in: Capsule())
        .accessibilityIdentifier("miniWorkoutBar.resumeCTA")
    }

    private func accessibilitySummary(elapsedText: String, restRemaining: Int?) -> String {
        let title = coordinator.miniBarDisplayTitle
        if let restRemaining {
            let restText = Self.formatRestCountdown(remainingSeconds: restRemaining)
            let restLabel = String(
                localized: "mini_workout_bar.rest_prefix",
                defaultValue: "Rest",
                comment: "Short rest countdown prefix inside mini workout bar"
            )
            return "\(title), \(elapsedText), \(restLabel) \(restText)"
        }
        return "\(title), \(elapsedText)"
    }

    /// Formats elapsed workout duration as `MM:SS` under 1 hour and `H:MM:SS` at/above 1 hour.
    static func formatElapsed(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Formats active rest timer remaining seconds as `MM:SS`.
    static func formatRestCountdown(remainingSeconds: Int) -> String {
        let clamped = max(0, remainingSeconds)
        let minutes = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", minutes, secs)
    }
}

#Preview("MiniWorkoutBar · Light (Resting)") {
    MiniWorkoutBarPreviewHost(withRestTimer: true)
        .preferredColorScheme(.light)
}

#Preview("MiniWorkoutBar · Dark (Resting)") {
    MiniWorkoutBarPreviewHost(withRestTimer: true)
        .preferredColorScheme(.dark)
}

@MainActor
private struct MiniWorkoutBarPreviewHost: View {
    let withRestTimer: Bool
    @State private var coordinator = ActiveWorkoutCoordinator()

    var body: some View {
        VStack {
            Spacer()
            MiniWorkoutBar(coordinator: coordinator, onExpand: {})
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .designThemePreview()
        .onAppear {
            if withRestTimer, coordinator.restTimer.phase != .resting {
                coordinator.restTimer.startRest(duration: 75)
            }
        }
    }
}
