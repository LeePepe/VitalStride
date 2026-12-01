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

#Preview("3b. 训练底栏 · 键盘上方双层独立悬浮") {
    ActiveWorkoutPreview(
        largeMode: false,
        initialVariant: .v01CleanStream,
        dockToggleVariant: .v01SingleIconOrbToggle,
        initialSimulationAction: .none,
        initialKeyboardVisible: true
    )
}
