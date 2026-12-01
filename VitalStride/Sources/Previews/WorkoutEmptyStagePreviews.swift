// swiftlint:disable no_hardcoded_chinese
import DesignKit
import SwiftData
import SwiftUI
import VitalModels
#Preview("3f. 空白训练起始页 · 极简居中提示 (已定稿)") {
    ActiveWorkoutView(source: .blank, emptyStageVariant: .v01MinimalCenteredHint)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}
