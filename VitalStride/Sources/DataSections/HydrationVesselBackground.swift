import DesignKit
import SwiftUI

/// Minimalist liquid-level vessel background (Direction A):
/// Renders a calm rising water fill anchored to the bottom of its container,
/// an optional subtle meniscus highlight, and an optional dashed preview line
/// showing the projected fill ratio after adding the pending cup volume.
struct HydrationVesselBackground: View {
    let fillRatio: Double
    var previewFillRatio: Double?
    var waterColor: Color
    var surfaceColor: Color
    var cornerRadius: CGFloat = Radius.card

    private var clampedFill: Double {
        guard fillRatio.isFinite else { return 0 }
        return min(1, max(0, fillRatio))
    }

    private var clampedPreview: Double? {
        guard let previewFillRatio, previewFillRatio.isFinite else { return nil }
        let clamped = min(1, max(0, previewFillRatio))
        return clamped > clampedFill + 0.005 ? clamped : nil
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let fillHeight = height * clampedFill

            ZStack(alignment: .bottom) {
                surfaceColor

                if let preview = clampedPreview {
                    let previewHeight = height * preview
                    let previewTopY = max(1, height - previewHeight)

                    Rectangle()
                        .fill(waterColor.opacity(0.08))
                        .frame(width: width, height: previewHeight)

                    HydrationDashedLevelLine()
                        .stroke(
                            waterColor.opacity(0.55),
                            style: StrokeStyle(lineWidth: 1.25, dash: [5, 4])
                        )
                        .frame(width: width, height: 1.5)
                        .position(x: width / 2, y: previewTopY)
                }

                if clampedFill > 0.001 {
                    LinearGradient(
                        colors: [
                            waterColor.opacity(0.26),
                            waterColor.opacity(0.14),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: width, height: fillHeight)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(waterColor.opacity(0.45))
                            .frame(height: 1.5)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.84), value: clampedFill)
        .animation(.easeOut(duration: 0.2), value: clampedPreview)
        .accessibilityHidden(true)
    }
}

private struct HydrationDashedLevelLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

#Preview("HydrationVesselBackground — Light") {
    HydrationVesselBackground(
        fillRatio: 0.55,
        previewFillRatio: 0.68,
        waterColor: Theme(seed: .ocean, neutral: .slate, isDark: false).accent,
        surfaceColor: Theme(seed: .ocean, neutral: .slate, isDark: false).surface
    )
    .frame(height: 180)
    .padding()
    .designThemePreview(seed: .ocean, neutral: .slate)
}

#Preview("HydrationVesselBackground — Dark") {
    HydrationVesselBackground(
        fillRatio: 0.72,
        previewFillRatio: 0.85,
        waterColor: Theme(seed: .ocean, neutral: .slate, isDark: true).accent,
        surfaceColor: Theme(seed: .ocean, neutral: .slate, isDark: true).surface
    )
    .frame(height: 180)
    .padding()
    .designThemePreview(seed: .ocean, neutral: .slate)
    .preferredColorScheme(.dark)
}
