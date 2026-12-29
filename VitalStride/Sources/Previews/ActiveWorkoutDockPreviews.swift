// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#if DEBUG
#Preview("3a. 训练底栏 · 单点图标 Toggle 圆钮 (已定稿)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v02GlassCockpit,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: false
    )
}

#Preview("3b. 训练数字键盘 · 完全让出底部 SafeArea (已定稿)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v02GlassCockpit,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .none,
        initialKeyboardVisible: true,
        keyboardBottomCornerStrategy: .safeAreaYielded
    )
}
#endif
