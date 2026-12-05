import Foundation

/// Balance updates (Accounts & net worth A2, docs/requirements/ACCOUNTS_NET_WORTH.md §5.2, §7.3):
/// the pure rules behind the Update Balances sheet. Pure; writes nothing.
public enum BalanceUpdate {
    /// What the user types is a "What you owe" amount for a credit card or a loan (§7.3, A3 §5.4) and
    /// the balance itself (or a property's estimate) for every other type. The stored balance is −owe EXACTLY (ACC-37, N7): owing 803.10 is stored
    /// −803.10, and a typed negative is a credit — owing −25.00 is stored +25.00 (never −abs(owe)).
    public static func storedBalance(typed: Decimal, type: AccountType) -> Decimal {
        asksWhatYouOwe(type) ? -typed : typed
    }

    /// The field asks "What you owe" (a card, a loan) rather than "Balance" (§7.3, §5.4). A loan's
    /// amount is NOT forced ≤ 0 owed (an overpaid loan exists, N7): any sign, stored −owe exactly.
    public static func asksWhatYouOwe(_ type: AccountType) -> Bool { type == .creditCard || type == .loan }

    /// A property's "Estimated value" is ≥ 0 (§5.2 rule 4, like values); no other balance has a sign rule.
    public static func allowsNegative(_ type: AccountType) -> Bool { type != .property && type != .investment }

    /// The field's title in the Update sheet and the new-account editor (§7.3, §5.4).
    public static func fieldTitle(_ type: AccountType) -> String {
        switch type {
        case .investment: return "Value"
        case .property: return "Estimated value"
        case .creditCard, .loan: return "What you owe"
        case .checking, .savings, .cash, .other: return "Balance"
        }
    }

    /// The label of the part of a change between two updates that logged transactions don't explain
    /// (§5.3; A3 review: a loan's is "Not in your transactions" too — never "Interest and other +$X",
    /// which read as more debt). Investment values keep "Other" (PORT-12).
    public static func otherChangeLabel(_ type: AccountType) -> String {
        switch type {
        case .investment: return "Other"
        case .property: return "Change in value"
        case .checking, .savings, .creditCard, .cash, .other, .loan: return "Not in your transactions"
        }
    }

    /// The footer under an account's Balance updates list (§5.3).
    public static func historyFooter(_ type: AccountType) -> String {
        switch type {
        case .loan:
            return "Interest, escrow and fees the app doesn't see. Payments you log as transfers to this loan are under Logged."
        case .property:
            return "Your estimates; the app doesn't look up prices."
        case .checking, .savings, .creditCard, .cash, .other, .investment:
            return "Differences are transactions the app doesn't have (or amounts that differ). Nothing is added for them."
        }
    }

    /// A loan's change in words (A3 review: never "Up" for less debt): "Paid down $710.00 since Oct 1"
    /// / "Owe $1,200.00 more since …" / "No change since …". `change` = balance change (up = less owed).
    /// The chart's change line, the history rows and VoiceOver all use it.
    public static func loanChangeText(_ change: Decimal, since: String, money: (Decimal) -> String) -> String {
        if change == 0 { return "No change since \(since)" }
        return change > 0 ? "Paid down \(money(change)) since \(since)" : "Owe \(money(-change)) more since \(since)"
    }

    /// The difference between a typed update and the app's balance, in words (A2 polish): for a card
    /// in what-you-owe terms — "You owe $1,245.58 less than the app shows" / "… more …" (a "+$1,245.58"
    /// read as owing more) — for every other type "Not in your transactions: −$42.10". `difference` =
    /// stored balance − the app's balance; `money` formats an amount ≥ 0, `signed` a signed one.
    /// `than` ends the card sentence: "the app shows" (the sheet) / "the app showed" (the history).
    public static func differenceText(_ difference: Decimal, type: AccountType, than: String = "the app shows",
                                      money: (Decimal) -> String, signed: (Decimal) -> String) -> String {
        if difference == 0 { return type == .property ? "Matches the app." : "Matches your transactions." }
        if type == .property { return "Change in value: \(signed(difference))" }
        guard asksWhatYouOwe(type) else { return "Not in your transactions: \(signed(difference))" }
        // A higher balance (towards +) means less is owed.
        return difference > 0 ? "You owe \(money(difference)) less than \(than)"
            : "You owe \(money(-difference)) more than \(than)"
    }

    /// A card's change between two updates in owe terms: "Owe $710.00 less since Oct 1" / "Owe $X
    /// more since …" / "No change since …" (`change` = balance change; up = less owed).
    public static func oweChangeText(_ change: Decimal, since: String, money: (Decimal) -> String) -> String {
        if change == 0 { return "No change since \(since)" }
        return change > 0 ? "Owe \(money(change)) less since \(since)" : "Owe \(money(-change)) more since \(since)"
    }

    /// The number the field speaks of for a stored balance: what is owed for a card (−balance), the
    /// balance for every other type. Inverse of `storedBalance`.
    public static func typedEquivalent(of balance: Decimal, type: AccountType) -> Decimal {
        asksWhatYouOwe(type) ? -balance : balance
    }
}

/// What one row of the Update Values / Update Balances sheet shows above its field (§7.3, ACC-13):
/// the app's balance for the chosen day, the account's latest point of its own family and the point
/// of that day a Save would replace. Built from the same `Balances` / `ValueHistory` rules as every
/// screen. Display only.
public struct UpdateRowFacts: Hashable, Sendable {
    public var family: ValuationFamily
    /// The balance the app has for the end of the chosen day (`Balances` as of that day: the latest
    /// point of the account's family on or before it + the transactions after the point's day).
    public var appBalance: Decimal
    /// The account's latest point of its own family (any day): "Last: $X on Oct 1".
    public var last: Valuation?
    /// The point of the account's family on the chosen day: a Save updates it in place ("Replaces $X
    /// you entered for Oct 22"). A point of the other family that day is never it (ACC-GR-16).
    public var replaces: Valuation?

    /// "Not in your transactions: −$42.10" for a typed balance (balance family only): the typed
    /// balance − the app's balance for that day. Nil for a value, and when the Save replaces that
    /// day's update (then the replace line says it).
    public func difference(storedBalance: Decimal) -> Decimal? {
        guard family == .balance, replaces == nil else { return nil }
        return Valuation.normalize(storedBalance) - appBalance
    }

    public static func make(account: Account, transactions: [Transaction], valuations: [Valuation], day: Date,
                            calendar: Calendar) -> UpdateRowFacts {
        let family = account.valuationFamily
        let start = calendar.startOfDay(for: day)
        let endOfDay = (calendar.date(byAdding: .day, value: 1, to: start) ?? start).addingTimeInterval(-0.001)
        let app = Balances.balance(of: account, transactions: transactions, valuations: valuations,
                                   calendar: calendar, asOf: endOfDay)
        let last = ValueHistory.anchor(accountId: account.id, family: family, valuations: valuations, asOf: nil,
                                       calendar: calendar)?.valuation
        let replaces = ValueHistory.existing(accountId: account.id, family: family, day: day, valuations: valuations,
                                             calendar: calendar)
        return UpdateRowFacts(family: family, appBalance: app, last: last, replaces: replaces)
    }
}

/// The account editor's opening-balance field (A3 review): for a card or a loan it asks "What you
/// owed at the start" as a POSITIVE number and stores −value (no "enter as a negative number"). An
/// existing account's stored opening balance is shown in those terms and is written back only when
/// the user changed the field — so a type change alone never flips its sign, and an untouched field
/// keeps the stored number exactly. Pure; the editor holds one of these.
public struct OpeningBalanceEntry: Hashable, Sendable {
    /// The stored opening balance of the account being edited (nil for a new account).
    public var stored: Decimal?
    /// What the user typed, in the field's terms at the time.
    public var typed: Decimal?
    public var edited = false

    public init(stored: Decimal?) { self.stored = stored }

    /// "What you owed at the start" (card, loan) instead of "Opening balance".
    public static func asksWhatYouOwed(_ type: AccountType) -> Bool { BalanceUpdate.asksWhatYouOwe(type) }

    /// The number the field shows for `type`.
    public func shown(for type: AccountType) -> Decimal? {
        if edited { return typed }
        return stored.map { Self.asksWhatYouOwed(type) ? -$0 : $0 }
    }

    /// The field changed (a write of the same number — a field writing its text back — is no edit).
    public mutating func set(_ value: Decimal?, for type: AccountType) {
        guard value != shown(for: type) else { return }
        typed = value
        edited = true
    }

    /// The opening balance to store for `type`: the stored one exactly while untouched.
    public func value(for type: AccountType) -> Decimal {
        guard edited else { return stored ?? 0 }
        let v = typed ?? 0
        return Self.asksWhatYouOwed(type) ? -v : v
    }
}
