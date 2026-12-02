// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UIKit) && !os(macOS)
private struct WorkoutKeyboardPreview: View {
    let cornerStrategy: KeyboardBottomCornerStrategy

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            WorkoutNumericKeyboardContentView(
                field: .weight,
                setType: .working,
                exercise: nil,
                recentWeightKg: 40,
                suggestedWeightKg: 42.5,
                suggestedReps: 8,
                theme: Theme(seed: .teal, neutral: .slate, isDark: false),
                cornerStrategy: cornerStrategy,
                onKeyPress: { _ in },
                onLeftAction: { _ in },
                onPresetReps: { _, _ in },
                onDone: {}
            )
            .frame(height: cornerStrategy.preferredHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }
}

#Preview("3b-Keyboard-A · 键盘底角同心匹配屏幕圆弧 (默认)") {
    WorkoutKeyboardPreview(cornerStrategy: .concentricCornerMatch)
}

#Preview("3b-Keyboard-B · 键盘完全让出底部 SafeArea") {
    WorkoutKeyboardPreview(cornerStrategy: .safeAreaYielded)
}
#endif
