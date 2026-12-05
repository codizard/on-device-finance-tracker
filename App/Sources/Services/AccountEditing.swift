import Foundation
import SwiftData
import FinanceCore

/// What the account editor writes (moved out of the view so the real edit path is tested,
/// Guardrails review P1). Never deletes or changes recorded values (PORT-GR-14); writes a kind only
/// when the user picked one or for a new account of a type with kinds (PORT-GR-9); writes the type
/// only when the Type picker changed it and the institution only when its field was edited (A3,
/// ACC-GR-10).
enum AccountEditing {
    struct Form {
        var name: String
        var type: AccountType
        var openingBalance: Decimal
        var isArchived: Bool
        var owner: AccountOwner
        /// The kind the user picked; nil = not picked in this session (the stored kind is kept).
        var pickedKind: InvestmentKind?
        /// New investment account: its first value (PORT-3). New loan: "What you owe" (typed, stored
        /// −owe exactly); new property: "Estimated value" (≥ 0) — its first balance update (ACC-25).
        var currentValue: Decimal?
        /// A4: `currentValue` is the number read from a screenshot, unchanged (its point's source is
        /// `balanceScreenshot` / `valueScreenshot`, ACC-33).
        var currentValueFromScreenshot = false
        var valueDay: Date
        /// The Bank / brokerage field AS EDITED in this session (A3, ACC-19); nil = not edited — the
        /// stored institution is kept verbatim (also while the row is hidden for Cash). Trimmed here.
        var institution: String? = nil
        /// The Type picker changed in this session (ACC-GR-10). Only then is `typeRaw` written — so a
        /// type this build doesn't know (read as Other) survives every other edit.
        var typeChanged: Bool = true
        /// A3: a picked kind of a loan or property (`LoanKind` / `PropertyKind` raw value); nil = not
        /// picked (the stored kind is kept: an existing loan shows "Not set" until one is chosen).
        var pickedKindRaw: String? = nil

        /// The kind picked in this session, as stored.
        var pickedRaw: String? { pickedKindRaw ?? pickedKind?.rawValue }

        /// The account as stored, with `name` (tests: an edit that changes nothing else).
        init(record: AccountRecord, name: String) {
            self.init(name: name, type: record.accountType, openingBalance: record.openingBalance,
                      isArchived: record.isArchived, owner: record.owner, pickedKind: nil, currentValue: nil,
                      valueDay: Date(), typeChanged: false)
        }

        init(name: String, type: AccountType, openingBalance: Decimal, isArchived: Bool, owner: AccountOwner,
             pickedKind: InvestmentKind?, currentValue: Decimal?, valueDay: Date, institution: String? = nil,
             typeChanged: Bool = true, pickedKindRaw: String? = nil) {
            self.name = name
            self.type = type
            self.openingBalance = openingBalance
            self.isArchived = isArchived
            self.owner = owner
            self.pickedKind = pickedKind
            self.currentValue = currentValue
            self.valueDay = valueDay
            self.institution = institution
            self.typeChanged = typeChanged
            self.pickedKindRaw = pickedKindRaw
        }
    }

    /// The kinds of a type, in the editor's order (nil = the type has no Kind row).
    static func kinds(of type: AccountType) -> [String]? {
        switch type {
        case .investment: return InvestmentKind.uiOrder.map(\.rawValue)
        case .loan: return LoanKind.allCases.map(\.rawValue)
        case .property: return PropertyKind.allCases.map(\.rawValue)
        case .checking, .savings, .creditCard, .cash, .other: return nil
        }
    }

    /// Applies an edit. While the account is an investment with values, those values set its
    /// balance, so the opening balance is left as it is. A type change deletes nothing and rewrites
    /// no point: the other family's points are kept, unused, and used again when the type changes
    /// back (ACC-14, ACC-GR-7). ACC-GR-10: the type is written only when the picker changed it (and
    /// then only if it differs from what the record reads as); the kind only when picked for a type
    /// that has kinds; the institution only when its field was edited (trimmed).
    static func update(_ account: AccountRecord, with form: Form, context: ModelContext) throws {
        let hasValues = try context.fetch(FetchDescriptor<ValuationRecord>()).contains {
            $0.accountId == account.id && Valuation.family(ofSource: $0.sourceRaw) == .value
        }
        if account.name != form.name { account.name = form.name }
        if form.typeChanged { account.accountType = form.type }
        let type = account.accountType
        if !(type == .investment && hasValues), account.openingBalance != form.openingBalance {
            account.openingBalance = form.openingBalance
        }
        if account.isArchived != form.isArchived { account.isArchived = form.isArchived }
        if account.owner != form.owner { account.owner = form.owner }
        if let kind = form.pickedRaw, kinds(of: type)?.contains(kind) == true, account.investmentKindRaw != kind {
            account.investmentKindRaw = kind
        }
        if let typed = form.institution {
            let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            if account.institution != trimmed { account.institution = trimmed }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// The editor footer for points kept but unused under the type shown (ACC-14, §7.4): "3 values are
    /// kept but not used while the type isn't Investment." / "2 balance updates are kept but not used
    /// while the type is Investment." Counts only the OTHER family's points of the account (ACC-GR-16);
    /// nil when there are none.
    static func keptButUnusedText(accountId: UUID, type: AccountType, valuations: [Valuation]) -> String? {
        let unusedFamily: ValuationFamily = type == .investment ? .balance : .value
        let n = valuations.filter { $0.accountId == accountId && $0.family == unusedFamily }.count
        guard n > 0 else { return nil }
        switch unusedFamily {
        case .value:
            return n == 1 ? "1 value is kept but not used while the type isn't Investment."
                : "\(n) values are kept but not used while the type isn't Investment."
        case .balance:
            return n == 1 ? "1 balance update is kept but not used while the type is Investment."
                : "\(n) balance updates are kept but not used while the type is Investment."
        }
    }

    /// Creates the account and its first point in one save (PORT-3, ACC-25): an investment's first
    /// value, a loan's "What you owe" (stored −owe exactly) or a property's estimate as its first
    /// balance update. If the point can't be written, the account isn't created either (nothing is
    /// lost silently; the editor stays open with the error). A new account of a type with kinds gets
    /// the picked kind, else the first one (Taxable brokerage, Mortgage, Home).
    @discardableResult
    static func create(_ form: Form, sortOrder: Int, context: ModelContext, calendar: Calendar,
                       now: Date = Date()) throws -> AccountRecord {
        let tracksPoints = form.type == .investment || form.type == .loan || form.type == .property
        let kinds = kinds(of: form.type)
        let kind = kinds.map { list in form.pickedRaw.flatMap { list.contains($0) ? $0 : nil } ?? list[0] } ?? ""
        let record = AccountRecord(
            name: form.name,
            typeRaw: form.type.rawValue,
            openingBalance: tracksPoints ? 0 : form.openingBalance,
            sortOrder: sortOrder,
            ownerRaw: form.owner.rawValue,
            investmentKindRaw: kind,
            // Cash and Property have no Bank / brokerage row (§5.1, A3 review).
            institution: form.type == .cash || form.type == .property
                ? "" : (form.institution ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
        context.insert(record)
        do {
            if tracksPoints, let typed = form.currentValue {
                let stored = BalanceUpdate.storedBalance(typed: typed, type: form.type)
                try ValuationService.record([ValuationService.Entry(accountId: record.id, value: stored,
                                                                     fromScreenshot: form.currentValueFromScreenshot)],
                                            day: form.valueDay, context: context, calendar: calendar, now: now)
            } else {
                try context.save()
            }
        } catch {
            context.rollback()
            throw error
        }
        return record
    }
}
