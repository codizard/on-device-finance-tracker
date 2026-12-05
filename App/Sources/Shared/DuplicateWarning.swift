import SwiftUI
import FinanceCore

/// The "Already saved" wording, shared by the entry form, Mark paid (Dashboard, Recurring) and the
/// Log Expense shortcut so a possible double entry reads the same everywhere. It only informs.
enum DuplicateWarning {
    /// "Already saved on Oct 4" (the year too when it isn't this year).
    static func alreadySaved(_ duplicate: FinanceCore.Transaction, now: Date = Date(), calendar: Calendar = .current) -> String {
        let sameYear = calendar.isDate(duplicate.date, equalTo: now, toGranularity: .year)
        let style = sameYear ? Date.FormatStyle.dateTime.month(.abbreviated).day()
                             : Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        return "Already saved on \(duplicate.date.formatted(style))"
    }

    /// " in Sam's Visa": where to find it (it may be under another person's filter).
    static func accountSuffix(_ duplicate: FinanceCore.Transaction, accounts: [AccountRecord]) -> String {
        accounts.first { $0.id == duplicate.accountId }.map { " in \($0.name)" } ?? ""
    }

    /// "Already saved on Oct 1 in Checking." — the sentence before each place's own advice.
    static func sentence(_ duplicate: FinanceCore.Transaction, accounts: [AccountRecord], now: Date = Date()) -> String {
        alreadySaved(duplicate, now: now) + accountSuffix(duplicate, accounts: accounts) + "."
    }
}

/// The warning's look outside the form: the form's exclamation mark in the warning colour, then text.
struct DuplicateNoteLabel: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
