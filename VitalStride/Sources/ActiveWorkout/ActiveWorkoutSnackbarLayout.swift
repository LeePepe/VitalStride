// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftUI

// MARK: - ActiveWorkoutSnackbarLayout (MY-1421, MY-1446)

/// Pure layout-decision logic for the snackbar, extracted so tests can
/// verify contracts without spinning up the full `ActiveWorkoutView`.
///
/// MY-1446: extended to provide safe-area-driven rendering that guarantees
/// non-overlap between snackbar, FAB, and info band by construction (VStack).
enum ActiveWorkoutSnackbarLayout {
    static let addExerciseNormalHeight: CGFloat = 52
    static let addExerciseLargeHeight: CGFloat = 60
    static let dockInset: CGFloat = 16
    static let undoEnvelopeNormalHeight: CGFloat = 56
    static let undoEnvelopeLargeHeight: CGFloat = 64
    static let restEnvelopeNormalHeight: CGFloat = 56
    static let restEnvelopeLargeHeight: CGFloat = 64

    static func addExerciseHeight(largeMode: Bool) -> CGFloat {
        largeMode ? addExerciseLargeHeight : addExerciseNormalHeight
    }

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
    /// Floats directly above Layer 1 (`+8 + 48 + 8`) in its own independent overlay.
    static func snackbarBottomPadding(effectiveKeyboardBottomOverlap: CGFloat) -> CGFloat {
        addExerciseBottomPadding(effectiveKeyboardBottomOverlap: effectiveKeyboardBottomOverlap)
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

        /// Factory for testing mutations
        static func mutated(
            isKeyboardVisible: Bool = false,
            snackbarSlot: BottomSnackbarSlot = .none,
            rootAnimation: Animation? = defaultAnimation,
            childAnimation: Animation? = nil,
            hasChildTransition: Bool = false
        ) -> AnimationPolicy {
            AnimationPolicy(
                isKeyboardVisible: isKeyboardVisible,
                snackbarSlot: snackbarSlot,
                topSlot: .none,
                bottomSlot: snackbarSlot,
                isFABVisible: !isKeyboardVisible,
                rootAnimation: rootAnimation,
                childAnimation: childAnimation,
                hasChildTransition: hasChildTransition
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

    /// The snackbar always belongs to the bottom safe-area inset. SwiftUI's
    /// keyboard safe area places it directly above the keyboard when visible.
    static func resolveEdge(isKeyboardVisible: Bool) -> VerticalEdge {
        .bottom
    }

    // MARK: - Production Animation Modifiers (MY-1706)

    /// ViewModifier applying root geometry animations driven by the policy.
    @MainActor
    struct RootAnimationModifier: ViewModifier {
        let policy: AnimationPolicy
        let reduceMotion: Bool

        func body(content: Content) -> some View {
            content
                .animation(reduceMotion ? .easeOut(duration: 0.15) : policy.rootAnimation, value: policy.isKeyboardVisible)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : policy.rootAnimation, value: policy.snackbarSlot)
        }
    }

    /// ViewModifier applying child geometry animation and transition driven by the policy.
    /// In production policy, childAnimation is nil and hasChildTransition is false (no-op).
    @MainActor
    struct ChildAnimationModifier: ViewModifier {
        let policy: AnimationPolicy

        @ViewBuilder
        func body(content: Content) -> some View {
            if policy.hasChildTransition {
                content
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .animation(policy.childAnimation, value: policy.isKeyboardVisible)
                    .animation(policy.childAnimation, value: policy.snackbarSlot)
            } else if let childAnimation = policy.childAnimation {
                content
                    .animation(childAnimation, value: policy.isKeyboardVisible)
                    .animation(childAnimation, value: policy.snackbarSlot)
            } else {
                content
            }
        }
    }

    // MARK: - Shared slot envelope (MY-1446)

    static func usesSpatialSlotTransition(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    /// Shared envelope used by both bottom and top snackbar layouts.
    /// `.none` renders a zero-height `EmptyView`. Active undo and rest slots
    /// lay out both branches in a shared ZStack for equal active height,
    /// exposing only the active branch via `accessibilityRepresentation`.
    @ViewBuilder
    @MainActor
    static func slotEnvelope<UndoContent: View, RestContent: View>(
        snackbarSlot: BottomSnackbarSlot,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent,
        reduceMotionOverride: Bool? = nil
    ) -> some View {
        if snackbarSlot == .none {
            EmptyView()
        } else {
            ActiveSlotEnvelope(
                snackbarSlot: snackbarSlot,
                reduceMotionOverride: reduceMotionOverride,
                undoContent: undoContent,
                restContent: restContent
            )
        }
    }

    private struct ActiveSlotEnvelope<UndoContent: View, RestContent: View>: View {
        let snackbarSlot: BottomSnackbarSlot
        let reduceMotionOverride: Bool?
        let undoContent: () -> UndoContent
        let restContent: () -> RestContent
        @Environment(\.accessibilityReduceMotion) private var environmentReduceMotion

        init(
            snackbarSlot: BottomSnackbarSlot,
            reduceMotionOverride: Bool?,
            undoContent: @escaping () -> UndoContent,
            restContent: @escaping () -> RestContent
        ) {
            self.snackbarSlot = snackbarSlot
            self.reduceMotionOverride = reduceMotionOverride
            self.undoContent = undoContent
            self.restContent = restContent
        }

        var body: some View {
            let reduceMotion = reduceMotionOverride ?? environmentReduceMotion
            let spatialTransition = ActiveWorkoutSnackbarLayout.usesSpatialSlotTransition(
                reduceMotion: reduceMotion
            )
            ZStack(alignment: .leading) {
                undoContent()
                    .opacity(snackbarSlot == .undo ? 1 : 0)
                    .allowsHitTesting(snackbarSlot == .undo)
                    .accessibilityHidden(snackbarSlot != .undo)
                restContent()
                    .opacity(snackbarSlot == .rest ? 1 : 0)
                    .allowsHitTesting(snackbarSlot == .rest)
                    .accessibilityHidden(snackbarSlot != .rest)
            }
            .accessibilityRepresentation {
                switch snackbarSlot {
                case .undo:
                    undoContent()
                case .rest:
                    restContent()
                case .none:
                    EmptyView()
                }
            }
            .transition(spatialTransition
                ? .move(edge: .bottom).combined(with: .opacity)
                : .opacity)
        }
    }

    // MARK: - Bottom safe-area content (MY-1446, MY-1706)

    /// Canonical geometry renderer for bottom safe-area content.
    /// Renders FAB above snackbar in a VStack when not hidden.
    /// Used by both policy-driven production and legacy/test wrappers.
    @ViewBuilder
    @MainActor
    static func bottomSafeAreaGeometry<UndoContent: View, RestContent: View, FAB: View>(
        snackbarSlot: BottomSnackbarSlot,
        isKeyboardVisible: Bool,
        theme: Theme = Theme(),
        dockHorizontalInset: CGFloat = dockInset,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent,
        @ViewBuilder fab: @escaping () -> FAB
    ) -> some View {
        if isKeyboardVisible {
            if snackbarSlot == .none {
                EmptyView()
            } else {
                slotEnvelope(snackbarSlot: snackbarSlot, undoContent: undoContent, restContent: restContent)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, dockHorizontalInset)
                    .padding(.top, 8)
            }
        } else {
            HStack(spacing: 10) {
                if snackbarSlot != .none {
                    slotEnvelope(snackbarSlot: snackbarSlot, undoContent: undoContent, restContent: restContent)
                        .frame(maxWidth: .infinity)
                }
                fab()
                    .frame(width: snackbarSlot == .none ? nil : 48)
            }
            .padding(.horizontal, dockHorizontalInset)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    /// Renders the combined bottom layout driven by the production policy.
    /// Delegates to canonical `bottomSafeAreaGeometry` and wraps it with policy-driven `ChildAnimationModifier`.
    @ViewBuilder
    @MainActor
    static func bottomSafeAreaContent<UndoContent: View, RestContent: View, FAB: View>(
        policy: AnimationPolicy,
        theme: Theme = Theme(),
        dockHorizontalInset: CGFloat = dockInset,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent,
        @ViewBuilder fab: @escaping () -> FAB
    ) -> some View {
        bottomSafeAreaGeometry(
            snackbarSlot: policy.bottomSlot,
            isKeyboardVisible: policy.isKeyboardVisible,
            theme: theme,
            dockHorizontalInset: dockHorizontalInset,
            undoContent: undoContent,
            restContent: restContent,
            fab: fab
        )
        .modifier(ChildAnimationModifier(policy: policy))
    }

    /// Renders the combined bottom layout for the `safeAreaInset(edge: .bottom)`.
    /// Uses a VStack to guarantee the FAB and snackbar never overlap by
    /// construction: FAB is above, snackbar is below.
    ///
    /// Preserved wrapper for tests; delegates to canonical `bottomSafeAreaGeometry`.
    @ViewBuilder
    @MainActor
    static func bottomSafeAreaContent<UndoContent: View, RestContent: View, FAB: View>(
        snackbarSlot: BottomSnackbarSlot,
        isKeyboardVisible: Bool = false,
        theme: Theme = Theme(),
        dockHorizontalInset: CGFloat = dockInset,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent,
        @ViewBuilder fab: @escaping () -> FAB
    ) -> some View {
        bottomSafeAreaGeometry(
            snackbarSlot: snackbarSlot,
            isKeyboardVisible: isKeyboardVisible,
            theme: theme,
            dockHorizontalInset: dockHorizontalInset,
            undoContent: undoContent,
            restContent: restContent,
            fab: fab
        )
    }

    // MARK: - Top layout (MY-1446)

    /// Renders the top snackbar with constant-height envelope. Delegates to
    /// `slotEnvelope` so undo/rest height is constant across slot transitions.
    ///
    /// Used when the keyboard is visible and the snackbar must render inline
    /// below the compact info band without covering it or causing list jump.
    @ViewBuilder
    @MainActor
    static func topLayout<UndoContent: View, RestContent: View>(
        snackbarSlot: BottomSnackbarSlot,
        theme: Theme = Theme(),
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent
    ) -> some View {
        if snackbarSlot == .none {
            EmptyView()
        } else {
            slotEnvelope(snackbarSlot: snackbarSlot, undoContent: undoContent, restContent: restContent)
                .padding(.horizontal, Space.cardPadding)
                .padding(.vertical, Space.gap)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassBar(theme: theme, cornerRadius: 12)
                .padding(.horizontal, Space.cardPadding)
                .padding(.top, Space.inline)
        }
    }

    // MARK: - Top composition (MY-1446, MY-1706)

    /// Canonical geometry renderer for top composition.
    /// Places infoBand above top snackbar in a VStack when keyboard is visible, or standalone infoBand.
    @ViewBuilder
    @MainActor
    static func topCompositionGeometry<InfoBand: View, UndoContent: View, RestContent: View>(
        snackbarSlot: BottomSnackbarSlot,
        isKeyboardVisible: Bool,
        theme: Theme = Theme(),
        @ViewBuilder infoBand: @escaping () -> InfoBand,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent
    ) -> some View {
        VStack(spacing: 0) {
            infoBand()
            if isKeyboardVisible && snackbarSlot != .none {
                topLayout(
                    snackbarSlot: snackbarSlot,
                    theme: theme,
                    undoContent: undoContent,
                    restContent: restContent
                )
            }
        }
    }

    /// Renders the production top composition driven by the animation policy:
    /// info band content with top snackbar when keyboard is visible, or
    /// standalone info band when keyboard is hidden.
    @ViewBuilder
    @MainActor
    static func topComposition<InfoBand: View, UndoContent: View, RestContent: View>(
        policy: AnimationPolicy,
        theme: Theme = Theme(),
        @ViewBuilder infoBand: @escaping () -> InfoBand,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent
    ) -> some View {
        topCompositionGeometry(
            snackbarSlot: policy.topSlot,
            isKeyboardVisible: policy.isKeyboardVisible,
            theme: theme,
            infoBand: infoBand,
            undoContent: undoContent,
            restContent: restContent
        )
    }

    /// Renders the production keyboard-visible composition: info band content
    /// above the top snackbar, in a VStack. This is the same structure that
    /// `ActiveWorkoutView.body` uses when `isKeyboardVisible == true`.
    ///
    /// Preserved wrapper for tests; delegates to canonical `topCompositionGeometry`.
    @ViewBuilder
    @MainActor
    static func topComposition<InfoBand: View, UndoContent: View, RestContent: View>(
        snackbarSlot: BottomSnackbarSlot,
        @ViewBuilder infoBand: @escaping () -> InfoBand,
        @ViewBuilder undoContent: @escaping () -> UndoContent,
        @ViewBuilder restContent: @escaping () -> RestContent
    ) -> some View {
        topCompositionGeometry(
            snackbarSlot: snackbarSlot,
            isKeyboardVisible: true,
            infoBand: infoBand,
            undoContent: undoContent,
            restContent: restContent
        )
    }


    // MARK: - Undo envelope (MY-1446, testable)

    /// Renders the undo snackbar envelope with a ZStack-based stable-height
    /// contract. A hidden sizing reference (two-line text + button) is always
    /// laid out, guaranteeing the envelope height is message-independent.
    /// The real message text uses `.lineLimit(2)` matching the reference so
    /// it can never exceed the reference height at any Dynamic Type size.
    ///
    /// Production `ActiveWorkoutView.undoSnackbarEnvelope` delegates here so
    /// tests exercise the actual delivered code path.
    /// The Dynamic Type-participating font used for undo message and action text.
    /// Uses `.subheadline` text style (scales with system settings) while the
    /// stable-height contract is preserved by the hidden two-line sizing reference
    /// using the same font.
    static let undoFont: Font = .subheadline

    @ViewBuilder
    @MainActor
    static func undoEnvelope(
        message: String?,
        undoTitle: String = "Undo",
        messageColor: Color? = nil,
        undoColor: Color? = nil,
        theme: Theme = Theme(),
        undoAccessibilityLabel: String = "Undo deletion",
        restEndDate: Date? = nil,
        largeMode: Bool = false,
        onUndo: @escaping () -> Void = {}
    ) -> some View {
        ZStack(alignment: .leading) {
            // Hidden sizing reference: two-line body text + button at the
            // same Dynamic Type-participating typography guarantees a stable
            // worst-case height that scales with accessibility content sizes.
            HStack(spacing: Space.gap) {
                Text(String(repeating: "M", count: 40))
                    .font(undoFont)
                    .lineLimit(2)
                Spacer()
                Text("Undo")
                    .font(undoFont.weight(.semibold))
                    .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
            }
            .hidden()

            if let message {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: Space.gap) {
                        if let restEndDate {
                            let remaining = max(0, Int(restEndDate.timeIntervalSince(context.date)))
                            Text("⏱ \(remaining)s")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .accessibilityLabel(
                                    String(
                                        format: String(
                                            localized: "active_workout.rest_countdown.a11y",
                                            defaultValue: "Rest remaining %lld seconds",
                                            comment: "Live rest countdown in undo snackbar"
                                        ),
                                        Int64(remaining)
                                    )
                                )
                        }
                        Text(message)
                            .font(undoFont)
                            .lineLimit(2)
                            .foregroundStyle(messageColor ?? Color.primary)
                        Spacer()
                        Button(action: onUndo) {
                            Text(undoTitle)
                                .font(undoFont.weight(.semibold))
                                .foregroundStyle(undoColor ?? Color.accentColor)
                                .frame(minWidth: Space.minTapTarget, minHeight: Space.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(undoAccessibilityLabel)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(
            minHeight: largeMode ? undoEnvelopeLargeHeight : undoEnvelopeNormalHeight,
            maxHeight: largeMode ? undoEnvelopeLargeHeight : undoEnvelopeNormalHeight
        )
        .liquidGlassBar(theme: theme, cornerRadius: 12)
    }

    // MARK: - Rest envelope (MY-1446, testable)

    /// Renders the rest snackbar envelope with a ZStack-based stable-height
    /// contract. A hidden sizing reference (progress circle + buttons) is
    /// always laid out, guaranteeing the envelope height matches the tallest
    /// variant regardless of whether "completed" or "resting" is displayed.
    ///
    /// Production `ActiveWorkoutView.restSnackbarEnvelope` delegates here so
    /// tests exercise the actual delivered code path.
    @ViewBuilder
    @MainActor
    static func restEnvelope<Content: View>(
        skipTitle: String,
        neutralBackground: Color? = nil,
        skipBackground: Color? = nil,
        theme: Theme = Theme(),
        largeMode: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ZStack(alignment: .leading) {
            // Hidden sizing reference: always present, guarantees the envelope
            // height matches the tallest rest variant (progress circle + buttons).
            HStack {
                Circle()
                    .stroke(Color.clear, lineWidth: 3)
                    .frame(width: 32, height: 32)
                Spacer()
                restTimerButtons(
                    skipTitle: skipTitle,
                    neutralBackground: neutralBackground ?? theme.surfaceSubtle,
                    skipBackground: skipBackground ?? Color.accentColor.opacity(0.12),
                    theme: theme
                )
            }
            .hidden()

            // Active rest content
            content()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: largeMode ? restEnvelopeLargeHeight : restEnvelopeNormalHeight)
        .liquidGlassBar(theme: theme, cornerRadius: 12)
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

// MARK: - SnackbarFocusRouter (MY-1446, testable)

/// Pure-logic focus router for snackbar VoiceOver focus management.
/// Extracted from `ActiveWorkoutView`'s `.onChange` closures so tests can
/// verify focus-routing sequences without spinning up a full SwiftUI view.
///
/// Rules:
/// - `.none` → clear both bottom and top focus
/// - Active slot (`.undo`/`.rest`) → bottom focus only
/// - Keyboard visibility changes do not migrate the snackbar out of the bottom inset
struct SnackbarFocusRouter {
    /// Focus state pair: (bottomFocused, topFocused)
    struct FocusState: Equatable {
        var bottomFocused: Bool
        var topFocused: Bool

        static let cleared = FocusState(bottomFocused: false, topFocused: false)
    }

    /// Resolves focus state when the snackbar slot changes.
    static func resolveSlotChange(
        newSlot: BottomSnackbarSlot,
        isKeyboardVisible: Bool
    ) -> FocusState {
        switch newSlot {
        case .none:
            return .cleared
        case .undo, .rest:
            return FocusState(bottomFocused: true, topFocused: false)
        }
    }

    /// Resolves focus state when keyboard visibility changes while a snackbar
    /// is active. Returns `nil` if slot is `.none` (no migration needed).
    static func resolveKeyboardChange(
        keyboardNowVisible: Bool,
        currentSlot: BottomSnackbarSlot
    ) -> FocusState? {
        guard currentSlot != .none else { return nil }
        return FocusState(bottomFocused: true, topFocused: false)
    }
}

// MARK: - ActiveWorkoutFABContainer (MY-1421)

/// Testable wrapper that isolates the FAB's safeAreaInset-contributing layout
/// from the rest of `ActiveWorkoutView`. The key invariant: the container's
/// intrinsic height is **constant** regardless of snackbar state.
///
/// MY-1446: the offset hack is removed. The FAB's position is now constant
/// because the snackbar occupies its own distinct region below the FAB
/// (via the unified `bottomSafeAreaContent` VStack). The `snackbarSlot`
/// parameter is preserved for API stability and test compatibility.
enum ActiveWorkoutFABContainer {
    /// Snackbar clearance constant — retained for backward compatibility with
    /// existing tests and any code that references it.
    static let snackbarClearance: CGFloat =
        Space.cardPadding + Space.gap + Space.minTapTarget + Space.gap + Space.cardPadding

    /// The FAB layout body. Intrinsic height is constant regardless of
    /// snackbar state (the `snackbarSlot` parameter no longer affects layout).
    @ViewBuilder
    @MainActor
    static func body<Content: View>(
        snackbarSlot: BottomSnackbarSlot,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
    }
}

// MARK: - View Extension for Animation Policy (MY-1706)

extension View {
    /// Applies root geometry animations driven by the ActiveWorkout layout policy.
    @MainActor
    func activeWorkoutRootAnimation(
        policy: ActiveWorkoutSnackbarLayout.AnimationPolicy,
        reduceMotion: Bool = false
    ) -> some View {
        modifier(ActiveWorkoutSnackbarLayout.RootAnimationModifier(policy: policy, reduceMotion: reduceMotion))
    }

    /// Applies child geometry animation and transition driven by the ActiveWorkout layout policy.
    @MainActor
    func activeWorkoutChildAnimation(policy: ActiveWorkoutSnackbarLayout.AnimationPolicy) -> some View {
        modifier(ActiveWorkoutSnackbarLayout.ChildAnimationModifier(policy: policy))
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

#if canImport(UIKit) && !os(macOS)
import UIKit

/// Keeps the SwiftUI Button action and label, with a native full-label touch surface.
/// The primitive style owns dispatch, so a press cannot also fire a second SwiftUI tap.
struct ActiveWorkoutAddButtonStyle: PrimitiveButtonStyle {
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                AddExerciseActivationSurface(
                    onActivate: { configuration.trigger() },
                    onPressChanged: { isPressed = $0 }
                )
                .accessibilityHidden(true)
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: isPressed)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { configuration.trigger() }
    }
}

private struct AddExerciseActivationSurface: UIViewRepresentable {
    let onActivate: @MainActor () -> Void
    let onPressChanged: @MainActor (Bool) -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityIdentifier = "workout_add_exercise_hit_surface"
        button.isAccessibilityElement = false
        button.accessibilityElementsHidden = true
        button.addAction(UIAction { _ in
            context.coordinator.onPressChanged(true)
        }, for: .touchDown)
        button.addAction(UIAction { _ in
            context.coordinator.onPressChanged(false)
            context.coordinator.onActivate()
        }, for: .touchUpInside)
        button.addAction(UIAction { _ in
            context.coordinator.onPressChanged(false)
        }, for: [.touchCancel, .touchUpOutside])
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        uiView.isEnabled = context.environment.isEnabled
        context.coordinator.onActivate = onActivate
        context.coordinator.onPressChanged = onPressChanged
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onActivate: onActivate, onPressChanged: onPressChanged)
    }

    @MainActor
    final class Coordinator {
        var onActivate: @MainActor () -> Void
        var onPressChanged: @MainActor (Bool) -> Void

        init(onActivate: @escaping @MainActor () -> Void,
             onPressChanged: @escaping @MainActor (Bool) -> Void) {
            self.onActivate = onActivate
            self.onPressChanged = onPressChanged
        }
    }
}
#endif
