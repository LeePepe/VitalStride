import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// ============================================================================
//  ColorSystem — the seed color system, shared with the design-system web port
//  (templates/shared/color-system.ts) and the visual-design-modernization
//  skill's references/color-system.md.
//
//  ONE seed → the whole primary token set. Semantic colors are FIXED.
//  Neutrals come from Radix slate or Tailwind neutral. Never invent a 2nd set.
//
//  Cross-platform: HSB / luminance are read via NSColor on macOS and UIColor on
//  iOS / watchOS — same algorithm, so the seed math is real on every target.
// ============================================================================

public extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

// MARK: - Preset seeds (identical to the web port)

public enum Seed: String, CaseIterable, Sendable {
    case ocean, blue, purple, teal, orange, appleBlue, poolsidePlay

    public var hex: String {
        switch self {
        case .ocean: return "#0A6099"
        case .blue: return "#0090FF"
        case .purple: return "#8E4EC6"
        case .teal: return "#12A594"
        case .orange: return "#F76B15"
        case .appleBlue: return "#007AFF"
        case .poolsidePlay: return "#0E7C82"
        }
    }

    public var color: Color { Color(hex: hex) }
}

// MARK: - Primary palette derivation

public struct PrimaryPalette: Sendable {
    public let primary, primaryHover, primaryActive: Color
    public let primarySubtle, primaryMuted, primaryBorder: Color
    public let primaryText, onPrimary, onPrimarySubtle, ring: Color
    public let interactiveFill, onInteractiveFill: Color

    public var interactiveAccent: Color { interactiveFill }
    public var onInteractiveAccent: Color { onInteractiveFill }
}

private func hsbComponents(_ c: Color) -> (h: Double, s: Double, b: Double) {
    #if canImport(AppKit)
    let ns = NSColor(c).usingColorSpace(.deviceRGB) ?? .black
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    return (Double(h), Double(s), Double(b))
    #elseif canImport(UIKit)
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    return (Double(h), Double(s), Double(b))
    #else
    return (0.58, 0.8, 0.9)
    #endif
}

public func hsbHue(_ c: Color) -> Double { hsbComponents(c).h }

private func relLuminance(_ c: Color) -> Double {
    func lin(_ v: CGFloat) -> Double {
        let x = Double(v)
        return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }
    #if canImport(AppKit)
    let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
    return 0.2126 * lin(ns.redComponent) + 0.7152 * lin(ns.greenComponent) + 0.0722 * lin(ns.blueComponent)
    #elseif canImport(UIKit)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    #else
    return 0.5
    #endif
}

private func contrastChoose(_ bg: Color) -> Color {
    let lum = relLuminance(bg)
    return (1.05 / (lum + 0.05)) >= ((lum + 0.05) / 0.05) ? .white : .black
}

private func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

func wcagContrastRatio(_ foreground: Color, _ background: Color) -> Double {
    let foregroundLuminance = relLuminance(foreground)
    let backgroundLuminance = relLuminance(background)
    let lighter = max(foregroundLuminance, backgroundLuminance)
    let darker = min(foregroundLuminance, backgroundLuminance)
    return (lighter + 0.05) / (darker + 0.05)
}

private func interactivePair(seed: Color, isDark: Bool) -> (fill: Color, onFill: Color) {
    let (h, s, b) = hsbComponents(seed)
    func c(_ brightness: Double) -> Color {
        Color(hue: h, saturation: clamp(s), brightness: clamp(brightness))
    }

    if isDark {
        let onFill = Color(hex: "#111113")
        var brightness = min(1, b + 0.25)
        var fill = c(brightness)
        while wcagContrastRatio(onFill, fill) < 4.5, brightness < 1 {
            brightness = min(1, brightness + 0.01)
            fill = c(brightness)
        }
        return (fill, onFill)
    }

    let onFill = Color.white
    var brightness = b
    var fill = c(brightness)
    while wcagContrastRatio(onFill, fill) < 4.5, brightness > 0.05 {
        brightness = max(0.05, brightness - 0.01)
        fill = c(brightness)
    }
    return (fill, onFill)
}

/// One seed → the whole primary token set. Same math as the web `makePrimaryPalette`.
public func makePrimaryPalette(seed: Color, isDark: Bool) -> PrimaryPalette {
    let (h, s, b) = hsbComponents(seed)
    func c(_ hh: Double, _ ss: Double, _ bb: Double) -> Color {
        Color(hue: hh, saturation: clamp(ss), brightness: clamp(bb))
    }
    if isDark {
        let primary = c(h, s - 0.05, b + 0.06)
        let interactive = interactivePair(seed: seed, isDark: isDark)
        return PrimaryPalette(
            primary: primary,
            primaryHover: c(h, s, b + 0.08),
            primaryActive: c(h, s, b + 0.14),
            primarySubtle: c(h, s * 0.45, 0.18),
            primaryMuted: c(h, s * 0.50, 0.26),
            primaryBorder: c(h, s * 0.55, 0.36),
            primaryText: c(h, s * 0.70, b + 0.28),
            onPrimary: contrastChoose(primary),
            onPrimarySubtle: c(h, s * 0.70, b + 0.28),
            ring: primary.opacity(0.65),
            interactiveFill: interactive.fill,
            onInteractiveFill: interactive.onFill
        )
    } else {
        let primary = seed
        let interactive = interactivePair(seed: seed, isDark: isDark)
        return PrimaryPalette(
            primary: primary,
            primaryHover: c(h, s, b - 0.08),
            primaryActive: c(h, s, b - 0.14),
            primarySubtle: c(h, s * 0.18, 0.97),
            primaryMuted: c(h, s * 0.40, 0.90),
            primaryBorder: c(h, s * 0.55, 0.80),
            primaryText: c(h, min(1, s + 0.10), b - 0.20),
            onPrimary: contrastChoose(primary),
            onPrimarySubtle: c(h, min(1, s + 0.10), b - 0.20),
            ring: primary.opacity(0.55),
            interactiveFill: interactive.fill,
            onInteractiveFill: interactive.onFill
        )
    }
}

/// Resolves paired accents (Ocean, Poolside Play) and Teal interactive overrides;
/// existing seed derivation remains unchanged.
public func makePrimaryPalette(seed: Seed, isDark: Bool) -> PrimaryPalette {
    switch seed {
    case .ocean:
        let accent = Color(hex: isDark ? "#6EC0F7" : "#0A6099")
        let derived = makePrimaryPalette(seed: accent, isDark: isDark)
        return PrimaryPalette(
            primary: accent, primaryHover: derived.primaryHover,
            primaryActive: derived.primaryActive, primarySubtle: derived.primarySubtle,
            primaryMuted: derived.primaryMuted, primaryBorder: derived.primaryBorder,
            primaryText: derived.primaryText, onPrimary: contrastChoose(accent),
            onPrimarySubtle: derived.onPrimarySubtle, ring: accent.opacity(0.65),
            interactiveFill: derived.interactiveFill, onInteractiveFill: derived.onInteractiveFill
        )
    case .poolsidePlay:
        let accent = Color(hex: isDark ? "#87CED2" : "#0E7C82")
        let derived = makePrimaryPalette(seed: accent, isDark: isDark)
        return PrimaryPalette(
            primary: accent,
            primaryHover: derived.primaryHover,
            primaryActive: derived.primaryActive,
            primarySubtle: derived.primarySubtle,
            primaryMuted: derived.primaryMuted,
            primaryBorder: derived.primaryBorder,
            primaryText: accent,
            onPrimary: contrastChoose(accent),
            onPrimarySubtle: accent,
            ring: accent.opacity(isDark ? 0.65 : 0.55),
            interactiveFill: Color(hex: "#0B7275"),
            onInteractiveFill: Color(hex: "#FFFFFF")
        )
    case .teal:
        let derived = makePrimaryPalette(seed: seed.color, isDark: isDark)
        return PrimaryPalette(
            primary: derived.primary,
            primaryHover: derived.primaryHover,
            primaryActive: derived.primaryActive,
            primarySubtle: derived.primarySubtle,
            primaryMuted: derived.primaryMuted,
            primaryBorder: derived.primaryBorder,
            primaryText: derived.primaryText,
            onPrimary: derived.onPrimary,
            onPrimarySubtle: derived.onPrimarySubtle,
            ring: derived.ring,
            interactiveFill: Color(hex: isDark ? "#2DD4BF" : "#0D7A6D"),
            onInteractiveFill: Color(hex: isDark ? "#111113" : "#FFFFFF")
        )
    case .blue, .purple, .orange, .appleBlue:
        return makePrimaryPalette(seed: seed.color, isDark: isDark)
    }
}

/// On-brand chart palette — walk the hue wheel from the seed (same offsets as web).
public func chartPalette(seed: Color, isDark: Bool) -> [Color] {
    let seedHue = hsbHue(seed) * 360
    let offsets: [Double] = [0, -15, 40, 95, 130, 175, -70, 210]
    return offsets.map { off in
        let h = (((seedHue + off).truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)) / 360
        return isDark
            ? Color(hue: h, saturation: 0.66, brightness: 0.82)
            : Color(hue: h, saturation: 0.72, brightness: 0.62)
    }
}

// MARK: - Neutral palettes (fixed hex)

public struct Neutrals: Sendable {
    public let bg, card, inner, text1, text2, text3, border: Color
}

public enum Neutral: String, CaseIterable, Sendable {
    case slate, neutral, warmBasalt

    /// Watch OLED dual-layer basalt surfaces and inks (shared across watchOS and cross-platform previews/tests).
    public static let watchOLED = Neutrals(
        bg: Color(hex: "#000000"),
        card: Color(hex: "#141919"),
        inner: Color(hex: "#1E2525"),
        text1: Color(hex: "#F5F3EE"),
        text2: Color(hex: "#A9B4B5"),
        text3: Color(hex: "#7D8889"),
        border: Color(hex: "#252C2C")
    )

    public func palette(isDark: Bool) -> Neutrals {
        switch (self, isDark) {
        case (.slate, false):
            return Neutrals(bg: Color(hex: "#F9F9FB"), card: Color(hex: "#FFFFFF"), inner: Color(hex: "#F0F0F3"),
                            text1: Color(hex: "#1C2024"), text2: Color(hex: "#60646C"), text3: Color(hex: "#80838D"),
                            border: Color(hex: "#D9D9E0"))
        case (.slate, true):
            return Neutrals(bg: Color(hex: "#111113"), card: Color(hex: "#18191B"), inner: Color(hex: "#282A2E"),
                            text1: Color(hex: "#EDEEF0"), text2: Color(hex: "#B0B4BA"), text3: Color(hex: "#777B84"),
                            border: Color(hex: "#363A3F"))
        case (.neutral, false):
            return Neutrals(bg: Color(hex: "#FAFAFA"), card: Color(hex: "#FFFFFF"), inner: Color(hex: "#F5F5F5"),
                            text1: Color(hex: "#171717"), text2: Color(hex: "#525252"), text3: Color(hex: "#737373"),
                            border: Color(hex: "#E5E5E5"))
        case (.neutral, true):
            return Neutrals(bg: Color(hex: "#171717"), card: Color(hex: "#262626"), inner: Color(hex: "#353535"),
                            text1: Color(hex: "#FAFAFA"), text2: Color(hex: "#A3A3A3"), text3: Color(hex: "#737373"),
                            border: Color(hex: "#404040"))
        case (.warmBasalt, false):
            #if os(watchOS)
            return Self.watchOLED
            #else
            return Neutrals(bg: Color(hex: "#FAF7F2"), card: Color(hex: "#FFFFFF"), inner: Color(hex: "#F2EDE4"),
                            text1: Color(hex: "#181715"), text2: Color(hex: "#2B2926"), text3: Color(hex: "#7A746B"),
                            border: Color(hex: "#E6DFD3"))
            #endif
        case (.warmBasalt, true):
            #if os(watchOS)
            return Self.watchOLED
            #else
            return Neutrals(bg: Color(hex: "#101212"), card: Color(hex: "#181C1C"), inner: Color(hex: "#202626"),
                            text1: Color(hex: "#F2EFE9"), text2: Color(hex: "#A9A49B"), text3: Color(hex: "#8C857B"),
                            border: Color(hex: "#2C3434"))
            #endif
        }
    }
}

// MARK: - Semantic colors (FIXED — never seed-derived)

public enum Semantic {
    public static func success(isDark: Bool) -> Color { Color(hex: isDark ? "#30D158" : "#34C759") }
    public static func warning(isDark: Bool) -> Color { Color(hex: isDark ? "#FF9F0A" : "#FF9500") }
    public static func danger(isDark: Bool) -> Color { Color(hex: isDark ? "#FF453A" : "#FF3B30") }

    // Solid caution / secondary pause action fill (5.02:1 AA with white foreground).
    public static let cautionInteractiveFill = Color(hex: "#B45309")
    public static let onCautionInteractiveFill = Color(hex: "#FFFFFF")
    public static var secondaryActionFill: Color { cautionInteractiveFill }

    // Independent heart icon & critical alert tokens.
    public static let heartAccent = Color(hex: "#E63946")
    public static var heartAlert: Color { heartAccent }
    public static var heartIcon: Color { heartAccent }
    public static let heartAlertText = Color(hex: "#C92A37")

    public static func heartAlertText(isDark: Bool) -> Color {
        isDark ? heartAccent : heartAlertText
    }

    // Clamps any zone index into the canonical 1...5 heart rate zone range.
    static func clampedHeartRateZone(_ zone: Int) -> Int {
        min(5, max(1, zone))
    }

    /// Core/dark heart rate zone spectrum color for zones 1...5.
    public static func heartRateZoneCoreColor(_ zone: Int) -> Color {
        switch clampedHeartRateZone(zone) {
        case 1: return Color(hex: "#8C857B")
        case 2: return Color(hex: "#2FA4AA")
        case 3: return Color(hex: "#87CED2")
        case 4: return Color(hex: "#F5B82E")
        default: return Color(hex: "#FF6F61")
        }
    }

    /// Adaptive heart rate zone color (core hex in dark/watchOS, readable ink in light mode).
    public static func heartRateZoneColor(_ zone: Int, isDark: Bool) -> Color {
        let clamped = clampedHeartRateZone(zone)
        if isDark {
            return heartRateZoneCoreColor(clamped)
        }
        switch clamped {
        case 1: return Color(hex: "#5C574F")
        case 2: return Color(hex: "#0E7C82")
        case 3: return Color(hex: "#0E7C82")
        case 4: return Color(hex: "#C87D0A")
        default: return Color(hex: "#C8372D")
        }
    }
}

// MARK: - OS-Native Dynamic Adaptive Color Resolution

func makeDynamicColor(light: Color, dark: Color) -> Color {
    #if canImport(AppKit)
    return Color(nsColor: NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.darkAqua, .aqua])
        let resolved = match == .darkAqua ? dark : light
        return NSColor(resolved)
    })
    #endif
    #if canImport(UIKit) && !canImport(AppKit)
    #if os(watchOS)
    return dark
    #else
    return Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
    })
    #endif
    #endif
    #if !canImport(AppKit) && !canImport(UIKit)
    return light
    #endif
}

func makeDynamicPrimaryPalette(seed: Seed) -> PrimaryPalette {
    let light = makePrimaryPalette(seed: seed, isDark: false)
    let dark = makePrimaryPalette(seed: seed, isDark: true)
    return PrimaryPalette(
        primary: makeDynamicColor(light: light.primary, dark: dark.primary),
        primaryHover: makeDynamicColor(light: light.primaryHover, dark: dark.primaryHover),
        primaryActive: makeDynamicColor(light: light.primaryActive, dark: dark.primaryActive),
        primarySubtle: makeDynamicColor(light: light.primarySubtle, dark: dark.primarySubtle),
        primaryMuted: makeDynamicColor(light: light.primaryMuted, dark: dark.primaryMuted),
        primaryBorder: makeDynamicColor(light: light.primaryBorder, dark: dark.primaryBorder),
        primaryText: makeDynamicColor(light: light.primaryText, dark: dark.primaryText),
        onPrimary: makeDynamicColor(light: light.onPrimary, dark: dark.onPrimary),
        onPrimarySubtle: makeDynamicColor(light: light.onPrimarySubtle, dark: dark.onPrimarySubtle),
        ring: makeDynamicColor(light: light.ring, dark: dark.ring),
        interactiveFill: makeDynamicColor(light: light.interactiveFill, dark: dark.interactiveFill),
        onInteractiveFill: makeDynamicColor(light: light.onInteractiveFill, dark: dark.onInteractiveFill)
    )
}

func makeDynamicNeutrals(_ neutral: Neutral) -> Neutrals {
    let light = neutral.palette(isDark: false)
    let dark = neutral.palette(isDark: true)
    return Neutrals(
        bg: makeDynamicColor(light: light.bg, dark: dark.bg),
        card: makeDynamicColor(light: light.card, dark: dark.card),
        inner: makeDynamicColor(light: light.inner, dark: dark.inner),
        text1: makeDynamicColor(light: light.text1, dark: dark.text1),
        text2: makeDynamicColor(light: light.text2, dark: dark.text2),
        text3: makeDynamicColor(light: light.text3, dark: dark.text3),
        border: makeDynamicColor(light: light.border, dark: dark.border)
    )
}

func makeDynamicChartPalette(seed: Color) -> [Color] {
    let light = chartPalette(seed: seed, isDark: false)
    let dark = chartPalette(seed: seed, isDark: true)
    return zip(light, dark).map { makeDynamicColor(light: $0, dark: $1) }
}
