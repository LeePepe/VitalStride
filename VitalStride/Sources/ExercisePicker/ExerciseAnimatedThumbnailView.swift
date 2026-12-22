import CoreGraphics
import DesignKit
import SwiftUI

/// Displays a 180×180 Warm Studio Plate exercise illustration in the exercise
/// detail sheet: renders the static `.heic` first frame immediately with zero
/// blank flash, then asynchronously decodes and loops `ExerciseMediaAnimated/*.webp`
/// when `accessibilityReduceMotion` is off. Releases all animation frames on
/// sheet dismissal or task cancellation.
struct ExerciseAnimatedThumbnailView: View {
    private struct LoadTrigger: Equatable {
        let mediaKey: String?
        let reduceMotion: Bool
    }

    private struct PlaybackTrigger: Equatable {
        let mediaKey: String?
        let isAnimating: Bool
        let frameCount: Int
    }

    let mediaKey: String?
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackSystemImage: String
    let fallbackTint: Color?
    let bundle: Bundle
    let syncCache: ExerciseThumbnailMemoryCache

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var staticThumbnail: ExerciseThumbnailView.LoadedThumbnail?
    @State private var requestTracker = ExerciseThumbnailView.ThumbnailRequestTracker()
    @State private var playbackState = ExerciseAnimationPlaybackState()

    init(
        mediaKey: String?,
        size: CGFloat = 180,
        cornerRadius: CGFloat = 20,
        fallbackSystemImage: String = "figure.strengthtraining.traditional",
        fallbackTint: Color? = nil,
        bundle: Bundle = .main,
        syncCache: ExerciseThumbnailMemoryCache = .shared
    ) {
        self.mediaKey = mediaKey
        self.size = size
        self.cornerRadius = cornerRadius
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
        self.bundle = bundle
        self.syncCache = syncCache
    }

    private var isDarkAppearance: Bool {
        theme.isDark || colorScheme == .dark
    }

    private var resolvedFallbackTint: Color {
        fallbackTint ?? theme.accent
    }

    private var resolvedStaticImage: CGImage? {
        if let displayed = ExerciseThumbnailView.displayedImage(
            for: mediaKey,
            loadedThumbnail: staticThumbnail
        ) {
            return displayed
        }
        return Self.resolveInitialStaticImage(
            for: mediaKey,
            bundle: bundle,
            cache: syncCache
        )
    }

    @MainActor
    static func resolveInitialStaticImage(
        for mediaKey: String?,
        bundle: Bundle = .main,
        cache: ExerciseThumbnailMemoryCache = .shared
    ) -> CGImage? {
        ExerciseThumbnailLoader.synchronousOrDecodedImage(
            for: mediaKey,
            bundle: bundle,
            cache: cache
        )
    }

    private var resolvedDisplayedImage: CGImage? {
        if let activeKey = mediaKey, !activeKey.isEmpty,
           playbackState.mediaKey == activeKey,
           let frameImage = playbackState.displayedFrameImage {
            return frameImage
        }
        return resolvedStaticImage
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack(alignment: .bottomTrailing) {
            if let displayedImage = resolvedDisplayedImage {
                mediaPlate(displayedImage, shape: shape)
            } else {
                fallbackPlate(shape: shape)
            }

            if playbackState.canTogglePlayback {
                playbackBadge
                    .padding(10)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture {
            guard playbackState.canTogglePlayback else { return }
            playbackState.togglePause()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(!playbackState.canTogglePlayback)
        .accessibilityAddTraits(playbackState.canTogglePlayback ? .isButton : [])
        .accessibilityLabel(playbackAccessibilityLabel)
        .accessibilityHint(
            playbackState.canTogglePlayback
                ? String(localized: "picker.animation.hint", comment: "Toggle exercise animation playback")
                : ""
        )
        .accessibilityAction {
            guard playbackState.canTogglePlayback else { return }
            playbackState.togglePause()
        }
        .onChange(of: reduceMotion) { _, newValue in
            playbackState.setReduceMotion(newValue)
        }
        .onDisappear {
            playbackState.reset()
        }
        .task(id: LoadTrigger(mediaKey: mediaKey, reduceMotion: reduceMotion)) {
            await loadStaticAndAnimatedFrames()
        }
        .task(
            id: PlaybackTrigger(
                mediaKey: playbackState.mediaKey,
                isAnimating: playbackState.isAnimating,
                frameCount: playbackState.frames.count
            )
        ) {
            guard playbackState.isAnimating else { return }
            while !Task.isCancelled && playbackState.isAnimating {
                let delayNs = playbackState.currentFrameDelayNanoseconds
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, playbackState.isAnimating else { break }
                playbackState.advanceFrame()
            }
        }
    }

    private var playbackAccessibilityLabel: String {
        guard playbackState.canTogglePlayback else { return "" }
        if playbackState.isUserPaused {
            return String(localized: "picker.animation.play", comment: "Play exercise animation")
        }
        return String(localized: "picker.animation.pause", comment: "Pause exercise animation")
    }

    @ViewBuilder
    private func mediaPlate(_ image: CGImage, shape: RoundedRectangle) -> some View {
        let plateColor = ExerciseThumbnailView.StudioPalette.plateColor(isDark: isDarkAppearance)
        let innerPadding: CGFloat = size >= 120 ? 8 : 2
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
                    shape.strokeBorder(
                        ExerciseThumbnailView.StudioPalette.lightBorder,
                        lineWidth: 1 / max(displayScale, 1)
                    )
                }
            }
    }

    @ViewBuilder
    private func fallbackPlate(shape: RoundedRectangle) -> some View {
        let iconSize = max(18, size * 0.36)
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
    }

    private var playbackBadge: some View {
        Image(systemName: playbackState.isUserPaused ? "play.fill" : "pause.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Color.white)
            .frame(width: 24, height: 24)
            .background(
                Circle()
                    .fill(Color.black.opacity(playbackState.isUserPaused ? 0.62 : 0.34))
            )
            .accessibilityHidden(true)
    }

    @MainActor
    private func loadStaticAndAnimatedFrames() async {
        let request = requestTracker.beginRequest(for: mediaKey)
        playbackState.reset()

        guard let requestedKey = request.normalizedKey else {
            guard requestTracker.isCurrent(
                token: request.token,
                normalizedKey: nil,
                isCancelled: Task.isCancelled
            ) else { return }
            staticThumbnail = nil
            return
        }

        if let syncHit = Self.resolveInitialStaticImage(
            for: requestedKey,
            bundle: bundle,
            cache: syncCache
        ) {
            staticThumbnail = ExerciseThumbnailView.LoadedThumbnail(key: requestedKey, image: syncHit)
        } else if staticThumbnail?.key != requestedKey {
            if let cached = await ExerciseThumbnailLoader.shared.cachedImage(for: requestedKey) {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                staticThumbnail = ExerciseThumbnailView.LoadedThumbnail(key: requestedKey, image: cached)
            } else {
                staticThumbnail = nil
                let decodedStatic = await ExerciseThumbnailLoader.shared.image(for: requestedKey, bundle: bundle)
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                staticThumbnail = ExerciseThumbnailView.resolvedThumbnail(
                    requestedKey: requestedKey,
                    currentMediaKey: requestTracker.activeKey,
                    isCancelled: Task.isCancelled,
                    image: decodedStatic
                )
            }
        }

        guard !reduceMotion else { return }

        let frames = await ExerciseAnimatedThumbnailLoader.shared.frames(for: requestedKey, bundle: bundle)
        guard requestTracker.isCurrent(
            token: request.token,
            normalizedKey: requestedKey,
            isCancelled: Task.isCancelled
        ) else { return }
        playbackState.load(mediaKey: requestedKey, frames: frames, reduceMotion: reduceMotion)
    }
}

#Preview("Animated Detail Plate — Light") {
    HStack(spacing: 16) {
        ExerciseAnimatedThumbnailView(mediaKey: "0043-qXTaZnJ", size: 180, cornerRadius: 20)
        ExerciseAnimatedThumbnailView(mediaKey: nil, size: 180, cornerRadius: 20)
    }
    .padding()
    .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.light)
}

#Preview("Animated Detail Plate — Dark") {
    HStack(spacing: 16) {
        ExerciseAnimatedThumbnailView(mediaKey: "0043-qXTaZnJ", size: 180, cornerRadius: 20)
        ExerciseAnimatedThumbnailView(mediaKey: nil, size: 180, cornerRadius: 20)
    }
    .padding()
    .designTheme(seed: .poolsidePlay, neutral: .warmBasalt)
    .preferredColorScheme(.dark)
}
