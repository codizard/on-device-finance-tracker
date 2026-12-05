import SwiftUI
import SwiftData
import FinanceCore

/// MERCH1 "Clean Names…" (Transactions → Select): the readable name `MerchantCleaner` proposes for
/// each selected row whose name looks like bank text, old → new, every row ticked; untick the ones to
/// keep. Change writes only the names of the ticked rows through `TransactionEditing.applyBatch`
/// (one save, all or nothing) and hands back the Undo offer. This file never writes a transaction
/// itself (verify.sh BULK1 check).
@MainActor
struct CleanNamesSheet: View {
    let records: [TransactionRecord]
    let onApplied: (BulkUndoOffer) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var proposals: [MerchantCleaner.Proposal] = []
    @State private var unticked: Set<UUID> = []
    @State private var failed = false

    private var chosen: [MerchantCleaner.Proposal] { proposals.filter { !unticked.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                if proposals.isEmpty {
                    Section {
                        Text("The selected names already look readable.")
                            .accessibilityIdentifier("cleanNames.none")
                    }
                } else {
                    Section {
                        ForEach(Array(proposals.enumerated()), id: \.element.id) { index, p in
                            Button {
                                if unticked.contains(p.id) { unticked.remove(p.id) } else { unticked.insert(p.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: unticked.contains(p.id) ? "circle" : "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(unticked.contains(p.id) ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.to).font(.body.weight(.semibold))
                                        Text(p.from).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(p.to), now \(p.from)")
                            .accessibilityAddTraits(unticked.contains(p.id) ? [] : .isSelected)
                            .accessibilityIdentifier("cleanNames.row.\(index)")
                        }
                    } header: {
                        Text(BulkWords.transactions(proposals.count))
                    } footer: {
                        Text("Only the names change. Untick a row to keep its name. You can undo right after.")
                    }
                }
            }
            .navigationTitle("Clean Names")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("cleanNames.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(chosen.isEmpty ? "Change" : "Change \(chosen.count)") { apply() }
                        .disabled(chosen.isEmpty)
                        .accessibilityIdentifier("cleanNames.apply")
                }
            }
            .alert("Nothing was changed", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The change couldn't be saved, so every transaction is as it was.")
            }
            .onAppear {
                if proposals.isEmpty { proposals = MerchantCleaner.proposals(for: records.map { $0.toDomain() }) }
            }
        }
    }

    private func apply() {
        let names = Dictionary(chosen.map { ($0.id, $0.to) }, uniquingKeysWith: { first, _ in first })
        let plan = BulkEdit.plan(.merchants(names), for: records.map { $0.toDomain() })
        guard !plan.rows.isEmpty else { dismiss(); return }
        do {
            let undo = try TransactionEditing.applyBatch(plan, records: records, in: modelContext)
            onApplied(BulkUndoOffer(undo: undo, message: BulkWords.done(plan.change, count: plan.rows.count)))
            dismiss()
        } catch {
            failed = true
        }
    }
}
