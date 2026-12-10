import DesignKit
import MicroRSIKit
import SwiftData
import SwiftUI

/// Settings → Training →「AI 记住的偏好」drawer displaying active user instincts
/// from the local `.none` `"Instinct"` partition with explicit/observed source
/// badges and 1-tap forget (`resetAnchorDate` tombstone).
struct InstinctPreferencesDrawerView: View {
    @Environment(\.theme) private var theme
    @Environment(\.instinctLedgerStore) private var environmentStore
    @Environment(\.modelContext) private var modelContext

    @State private var records: [InstinctRecord] = []
    @State private var isLoading = true

    private let explicitStore: InstinctLedgerStore?
    private let previewRecords: [InstinctRecord]?

    init(
        store: InstinctLedgerStore? = nil,
        previewRecords: [InstinctRecord]? = nil
    ) {
        self.explicitStore = store
        self.previewRecords = previewRecords
    }

    private var resolvedStore: InstinctLedgerStore {
        explicitStore ?? environmentStore ?? InstinctLedgerStore(modelContainer: modelContext.container)
    }

    var body: some View {
        List {
            if isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(
                            String(
                                localized: "settings.instinct_preferences.loading",
                                defaultValue: "Loading saved preferences…",
                                comment: "Loading state in InstinctPreferencesDrawerView"
                            )
                        )
                        .font(TypeScale.body)
                        .foregroundStyle(theme.secondaryForeground)
                    }
                    .padding(.vertical, 8)
                }
            } else if records.isEmpty {
                Section {
                    ContentUnavailableView(
                        String(
                            localized: "settings.instinct_preferences.empty_title",
                            defaultValue: "No Saved AI Preferences",
                            comment: "Empty state title in InstinctPreferencesDrawerView"
                        ),
                        systemImage: "sparkles",
                        description: Text(
                            String(
                                localized: "settings.instinct_preferences.empty_message",
                                defaultValue: "Explicit training preferences and repeated exercise swaps will appear here. Stored locally on this device only.",
                                comment: "Empty state message in InstinctPreferencesDrawerView"
                            )
                        )
                    )
                    .padding(.vertical, 12)
                }
            } else {
                Section {
                    ForEach(records, id: \.id) { record in
                        InstinctPreferenceRow(record: record) {
                            forgetRecord(record)
                        }
                    }
                } header: {
                    Text(
                        String(
                            localized: "settings.instinct_preferences.section_active",
                            defaultValue: "Active Preferences",
                            comment: "Section header for active AI instinct preferences"
                        )
                    )
                } footer: {
                    Text(
                        String(
                            localized: "settings.instinct_preferences.footer_privacy",
                            defaultValue: "Preferences stay strictly on this device and are purged if Health permissions are revoked.",
                            comment: "Privacy footer for InstinctPreferencesDrawerView"
                        )
                    )
                }
            }
        }
        .navigationTitle(
            String(
                localized: "settings.instinct_preferences.title",
                defaultValue: "AI Remembered Preferences",
                comment: "Navigation title for InstinctPreferencesDrawerView"
            )
        )
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await loadRecords()
        }
    }

    private func loadRecords() async {
        if let previewRecords {
            records = previewRecords
            isLoading = false
            return
        }
        let active = await resolvedStore.activeInstincts(now: Date())
        records = active.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                return lhs.source == .userExplicit
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        isLoading = false
    }

    private func forgetRecord(_ record: InstinctRecord) {
        if previewRecords != nil {
            records.removeAll { $0.id == record.id }
            return
        }
        Task {
            _ = await resolvedStore.forget(id: record.id, now: Date())
            await loadRecords()
        }
    }
}

private struct InstinctPreferenceRow: View {
    @Environment(\.theme) private var theme
    let record: InstinctRecord
    let onForget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.statement)
                    .font(TypeScale.body.weight(.semibold))
                    .foregroundStyle(theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                sourceBadge
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }

            HStack(spacing: 12) {
                if let expiresAt = record.expiresAt {
                    Text(
                        String(
                            localized: "settings.instinct_preferences.expires_label",
                            defaultValue: "Expires \(expiresAt, format: .dateTime.month().day())",
                            comment: "Expiry date label for temporary instinct preference"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(theme.secondaryForeground)
                } else {
                    Text(
                        String(
                            localized: "settings.instinct_preferences.confidence_label",
                            defaultValue: "Confidence \(Int((record.confidence * 100).rounded()))%",
                            comment: "Confidence percentage label for instinct preference"
                        )
                    )
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.secondaryForeground)
                }

                Spacer(minLength: 8)

                Button(role: .destructive, action: onForget) {
                    Label(
                        String(
                            localized: "instinct.undo.forget_habit",
                            defaultValue: "Forget Habit",
                            comment: "Tier-2 undo button to permanently forget an AI instinct"
                        ),
                        systemImage: "trash"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .frame(minHeight: 36)
                .accessibilityIdentifier("instinct_forget_\(record.id)")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private var sourceBadge: some View {
        let isExplicit = record.source == .userExplicit
        let label = isExplicit
            ? String(
                localized: "instinct.source.explicit",
                defaultValue: "Explicit",
                comment: "Badge for user-explicit AI preference"
            )
            : String(
                localized: "instinct.source.observed",
                defaultValue: "Observed",
                comment: "Badge for implicitly observed AI preference"
            )
        return Text(label)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(isExplicit ? theme.primary.primary : theme.secondaryForeground)
            .background(
                (isExplicit ? theme.primary.primary : theme.secondaryForeground).opacity(0.14),
                in: Capsule()
            )
    }
}

#Preview("Instinct Preferences — Populated") {
    let now = Date()
    NavigationStack {
        InstinctPreferencesDrawerView(
            previewRecords: [
                InstinctRecord(
                    id: "explicit.shoulder-guard",
                    conflictKey: "injury.shoulder",
                    statement: "Avoid heavy overhead press during recovery",
                    source: .userExplicit,
                    status: .active,
                    confidence: 1.0,
                    createdAt: now.addingTimeInterval(-86_400 * 3),
                    updatedAt: now.addingTimeInterval(-3600),
                    expiresAt: now.addingTimeInterval(86_400 * 14)
                ),
                InstinctRecord(
                    id: "swap.barbell-bench.to.dumbbell-bench",
                    conflictKey: "swap.barbell-bench",
                    statement: "Prefer dumbbell bench over barbell bench",
                    source: .implicitObserved,
                    status: .active,
                    confidence: 0.75,
                    createdAt: now.addingTimeInterval(-86_400 * 10),
                    updatedAt: now.addingTimeInterval(-7200)
                ),
            ]
        )
    }
    .designThemePreview()
}
