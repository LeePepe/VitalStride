import CoreGraphics
import SwiftUI

/// Displays an exercise's local 180×180 HEIC thumbnail asynchronously,
/// falling back gracefully to an SF Symbol icon when `mediaKey` is nil or
/// unavailable. Uses a soft light-surface rounded container in dark mode so
/// white-background illustrations remain legible without inverting colors.
struct ExerciseThumbnailView: View {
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
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackSystemImage: String
    let fallbackTint: Color

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedThumbnail: LoadedThumbnail?
    @State private var requestTracker = ThumbnailRequestTracker()

    init(
        mediaKey: String?,
        size: CGFloat = 44,
        cornerRadius: CGFloat = 10,
        fallbackSystemImage: String = "figure.strengthtraining.traditional",
        fallbackTint: Color = .accentColor
    ) {
        self.mediaKey = mediaKey
        self.size = size
        self.cornerRadius = cornerRadius
        self.fallbackSystemImage = fallbackSystemImage
        self.fallbackTint = fallbackTint
    }

    var body: some View {
        ZStack {
            if let displayedImage = Self.displayedImage(
                for: mediaKey,
                loadedThumbnail: loadedThumbnail
            ) {
                Image(decorative: displayedImage, scale: 1.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size >= 64 ? 4 : 2)
                    .frame(width: size, height: size)
                    .background(imagePlateColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 1)
                    }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fallbackTint.opacity(0.14))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: fallbackSystemImage)
                            .font(.system(size: max(14, size * 0.4), weight: .semibold))
                            .foregroundStyle(fallbackTint)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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
            if loadedThumbnail?.key != requestedKey {
                guard requestTracker.isCurrent(
                    token: request.token,
                    normalizedKey: requestedKey,
                    isCancelled: Task.isCancelled
                ) else { return }
                loadedThumbnail = nil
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

    private var imagePlateColor: Color {
        colorScheme == .dark ? Color(white: 0.90) : Color.white
    }
}

#Preview("Thumbnail — Light (Media & Fallback)") {
    HStack(spacing: 16) {
        ExerciseThumbnailView(mediaKey: "0025-EIeI8Vf", size: 52, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: nil, size: 52, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: "0043-qXTaZnJ", size: 96, cornerRadius: 16)
    }
    .padding()
    .preferredColorScheme(.light)
}

#Preview("Thumbnail — Dark (Media & Fallback)") {
    HStack(spacing: 16) {
        ExerciseThumbnailView(mediaKey: "0025-EIeI8Vf", size: 52, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: nil, size: 52, cornerRadius: 12)
        ExerciseThumbnailView(mediaKey: "0043-qXTaZnJ", size: 96, cornerRadius: 16)
    }
    .padding()
    .background(Color.black)
    .preferredColorScheme(.dark)
}
