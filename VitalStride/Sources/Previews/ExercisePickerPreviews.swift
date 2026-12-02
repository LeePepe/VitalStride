// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels

#Preview("4a. 动作选择 · 单行四键默认态 + Filter 常驻展开") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        initialSideFilterExpanded: true,
        initialSearchExpanded: false,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .designThemePreview()
}

#Preview("4b. 动作选择 · 搜索展开态 (隐藏完成与新建)") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        initialSideFilterExpanded: false,
        initialSearchExpanded: true,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .preferredColorScheme(.dark)
    .designThemePreview()
}

#Preview("4c. 动作选择 · 单行四键 (Filter 收起态)") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        initialSideFilterExpanded: false,
        initialSearchExpanded: false,
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .designThemePreview()
}

#Preview("4d. 动作选择 · 带搜索词收起态 + 完成按钮恢复") {
    ExercisePickerView(
        initialSelectedPresetIDs: ["550e8400-e29b-41d4-a716-446655440001"],
        initialSideFilterExpanded: false,
        initialSearchExpanded: false,
        initialSearchText: "卧推",
        onConfirm: { _ in }
    )
    .modelContainer(ContentViewPreviewFixtures.makeSeededPickerContainer())
    .preferredColorScheme(.dark)
    .designThemePreview()
}
