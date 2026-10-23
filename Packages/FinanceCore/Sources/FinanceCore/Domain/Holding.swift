import Foundation

/// What a holding row is (docs/requirements/PORTFOLIO.md §14.4). Raw values are stored and backed
/// up: pinned (`WireFormatGoldenTests`).
public enum HoldingKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// Stock, ETF, fund, bond, crypto coin …
    case security
    /// Cash, core / sweep / settlement money market.
    case cash
    /// "Pending Activity" (Fidelity): value only.
    case pending
}

/// One position of a valuation: what part of "this account was worth X on that day" it is.
/// Holdings come only from positions files (one way in); they are replaced as a set when the same
/// day is imported again and deleted with their valuation.
public struct Holding: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The valuation (account + as-of day) this holding belongs to.
    public var valuationId: UUID
    /// Denormalized copy of the valuation's account (orphan safety, queries).
    public var accountId: UUID
    /// As in the file, trimmed, trailing `*` removed (`SPAXX**` → `SPAXX`); may be "".
    public var symbol: String
    /// Description as in the file; may be "".
    public var name: String
    /// Canonical decimal text (`DecimalText`), "" when the file has none (cash/pending). Never rounded.
    public var quantityText: String
    /// Canonical decimal text, "" when none.
    public var priceText: String
    /// Market value, 2 decimal places (normalized like `Valuation.value`); may be negative.
    public var value: Decimal
    /// Canonical decimal text of the TOTAL cost basis, "" when the file has none. Stored, not shown (P2).
    public var costBasisText: String
    /// `HoldingKind` raw value, kept VERBATIM (an unknown kind from a newer build is never rewritten).
    public var kindRaw: String
    /// Row order in the file: the stable tie-break for display.
    public var sortOrder: Int
    public var createdAt: Date

    /// `value` is rounded to cents here, so every path that builds a holding stores the same thing.
    public init(id: UUID = UUID(), valuationId: UUID, accountId: UUID, symbol: String = "", name: String = "",
                quantityText: String = "", priceText: String = "", value: Decimal, costBasisText: String = "",
                kindRaw: String = HoldingKind.security.rawValue, sortOrder: Int = 0, createdAt: Date = Date()) {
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

    /// The kind for display and rules; an unknown raw value reads as `.security` (never rewritten).
    public var kind: HoldingKind { HoldingKind(rawValue: kindRaw) ?? .security }
}
