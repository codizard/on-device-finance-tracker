import Foundation

/// "This account was worth `value` on `date`" — an investment account's recorded value
/// (docs/requirements/PORTFOLIO.md §4.1). Values are kept as history; the latest one on or before a
/// day anchors the balance (`Balances`).
public struct Valuation: Codable, Hashable, Identifiable, Sendable {
    /// `sourceRaw` values (pinned, `WireFormatGoldenTests`): typed in Update Values, written by a
    /// positions import (P2), written by a values CSV import (P2).
    public static let manualSource = "manual"
    public static let positionsFileSource = "positionsFile"
    public static let valuesFileSource = "valuesFile"

    public var id: UUID
    public var accountId: UUID
    /// The as-of day, stored at local noon (like CSV import dates).
    public var date: Date
    /// Market value of the whole account on that day: ≥ 0, 2 decimal places (`normalize`).
    public var value: Decimal
    public var note: String
    /// "manual" (Update Values); P2 adds "positionsFile" / "valuesFile". Kept verbatim.
    public var sourceRaw: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), accountId: UUID, date: Date, value: Decimal, note: String = "",
                sourceRaw: String = Valuation.manualSource, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.accountId = accountId
        self.date = date
        self.value = value
        self.note = note
        self.sourceRaw = sourceRaw
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Rounds to cents (`.plain`). Used on every write and every comparison (PORT-GR-12): the store
    /// keeps `Decimal` as REAL, so an unrounded value would come back with noise.
    public static func normalize(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }

    /// Same-day ties: the later `updatedAt` wins, then the greater id (deterministic, PORT-GR-11).
    static func wins(_ a: Valuation, over b: Valuation) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        return a.id.uuidString > b.id.uuidString
    }
}
