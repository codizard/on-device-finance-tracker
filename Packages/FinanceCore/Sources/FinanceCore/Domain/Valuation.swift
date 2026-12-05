import Foundation

/// Which kind of recorded point a `Valuation` is (docs/requirements/ACCOUNTS_NET_WORTH.md §5.2 rule 1,
/// D-4). The family lives in `sourceRaw`: a source starting with `balance` is a **balance update**
/// (what the bank says a non-investment account's balance is); every other source — also an unknown
/// one (PORT-GR-9: unknown = manual) — is a **value** (an investment's market value). An account
/// uses only the points of its own family (`Account.valuationFamily`); the other family's points are
/// kept and never used, compared, replaced or counted (ACC-GR-16).
public enum ValuationFamily: String, Hashable, Sendable, CaseIterable {
    case value
    case balance
}

/// "This account was worth `value` on `date`" — an investment account's recorded value
/// (docs/requirements/PORTFOLIO.md §4.1), or — balance family (A2) — "on `date` the bank said this
/// account's balance was `value`". Points are kept as history; the latest one of the account's
/// family on or before a day anchors the balance (`Balances`).
public struct Valuation: Codable, Hashable, Identifiable, Sendable {
    /// `sourceRaw` values (pinned, `WireFormatGoldenTests`): typed in Update Values, written by a
    /// positions import (P2), written by a values CSV import (P2), typed in Update Balances (A2).
    public static let manualSource = "manual"
    public static let positionsFileSource = "positionsFile"
    public static let valuesFileSource = "valuesFile"
    public static let balanceSource = "balance"
    /// A4 (ACC-33): a balance update / a value whose number was read from a screenshot and saved
    /// unchanged (the family follows the prefix rule as before: `balance…` = balance update).
    public static let balanceScreenshotSource = "balanceScreenshot"
    public static let valueScreenshotSource = "valueScreenshot"
    /// Every source this build writes (listed in `schema.txt`, ACC-GR-9; a change fails
    /// `SchemaTripwireTests`, and A4's two screenshot sources bumped the store generation to 8).
    /// Unknown sources from a newer build are kept verbatim.
    public static let knownSources = [manualSource, positionsFileSource, valuesFileSource, balanceSource,
                                      balanceScreenshotSource, valueScreenshotSource]
    /// "From a screenshot" in the history (A4).
    public static func isScreenshotSource(_ sourceRaw: String) -> Bool {
        sourceRaw == balanceScreenshotSource || sourceRaw == valueScreenshotSource
    }
    /// The prefix that makes a source a balance update (§5.2 rule 1): `balance`,
    /// `balanceScreenshot` (A4) and later `balancesFile` (with I2).
    public static let balanceFamilyPrefix = "balance"

    /// The family of a source (§5.2 rule 1): `balance…` = balance update, anything else = value.
    public static func family(ofSource sourceRaw: String) -> ValuationFamily {
        sourceRaw.hasPrefix(balanceFamilyPrefix) ? .balance : .value
    }

    public var family: ValuationFamily { Self.family(ofSource: sourceRaw) }

    public var id: UUID
    public var accountId: UUID
    /// The as-of day, stored at local noon (like CSV import dates).
    public var date: Date
    /// Value family: market value of the whole account on that day, ≥ 0. Balance family: the
    /// balance, any sign (a card owing $803.10 is −803.10, §5.2 rule 4). 2 decimal places (`normalize`).
    public var value: Decimal
    public var note: String
    /// "manual" (Update Values); P2 adds "positionsFile" / "valuesFile"; A2 "balance"; A4
    /// "balanceScreenshot" / "valueScreenshot". Kept verbatim.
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
