// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#Preview("3a. 训练底栏 · 单点图标 Toggle 圆钮 (已定稿)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .rest60s,
        initialKeyboardVisible: false
    )
}

#Preview("3b-Keyboard-A · 键盘底角同心匹配屏幕圆弧 (默认)") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .none,
        initialKeyboardVisible: true,
        keyboardBottomCornerStrategy: .concentricCornerMatch
    )
}

#Preview("3b-Keyboard-B · 键盘完全让出底部 SafeArea") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .none,
        initialKeyboardVisible: true,
        keyboardBottomCornerStrategy: .safeAreaYielded
    )
}
