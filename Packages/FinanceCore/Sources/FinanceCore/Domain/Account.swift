import Foundation

public struct Account: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var type: AccountType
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
        positionsImportKey: String = ""
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.openingBalance = openingBalance
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.owner = owner
        self.investmentKindRaw = investmentKindRaw
        self.positionsImportKey = positionsImportKey
    }

    public var investmentKind: InvestmentKind? { InvestmentKind(rawValue: investmentKindRaw) }

    /// Balance follows the values the user records (PORTFOLIO.md §4.2), not only transactions.
    public var isValueTracked: Bool { type == .investment }
}
