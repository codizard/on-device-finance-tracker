import Foundation
import SwiftData
import FinanceCore

// SwiftData storage models. These are the app's on-disk representation only; all business logic
// operates on the FinanceCore value types (see DomainMapping.swift).
//
// Storage conventions (binding for every worker):
// - Enums are stored as raw `String` values (`typeRaw`), never as the enum itself.
// - Links between records are plain `UUID` foreign keys, NOT `@Relationship`, so deleting a record
//   never cascades or nullifies anything unexpectedly. Callers resolve ids themselves.
// - Every stored property has a default value and there are no `.unique` attributes. That keeps the
//   schema compatible with a future optional CloudKit-backed `ModelConfiguration` (CloudKit forbids
//   unique constraints and requires defaults) without rewriting the data layer (spec §14).
// - Money is `Decimal`. Transaction / rule amounts are stored POSITIVE; `typeRaw` gives direction.
//   Avoid sorting or filtering on `Decimal` inside `#Predicate`/`SortDescriptor`; do it in memory.

@Model
final class AccountRecord {
    var id: UUID = UUID()
    var name: String = ""
    /// Raw value of `FinanceCore.AccountType`, kept VERBATIM (ACC-GR-10): an unknown one (a newer
    /// build's type) reads as Other and is written only when the user changes the type.
    var typeRaw: String = "checking"
    /// May be negative (e.g. a credit card that starts with an amount owed).
    var openingBalance: Decimal = 0
    var isArchived: Bool = false
    var sortOrder: Int = 0
    /// Created by 'Load sample data'; removed by 'Clear sample data'.
    var isSample: Bool = false
    var createdAt: Date = Date()
    /// Raw value of `FinanceCore.AccountOwner` (0.3; the default keeps older stores migrating lightly).
    var ownerRaw: String = "me"
    /// Raw value of `FinanceCore.InvestmentKind`, "" = none (portfolio P1). Kept verbatim: an unknown
    /// value is shown as "Investment" and never rewritten (PORT-GR-9).
    var investmentKindRaw: String = ""
    /// `"<preset>:<last 4 characters of the file's account id>"` (portfolio P2, e.g. "fidelity:5678"),
    /// "" = never mapped. Lets the next positions import pre-select this account. Never a full
    /// account number (P2-GR-16).
    var positionsImportKey: String = ""
    /// The bank, card issuer or brokerage that holds it (Accounts & net worth A3, ACC-19), free text,
    /// "" = none. Older stores migrate to "" (never filled silently, §5.1). Kept verbatim.
    var institution: String = ""

    init(
        id: UUID = UUID(),
        name: String,
        typeRaw: String,
        openingBalance: Decimal = 0,
        isArchived: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        ownerRaw: String = "me",
        investmentKindRaw: String = "",
        positionsImportKey: String = "",
        institution: String = ""
    ) {
        self.id = id
        self.name = name
        self.typeRaw = typeRaw
        self.institution = institution
        self.openingBalance = openingBalance
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.ownerRaw = ownerRaw
        self.investmentKindRaw = investmentKindRaw
        self.positionsImportKey = positionsImportKey
    }
}

/// A recorded value of an investment account: "worth `value` on `date`" (portfolio P1,
/// docs/requirements/PORTFOLIO.md §4.3). Linked by `accountId` (no relationship). Never deleted
/// except by the user's delete (`ValuationService`), restore/erase, and Clear sample data.
@Model
final class ValuationRecord {
    var id: UUID = UUID()
    var accountId: UUID = UUID()
    /// The as-of day, at local noon.
    var date: Date = Date()
    /// Rounded to cents before every write (`Valuation.normalize`): the store keeps REAL.
    var value: Decimal = 0
    var note: String = ""
    /// "manual" | P2: "positionsFile" / "valuesFile". Kept verbatim.
    var sourceRaw: String = "manual"
    /// Created by 'Load sample data'; removed by 'Clear sample data'.
    var isSample: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(), accountId: UUID, date: Date, value: Decimal, note: String = "",
         sourceRaw: String = "manual", createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.accountId = accountId
        self.date = date
        // Rounded to cents on every path that creates a record (PORT-GR-12).
        self.value = Valuation.normalize(value)
        self.note = note
        self.sourceRaw = sourceRaw
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// One position of a recorded value (portfolio P2, docs/requirements/PORTFOLIO.md §14.4): what part
/// of "this account was worth X on that day" it is. Linked by `valuationId` / `accountId` (no
/// relationship: deleting a value never cascades by itself). Written only by a positions import
/// (`PositionsImportService`), restore and sample data; deleted only with its value
/// (`ValuationService.delete`), by a re-import of its value's day, restore/erase and Clear sample data
/// (flagged only). A holding whose value is gone (an orphan) is kept, not shown (P2-GR-12).
@Model
final class HoldingRecord {
    var id: UUID = UUID()
    var valuationId: UUID = UUID()
    var accountId: UUID = UUID()
    var symbol: String = ""
    var name: String = ""
    /// Canonical decimal TEXT (`DecimalText`), byte for byte as read: the store keeps Decimal as REAL,
    /// which would turn fractional shares into noise (P2-GR-8). "" = none.
    var quantityText: String = ""
    var priceText: String = ""
    /// Market value, rounded to cents on every path that creates a record (`Holding` init).
    var value: Decimal = 0
    /// Total cost basis as canonical text, "" = none. Stored, not shown (P2).
    var costBasisText: String = ""
    /// Raw value of `FinanceCore.HoldingKind`. Kept verbatim (P2-GR-17).
    var kindRaw: String = "security"
    /// Row order in the file (display tie-break).
    var sortOrder: Int = 0
    /// Created by 'Load sample data'; removed by 'Clear sample data'.
    var isSample: Bool = false
    var createdAt: Date = Date()

    init(id: UUID = UUID(), valuationId: UUID, accountId: UUID, symbol: String = "", name: String = "",
         quantityText: String = "", priceText: String = "", value: Decimal, costBasisText: String = "",
         kindRaw: String = "security", sortOrder: Int = 0, createdAt: Date = Date()) {
        self.id = id
        self.valuationId = valuationId
        self.accountId = accountId
        self.symbol = symbol
        self.name = name
        self.quantityText = quantityText
        self.priceText = priceText
        self.value = Valuation.normalize(value)
        self.costBasisText = costBasisText
        self.kindRaw = kindRaw
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

@Model
final class CategoryRecord {
    var id: UUID = UUID()
    var name: String = ""
    /// nil = top-level (parent) category. Exactly two levels: a child's parent is always top-level.
    var parentId: UUID?
    /// SF Symbol name.
    var symbolName: String = "tag"
    /// "#RRGGBB".
    var colorHex: String = "#8E8E93"
    var isArchived: Bool = false
    var sortOrder: Int = 0

    init(
        id: UUID = UUID(),
        name: String,
        parentId: UUID? = nil,
        symbolName: String = "tag",
        colorHex: String = "#8E8E93",
        isArchived: Bool = false,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.isArchived = isArchived
        self.sortOrder = sortOrder
    }
}

@Model
final class RecurringRuleRecord {
    var id: UUID = UUID()
    var name: String = ""
    var amount: Decimal = 0
    /// Raw value of `FinanceCore.TransactionType`.
    var typeRaw: String = "expense"
    var categoryId: UUID?
    var accountId: UUID = UUID()
    var toAccountId: UUID?
    var merchant: String = ""
    /// JSON encoding of `FinanceCore.Frequency` (it has associated values, so no single raw String).
    var frequencyJSON: String = ""
    var startDate: Date = Date()
    var endDate: Date?
    /// Raw value of `FinanceCore.RecurrenceMode` ("autoCreate" / "remind").
    var modeRaw: String = "remind"
    var lastProcessedDate: Date?
    var isActive: Bool = true
    var isSample: Bool = false

    init(
        id: UUID = UUID(),
        name: String,
        amount: Decimal,
        typeRaw: String,
        categoryId: UUID? = nil,
        accountId: UUID,
        toAccountId: UUID? = nil,
        merchant: String = "",
        frequencyJSON: String,
        startDate: Date,
        endDate: Date? = nil,
        modeRaw: String,
        lastProcessedDate: Date? = nil,
        isActive: Bool = true
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.typeRaw = typeRaw
        self.categoryId = categoryId
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.merchant = merchant
        self.frequencyJSON = frequencyJSON
        self.startDate = startDate
        self.endDate = endDate
        self.modeRaw = modeRaw
        self.lastProcessedDate = lastProcessedDate
        self.isActive = isActive
    }
}

@Model
final class BudgetRecord {
    var id: UUID = UUID()
    /// A parent category's budget includes its children's spending (computed in FinanceCore).
    var categoryId: UUID = UUID()
    /// Monthly limit, > 0.
    var monthlyLimit: Decimal = 0
    var isSample: Bool = false
    var createdAt: Date = Date()

    init(id: UUID = UUID(), categoryId: UUID, monthlyLimit: Decimal, createdAt: Date = Date()) {
        self.id = id
        self.categoryId = categoryId
        self.monthlyLimit = monthlyLimit
        self.createdAt = createdAt
    }
}

/// App-level settings. Exactly one row is expected; use `AppSettingsRecord.fetchOrCreate(in:)`.
@Model
final class AppSettingsRecord {
    var id: UUID = UUID()
    /// Set once the default categories + Cash account have been seeded (never re-seed).
    var hasSeededDefaults: Bool = false
    /// ISO 4217 code used for display. Defaults to the device locale's currency.
    var currencyCode: String = "USD"
    /// Optional Face ID / Touch ID app lock (spec §15). Off by default.
    var appLockEnabled: Bool = false
    /// "Remember recent choices" for the entry form.
    var lastUsedAccountId: UUID?
    var lastUsedCategoryId: UUID?
    var createdAt: Date = Date()
    /// What to call the partner in the household filter and account owner ("" = "Partner").
    var partnerName: String = ""

    init(id: UUID = UUID(), currencyCode: String = Money.defaultCurrencyCode) {
        self.id = id
        self.currencyCode = currencyCode
    }

    /// Returns the single settings row, inserting it if missing. Does not save.
    /// Nonisolated so view helper methods (nonisolated under the iOS 17 SDK) can call it.
    static func fetchOrCreate(in context: ModelContext) -> AppSettingsRecord {
        var descriptor = FetchDescriptor<AppSettingsRecord>(
            sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)]
        )
        descriptor.fetchLimit = 1
        if let existing = try? context.fetch(descriptor).first {
            return existing
        }
        let settings = AppSettingsRecord()
        context.insert(settings)
        return settings
    }
}

// MARK: - Liveness

extension PersistentModel {
    /// True once the model was deleted (pending or saved) or is no longer attached to a context —
    /// e.g. deleted on another screen, or wiped by restore / erase while a sheet still holds it.
    /// Reading or writing properties of such a model can trap, so screens that keep a record for
    /// display or editing check this first and show nothing / dismiss.
    var isGone: Bool { isDeleted || modelContext == nil }
}
