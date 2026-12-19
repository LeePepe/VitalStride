import CoreGraphics
import SwiftUI

/// Displays an exercise's local 180×180 HEIC thumbnail asynchronously,
/// falling back gracefully to an SF Symbol icon when `mediaKey` is nil or
/// unavailable. Uses a soft light-surface rounded container in dark mode so
/// white-background illustrations remain legible without inverting colors.
struct ExerciseThumbnailView: View {
    let mediaKey: String?
    let size: CGFloat
    let cornerRadius: CGFloat
    let fallbackSystemImage: String
    let fallbackTint: Color

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: CGImage?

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
            if let loadedImage {
                Image(decorative: loadedImage, scale: 1.0, orientation: .up)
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
            guard let mediaKey, !mediaKey.isEmpty else {
                loadedImage = nil
                return
            }
            if let cached = await ExerciseThumbnailLoader.shared.cachedImage(for: mediaKey) {
                loadedImage = cached
                return
            }
            loadedImage = await ExerciseThumbnailLoader.shared.image(for: mediaKey)
        }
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
