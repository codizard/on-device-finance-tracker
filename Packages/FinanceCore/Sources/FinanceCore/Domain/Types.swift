import Foundation

/// Direction of money movement. Amounts are always stored positive; the type gives the sign.
public enum TransactionType: String, Codable, Hashable, Sendable, CaseIterable {
    case expense
    case income
    case transfer
}

/// Whose account it is, in a household tracked on one phone. Every transaction belongs to the
/// person of its account; nothing is chosen per transaction.
public enum AccountOwner: String, Codable, Hashable, Sendable, CaseIterable {
    case me
    case partner
    case joint
}

public enum AccountType: String, Codable, Hashable, Sendable, CaseIterable {
    case checking
    case savings
    case creditCard
    case cash
    case investment
    case other
    /// A debt (Accounts & net worth A3, ACCOUNTS_NET_WORTH.md §5.4): mortgage, auto, student, HELOC,
    /// personal. Its balance is negative (what is owed); it follows balance updates ("What you owe").
    case loan
    /// A home, vehicle or other property (A3): its balance is the user's estimate (≥ 0, balance updates).
    case property
}

/// What kind of investment account (only for `AccountType.investment`; docs/requirements/PORTFOLIO.md
/// §4.1). A sub-kind, not new `AccountType` cases, so every released backup reader still decodes
/// `type`. Raw values are stored and backed up: pinned (`WireFormatGoldenTests`).
public enum InvestmentKind: String, Codable, Hashable, Sendable, CaseIterable {
    case brokerage          // taxable brokerage
    case retirement401k     // 401(k), 403(b), 457, TSP
    case ira                // traditional / rollover / SEP IRA
    case rothIRA
    case hsa
    case plan529
    case crypto
    case other
}

/// What kind of loan (only for `AccountType.loan`, A3, §5.4). Stored in the account's
/// `investmentKindRaw` column (the column holds the sub-kind of investment, loan and property
/// accounts; never renamed, GR-9). Raw values are stored and backed up: pinned (`WireFormatGoldenTests`).
public enum LoanKind: String, Codable, Hashable, Sendable, CaseIterable {
    case mortgage
    case auto
    case student
    case heloc
    case personal
    case other
}

/// What kind of property (only for `AccountType.property`, A3, §5.4). Stored like `LoanKind`.
public enum PropertyKind: String, Codable, Hashable, Sendable, CaseIterable {
    case home
    case vehicle
    case other
}
