import SwiftUI
import UIKit
import FinanceCore

/// NOTIFY1 Settings → Reminders. Off by default; turning it on asks iOS for permission. Every choice
/// is a device-only UserDefaults value written only by the user's action (`@AppStorage` setters); each
/// change rebuilds the pending reminders from the data (`ReminderService`).
@MainActor
struct RemindersSettingsView: View {
    @AppStorage(ReminderService.enabledKey) private var enabled = false
    @AppStorage(ReminderService.billsKey) private var bills = true
    @AppStorage(ReminderService.timeKey) private var minutes = ReminderSettings.defaultMinutes
    @AppStorage(ReminderService.dayBeforeKey) private var dayBefore = false
    @AppStorage(ReminderService.includeAutomaticKey) private var includeAutomatic = false
    @AppStorage(ReminderService.budgetsKey) private var budgets = true
    @AppStorage(ReminderService.reviewKey) private var review = false
    @State private var isAsking = false
    /// iOS said no (now or earlier in iOS Settings).
    @State private var deniedByIOS = false

    var body: some View {
        Form {
            Section {
                Toggle("Reminders", isOn: enabledBinding)
                    .disabled(isAsking)
                    .accessibilityIdentifier("reminders.enabled")
                if deniedByIOS {
                    Text("Notifications for My Private Tally are off in iOS Settings.")
                        .font(.footnote)
                        .accessibilityIdentifier("reminders.denied")
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .accessibilityIdentifier("reminders.openSettings")
                }
            } footer: {
                Text("Reminders are made on this iPhone from your own data — nothing is sent anywhere. "
                     + "With App Lock on they show no names or amounts. Sample data never sends reminders.")
            }

            if enabled {
                Section {
                    Toggle("Bills due", isOn: $bills)
                        .accessibilityIdentifier("reminders.bills")
                    if bills {
                        Toggle("Also the day before", isOn: $dayBefore)
                            .accessibilityIdentifier("reminders.dayBefore")
                        Toggle("Include automatic bills", isOn: $includeAutomatic)
                            .accessibilityIdentifier("reminders.includeAutomatic")
                    }
                    DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("reminders.time")
                } header: {
                    Text("Bills")
                } footer: {
                    Text("On the morning of the due day for recurring expenses set to Remind me. "
                         + "Automatic bills are recorded for you, so they're off unless you want them.")
                }

                Section {
                    Toggle("Budget heads-up", isOn: $budgets)
                        .accessibilityIdentifier("reminders.budgets")
                } footer: {
                    Text("Once when a budget passes 80 % in a month, and once when it is used up.")
                }

                Section {
                    Toggle("Waiting in To review", isOn: $review)
                        .accessibilityIdentifier("reminders.review")
                } footer: {
                    Text("At most once a day, at the time above, while items from bank alerts or imports are waiting.")
                }
            }
        }
        .navigationTitle("Reminders")
        .onChange(of: bills) { _, _ in ReminderService.shared.rebuildNow() }
        .onChange(of: minutes) { _, _ in ReminderService.shared.rebuildNow() }
        .onChange(of: dayBefore) { _, _ in ReminderService.shared.rebuildNow() }
        .onChange(of: includeAutomatic) { _, _ in ReminderService.shared.rebuildNow() }
        .onChange(of: budgets) { _, _ in ReminderService.shared.rebuildNow() }
        .onChange(of: review) { _, _ in ReminderService.shared.rebuildNow() }
        .task {
            if enabled { deniedByIOS = !(await ReminderService.shared.isAuthorized()) }
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { enabled },
            set: { on in
                if on {
                    isAsking = true
                    Task { @MainActor in
                        let granted = await ReminderService.shared.turnOn()
                        deniedByIOS = !granted
                        isAsking = false
                    }
                } else {
                    deniedByIOS = false
                    ReminderService.shared.turnOff()
                }
            }
        )
    }

    /// The chosen time as a Date today (only hour and minute matter).
    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                let settings = ReminderSettings(minutesAfterMidnight: minutes)
                let (h, m) = settings.timeOfDay
                return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
            }
        )
    }
}
