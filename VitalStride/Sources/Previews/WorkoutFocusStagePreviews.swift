// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels

#Preview("Focus V01 · 剪影奔跑小猫贴图 · 可切换 92/136/172") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v01MinimalGiantChrono)
}

#Preview("Focus V02 · 像素奔跑橘猫贴图 · 可切换 92/136/172") {
    ActiveWorkoutPreview(largeMode: true, initialFocusVariant: .v02DualGlassCockpit)
}

#Preview("Focus Rest · 小猫休息趴卧贴图 · 2 FPS 呼吸") {
    ActiveWorkoutPreview(
        largeMode: true,
        initialFocusVariant: .v01MinimalGiantChrono,
        initialSimulationAction: .rest60s
    )
}
