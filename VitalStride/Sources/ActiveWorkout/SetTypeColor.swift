import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Solid system surfaces used by the workout content layer. Keep these separate
/// from Liquid Glass and DesignKit theme tokens so the logging surface follows
/// the platform appearance in both light and dark mode.
#if canImport(UIKit)
let workoutSecondaryGroupedBackground = Color(uiColor: .secondarySystemGroupedBackground)
let workoutTertiaryFill = Color(uiColor: .tertiarySystemFill)
let workoutSeparator = Color(uiColor: .separator)
#elseif canImport(AppKit)
import AppKit
let workoutSecondaryGroupedBackground = Color(nsColor: .underPageBackgroundColor)
let workoutTertiaryFill = Color(nsColor: .controlBackgroundColor)
let workoutSeparator = Color(nsColor: .separatorColor)
#endif
