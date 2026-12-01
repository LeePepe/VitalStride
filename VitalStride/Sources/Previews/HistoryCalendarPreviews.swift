// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#Preview("2a. Tab 1 训练列表 · 混合数据 (Light)") {
    WorkoutListPreviewFixture(scenario: .mixed)
        .designThemePreview()
}

#Preview("2b. Tab 1 训练列表 · 混合数据 (Dark)") {
    WorkoutListPreviewFixture(scenario: .mixed)
        .preferredColorScheme(.dark)
        .designThemePreview()
}

// MARK: - Settings

#Preview("6. Tab 2 · 设置页 (Settings)") {
    ContentView(initialTab: .settings)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}
