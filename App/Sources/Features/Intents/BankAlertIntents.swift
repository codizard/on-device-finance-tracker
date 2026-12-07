import AppIntents
import Foundation

/// ALERT1: "Add Bank Alert to Review". iOS doesn't let an app read other apps' notifications; the
/// user's own Shortcuts personal automation ("Message → when I get a message from <bank>") passes the
/// message text (Shortcut Input) here. Runs on this iPhone, in the app's process, without opening the
/// app; adds at most one transaction to To review (`BankAlertService`). The reply says only the amount
/// and merchant it added (or why nothing was added), so it shows no other data while the app is locked.
struct AddBankAlertIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Bank Alert to Review"
    static var description = IntentDescription(
        "Reads a bank alert's text on this iPhone and adds the transaction to To review in My Private Tally. Codes, balances and declined alerts add nothing. Turn it on in Settings → Bank alerts."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Text", description: "The alert's message text (Shortcut Input).",
               inputOptions: String.IntentInputOptions(multiline: true),
               requestValueDialog: IntentDialog("What does the alert say?"))
    var text: String

    @Parameter(title: "Sender", description: "Who sent it (optional): helps remember the account.")
    var sender: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to To review") {
            \.$sender
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = BankAlertService.receiveText(text, sender: sender) { try PersistenceController.shared }
        return .result(dialog: "\(message)")
    }
}

/// ALERT1: "Add Wallet Transaction to Review", for Shortcuts' Wallet "Transaction" automation (its
/// outputs: Merchant, Amount, Card or Pass, Name). Same rules as the bank alert intent.
struct AddWalletTransactionIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Wallet Transaction to Review"
    static var description = IntentDescription(
        "Adds an Apple Pay / Wallet transaction to To review in My Private Tally, on this iPhone. Turn it on in Settings → Bank alerts."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Merchant", description: "Shortcut Input → Merchant.")
    var merchant: String?

    @Parameter(title: "Amount", description: "Shortcut Input → Amount (for example $12.50).",
               requestValueDialog: IntentDialog("How much was it?"))
    var amount: String

    @Parameter(title: "Card or Pass", description: "Shortcut Input → Card or Pass (optional).")
    var card: String?

    @Parameter(title: "Name", description: "Shortcut Input → Name (optional).")
    var name: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$amount) at \(\.$merchant) to To review") {
            \.$card
            \.$name
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = BankAlertService.receiveWallet(merchant: merchant, amount: amount, card: card, name: name) {
            try PersistenceController.shared
        }
        return .result(dialog: "\(message)")
    }
}
