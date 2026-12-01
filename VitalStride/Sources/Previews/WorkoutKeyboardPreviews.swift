// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UIKit) && !os(macOS)
#Preview("5. 训练键盘 · 重量输入 (Working Set)") {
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
            onKeyPress: { _ in },
            onLeftAction: { _ in },
            onPresetReps: { _, _ in },
            onDone: {}
        )
        .frame(height: 300)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
}
#endif
