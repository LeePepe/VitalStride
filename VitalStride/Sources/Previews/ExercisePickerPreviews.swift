// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#Preview("4a. 动作选择 · 底部 Glass 筛选圆钮 (默认收起态)") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        initialSideFilterExpanded: false,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .designThemePreview()
}

#Preview("4b. 动作选择 · 底部 Glass 水平双行筛选 (展开态)") {
    ExercisePickerView(
        initialSelectedPresetIDs: [],
        initialSideFilterExpanded: true,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .preferredColorScheme(.dark)
    .designThemePreview()
}
