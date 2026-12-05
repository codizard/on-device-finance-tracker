import Foundation

/// Import I4 part 2a (docs/requirements/IMPORT.md IMP-44, PORTFOLIO.md §14): an investment account's OFX /
/// QFX download read into the same `PositionsFile` a positions CSV becomes, so it goes through the same
/// preview ("Import into"), plan (`PositionsImportPlan`) and one-save apply. Pure; never throws.
///
/// - One file account per `INVSTMTRS`, keyed by `INVACCTFROM/ACCTID`'s last 4 (the reader keeps nothing
///   else): `positionsImportKey` = `ofx:<last 4>`, the bank downloads' source key scheme.
/// - Each position → a holding: symbol = `SECLIST` ticker, name = `SECNAME` (not in the list: the
///   `UNIQUEID` — a CUSIP — and a warning); quantity / price = `UNITS` / `UNITPRICE` as canonical decimal
///   text (never through `Double`; a lone decimal comma is a decimal point: OFX has no grouping);
///   value = `MKTVAL` (else units × price; options × shares per contract, 100 when not given; bonds:
///   face value × price as a percentage of par / 100). A
///   `MKTVAL` that differs from units × price beyond PositionsCSV's tolerance is used and flagged.
/// - Cost basis: OFX positions have none → empty (never guessed, never from `AVGCOSTBASIS`).
/// - `INVBAL/AVAILCASH` → a cash line ("Cash"), unless a cash position (a core money-market symbol)
///   already holds exactly that amount (the same money twice).
/// - The day: `DTASOF`; else the latest `DTPRICEASOF`.
/// - `INVTRANLIST` (buys, sells, dividends) is not imported; the preview says so.
public enum PositionsOFX {
    /// The preview footnote for the investment transactions left out.
    public static func transactionsNote(_ count: Int) -> String {
        "The file's \(count) investment transaction\(count == 1 ? "" : "s") (buys, sells, dividends) "
            + "\(count == 1 ? "is" : "are") not imported: only the positions on the file's date are."
    }

    public static let costBasisNote = "OFX downloads have no cost basis, so these holdings show no gain. "
        + "A positions CSV from the brokerage with cost basis adds it on its day."

    public static let bankPartNote = "This file also has bank or card transactions. They aren't imported here: "
        + "import the file from Import / Export to add them."

    /// The bytes of a picked file (already read by the import flow) → positions. A file that isn't an OFX
    /// with investment positions gives zero accounts and a `failure` in the user's words.
    public static func parse(data: Data, fileName: String = "", calendar: Calendar = TransactionCSV.defaultCalendar) -> PositionsFile {
        switch ImportReader.read(data, fileName: fileName) {
        case let .failure(refusal):
            return PositionsCSV.refused(.ofx, refusal.message)
        case let .success(table):
            guard let bank = table.bankFile, bank.kind == .ofx else {
                return PositionsCSV.refused(.ofx, "This isn't an OFX / QFX download.")
            }
            return file(bank, calendar: calendar)
        }
    }

    /// A read OFX file's investment statements → positions.
    public static func file(_ bank: BankFile, calendar: Calendar = TransactionCSV.defaultCalendar) -> PositionsFile {
        var accounts: [PositionsFileAccount] = []
        var skipped: [SkippedRow] = []
        var emptyRows = 0
        var days: [String] = []
        var priceDays: [String] = []
        var transactions = 0
        let institution = MerchantSuggester.collapse(bank.institution)
        for (index, statement) in bank.investments.enumerated() where statement.hasPositions {
            let id = statement.lastFour ?? ""
            let masked = id.isEmpty ? "" : "…" + id
            var name = ""
            if !institution.isEmpty { name = masked.isEmpty ? institution : "\(institution) \(masked)" }
            var account = PositionsFileAccount(id: id.isEmpty ? "#\(index + 1)" : id, fileAccountId: id, fileAccountName: name,
                                               rows: [], fileTotal: nil, warningItems: [])
            if accounts.contains(where: { $0.id == account.id }) { account.id += "#\(index + 1)" }
            let who = masked.isEmpty ? name : masked
            if let d = statement.asOfDate { days.append(d) }
            transactions += statement.transactionCount
            var cashValues: [Decimal] = []

            for p in statement.positions {
                if let d = p.priceDate { priceDays.append(d) }
                let label = !p.ticker.isEmpty ? p.ticker : (!p.securityName.isEmpty ? p.securityName : p.uniqueId)
                func skip(_ reason: String) { skipped.append(SkippedRow(row: p.line, reason: "\(label.isEmpty ? "A position" : label): \(reason)")) }
                let units: String?, price: String?, market: String?
                do {
                    units = try number(p.unitsText, "UNITS")
                    price = try number(p.unitPriceText, "UNITPRICE")
                    market = try number(p.marketValueText, "MKTVAL")
                } catch {
                    skip((error as? NumberError)?.reason ?? "not a number")
                    continue
                }
                var computed: Decimal?
                if let u = units.flatMap(DecimalText.decimal), let pr = price.flatMap(DecimalText.decimal) {
                    var product = u * pr
                    switch p.kind {
                    case .option:
                        // Units are contracts, the price is per share of the underlying.
                        product *= DecimalText.canonical(p.sharesPerContract).flatMap(DecimalText.decimal) ?? 100
                    case .debt:
                        // Units are face value, the price a percentage of par.
                        product /= 100
                    case .stock, .mutualFund, .other:
                        break
                    }
                    if !product.isNaN { computed = Valuation.normalize(product) }
                }
                let fileValue = market.flatMap(DecimalText.decimal).map(Valuation.normalize)
                guard let value = fileValue ?? computed, !value.isNaN else {
                    skip("no market value (MKTVAL), or units and price")
                    continue
                }
                let unitsValue = units.flatMap(DecimalText.decimal)
                if value == 0, unitsValue == nil || unitsValue == 0 {
                    emptyRows += 1
                    continue
                }
                var symbol = p.ticker
                var holdingName = p.securityName
                if !p.inSecurityList || (symbol.isEmpty && holdingName.isEmpty) {
                    symbol = ""
                    holdingName = p.uniqueId.isEmpty ? "Unnamed security" : p.uniqueId
                    account.warningItems.append(.notInSecurityList(account: who, id: holdingName))
                }
                if let fileValue, let computed, let diff = PositionsCSV.mismatch(fileValue: fileValue, computed: computed) {
                    account.warningItems.append(.priceMismatch(account: who, holding: symbol.isEmpty ? holdingName : symbol,
                                                               difference: diff))
                }
                let isCash = PositionsCSV.cashSymbols.contains(symbol.uppercased())
                    || (p.kind == .mutualFund && holdingName.lowercased().contains("money market")
                        && (price.flatMap(DecimalText.decimal) ?? 1) == 1)
                if isCash { cashValues.append(value) }
                account.rows.append(PositionRow(line: p.line, symbol: symbol, name: holdingName, quantityText: units ?? "",
                                                priceText: price ?? "", value: value, costBasisText: "",
                                                kind: isCash ? .cash : .security))
            }

            if let text = statement.availableCashText {
                do {
                    if let cash = try number(text, "AVAILCASH").flatMap(DecimalText.decimal).map(Valuation.normalize), !cash.isNaN,
                       cash != 0, !cashValues.contains(cash) {
                        account.rows.append(PositionRow(line: statement.cashLine, symbol: "", name: "Cash", quantityText: "",
                                                        priceText: "", value: cash, costBasisText: "", kind: .cash))
                    }
                } catch {
                    skipped.append(SkippedRow(row: statement.cashLine, reason: "Cash: \((error as? NumberError)?.reason ?? "not a number")"))
                }
            }
            if !account.rows.isEmpty { accounts.append(account) }
        }

        let dayText = days.max() ?? priceDays.max()
        let asOf = dayText.flatMap { TextParsing.isoDay($0, calendar: calendar) }
        var footnotes: [String] = []
        if transactions > 0 { footnotes.append(transactionsNote(transactions)) }
        if !accounts.isEmpty { footnotes.append(costBasisNote) }
        if bank.hasTransactions { footnotes.append(bankPartNote) }
        var file = PositionsFile(preset: .ofx, accounts: accounts, asOfDate: asOf, asOfDateSource: asOf == nil ? .none : .content,
                                 skipped: skipped, warningItems: accounts.flatMap(\.warningItems), columnMapping: [],
                                 emptyRowCount: emptyRows, failure: accounts.isEmpty ? "No positions found in this OFX file." : nil)
        file.footnotes = footnotes
        return file
    }

    struct NumberError: Error { var reason: String }

    /// An OFX number → canonical decimal text; nil when empty. OFX writes no grouping, so a lone comma is
    /// the decimal mark (`12,5` = 12.5, some European brokers); a comma with a point is refused.
    static func number(_ raw: String, _ tag: String) throws -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.contains(",") {
            guard !s.contains("."), s.filter({ $0 == "," }).count == 1 else {
                throw NumberError(reason: "\(tag) '\(raw)' isn't a number")
            }
            s = s.replacingOccurrences(of: ",", with: ".")
        }
        switch DecimalText.cell(s) {
        case .none: return nil
        case let .number(text): return text
        case let .invalid(reason): throw NumberError(reason: "\(tag): \(reason)")
        }
    }
}
