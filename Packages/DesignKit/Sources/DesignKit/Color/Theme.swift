import SwiftUI

// ============================================================================
//  Theme — a resolved token set for the current (seed, neutral, colorScheme).
//  Inject via .designTheme(seed:neutral:); read with @Environment(\.theme).
//  This is the SwiftUI equivalent of the web CSS-variable set.
// ============================================================================

public struct Theme: Sendable {
    public let seed: Seed
    public let neutral: Neutral
    public let isDark: Bool
    private let isDynamic: Bool

    public let primary: PrimaryPalette
    public let neutrals: Neutrals
    public let charts: [Color]

    public var canvas: Color { neutrals.bg }
    public var surface: Color { neutrals.card }
    public var surfaceSubtle: Color { neutrals.inner }
    public var inner: Color { neutrals.inner }
    public var foreground: Color { neutrals.text1 }
    public var secondaryForeground: Color { neutrals.text2 }
    public var tertiaryForeground: Color { neutrals.text3 }
    public var border: Color { neutrals.border }
    public var accent: Color { primary.primary }
    public var onAccent: Color { primary.onPrimary }
    public var interactiveAccent: Color { primary.interactiveFill }
    public var onInteractiveAccent: Color { primary.onInteractiveFill }
    public var interactiveFill: Color { primary.interactiveFill }
    public var onInteractiveFill: Color { primary.onInteractiveFill }
    public var accentSubtle: Color { primary.primarySubtle }
    public var critical: Color { danger }

    // Solid caution / secondary pause interactive tokens.
    public var cautionInteractiveFill: Color { Semantic.cautionInteractiveFill }
    public var onCautionInteractiveFill: Color { Semantic.onCautionInteractiveFill }
    public var secondaryActionFill: Color { Semantic.secondaryActionFill }

    // Cross-platform Watch OLED dual-layer basalt surfaces, inks, and accent.
    public var watchCanvas: Color { Neutral.watchOLED.bg }
    public var watchCard: Color { Neutral.watchOLED.card }
    public var watchSlot: Color { Neutral.watchOLED.inner }
    public var watchInner: Color { Neutral.watchOLED.inner }
    public var watchTrack: Color { Neutral.watchOLED.border }
    public var watchText1: Color { Neutral.watchOLED.text1 }
    public var watchText2: Color { Neutral.watchOLED.text2 }
    public var watchText3: Color { Neutral.watchOLED.text3 }
    public var watchAccent: Color { Color(hex: "#87CED2") }

    // Heart icon & critical alert tokens.
    public var heartAccent: Color { Semantic.heartAccent }
    public var heartAlert: Color { Semantic.heartAlert }
    public var heartIcon: Color { Semantic.heartIcon }
    public var heartAlertText: Color {
        isDynamic
            ? makeDynamicColor(
                light: Semantic.heartAlertText(isDark: false),
                dark: Semantic.heartAlertText(isDark: true)
            )
            : Semantic.heartAlertText(isDark: isDark)
    }

    public var success: Color {
        isDynamic
            ? makeDynamicColor(light: Semantic.success(isDark: false), dark: Semantic.success(isDark: true))
            : Semantic.success(isDark: isDark)
    }
    public var warning: Color {
        isDynamic
            ? makeDynamicColor(light: Semantic.warning(isDark: false), dark: Semantic.warning(isDark: true))
            : Semantic.warning(isDark: isDark)
    }
    public var danger: Color {
        isDynamic
            ? makeDynamicColor(light: Semantic.danger(isDark: false), dark: Semantic.danger(isDark: true))
            : Semantic.danger(isDark: isDark)
    }

    public init(seed: Seed = .ocean, neutral: Neutral = .slate, isDark: Bool = false) {
        self.seed = seed
        self.neutral = neutral
        self.isDark = isDark
        self.isDynamic = false
        self.primary = makePrimaryPalette(seed: seed, isDark: isDark)
        self.neutrals = neutral.palette(isDark: isDark)
        self.charts = chartPalette(seed: seed.color, isDark: isDark)
    }

    /// Creates a theme whose semantic, neutral, primary, and chart colors
    /// dynamically track OS light/dark appearance without view-tree plumbing.
    public static func dynamic(seed: Seed = .teal, neutral: Neutral = .slate) -> Theme {
        Theme(dynamicSeed: seed, neutral: neutral)
    }

    private init(dynamicSeed seed: Seed, neutral: Neutral) {
        self.seed = seed
        self.neutral = neutral
        #if os(watchOS)
        self.isDark = true
        #else
        self.isDark = false
        #endif
        self.isDynamic = true
        self.primary = makeDynamicPrimaryPalette(seed: seed)
        self.neutrals = makeDynamicNeutrals(neutral)
        self.charts = makeDynamicChartPalette(seed: seed.color)
    }

    /// Chart color by index, wrapping the 8-stop palette.
    public func chart(_ i: Int) -> Color { charts[i % charts.count] }

    /// Adaptive heart rate zone color for zones 1...5 (defaults to current theme's `isDark`).
    public func heartRateZoneColor(_ zone: Int, isDark overrideIsDark: Bool? = nil) -> Color {
        if let overrideIsDark {
            return Semantic.heartRateZoneColor(zone, isDark: overrideIsDark)
        }
        if isDynamic {
            return makeDynamicColor(
                light: Semantic.heartRateZoneColor(zone, isDark: false),
                dark: Semantic.heartRateZoneColor(zone, isDark: true)
            )
        }
        return Semantic.heartRateZoneColor(zone, isDark: isDark)
    }

    /// Readable foreground color for a heart rate zone pill/badge in the current color scheme.
    public func heartRateZoneForeground(_ zone: Int) -> Color {
        heartRateZoneColor(zone)
    }

    /// Subtle translucent pill fill for a heart rate zone (0.18 for Z1-Z4, 0.20 for Z5).
    public func heartRateZoneBackground(_ zone: Int) -> Color {
        let clamped = Semantic.clampedHeartRateZone(zone)
        let opacity: Double = clamped == 5 ? 0.20 : 0.18
        return Semantic.heartRateZoneCoreColor(clamped).opacity(opacity)
    }

    /// Pill border color for a heart rate zone (0.40 for Z1-Z2, 0.42 for Z3-Z4, 0.45 for Z5).
    public func heartRateZoneBorder(_ zone: Int) -> Color {
        let clamped = Semantic.clampedHeartRateZone(zone)
        let opacity: Double
        switch clamped {
        case 1, 2: opacity = 0.40
        case 3, 4: opacity = 0.42
        default: opacity = 0.45
        }
        return Semantic.heartRateZoneCoreColor(clamped).opacity(opacity)
    }
}

// MARK: - Design tokens (shape, spacing, type) — one language, all platforms

public enum Radius {
    public static let outer: CGFloat = 32
    public static let card: CGFloat = 24
    public static let control: CGFloat = 16
    public static let pill: CGFloat = 999
    public static let inner: CGFloat = 16
    /// Compact chip / badge corner radius (e.g. workout source badge).
    public static let badge: CGFloat = 6
}

public enum Space {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let sm: CGFloat = 12
    public static let md: CGFloat = 16
    public static let lg: CGFloat = 24
    public static let xl: CGFloat = 32
    public static let cardPadding: CGFloat = 16
    public static let gap: CGFloat = 12
    public static let contentMaxWidth: CGFloat = 1200
    /// 4pt — tightest inline gap (icon ↔ glyph inside a chip).
    public static let hair: CGFloat = 4
    /// 8pt — compact horizontal padding for chips / badges.
    public static let inline: CGFloat = 8
    /// 4pt — vertical padding for chips / badges.
    public static let chipVertical: CGFloat = 4
    /// Minimum tap-target size per Apple HIG.
    public static let minTapTarget: CGFloat = 44
}

public enum TypeScale {
    public static let display = Font.system(size: 26, weight: .semibold).monospacedDigit()
    public static let title = Font.system(size: 16, weight: .semibold)
    public static let body = Font.system(size: 14)
    public static let meta = Font.system(size: 12)
    public static let num = Font.system(size: 14).monospacedDigit()
    public static let metricXL = Font.system(size: 44, weight: .semibold).monospacedDigit()
    public static let metricXXL = Font.system(size: 64, weight: .semibold).monospacedDigit()
}

// MARK: - Environment plumbing

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.dynamic(seed: .teal, neutral: .slate)
}

public extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

public extension View {
    /// Resolve the theme from a (seed, neutral) + the current colorScheme.
    func designTheme(seed: Seed = .ocean, neutral: Neutral = .slate) -> some View {
        modifier(ThemeResolver(seed: seed, neutral: neutral))
    }

    /// Convenience for `#Preview` blocks: applies the app's default theme
    /// (teal / slate) plus page padding so previews render like production.
    /// Use in previews of any view that reads `@Environment(\.theme)`.
    func designThemePreview(seed: Seed = .teal, neutral: Neutral = .slate) -> some View {
        modifier(ThemeResolver(seed: seed, neutral: neutral))
    }
}

private struct ThemeResolver: ViewModifier {
    let seed: Seed
    let neutral: Neutral
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        #if os(watchOS)
        let resolvedDark = true
        #else
        let resolvedDark = scheme == .dark
        #endif
        let theme = Theme(seed: seed, neutral: neutral, isDark: resolvedDark)
        content
            .environment(\.theme, theme)
            .background(theme.neutrals.bg)
            .foregroundStyle(theme.neutrals.text1)
    }
}
