import SwiftUI

/// Settings → Bank alerts (ALERT1). iOS gives no app a way to read other apps' notifications; this
/// screen turns on the two App Intents the user's own Shortcuts automations call, and shows how to
/// set those up. The toggle is the only writer of `bankAlertsEnabled` (a user action).
@MainActor
struct BankAlertsView: View {
    @AppStorage(BankAlertService.enabledKey) private var enabled = false
    @State private var showPaste = false
    @State private var remembered = BankAlertService.rememberedAccountCount()

    var body: some View {
        Form {
            Section {
                Toggle("Add bank alerts to To review", isOn: $enabled)
                    .accessibilityIdentifier("bankAlerts.toggle")
            } footer: {
                Text(enabled
                     ? "On: alerts your automations pass to My Private Tally are added to To review for you to check."
                     : "Off: the automations add nothing and say so.")
                    .accessibilityIdentifier("bankAlerts.state")
            }

            Section {
                Text("iOS doesn't let any app read other apps' notifications. Instead, your iPhone's own "
                     + "Shortcuts automations hand a bank's message to My Private Tally. It is read on this "
                     + "iPhone, only the transaction is kept, and it waits in To review until you check it. "
                     + "Codes, balances and declined alerts add nothing.")
                    .font(.subheadline)
                    .accessibilityIdentifier("bankAlerts.why")
            }

            Section {
                step(1, "Open the Shortcuts app → Automation → New Automation (+) → Message.")
                step(2, "Under Message Contains, type a word your bank's texts always use, like \"purchase\" or \"transaction\". (Banks text from short numbers, so they often aren't in the Sender list.)")
                step(3, "Choose Run Immediately, then Next → New Blank Automation.")
                step(4, "Add the action \"Add Bank Alert to Review\" (My Private Tally).")
                step(5, "Tap Text. In the row above the keyboard, tap Shortcut Input.")
                step(6, "Tap Done. Repeat for each bank that texts you.")
                example("When it's set up, the action reads:", "Add [Shortcut Input] to To review")
                example("A text like this:", "Chase: You made a $12.50 transaction with BLUE BOTTLE on card ending in 1234.")
                example("…lands in To review as:", "$12.50 · Blue Bottle")
            } header: {
                Text("Texts from your bank")
            } footer: {
                Text("To check the action alone, tap Add Bank Alert in the Shortcuts app and paste a bank text. You should see \"Added … to To review.\"")
            }

            Section {
                step(1, "Open the Shortcuts app → Automation → New Automation (+) → Transaction.")
                step(2, "Under When I tap, pick your cards. Choose Run Immediately, then Next → New Blank Automation.")
                step(3, "Add the action \"Add Wallet Transaction to Review\" (My Private Tally).")
                step(4, "Tap Amount. In the row above the keyboard, tap Transaction (the card icon). Then tap that Transaction chip and pick Amount.")
                step(5, "Tap Merchant and do the same: Transaction → Merchant.")
                step(6, "Optional: tap the arrow on the action, and set Card or Pass the same way.")
                step(7, "Tap Done. Each Apple Pay tap in a shop now lands in To review.")
                example("When it's set up, the action reads:", "Add [Amount] at [Merchant] to To review")
                example("A tap like this:", "$18.40 at Sightglass Coffee, Apple Card")
                example("…lands in To review as:", "$18.40 · Sightglass Coffee")
            } header: {
                Text("Apple Pay and Wallet")
            } footer: {
                Text("Use Transaction (card icon), not Shortcut Input. If a \"Receive … from Nowhere\" block appears and Merchant is missing, clear the slot and pick Transaction instead. "
                     + "The ▶ button can't test this: it sends no purchase, so it asks for the amount. "
                     + "If you set up both texts and Wallet for one card, the second one says \"Looks like one you already have\" so you can discard it.")
            }

            Section {
                step(1, "Copy the alert's text (touch and hold it in Messages or Mail → Copy).")
                step(2, "Tap Paste a Bank Alert here or in To review. You see what will be added before adding it.")
                Button {
                    showPaste = true
                } label: {
                    Label("Paste a Bank Alert", systemImage: "doc.on.clipboard")
                }
                .accessibilityIdentifier("bankAlerts.paste")
            } header: {
                Text("Push and email alerts")
            }

            if remembered > 0 {
                Section {
                    Button("Forget Remembered Accounts", role: .destructive) {
                        BankAlertService.forgetAccounts()
                        remembered = BankAlertService.rememberedAccountCount()
                    }
                } footer: {
                    Text(remembered == 1 ? "1 card or sender is matched to an account you chose in To review."
                                         : "\(remembered) cards or senders are matched to accounts you chose in To review.")
                }
            }
        }
        .navigationTitle("Bank Alerts")
        .sheet(isPresented: $showPaste) { BankAlertPasteView() }
    }

    /// A worked example: a caption and the exact text the user should see. Words in `[brackets]` are
    /// Shortcuts variables and show in blue, the way the Shortcuts editor shows them.
    private func example(_ caption: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Self.styledExample(text))
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityElement(children: .combine)
    }

    /// "Add [Amount] at [Merchant]" → bracketed words bold and blue, brackets dropped.
    static func styledExample(_ text: String) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            result += AttributedString(String(rest[..<open]))
            var variable = AttributedString(String(rest[rest.index(after: open)..<close]))
            variable.foregroundColor = Theme.info
            variable.font = .subheadline.weight(.semibold)
            result += variable
            rest = rest[rest.index(after: close)...]
        }
        result += AttributedString(String(rest))
        return result
    }

    private func step(_ n: Int, _ text: String) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Text("\(n)").font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}
