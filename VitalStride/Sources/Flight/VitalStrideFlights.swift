import AIService
import DesignKit
import FlightKit
import MicroRSIKit
import SwiftUI

enum WorkoutFlight {
    static let sidebarSchemeC = FlightDescriptor(
        key: "workout.active.sidebar_scheme_c",
        title: String(localized: "flight.workout.sidebarSchemeC.title", comment: "Flight flag title"),
        summary: String(localized: "flight.workout.sidebarSchemeC.summary", comment: "Flight flag summary"),
        category: "Workout",
        defaultValue: false
    )

    static let focusModeDefault = FlightDescriptor(
        key: "workout.active.focus_mode_default",
        title: String(localized: "flight.workout.focusModeDefault.title", defaultValue: "Focus Mode Default", comment: "Flight flag title for default active workout focus mode"),
        summary: String(localized: "flight.workout.focusModeDefault.summary", defaultValue: "Start active workouts in Focus Now mode by default", comment: "Flight flag summary for default active workout focus mode"),
        category: "Workout",
        defaultValue: false
    )

    static let all: [FlightDescriptor] = [sidebarSchemeC, focusModeDefault]
}

enum JevArenaFlight {
    static let mlxTinyContender = FlightDescriptor(
        key: "ai.jev_arena.mlx_tiny_enabled",
        title: String(
            localized: "flight.jev_arena.mlx_tiny.title",
            defaultValue: "MLX Tiny Shadow Contender",
            comment: "Flight flag title for experimental MLX Tiny JevArena contender"
        ),
        summary: String(
            localized: "flight.jev_arena.mlx_tiny.summary",
            defaultValue: "Enable experimental on-device mlx_tiny contender inside 5-way JevArena shadow racing",
            comment: "Flight flag summary for experimental MLX Tiny JevArena contender"
        ),
        category: "JevArena",
        defaultValue: false
    )

    static let shadowRacing = FlightDescriptor(
        key: "ai.jev_arena.shadow_racing_enabled",
        title: String(
            localized: "flight.jev_arena.shadow_racing.title",
            defaultValue: "5-Way Shadow Racing",
            comment: "Flight flag title for JevArena shadow racing"
        ),
        summary: String(
            localized: "flight.jev_arena.shadow_racing.summary",
            defaultValue: "Run coreml, apple_fm, falcon_jev, and mlx_tiny concurrently behind rule primary",
            comment: "Flight flag summary for JevArena shadow racing"
        ),
        category: "JevArena",
        defaultValue: true
    )

    static let all: [FlightDescriptor] = [shadowRacing, mlxTinyContender]
}

struct JevArenaDebugSectionView: View {
    @Environment(\.theme) private var theme
    let coordinator: JevArenaCoordinator?
    let previewSnapshot: JevArenaDashboardSnapshot?

    @State private var snapshot: JevArenaDashboardSnapshot?

    init(
        coordinator: JevArenaCoordinator? = nil,
        previewSnapshot: JevArenaDashboardSnapshot? = nil
    ) {
        self.coordinator = coordinator
        self.previewSnapshot = previewSnapshot
    }

    var body: some View {
        let resolved = previewSnapshot ?? snapshot
        Section {
            if let resolved {
                HStack {
                    Text(
                        String(
                            localized: "flight.jev_arena.primary_label",
                            defaultValue: "Primary / Reference",
                            comment: "Primary and reference backend header in FlightDebugView arena dashboard"
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryForeground)
                    Spacer()
                    Text("\(resolved.primaryBackendID) → \(resolved.referenceBackendID)")
                        .font(.caption.weight(.semibold))
                        .monospaced()
                }

                HStack {
                    Text(
                        String(
                            localized: "flight.jev_arena.evaluations_label",
                            defaultValue: "Recorded Races",
                            comment: "Total JevArena race count label"
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryForeground)
                    Spacer()
                    Text("\(resolved.totalEvaluations)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }

                ForEach(resolved.contenders) { contender in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(contender.backendID)
                                .font(.subheadline.weight(.semibold))
                                .monospaced()
                            if contender.isPrimary {
                                Text(
                                    String(
                                        localized: "flight.jev_arena.primary_badge",
                                        defaultValue: "PRIMARY",
                                        comment: "Primary contender badge"
                                    )
                                )
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.primary.primary.opacity(0.14), in: Capsule())
                                .foregroundStyle(theme.primary.primary)
                            }
                            Spacer()
                            Text(formattedAgreement(contender.agreementRate))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(theme.foreground)
                        }

                        HStack(spacing: 10) {
                            Text(formattedLatency(contender.averageLatencyMs))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(theme.secondaryForeground)
                            Text("OK \(contender.successCount) · ERR \(contender.errorCount)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(theme.secondaryForeground)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("jev_arena_row_\(contender.backendID)")
                }
            } else {
                Text(
                    String(
                        localized: "flight.jev_arena.empty_summary",
                        defaultValue: "No JevArena races recorded yet.",
                        comment: "Empty state in FlightDebugView arena dashboard"
                    )
                )
                .font(.subheadline)
                .foregroundStyle(theme.secondaryForeground)
            }
        } header: {
            Text(
                String(
                    localized: "flight.jev_arena.section_title",
                    defaultValue: "JevArena 5-Way Reconciliation",
                    comment: "Section title for JevArena dashboard inside FlightDebugView"
                )
            )
        }
        .task {
            guard previewSnapshot == nil, let coordinator else { return }
            snapshot = await coordinator.dashboardSnapshot()
        }
    }

    private func formattedAgreement(_ rate: Double?) -> String {
        guard let rate, rate.isFinite else { return "—" }
        return "\(Int((rate * 100).rounded()))%"
    }

    private func formattedLatency(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return "— ms" }
        return String(format: "%.1f ms", ms)
    }
}

private struct FlightStoreKey: EnvironmentKey {
    static let defaultValue: FlightStore? = nil
}

extension EnvironmentValues {
    var flightStore: FlightStore? {
        get { self[FlightStoreKey.self] }
        set { self[FlightStoreKey.self] = newValue }
    }
}
