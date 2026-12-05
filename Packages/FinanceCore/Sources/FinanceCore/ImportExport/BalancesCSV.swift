import Foundation

/// Balances CSV export (A2 follow-up, ACC-18): the balance-update family of points (`sourceRaw`
/// starting with `balance`, incl. A4's `balanceScreenshot`) in their own file, next to the values
/// and holdings exports. Pure; export only — the app has no balances import yet.
public enum BalancesCSV {
    /// Pinned (`WireFormatGoldenTests`). The amount column is deliberately NOT named `balance` or
    /// `value`: `date,account,balance` is Monarch's balances layout and `date,account,value` this app's
    /// values file, and either would read these rows back as investment values (ACC-GR-17).
    public static let header = ["date", "account", "balance_update", "source", "note"]

    /// One row per BALANCE-family point given (the caller leaves sample points out), oldest first
    /// (then account name, then id — the values export's order). `date` = the local day
    /// (`yyyy-MM-dd`); `balance_update` = the balance as stored (2 places, any sign: a card owing
    /// $803.10 is `-803.1`, a card credit positive); `source` = the stored source verbatim (`balance`
    /// typed, `balanceScreenshot` read from a screenshot, a newer build's `balance…` kept as is);
    /// `note` as entered. RFC 4180 like the transactions export.
    public static func export(valuations: [Valuation], accounts: [Account], calendar: Calendar) -> String {
        CSVCodec.encode(rows(valuations: valuations, accounts: accounts, calendar: calendar))
    }

    /// The export's rows as text, header first (the CSV and the workbook's Balances sheet, XLSX1).
    public static func rows(valuations: [Valuation], accounts: [Account], calendar: Calendar) -> [[String]] {
        let names = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let sorted = valuations.filter { $0.family == .balance }.sorted { a, b in
            let (da, db) = (calendar.startOfDay(for: a.date), calendar.startOfDay(for: b.date))
            if da != db { return da < db }
            let (na, nb) = (names[a.accountId] ?? "", names[b.accountId] ?? "")
            if na != nb { return na < nb }
            return a.id.uuidString < b.id.uuidString
        }
        var rows = [header]
        for v in sorted {
            rows.append([TextParsing.ymdString(v.date, calendar: calendar), names[v.accountId] ?? "",
                         TextParsing.string(Valuation.normalize(v.value)), v.sourceRaw, v.note])
        }
        return rows
    }

    /// The number of rows `export` writes (the result line: "Exported 14 balance updates.").
    public static func count(_ valuations: [Valuation]) -> Int {
        valuations.filter { $0.family == .balance }.count
    }
}
