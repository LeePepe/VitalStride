// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftUI

// MARK: - ActiveWorkoutSnackbarLayout (MY-1421, MY-1446)

/// Pure layout-decision logic for the dual independent bottom overlays and
/// rest snackbar controls, extracted so tests can verify contracts without
/// spinning up the full `ActiveWorkoutView`.
enum ActiveWorkoutSnackbarLayout {
    // MARK: - Dual Independent Bottom Overlay Geometry (TIA-1136)

    static let floatingHorizontalInset: CGFloat = 14
    static let floatingBottomGap: CGFloat = 8
    static let floatingAddExerciseHeight: CGFloat = 48
    static let floatingInterLayerSpacing: CGFloat = 8
    static let floatingScrollBottomClearance: CGFloat = 132

    /// Layer 1 (`floatingAddExerciseOverlay`) bottom padding above the safe area.
    /// Depends SOLELY on `effectiveKeyboardBottomOverlap` — completely invariant
    /// across `BottomSnackbarSlot` (`.none`, `.rest`, `.undo`) for 0px jump!
    static func addExerciseBottomPadding(effectiveKeyboardBottomOverlap: CGFloat) -> CGFloat {
        max(0, effectiveKeyboardBottomOverlap) + floatingBottomGap
    }

    /// Layer 2 (`floatingSnackbarOverlay`) bottom padding above the safe area.
    /// Floats directly above Layer 1 (`+8 + 48 + 8`) in its own independent overlay
    /// across both `.tiled` and `.focus` modes so it never overlaps dock controls.
    static func snackbarBottomPadding(
        displayMode: WorkoutDisplayMode = .tiled,
        effectiveKeyboardBottomOverlap: CGFloat
    ) -> CGFloat {
        _ = displayMode
        return addExerciseBottomPadding(effectiveKeyboardBottomOverlap: effectiveKeyboardBottomOverlap)
            + floatingAddExerciseHeight
            + floatingInterLayerSpacing
    }

    /// Formats rest countdown seconds into monospaced `m:ss` (e.g. `1:00`, `0:59`, `0:05`).
    static func formatRestCountdown(_ remainingSeconds: Int) -> String {
        let clamped = max(0, remainingSeconds)
        let minutes = clamped / 60
        let seconds = clamped % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    #if canImport(UIKit) && !os(macOS)
    /// Computes the keyboard's overlap above the view's bottom safe-area boundary.
    /// Returns `0` when the keyboard frame does not overlap the screen bottom.
    static func computeKeyboardBottomOverlap(
        keyboardEndFrameInScreen: CGRect,
        screenBounds: CGRect,
        safeAreaBottomInset: CGFloat
    ) -> CGFloat {
        guard !keyboardEndFrameInScreen.isNull,
              !keyboardEndFrameInScreen.isEmpty,
              screenBounds.height > 0 else {
            return 0
        }
        let intersection = screenBounds.intersection(keyboardEndFrameInScreen)
        guard !intersection.isNull, intersection.height > 0 else {
            return 0
        }
        let rawOverlapFromScreenBottom = max(0, screenBounds.maxY - keyboardEndFrameInScreen.minY)
        return max(0, rawOverlapFromScreenBottom - max(0, safeAreaBottomInset))
    }
    #endif

    /// Resolves effective keyboard bottom overlap, honoring preview simulation when toggled.
    static func resolveEffectiveKeyboardBottomOverlap(
        measuredKeyboardOverlap: CGFloat,
        simulatedKeyboardVisible: Bool,
        simulatedKeyboardHeight: CGFloat
    ) -> CGFloat {
        if simulatedKeyboardVisible {
            return max(measuredKeyboardOverlap, simulatedKeyboardHeight)
        }
        return max(0, measuredKeyboardOverlap)
    }

    // MARK: - Animation & Layout Policy (MY-1706)

    /// MainActor-isolated animation and layout policy describing root and child
    /// geometry ownership, visibility, and presentation slots.
    @MainActor
    struct AnimationPolicy: Equatable {
        /// Keyboard visibility state
        let isKeyboardVisible: Bool

        /// Original requested snackbar slot (.none, .rest, .undo)
        let snackbarSlot: BottomSnackbarSlot

        /// Resolved active top snackbar slot
        let topSlot: BottomSnackbarSlot

        /// Resolved active bottom snackbar slot
        let bottomSlot: BottomSnackbarSlot

        /// Whether the add-exercise FAB should be visible at the bottom
        let isFABVisible: Bool

        /// Root geometry animation owner aligned with the system keyboard spring.
        let rootAnimation: Animation?

        /// Child geometry animation driver (nil in production — single owner invariant)
        let childAnimation: Animation?

        /// Whether a child insertion/removal transition is attached (false in production — single owner invariant)
        let hasChildTransition: Bool

        /// Invariant: true if root animation driver is present
        var hasRootAnimation: Bool {
            rootAnimation != nil
        }

        /// Invariant: true if child animation driver is present
        var hasChildAnimation: Bool {
            childAnimation != nil
        }

        /// Enforces single animation ownership: exactly one root animation driver,
        /// no child animation driver, and no child transition.
        var hasSingleAnimationOwner: Bool {
            hasRootAnimation && !hasChildAnimation && !hasChildTransition
        }

        /// Production animation matches the system keyboard safe-area curve.
        static let defaultAnimation: Animation = .interpolatingSpring(
            mass: 3,
            stiffness: 1000,
            damping: 500
        )

        /// Factory for production policy
        static func production(
            isKeyboardVisible: Bool,
            snackbarSlot: BottomSnackbarSlot
        ) -> AnimationPolicy {
            AnimationPolicy(
                isKeyboardVisible: isKeyboardVisible,
                snackbarSlot: snackbarSlot,
                topSlot: .none,
                bottomSlot: snackbarSlot,
                isFABVisible: !isKeyboardVisible,
                rootAnimation: defaultAnimation,
                childAnimation: nil,
                hasChildTransition: false
            )
        }
    }

    typealias Policy = AnimationPolicy

    /// Resolves the production layout and animation policy for given keyboard and snackbar state.
    @MainActor
    static func policy(
        isKeyboardVisible: Bool,
        snackbarSlot: BottomSnackbarSlot
    ) -> AnimationPolicy {
        .production(isKeyboardVisible: isKeyboardVisible, snackbarSlot: snackbarSlot)
    }

    // MARK: - Rest timer button layout (MY-1446, TIA-1136, testable)

    static let restPillVisualHeight: CGFloat = 34

    /// A single rest timer button with crisp 34pt visual pill and 44pt touch hit target.
    /// Extracted so tests can measure individual buttons without relying on
    /// SwiftUI→UIView identifier propagation.
    @ViewBuilder
    @MainActor
    static func restTimerButton(
        title: String,
        isBold: Bool = false,
        background: Color? = nil,
        foreground: Color? = nil,
        theme: Theme = Theme(),
        accessibilityIdentifier: String,
        accessibilityLabel: String,
        action: @escaping () -> Void = {}
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospacedDigit().weight(isBold ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(foreground ?? Color.primary)
                .padding(.horizontal, 11)
                .frame(minHeight: restPillVisualHeight)
                .background(background ?? theme.surfaceSubtle, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Renders the rest timer adjust buttons (-10s, +10s, Skip) with aligned
    /// 34pt visual pills inside 44pt touch targets and compact 6pt spacing.
    @ViewBuilder
    @MainActor
    static func restTimerButtons(
        minus10Title: String = String(localized: "rest_timer.minus10.title", defaultValue: "-10s", comment: "Rest timer subtract 10 seconds button title"),
        plus10Title: String = String(localized: "rest_timer.plus10.title", defaultValue: "+10s", comment: "Rest timer add 10 seconds button title"),
        skipTitle: String,
        neutralBackground: Color? = nil,
        skipBackground: Color? = nil,
        theme: Theme = Theme(),
        minus10AccessibilityLabel: String = String(localized: "rest_timer.minus10.a11y", defaultValue: "Subtract 10 seconds", comment: "Rest timer -10s accessibility label"),
        plus10AccessibilityLabel: String = String(localized: "rest_timer.plus10.a11y", defaultValue: "Add 10 seconds", comment: "Rest timer +10s accessibility label"),
        skipAccessibilityLabel: String = String(localized: "rest_timer.skip.a11y", defaultValue: "Skip rest", comment: "Rest timer skip accessibility label"),
        onMinus10: @escaping () -> Void = {},
        onPlus10: @escaping () -> Void = {},
        onSkip: @escaping () -> Void = {}
    ) -> some View {
        #if canImport(UIKit) && !os(macOS)
        let neutralBg = Color(uiColor: .tertiarySystemFill)
        #else
        let neutralBg = theme.surfaceSubtle
        #endif
        HStack(spacing: 6) {
            restTimerButton(
                title: minus10Title,
                background: neutralBackground ?? neutralBg,
                foreground: Color.primary,
                theme: theme,
                accessibilityIdentifier: "rest_button_minus10",
                accessibilityLabel: minus10AccessibilityLabel,
                action: onMinus10
            )
            restTimerButton(
                title: plus10Title,
                background: neutralBackground ?? neutralBg,
                foreground: Color.primary,
                theme: theme,
                accessibilityIdentifier: "rest_button_plus10",
                accessibilityLabel: plus10AccessibilityLabel,
                action: onPlus10
            )
            restTimerButton(
                title: skipTitle,
                isBold: true,
                background: skipBackground ?? Color.accentColor,
                foreground: Color.white,
                theme: theme,
                accessibilityIdentifier: "rest_button_skip",
                accessibilityLabel: skipAccessibilityLabel,
                action: onSkip
            )
        }
    }
}

/// Production timer status: 22pt progress ring + `"休息"` label + `m:ss` monospaced countdown.
struct ActiveWorkoutRestStatus: View {
    static let ringDiameter: CGFloat = 22

    let remaining: Int
    let totalSeconds: Int
    let theme: Theme
    var onRingFrame: @MainActor (CGRect) -> Void = { _ in }
    var onReadoutFrame: @MainActor (CGRect) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let formattedTime = ActiveWorkoutSnackbarLayout.formatRestCountdown(remaining)
        let progress = 1 - Double(max(0, remaining)) / Double(max(1, totalSeconds))
        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .stroke(workoutSeparator, lineWidth: 2.25)
                Circle()
                    .trim(from: 0, to: min(1, max(0, progress)))
                    .stroke(
                        Color.accentColor,
                        style: StrokeStyle(lineWidth: 2.25, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 1), value: remaining)
            }
            .frame(width: Self.ringDiameter, height: Self.ringDiameter)
            .background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named("RestStatus"))
                    Color.clear.onAppear { onRingFrame(frame) }
                        .onChange(of: frame) { _, value in onRingFrame(value) }
                }
            }

            Text(String(localized: "active_workout.rest_snackbar.label", defaultValue: "休息", comment: "Compact rest timer label"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Text(formattedTime)
                .font(.system(.callout, design: .rounded).monospacedDigit().weight(.bold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .layoutPriority(1)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: formattedTime)
                .background {
                    GeometryReader { proxy in
                        let frame = proxy.frame(in: .named("RestStatus"))
                        Color.clear.onAppear { onReadoutFrame(frame) }
                            .onChange(of: frame) { _, value in onReadoutFrame(value) }
                    }
                }
        }
        .frame(minHeight: 36)
        .coordinateSpace(name: "RestStatus")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "休息中 \(remaining)s / \(totalSeconds)s", comment: "Rest timer progress a11y label"))
        .accessibilityIdentifier("workout_rest_status")
    }
}

#Preview("Rest status — light") {
    ActiveWorkoutRestStatus(remaining: 59, totalSeconds: 60, theme: Theme())
}

#Preview("Rest status — dark") {
    ActiveWorkoutRestStatus(remaining: 9, totalSeconds: 60, theme: Theme(isDark: true))
        .preferredColorScheme(.dark)
}
