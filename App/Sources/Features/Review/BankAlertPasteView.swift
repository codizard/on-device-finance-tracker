import SwiftUI
import SwiftData
import FinanceCore

/// ALERT1 "Paste a bank alert": for push / email alerts no automation can hand over. The text is read
/// with the same parser as the automations and what will be added is shown BEFORE adding. The text
/// lives only in this sheet's memory; only the added transaction (in To review) is kept.
/// Works whether or not the automations are turned on (the user adds it by hand).
@MainActor
struct BankAlertPasteView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var text: String = LaunchOptions.bankAlertText ?? ""
    /// The result line after Add (the sheet then closes).
    @State private var result: String?

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PasteButton(payloadType: String.self) { strings in
                        guard let first = strings.first else { return }
                        Task { @MainActor in text = first }
                    }
                    .accessibilityIdentifier("bankAlertPaste.paste")
                    TextField("Or type the alert text", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("bankAlertPaste.text")
                } footer: {
                    Text("Copy the alert from the notification, Messages or Mail, then paste it here. "
                         + "It is read on this iPhone; the text itself isn't kept.")
                }
                previewSection
                if let result {
                    Section {
                        Text(result).accessibilityIdentifier("bankAlertPaste.result")
                    }
                }
            }
            .navigationTitle("Paste a Bank Alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var preview: BankAlertService.Preview? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return BankAlertService.preview(text: trimmed, sender: nil, source: .paste, now: Date(),
                                        context: modelContext, defaults: .standard)
    }

    @ViewBuilder
    private var previewSection: some View {
        if let preview {
            switch preview {
            case .add(let plan):
                Section("Will be added to To review") {
                    LabeledContent("Amount") {
                        SignedAmountText(amount: plan.alert.amount, type: plan.alert.type, currencyCode: currencyCode)
                    }
                    .accessibilityIdentifier("bankAlertPaste.amount")
                    if !plan.alert.merchant.isEmpty {
                        LabeledContent(plan.alert.type == .income ? "From" : "Merchant", value: plan.alert.merchant)
                            .accessibilityIdentifier("bankAlertPaste.merchant")
                    }
                    LabeledContent("Account", value: plan.accountName)
                    LabeledContent("Category", value: plan.categoryName ?? "Uncategorized")
                    LabeledContent("Date", value: plan.alert.date.formatted(date: .abbreviated, time: .omitted))
                    ForEach(BankAlertNotes.lines(accountGuessed: plan.accountGuessed, lastFour: plan.alert.lastFour,
                                                 possibleTransfer: plan.alert.possibleTransfer), id: \.self) { line in
                        DuplicateNoteLabel(text: line)
                    }
                    if plan.duplicate != nil {
                        DuplicateNoteLabel(text: BankAlertNotes.looksLikeOne)
                            .accessibilityIdentifier("bankAlertPaste.duplicate")
                    }
                    Button {
                        add(plan)
                    } label: {
                        Label("Add to To review", systemImage: "tray.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .prominentButton()
                    .accessibilityIdentifier("bankAlertPaste.add")
                }
            case .alreadyAdded:
                Section { Text("This alert was already added.").accessibilityIdentifier("bankAlertPaste.nothing") }
            case .noAccount:
                Section { Text("Add an account first.").accessibilityIdentifier("bankAlertPaste.nothing") }
            case .notATransaction(let reason):
                Section {
                    Text(reason == .noAmount ? "No amount found — nothing to add."
                                             : "Not a transaction — nothing to add.")
                        .accessibilityIdentifier("bankAlertPaste.nothing")
                }
            }
        }
    }

    private func add(_ plan: BankAlertService.Plan) {
        let line = BankAlertService.commit(plan, context: modelContext, defaults: .standard)
        if line.hasPrefix("Added") {
            dismiss()
        } else {
            result = line
        }
    }
}

/// The review card's / paste preview's notes for an alert, one wording everywhere.
enum BankAlertNotes {
    static let looksLikeOne = "Looks like one you already have. Discard it if it's the same."

    static func lines(accountGuessed: Bool, lastFour: String?, possibleTransfer: Bool) -> [String] {
        var out: [String] = []
        if accountGuessed {
            out.append(lastFour.map { "No account matched …\($0). Check the account." } ?? "Check the account.")
        }
        if possibleTransfer { out.append("Might be a transfer or card payment. Edit it if so.") }
        return out
    }
}
