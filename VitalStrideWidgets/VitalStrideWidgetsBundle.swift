import SwiftUI
import WidgetKit

@main
struct VitalStrideWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RestTimerLiveActivity()
        HydrationWidget()
    }
}
