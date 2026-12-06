import SwiftUI
import Testing
@testable import DesignKit
#if canImport(AppKit)
import AppKit
#endif

@Suite("Pantone Scheme C — Poolside Play")
struct PantoneSchemeCTests {
    #if canImport(AppKit)
    private func expectColor(_ actual: Color, matchesHex hex: String, tolerance: CGFloat = 0.002) throws {
        let actualRGB = try #require(NSColor(actual).usingColorSpace(.sRGB))
        let expectedRGB = try #require(NSColor(Color(hex: hex)).usingColorSpace(.sRGB))
        #expect(abs(actualRGB.redComponent - expectedRGB.redComponent) <= tolerance)
        #expect(abs(actualRGB.greenComponent - expectedRGB.greenComponent) <= tolerance)
        #expect(abs(actualRGB.blueComponent - expectedRGB.blueComponent) <= tolerance)
        #expect(abs(actualRGB.alphaComponent - expectedRGB.alphaComponent) <= tolerance)
    }

    private func expectColor(_ actual: Color, matchesHex hex: String, alpha: CGFloat, tolerance: CGFloat = 0.01) throws {
        let actualRGB = try #require(NSColor(actual).usingColorSpace(.sRGB))
        let expectedRGB = try #require(NSColor(Color(hex: hex)).usingColorSpace(.sRGB))
        #expect(abs(actualRGB.redComponent - expectedRGB.redComponent) <= tolerance)
        #expect(abs(actualRGB.greenComponent - expectedRGB.greenComponent) <= tolerance)
        #expect(abs(actualRGB.blueComponent - expectedRGB.blueComponent) <= tolerance)
        #expect(abs(actualRGB.alphaComponent - alpha) <= tolerance)
    }

    @Test("Seed.poolsidePlay resolves exact light, dark, and interactive tokens")
    @MainActor
    func poolsidePlayTokens() throws {
        let lightTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false)
        let darkTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)

        try expectColor(lightTheme.accent, matchesHex: "#0E7C82")
        try expectColor(lightTheme.primary.primaryText, matchesHex: "#0E7C82")
        try expectColor(darkTheme.accent, matchesHex: "#87CED2")
        try expectColor(darkTheme.primary.primaryText, matchesHex: "#87CED2")

        for theme in [lightTheme, darkTheme] {
            try expectColor(theme.interactiveFill, matchesHex: "#0B7275")
            try expectColor(theme.onInteractiveFill, matchesHex: "#FFFFFF")
            try expectColor(theme.interactiveAccent, matchesHex: "#0B7275")
            try expectColor(theme.onInteractiveAccent, matchesHex: "#FFFFFF")
            try expectColor(theme.primary.interactiveFill, matchesHex: "#0B7275")
            try expectColor(theme.primary.onInteractiveFill, matchesHex: "#FFFFFF")
            try expectColor(theme.primary.interactiveAccent, matchesHex: "#0B7275")
            try expectColor(theme.primary.onInteractiveAccent, matchesHex: "#FFFFFF")

            try expectColor(theme.cautionInteractiveFill, matchesHex: "#B45309")
            try expectColor(theme.onCautionInteractiveFill, matchesHex: "#FFFFFF")
            try expectColor(theme.secondaryActionFill, matchesHex: "#B45309")
        }
    }

    @Test("Neutral.warmBasalt resolves exact light, dark, and Watch OLED tokens while preserving legacy neutrals")
    @MainActor
    func warmBasaltAndWatchOLEDTokens() throws {
        let light = Neutral.warmBasalt.palette(isDark: false)
        try expectColor(light.bg, matchesHex: "#FAF7F2")
        try expectColor(light.card, matchesHex: "#FFFFFF")
        try expectColor(light.inner, matchesHex: "#F2EDE4")
        try expectColor(light.text1, matchesHex: "#181715")
        try expectColor(light.text2, matchesHex: "#2B2926")
        try expectColor(light.text3, matchesHex: "#7A746B")
        try expectColor(light.border, matchesHex: "#E6DFD3")

        let dark = Neutral.warmBasalt.palette(isDark: true)
        try expectColor(dark.bg, matchesHex: "#101212")
        try expectColor(dark.card, matchesHex: "#181C1C")
        try expectColor(dark.inner, matchesHex: "#202626")
        try expectColor(dark.text1, matchesHex: "#F2EFE9")
        try expectColor(dark.text2, matchesHex: "#A9A49B")
        try expectColor(dark.text3, matchesHex: "#8C857B")
        try expectColor(dark.border, matchesHex: "#2C3434")

        let theme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)
        try expectColor(theme.watchCanvas, matchesHex: "#000000")
        try expectColor(theme.watchCard, matchesHex: "#141919")
        try expectColor(theme.watchSlot, matchesHex: "#1E2525")
        try expectColor(theme.watchInner, matchesHex: "#1E2525")
        try expectColor(theme.watchTrack, matchesHex: "#252C2C")
        try expectColor(theme.watchText1, matchesHex: "#F5F3EE")
        try expectColor(theme.watchText2, matchesHex: "#A9B4B5")
        try expectColor(theme.watchText3, matchesHex: "#7D8889")
        try expectColor(theme.watchAccent, matchesHex: "#87CED2")

        // Legacy neutrals remain untouched.
        try expectColor(Neutral.slate.palette(isDark: false).bg, matchesHex: "#F9F9FB")
        try expectColor(Neutral.slate.palette(isDark: true).bg, matchesHex: "#111113")
        try expectColor(Neutral.neutral.palette(isDark: false).bg, matchesHex: "#FAFAFA")
        try expectColor(Neutral.neutral.palette(isDark: true).bg, matchesHex: "#171717")
    }

    @Test("Heart alert and Z1-Z5 heart rate zone tokens resolve and clamp out-of-range zones")
    @MainActor
    func heartAndZoneTokens() throws {
        let lightTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false)
        let darkTheme = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)

        try expectColor(Semantic.heartAccent, matchesHex: "#E63946")
        try expectColor(Semantic.heartAlert, matchesHex: "#E63946")
        try expectColor(Semantic.heartIcon, matchesHex: "#E63946")
        try expectColor(Semantic.heartAlertText, matchesHex: "#C92A37")
        try expectColor(lightTheme.heartAccent, matchesHex: "#E63946")
        try expectColor(lightTheme.heartAlert, matchesHex: "#E63946")
        try expectColor(lightTheme.heartIcon, matchesHex: "#E63946")
        try expectColor(lightTheme.heartAlertText, matchesHex: "#C92A37")
        try expectColor(darkTheme.heartAlertText, matchesHex: "#E63946")

        let expectedDarkHexes = [1: "#8C857B", 2: "#2FA4AA", 3: "#87CED2", 4: "#F5B82E", 5: "#FF6F61"]
        let expectedLightHexes = [1: "#5C574F", 2: "#0E7C82", 3: "#0E7C82", 4: "#C87D0A", 5: "#C8372D"]
        let expectedBgOpacities: [Int: CGFloat] = [1: 0.18, 2: 0.18, 3: 0.18, 4: 0.18, 5: 0.20]
        let expectedBorderOpacities: [Int: CGFloat] = [1: 0.40, 2: 0.40, 3: 0.42, 4: 0.42, 5: 0.45]

        for zone in 1...5 {
            let coreHex = try #require(expectedDarkHexes[zone])
            let lightHex = try #require(expectedLightHexes[zone])

            try expectColor(Semantic.heartRateZoneCoreColor(zone), matchesHex: coreHex)
            try expectColor(Semantic.heartRateZoneColor(zone, isDark: true), matchesHex: coreHex)
            try expectColor(Semantic.heartRateZoneColor(zone, isDark: false), matchesHex: lightHex)

            try expectColor(darkTheme.heartRateZoneColor(zone), matchesHex: coreHex)
            try expectColor(darkTheme.heartRateZoneForeground(zone), matchesHex: coreHex)
            try expectColor(darkTheme.heartRateZoneColor(zone, isDark: false), matchesHex: lightHex)

            try expectColor(lightTheme.heartRateZoneColor(zone), matchesHex: lightHex)
            try expectColor(lightTheme.heartRateZoneForeground(zone), matchesHex: lightHex)
            try expectColor(lightTheme.heartRateZoneColor(zone, isDark: true), matchesHex: coreHex)

            try expectColor(
                darkTheme.heartRateZoneBackground(zone),
                matchesHex: coreHex,
                alpha: try #require(expectedBgOpacities[zone])
            )
            try expectColor(
                darkTheme.heartRateZoneBorder(zone),
                matchesHex: coreHex,
                alpha: try #require(expectedBorderOpacities[zone])
            )
        }

        // Clamping out-of-range zones safely to 1...5.
        try expectColor(Semantic.heartRateZoneCoreColor(0), matchesHex: "#8C857B")
        try expectColor(Semantic.heartRateZoneCoreColor(-3), matchesHex: "#8C857B")
        try expectColor(Semantic.heartRateZoneCoreColor(6), matchesHex: "#FF6F61")
        try expectColor(Semantic.heartRateZoneCoreColor(99), matchesHex: "#FF6F61")
        try expectColor(lightTheme.heartRateZoneForeground(0), matchesHex: "#5C574F")
        try expectColor(lightTheme.heartRateZoneForeground(9), matchesHex: "#C8372D")
    }
    #endif

    @Test("Pantone Scheme C core tokens satisfy WCAG AA/AAA contrast gates")
    @MainActor
    func coreContrastGates() {
        let light = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false)
        let dark = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)

        // Aqua Splash (#87CED2) on OLED black (#000000) >= 11.5 (AAA) and Watch Card (#141919) >= 9.5 (AAA)
        #expect(wcagContrastRatio(dark.watchAccent, dark.watchCanvas) >= 11.5)
        #expect(wcagContrastRatio(dark.watchAccent, dark.watchCard) >= 9.5)
        #expect(wcagContrastRatio(dark.accent, dark.watchCanvas) >= 11.5)
        #expect(wcagContrastRatio(dark.accent, dark.watchCard) >= 9.5)

        // Light readable teal (#0E7C82) on White (#FFFFFF) >= 4.9 (AA) and Warm Sand (#FAF7F2) >= 4.5 (AA)
        #expect(wcagContrastRatio(light.accent, light.surface) >= 4.9)
        #expect(wcagContrastRatio(light.accent, light.canvas) >= 4.5)

        // Solid primary CTA white (#FFFFFF) on Lagoon Deep (#0B7275) >= 5.5 (AA)
        #expect(wcagContrastRatio(light.onInteractiveFill, light.interactiveFill) >= 5.5)
        #expect(wcagContrastRatio(dark.onInteractiveFill, dark.interactiveFill) >= 5.5)

        // Solid caution CTA white (#FFFFFF) on Caution (#B45309) >= 5.0 (AA)
        #expect(wcagContrastRatio(light.onCautionInteractiveFill, light.cautionInteractiveFill) >= 5.0)
        #expect(wcagContrastRatio(dark.onCautionInteractiveFill, dark.cautionInteractiveFill) >= 5.0)
    }

    @Test("Z1-Z5 zone foregrounds achieve readable WCAG contrast on Light, Dark, and Watch surfaces")
    @MainActor
    func zoneForegroundContrast() {
        let light = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: false)
        let dark = Theme(seed: .poolsidePlay, neutral: .warmBasalt, isDark: true)

        for zone in 1...5 {
            let lightFg = light.heartRateZoneForeground(zone)
            let darkFg = dark.heartRateZoneForeground(zone)

            // Light surfaces: #FFFFFF (card) and #FAF7F2 (Warm Sand)
            let lightMin: Double = zone == 4 ? 3.0 : 4.5
            #expect(wcagContrastRatio(lightFg, light.surface) >= lightMin)
            #expect(wcagContrastRatio(lightFg, light.canvas) >= lightMin)

            // Dark iOS card (#181C1C) and Watch card (#141919): >= 4.5 WCAG AA for all zones
            #expect(wcagContrastRatio(darkFg, dark.surface) >= 4.5)
            #expect(wcagContrastRatio(darkFg, dark.watchCard) >= 4.5)

            // Watch HR slot (#1E2525): >= 4.2 for Z1 recovery muted tone, >= 5.0 for active zones Z2-Z5
            let watchSlotMin: Double = zone == 1 ? 4.2 : 5.0
            #expect(wcagContrastRatio(darkFg, dark.watchSlot) >= watchSlotMin)
        }
    }

    @Test("dynamic poolsidePlay + warmBasalt theme resolves cleanly")
    @MainActor
    func dynamicThemeResolves() throws {
        let dynamic = Theme.dynamic(seed: .poolsidePlay, neutral: .warmBasalt)
        #expect(dynamic.seed == .poolsidePlay)
        #expect(dynamic.neutral == .warmBasalt)
        #expect(dynamic.charts.count == 8)

        #if canImport(AppKit)
        var lightAccent: NSColor?
        var darkAccent: NSColor?
        var lightZone3: NSColor?
        var darkZone3: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            lightAccent = NSColor(dynamic.accent).usingColorSpace(.sRGB)
            lightZone3 = NSColor(dynamic.heartRateZoneForeground(3)).usingColorSpace(.sRGB)
        }
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            darkAccent = NSColor(dynamic.accent).usingColorSpace(.sRGB)
            darkZone3 = NSColor(dynamic.heartRateZoneForeground(3)).usingColorSpace(.sRGB)
        }
        try expectColor(Color(nsColor: try #require(lightAccent)), matchesHex: "#0E7C82")
        try expectColor(Color(nsColor: try #require(darkAccent)), matchesHex: "#87CED2")
        try expectColor(Color(nsColor: try #require(lightZone3)), matchesHex: "#0E7C82")
        try expectColor(Color(nsColor: try #require(darkZone3)), matchesHex: "#87CED2")

        for scheme in [ColorScheme.light, .dark] {
            let preview = Text("Poolside Play")
                .padding()
                .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
                .environment(\.colorScheme, scheme)
            let image = try #require(ImageRenderer(content: preview).nsImage)
            #expect(image.size.width > 0 && image.size.height > 0)
        }
        #endif
    }
}
