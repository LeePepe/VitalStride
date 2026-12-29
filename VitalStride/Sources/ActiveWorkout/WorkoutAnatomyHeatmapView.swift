import BodyHighlighter
import DesignKit
import SwiftUI
import VitalModels

// Third-Party Attribution:
// Uses `gossamr/swift-body-highlighter` (v0.2.1), licensed under the MIT License.
// Copyright (c) 2025 gossamr.

struct WorkoutAnatomyMuscleHighlight: Sendable, Equatable {
    let muscleGroup: MuscleGroup
    let slugs: [BodyPartSlug]
    let intensity: Int
}

struct WorkoutAnatomyHeatmapPalette: Sendable, Equatable {
    let plateBackground: Color
    let plateBorder: Color
    let unworkedFill: Color
    let strokeColor: Color
    let skeletalFill: Color
    let headAndHairFill: Color
    let intensityColors: [Color]

    private static func srgb(_ hex: UInt32) -> Color {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        return Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
    }

    static func resolve(for theme: Theme) -> WorkoutAnatomyHeatmapPalette {
        let intensityColors: [Color] = if theme.isDark {
            [
                srgb(0x2F5E62),
                srgb(0x529BA0),
                srgb(0x87CED2),
            ]
        } else {
            [
                srgb(0x8CC3C6),
                srgb(0x4A9FA4),
                srgb(0x0E7C82),
            ]
        }

        return WorkoutAnatomyHeatmapPalette(
            plateBackground: theme.inner,
            plateBorder: theme.border,
            unworkedFill: srgb(theme.isDark ? 0x273030 : 0xE2DBD0),
            strokeColor: srgb(theme.isDark ? 0x3B4646 : 0xC8BFAF),
            skeletalFill: srgb(theme.isDark ? 0x232B2B : 0xEAE4DA),
            headAndHairFill: srgb(theme.isDark ? 0x2B3434 : 0xD9D1C3),
            intensityColors: intensityColors
        )
    }

    func color(forIntensity intensity: Int) -> Color {
        guard !intensityColors.isEmpty else { return unworkedFill }
        let clampedIndex = min(max(intensity, 1), intensityColors.count) - 1
        return intensityColors[clampedIndex]
    }
}

enum WorkoutAnatomyHeatmapMapper {
    static let maxIntensityLevel: Int = 3

    static func slugs(for muscleGroup: MuscleGroup) -> [BodyPartSlug] {
        switch muscleGroup {
        case .chest:
            return [.pectoralis_major]
        case .back:
            return [
                .latissimus_dorsi,
                .trapezius,
                .trapezius_upper,
                .teres_major,
                .infraspinatus,
                .erector_spinae,
            ]
        case .shoulders:
            return [
                .deltoids,
                .deltoid_anterior,
                .deltoid_lateral,
                .deltoid_posterior,
            ]
        case .legs:
            return [
                .rectus_femoris,
                .vastus_lateralis,
                .vastus_medialis,
                .gluteus_maximus,
                .gluteus_medius,
                .biceps_femoris,
                .semitendinosus,
                .semimembranosus,
                .gastrocnemius_lateral,
                .gastrocnemius_medial,
                .soleus,
            ]
        case .arms:
            return [
                .biceps_brachii,
                .brachialis,
                .triceps_brachii_long,
                .triceps_brachii_lateral,
                .triceps_brachii_medial,
                .brachioradialis,
            ]
        case .core:
            return [
                .rectus_abdominis,
                .obliques,
            ]
        case .fullBody:
            return [
                .pectoralis_major,
                .latissimus_dorsi,
                .deltoids,
                .deltoid_posterior,
                .rectus_abdominis,
                .rectus_femoris,
                .gluteus_maximus,
                .biceps_femoris,
            ]
        }
    }

    static func intensity(for share: WorkoutSummaryMuscleShare, maxShare: Double) -> Int {
        guard share.workingSetCount > 0, share.share.isFinite, share.share > 0 else {
            return 1
        }
        let normalizedRatio = (maxShare.isFinite && maxShare > 0) ? (share.share / maxShare) : 1.0
        if normalizedRatio >= 0.85 {
            return 3
        }
        if normalizedRatio >= 0.50 {
            return 2
        }
        return 1
    }

    static func highlights(
        from shares: [WorkoutSummaryMuscleShare]
    ) -> [WorkoutAnatomyMuscleHighlight] {
        let activeShares = shares.filter { $0.workingSetCount > 0 && $0.share.isFinite && $0.share > 0 }
        guard let maxShare = activeShares.map(\.share).max(), maxShare > 0 else {
            return []
        }
        return activeShares.map { share in
            WorkoutAnatomyMuscleHighlight(
                muscleGroup: share.muscleGroup,
                slugs: slugs(for: share.muscleGroup),
                intensity: intensity(for: share, maxShare: maxShare)
            )
        }
    }
}

struct WorkoutAnatomyHeatmapView: View {
    @Environment(\.theme) private var theme

    private let highlights: [WorkoutAnatomyMuscleHighlight]
    private let gender: BodyGender
    private let section: BodySection

    private static let unworkedMuscleStrokeSVGWidth: CGFloat = 5.5
    private static let highlightedMuscleStrokeSVGWidth: CGFloat = 4.5

    init(
        highlights: [WorkoutAnatomyMuscleHighlight],
        gender: BodyGender = .man,
        section: BodySection = .full
    ) {
        self.highlights = highlights
        self.gender = gender
        self.section = section
    }

    init(
        muscleShares: [WorkoutSummaryMuscleShare],
        gender: BodyGender = .man,
        section: BodySection = .full
    ) {
        self.highlights = WorkoutAnatomyHeatmapMapper.highlights(from: muscleShares)
        self.gender = gender
        self.section = section
    }

    private var palette: WorkoutAnatomyHeatmapPalette {
        WorkoutAnatomyHeatmapPalette.resolve(for: theme)
    }

    private var bodyPartData: [BodyPartData] {
        let currentPalette = palette
        var entries: [BodyPartData] = [
            BodyPartData(
                slug: .head,
                style: BodyPartStyle(
                    fill: currentPalette.headAndHairFill,
                    stroke: currentPalette.strokeColor,
                    strokeWidth: Self.unworkedMuscleStrokeSVGWidth
                ),
                override: true
            ),
            BodyPartData(
                slug: .hair,
                style: BodyPartStyle(
                    fill: currentPalette.headAndHairFill,
                    stroke: currentPalette.strokeColor,
                    strokeWidth: Self.unworkedMuscleStrokeSVGWidth
                ),
                override: true
            ),
        ]

        var highestIntensityBySlug: [BodyPartSlug: Int] = [:]
        for item in highlights {
            for slug in item.slugs {
                if let existing = highestIntensityBySlug[slug] {
                    highestIntensityBySlug[slug] = max(existing, item.intensity)
                } else {
                    highestIntensityBySlug[slug] = item.intensity
                }
            }
        }

        for (slug, intensity) in highestIntensityBySlug {
            entries.append(
                BodyPartData(
                    slug: slug,
                    style: BodyPartStyle(
                        fill: currentPalette.color(forIntensity: intensity),
                        stroke: currentPalette.strokeColor,
                        strokeWidth: Self.highlightedMuscleStrokeSVGWidth
                    ),
                    intensity: intensity
                )
            )
        }

        for slug in BodyPartGroup.muscles where highestIntensityBySlug[slug] == nil {
            entries.append(
                BodyPartData(
                    slug: slug,
                    style: BodyPartStyle(
                        fill: currentPalette.unworkedFill,
                        stroke: currentPalette.strokeColor,
                        strokeWidth: Self.unworkedMuscleStrokeSVGWidth
                    )
                )
            )
        }

        return entries
    }

    var body: some View {
        let resolvedData = bodyPartData
        let currentPalette = palette
        HStack(spacing: 6) {
            figureView(side: .anterior, data: resolvedData, palette: currentPalette)
            figureView(side: .posterior, data: resolvedData, palette: currentPalette)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
        .background(
            currentPalette.plateBackground,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(currentPalette.plateBorder, lineWidth: 1)
        )
        .accessibilityHidden(true)
    }

    private func figureView(
        side: BodySide,
        data: [BodyPartData],
        palette: WorkoutAnatomyHeatmapPalette
    ) -> some View {
        BodyView(
            data: data,
            side: side,
            gender: gender,
            section: section,
            colors: palette.intensityColors,
            scale: 1.02,
            border: palette.strokeColor,
            disabledParts: BodyPartGroup.skeletal_etc.slugs,
            disabledFill: palette.skeletalFill,
            defaultFill: palette.unworkedFill,
            defaultStroke: palette.strokeColor,
            defaultStrokeWidth: 0.8
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("Anatomy Heatmap · Light") {
    WorkoutAnatomyHeatmapView(
        muscleShares: [
            WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 9, volumeKg: 4200, share: 0.50),
            WorkoutSummaryMuscleShare(muscleGroup: .shoulders, workingSetCount: 5, volumeKg: 2100, share: 0.28),
            WorkoutSummaryMuscleShare(muscleGroup: .arms, workingSetCount: 4, volumeKg: 1400, share: 0.22),
        ]
    )
    .frame(width: 150, height: 134)
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("Anatomy Heatmap · Dark") {
    WorkoutAnatomyHeatmapView(
        muscleShares: [
            WorkoutSummaryMuscleShare(muscleGroup: .back, workingSetCount: 9, volumeKg: 4600, share: 0.56),
            WorkoutSummaryMuscleShare(muscleGroup: .chest, workingSetCount: 7, volumeKg: 3360, share: 0.44),
        ]
    )
    .frame(width: 150, height: 134)
    .padding()
    .designThemePreview(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
