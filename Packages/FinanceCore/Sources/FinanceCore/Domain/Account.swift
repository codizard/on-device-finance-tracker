import Foundation

public struct Account: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The stored `AccountType` raw value, kept VERBATIM (ACC-GR-10, N5): a type from a newer build
    /// reads as `.other` (`type`) and survives every read and every other edit; only a real change
    /// of the type (the Type picker) writes it.
    public var typeRaw: String
    /// What kind of money this is. An unknown `typeRaw` reads as `.other`. Setting the type it already
    /// reads as writes nothing (so `a.type = .other` keeps a `"futureType"`); setting another one
    /// writes its raw value.
    public var type: AccountType {
        get { AccountType(rawValue: typeRaw) ?? .other }
        set { if newValue != type { typeRaw = newValue.rawValue } }
    }
    /// The bank, card issuer or brokerage that holds it (A3, ACC-19), free text, "" = none. Kept
    /// verbatim; trimmed only when the user edits the field.
    public var institution: String
    public var openingBalance: Decimal
    public var isArchived: Bool
    public var sortOrder: Int
    public var createdAt: Date
    public var owner: AccountOwner
    /// `InvestmentKind` raw value, "" = none. Kept VERBATIM: a value from a newer build is never
    /// replaced (PORT-GR-9); `investmentKind` is nil for it and for "".
    public var investmentKindRaw: String
    /// `"<preset>:<last 4 characters of the file's account id>"` (e.g. `"fidelity:5678"`), "" = never
    /// mapped. Lets the next positions import pre-select this account; never a full account number.
    public var positionsImportKey: String

    public init(
        id: UUID = UUID(),
        name: String,
        type: AccountType,
        openingBalance: Decimal = 0,
        isArchived: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        owner: AccountOwner = .me,
        investmentKindRaw: String = "",
        positionsImportKey: String = "",
        institution: String = "",
        typeRaw: String? = nil
    ) {
        self.id = id
        self.name = name
        self.typeRaw = typeRaw ?? type.rawValue
        self.institution = institution
        self.openingBalance = openingBalance
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.owner = owner
        self.investmentKindRaw = investmentKindRaw
        self.positionsImportKey = positionsImportKey
    }

    public var investmentKind: InvestmentKind? { InvestmentKind(rawValue: investmentKindRaw) }
    /// The loan kind of a loan account (nil for "" = "Not set" and for a kind from a newer build).
    public var loanKind: LoanKind? { type == .loan ? LoanKind(rawValue: investmentKindRaw) : nil }
    /// The property kind of a property account (nil = "Not set" / unknown).
    public var propertyKind: PropertyKind? { type == .property ? PropertyKind(rawValue: investmentKindRaw) : nil }

    /// A debt: its balance is what is owed, entered as "What you owe" (credit cards and loans, §5.4).
    public var owesMoney: Bool { type == .creditCard || type == .loan }

    /// Balance follows the values the user records (PORTFOLIO.md §4.2), not only transactions.
    public var isValueTracked: Bool { type == .investment }

    /// The family of recorded points this account uses (ACCOUNTS_NET_WORTH.md §5.2 rule 1): values for
    /// an investment account, balance updates for every other type. Points of the other family (left
    /// from a type change) are kept and never used (rule 3, ACC-GR-7).
    public var valuationFamily: ValuationFamily { isValueTracked ? .value : .balance }
}
