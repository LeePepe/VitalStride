import CoreGraphics
import DesignKit
import SwiftUI

/// Displays an exercise's local 180×180 HEIC thumbnail asynchronously,
/// falling back gracefully to an SF Symbol icon when `mediaKey` is nil or
/// unavailable. Uses a Warm Studio Plate (`#FFFFFF` light / `#E7E2D8` warm
/// paper dark with `.multiply` blending) so white-background illustrations
/// stay legible without dark-mode glare or double borders.
struct ExerciseThumbnailView: View {
    enum PresentationStyle: Equatable, Sendable {
        case plate(cornerRadius: CGFloat)
        case fullBleed
    }

    enum StudioPalette {
        static let lightPlate = Color(hex: "#FFFFFF")
        static let lightBorder = Color(hex: "#E6DFD3")
        static let darkWarmPaperPlate = Color(hex: "#E7E2D8")

        static func plateColor(isDark: Bool) -> Color {
            isDark ? darkWarmPaperPlate : lightPlate
        }
    }

    struct LoadedThumbnail: Sendable {
        let key: String
        let image: CGImage
    }

    @MainActor
    final class ThumbnailRequestTracker {
        private(set) var activeKey: String?
        private(set) var generation: Int = 0

        @discardableResult
        func beginRequest(for mediaKey: String?) -> (token: Int, normalizedKey: String?) {
            generation += 1
            let normalized: String? = if let mediaKey, !mediaKey.isEmpty {
                mediaKey
            } else {
                nil
            }
            activeKey = normalized
            return (generation, normalized)
        }

        func isCurrent(token: Int, normalizedKey: String?, isCancelled: Bool) -> Bool {
            !isCancelled && generation == token && activeKey == normalizedKey
        }
    }

    let mediaKey: String?
    let width: CGFloat
    let height: CGFloat
    let presentationStyle: PresentationStyle
    let fallbackSystemImage: String
    let fallbackTint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var loadedThumbnail: LoadedThumbnail?
    @State private var requestTracker = ThumbnailRequestTracker()

    init(
        mediaKey: String?,
        size: CGFloat = 44,
        cornerRadius: CGFloat = 10,
        fallbackSystemImage: String = "figure.strengthtraining.traditional",
        fallbackTint: Color? = nil
    ) {
        self.mediaKey = mediaKey
        self.width = size
        self.height = size
        self.presentationStyle = .plate(cornerRadius: cornerRadius)
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
    }

    init(
        mediaKey: String?,
        width: CGFloat,
        height: CGFloat,
        presentationStyle: PresentationStyle,
        fallbackSystemImage: String = "figure.strengthtraining.traditional",
        fallbackTint: Color? = nil
    ) {
        self.mediaKey = mediaKey
        self.width = width
        self.height = height
        self.presentationStyle = presentationStyle
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
    }

    private var isDarkAppearance: Bool {
        theme.isDark || colorScheme == .dark
    }

    private var resolvedFallbackTint: Color {
        fallbackTint ?? theme.accent
    }

    private var resolvedDisplayedImage: CGImage? {
        if let displayed = Self.displayedImage(for: mediaKey, loadedThumbnail: loadedThumbnail) {
            return displayed
        }
        return ExerciseThumbnailLoader.synchronousCachedImage(for: mediaKey)
    }

    var body: some View {
        let minDimension = min(width, height)
        ZStack {
            if let displayedImage = resolvedDisplayedImage {
                mediaIllustration(displayedImage, minDimension: minDimension)
            } else {
                fallbackIllustration(minDimension: minDimension)
            }
        }
        .frame(width: width, height: height)
        .modifier(PresentationClipModifier(style: presentationStyle))
        .accessibilityHidden(true)
        .task(id: mediaKey) {
            let request = requestTracker.beginRequest(for: mediaKey)
            guard let requestedKey = request.normalizedKey else {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: nil,
                    isCancelled: Task.isCancelled
                ) else { return }
                loadedThumbnail = nil
                return
            }
            if let syncHit = ExerciseThumbnailLoader.synchronousCachedImage(for: requestedKey) {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                loadedThumbnail = LoadedThumbnail(key: requestedKey, image: syncHit)
                return
            }
            if loadedThumbnail?.key == requestedKey {
                return
            }
            if let cached = await ExerciseThumbnailLoader.shared.cachedImage(for: requestedKey) {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                guard let resolved = Self.resolvedThumbnail(
                    requestedKey: requestedKey,
                    currentMediaKey: requestTracker.activeKey,
                    isCancelled: Task.isCancelled,
                    image: cached
                ) else { return }
                loadedThumbnail = resolved
                return
            }
            if loadedThumbnail?.key != requestedKey {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                loadedThumbnail = nil
            }
            let decoded = await ExerciseThumbnailLoader.shared.image(for: requestedKey)
            guard requestTracker.isCurrent(
                token: request.token,
                normalizedKey: requestedKey,
                isCancelled: Task.isCancelled
            ) else { return }
            loadedThumbnail = Self.resolvedThumbnail(
                requestedKey: requestedKey,
                currentMediaKey: requestTracker.activeKey,
                isCancelled: Task.isCancelled,
                image: decoded
            )
        }
    }

    @ViewBuilder
    private func mediaIllustration(_ image: CGImage, minDimension: CGFloat) -> some View {
        let plateColor = StudioPalette.plateColor(isDark: isDarkAppearance)
        let innerPadding: CGFloat = minDimension >= 120 ? 8 : 2
        switch presentationStyle {
        case .plate(let cornerRadius):
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape
                .fill(plateColor)
                .overlay {
                    Image(decorative: image, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .blendMode(.multiply)
                        .padding(innerPadding)
                }
                .clipShape(shape)
                .overlay {
                    if !isDarkAppearance {
                        shape.strokeBorder(StudioPalette.lightBorder, lineWidth: 1 / max(displayScale, 1))
                    }
                }
        case .fullBleed:
            Rectangle()
                .fill(plateColor)
                .overlay {
                    Image(decorative: image, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .blendMode(.multiply)
                        .padding(innerPadding)
                }
        }
    }

    @ViewBuilder
    private func fallbackIllustration(minDimension: CGFloat) -> some View {
        let iconSize = max(18, minDimension * 0.36)
        switch presentationStyle {
        case .plate(let cornerRadius):
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape
                .fill(theme.inner)
                .overlay {
                    Image(systemName: fallbackSystemImage)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(resolvedFallbackTint)
                }
                .overlay {
                    shape.strokeBorder(theme.border.opacity(isDarkAppearance ? 0.85 : 0.7), lineWidth: 1)
                }
        case .fullBleed:
            Rectangle()
                .fill(theme.inner)
                .overlay {
                    Image(systemName: fallbackSystemImage)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(resolvedFallbackTint)
                }
        }
    }

    private struct PresentationClipModifier: ViewModifier {
        let style: PresentationStyle

        func body(content: Content) -> some View {
            switch style {
            case .plate(let cornerRadius):
                content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            case .fullBleed:
                content.clipped()
            }
        }
    }

    nonisolated static func displayedImage(
        for mediaKey: String?,
        loadedThumbnail: LoadedThumbnail?
    ) -> CGImage? {
        guard let mediaKey, !mediaKey.isEmpty,
              let loadedThumbnail,
              loadedThumbnail.key == mediaKey else {
            return nil
        }
        return loadedThumbnail.image
    }

    nonisolated static func resolvedThumbnail(
        requestedKey: String,
        currentMediaKey: String?,
        isCancelled: Bool,
        image: CGImage?
    ) -> LoadedThumbnail? {
        guard !isCancelled, requestedKey == currentMediaKey, let image else {
            return nil
        }
        return LoadedThumbnail(key: requestedKey, image: image)
    }

    nonisolated static func shouldClearThumbnail(
        for currentMediaKey: String?,
        isCancelled: Bool
    ) -> Bool {
        guard !isCancelled else { return false }
        return currentMediaKey?.isEmpty ?? true
    }

    nonisolated static func shouldClearMismatchedThumbnail(
        requestedKey: String,
        currentMediaKey: String?,
        isCancelled: Bool,
        loadedThumbnail: LoadedThumbnail?
    ) -> Bool {
        guard !isCancelled, requestedKey == currentMediaKey, let loadedThumbnail else {
            return false
        }
        return loadedThumbnail.key != requestedKey
    }
}

#Preview("Thumbnail — Light (Media & Fallback)") {
    HStack(spacing: 16) {
        ExerciseThumbnailView(mediaKey: "0025-EIeI8Vf", size: 58, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: nil, size: 58, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: "0043-qXTaZnJ", size: 180, cornerRadius: 20)
    }
    .padding()
    .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("Thumbnail — Dark (Media & Fallback)") {
    HStack(spacing: 16) {
        ExerciseThumbnailView(mediaKey: "0025-EIeI8Vf", size: 58, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: nil, size: 58, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: "0043-qXTaZnJ", size: 180, cornerRadius: 20)
    }
    .padding()
    .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
