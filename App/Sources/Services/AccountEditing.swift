import Foundation
import SwiftData
import FinanceCore

/// What the account editor writes (moved out of the view so the real edit path is tested,
/// Guardrails review P1). Never deletes or changes recorded values (PORT-GR-14); writes a kind only
/// when the user picked one or for a new investment account (PORT-GR-9).
enum AccountEditing {
    struct Form {
        var name: String
        var type: AccountType
        var openingBalance: Decimal
        var isArchived: Bool
        var owner: AccountOwner
        /// The kind the user picked; nil = not picked in this session (the stored kind is kept).
        var pickedKind: InvestmentKind?
        /// New investment account: its first value and day (PORT-3).
        var currentValue: Decimal?
        var valueDay: Date
    }

    /// Applies an edit. While the account is an investment with values, those values set its
    /// balance, so the opening balance is left as it is.
    static func update(_ account: AccountRecord, with form: Form, context: ModelContext) throws {
        let hasValues = try context.fetch(FetchDescriptor<ValuationRecord>()).contains { $0.accountId == account.id }
        account.name = form.name
        account.accountType = form.type
        if !(form.type == .investment && hasValues) { account.openingBalance = form.openingBalance }
        account.isArchived = form.isArchived
        account.owner = form.owner
        if form.type == .investment, let kind = form.pickedKind { account.investmentKindRaw = kind.rawValue }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Creates the account and, for an investment with a current value, its first value — in one
    /// save: if the value can't be written, the account isn't created either (nothing is lost
    /// silently; the editor stays open with the error).
    @discardableResult
    static func create(_ form: Form, sortOrder: Int, context: ModelContext, calendar: Calendar,
                       now: Date = Date()) throws -> AccountRecord {
        let isInvestment = form.type == .investment
        let record = AccountRecord(
            name: form.name,
            typeRaw: form.type.rawValue,
            openingBalance: isInvestment ? 0 : form.openingBalance,
            sortOrder: sortOrder,
            ownerRaw: form.owner.rawValue,
            investmentKindRaw: isInvestment ? (form.pickedKind ?? .brokerage).rawValue : ""
        )
        context.insert(record)
        do {
            if isInvestment, let value = form.currentValue {
                try ValuationService.record([ValuationService.Entry(accountId: record.id, value: value)],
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
