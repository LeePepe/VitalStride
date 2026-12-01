// swiftlint:disable no_hardcoded_chinese
// MY-1269: Chinese string values are the xcstrings *source keys* that get
// resolved through Localizable.xcstrings via String(localized:) — that is the
// intended flow, not a hardcoded literal. Rule stays silenced at file scope
// until we migrate to ASCII key IDs (tracked in the follow-up i18n sub-issue).
import DesignKit
import SwiftUI
import TelemetryKit
import VitalModels

enum AppTab: Hashable {
    // swiftlint:disable:next identifier_name
    case overview, workout, data, ai, settings
}

@Observable
final class AppNavigation {
    var selectedTab = AppTab.overview
    /// Set by `CrashRecoveryModifier` when the user chooses "恢复训练".
    /// `WorkoutListView` observes this, opens `ActiveWorkoutView` in resume
    /// mode, and clears it back to `nil`.
    var crashRecoveryResume: Workout?
    var showWorkoutLoadProgression = false
    var showStepsBodySettings = false

    init(selectedTab: AppTab = .overview) {
        self.selectedTab = selectedTab
    }
}

struct ContentView: View {
    static let visibleTabs: [AppTab] = [.overview, .workout, .settings]

    @State private var navigation: AppNavigation
    @State private var showingStartOptions = false
    @State private var showingActiveWorkout = false
    @State private var pendingSource: WorkoutStartSource?

    init(initialTab: AppTab = .overview) {
        self._navigation = State(initialValue: AppNavigation(selectedTab: initialTab))
    }

    private func bottomNavigationBar(selectedTab: Binding<AppTab>) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                bottomTabButton(
                    title: String(localized: "今日总结", comment: "Overview tab title"),
                    systemImage: "sparkles.rectangle.stack.fill",
                    tab: .overview,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "历史", comment: "History tab title"),
                    systemImage: "calendar.badge.clock",
                    tab: .workout,
                    selection: selectedTab
                )
                bottomTabButton(
                    title: String(localized: "设置", comment: "Settings tab title"),
                    systemImage: "gearshape.fill",
                    tab: .settings,
                    selection: selectedTab
                )
            }
            .padding(5)
            .background(Color.clear.glassEffect(.regular, in: Capsule()))
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
            .accessibilityIdentifier("content_bottom_tab_bar")

            Spacer(minLength: 0)

            if selectedTab.wrappedValue == .overview || selectedTab.wrappedValue == .workout {
                Button {
                    showingStartOptions = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.bold))
                        .frame(width: 48, height: 48)
                        .foregroundStyle(Color.primary)
                        .background(Color.clear.glassEffect(.regular, in: Circle()))
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "开始训练", comment: "Start workout"))
                .accessibilityIdentifier("content_start_workout_orb")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.clear)
    }

    private func bottomTabButton(
        title: String,
        systemImage: String,
        tab: AppTab,
        selection: Binding<AppTab>
    ) -> some View {
        Button {
            selection.wrappedValue = tab
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .frame(minWidth: 76, minHeight: 40, maxHeight: 40)
                .foregroundStyle(selection.wrappedValue == tab ? Color.accentColor : Color.secondary)
                .background(
                    selection.wrappedValue == tab
                        ? Color.accentColor.opacity(0.12)
                        : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selection.wrappedValue == tab
                            ? String(localized: "已选择", comment: "Selected tab")
                            : "")
    }

    var body: some View {
        @Bindable var nav = navigation
        Group {
            switch nav.selectedTab {
            case .overview:
                OverviewView()
            case .workout, .data, .ai:
                WorkoutListView()
            case .settings:
                SettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomNavigationBar(selectedTab: $nav.selectedTab)
        }
        .environment(navigation)
        .detectsCrashRecovery(navigation: navigation)
        .onChange(of: nav.selectedTab) { _, newTab in
            TelemetryService.shared.trackNonisolated(
                .tabSwitched(tab: TelemetryHelpers.tabIdentifier(newTab))
            )
        }
        .sheet(isPresented: $showingStartOptions, onDismiss: {
            if pendingSource != nil { showingActiveWorkout = true }
        }) {
            StartWorkoutView { source in
                pendingSource = source
                showingStartOptions = false
            }
        }
        #if canImport(UIKit) && !os(macOS)
        .fullScreenCover(isPresented: $showingActiveWorkout, onDismiss: {
            pendingSource = nil
        }) {
            ActiveWorkoutView(source: pendingSource ?? .blank)
        }
        #else
        .sheet(isPresented: $showingActiveWorkout, onDismiss: {
            pendingSource = nil
        }) {
            ActiveWorkoutView(source: pendingSource ?? .blank)
        }
        #endif
    }
}

#Preview("VitalStride · 三 Tab 完整体验") {
    ContentView()
        .environment(\.workoutListSnapshotMode, .populated)
        .environment(\.workoutListSnapshotRecords, ContentViewPreviewFixtures.sampleHealthKitWorkouts)
        .modelContainer(ContentViewPreviewFixtures.makeSeededAppContainer())
        .designThemePreview()
}
