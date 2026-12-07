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
                step(1, "Open the Shortcuts app → Automation → New Automation (+).")
                step(2, "Choose Message. Under Sender, pick your bank's number or contact; or under Message Contains, type a word its alerts use (like \"purchase\").")
                step(3, "Choose Run Immediately, then Next → New Blank Automation.")
                step(4, "Add the action \"Add Bank Alert to Review\" (My Private Tally). Tap Text and choose Shortcut Input.")
                step(5, "Tap Done. Repeat for each bank that texts you.")
            } header: {
                Text("Texts from your bank")
            }

            Section {
                step(1, "Shortcuts → Automation → New Automation (+) → Wallet.")
                step(2, "Pick your cards, choose Run Immediately, then Next → New Blank Automation.")
                step(3, "Add \"Add Wallet Transaction to Review\". Set Merchant, Amount and Card or Pass to the matching Shortcut Input values.")
                step(4, "Tap Done. Each Apple Pay purchase now lands in To review.")
            } header: {
                Text("Apple Pay and Wallet")
            } footer: {
                Text("If you set up both for one card, the second one says \"Looks like one you already have\" so you can discard it.")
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
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPaste) { BankAlertPasteView() }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Text("\(n)").font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}
