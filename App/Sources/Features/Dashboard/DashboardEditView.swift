import SwiftUI
import FinanceCore

/// Where the Dashboard layout is stored (docs/requirements/THEMES_AND_DASHBOARD.md §6).
enum DashboardLayoutStore {
    /// UserDefaults key (pinned, GR-9): JSON `[{"id":…,"shown":…}]`, absent = default layout. A
    /// display preference of this device: not in backups or CSV. Written only when the user edits
    /// the layout — reading never writes it back (DASH-11), so a value this build can't read stays
    /// as it is until the user chooses.
    static let key = "dashboardLayout"
}

/// "Edit Dashboard" (DASH-2…5, 12): one Show toggle per card in the current order, drag handles
/// (the list is always in edit mode), VoiceOver / Switch Control "Move up" / "Move down", and Reset
/// to Default. `review` is a fixed, explained row. Changes apply at once; Done only closes.
/// One layout for the household: the person filter is not part of it (DASH-9).
struct DashboardEditView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DashboardLayoutStore.key) private var layoutJSON: String?
    @State private var isConfirmingReset = false

    private var layout: DashboardLayout { DashboardLayout.decode(layoutJSON) }

    /// The only place the layout is written: a user action in this sheet.
    private func edit(_ change: (inout DashboardLayout) -> Void) {
        let current = layout
        var updated = current
        change(&updated)
        guard updated != current else { return }   // nothing changed: nothing written
        layoutJSON = updated.encoded()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "pin.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        cardLabel(.review)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("To review, always shown when something needs a check, always first")
                    .accessibilityIdentifier("dashboardEdit.fixed.review")
                } footer: {
                    Text("The review card can't be hidden and is always first.")
                }

                Section {
                    ForEach(layout.movableCards, id: \.self) { card in
                        Toggle(isOn: Binding(get: { layout.isShown(card) },
                                             set: { shown in edit { $0.setShown(card, shown) } })) {
                            cardLabel(card)
                        }
                        .accessibilityIdentifier("dashboardEdit.toggle.\(card.rawValue)")
                        .accessibilityActions {
                            ForEach(layout.accessibilityMoves(for: card), id: \.name) { action in
                                Button(action.name) { edit { $0.move(card, by: action.offset) } }
                            }
                        }
                    }
                    .onMove { source, destination in
                        edit { $0.move(fromOffsets: source, toOffset: destination) }
                    }
                } header: {
                    Text("Show")
                } footer: {
                    Text("Drag to change the order. Changes apply at once.")
                }

                Section {
                    Button("Reset to Default", role: .destructive) { isConfirmingReset = true }
                        .accessibilityIdentifier("dashboardEdit.reset")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("dashboardEdit.done")
                }
            }
            .confirmationDialog("Show the default cards in the default order?", isPresented: $isConfirmingReset,
                                titleVisibility: .visible) {
                Button("Reset to Default", role: .destructive) { edit { $0.resetToDefault() } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// Plain name, and when the card shows by itself (a caption) for conditional cards.
    private func cardLabel(_ card: DashboardCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(card.displayName)
            if let caption = card.editorCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    DashboardEditView()
}
