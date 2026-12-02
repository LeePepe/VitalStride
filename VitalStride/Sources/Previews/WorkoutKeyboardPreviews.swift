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
                cornerStrategy: .safeAreaYielded,
                onKeyPress: { _ in },
                onLeftAction: { _ in },
                onPresetReps: { _, _ in },
                onDone: {}
            )
            .frame(height: WorkoutNumericKeyboard.preferredHeight(.safeAreaYielded))
        }
        .ignoresSafeArea(edges: .bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }
}

#Preview("3b. 训练数字键盘 · 完全让出底部 SafeArea (已定稿)") {
    WorkoutKeyboardPreview()
}
#endif
