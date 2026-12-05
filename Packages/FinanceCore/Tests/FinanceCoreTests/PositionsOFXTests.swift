import XCTest
@testable import FinanceCore

/// Import I4 part 2a (IMPORT.md IMP-44, PORTFOLIO.md §14): an investment OFX / QFX read into the same
/// `PositionsFile` as a positions CSV — positions, cash, the day, last 4 only, file text kept, MKTVAL
/// used and flagged, a security missing from SECLIST named by its CUSIP and flagged, no cost basis,
/// investment transactions not imported; truncated and other-currency files refused.
final class PositionsOFXTests: XCTestCase {
    typealias F = ImportFixtures
    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    // MARK: - Fixtures (synthetic; account numbers and amounts made up, layouts as the brokers write them)

    /// Fidelity-like OFX 1.x (SGML, leaves not closed): stock, ETF with 12-dp units, a fund whose MKTVAL is
    /// off, the core money market (also AVAILCASH), a bond missing from SECLIST, two investment transactions.
    static let fidelity = """
        OFXHEADER:100\r
        DATA:OFXSGML\r
        VERSION:102\r
        SECURITY:NONE\r
        ENCODING:USASCII\r
        CHARSET:1252\r
        COMPRESSION:NONE\r
        OLDFILEUID:NONE\r
        NEWFILEUID:NONE\r
        \r
        <OFX>\r
        <SIGNONMSGSRSV1><SONRS><STATUS><CODE>0<SEVERITY>INFO</STATUS><DTSERVER>20261012180000.000[-4:EDT]<LANGUAGE>ENG<FI><ORG>Fidelity<FID>7776</FI></SONRS></SIGNONMSGSRSV1>\r
        <INVSTMTMSGSRSV1><INVSTMTTRNRS><TRNUID>1<STATUS><CODE>0<SEVERITY>INFO</STATUS>\r
        <INVSTMTRS><DTASOF>20261012160000.000[-4:EDT]<CURDEF>USD\r
        <INVACCTFROM><BROKERID>fidelity.com<ACCTID>Z12345678</INVACCTFROM>\r
        <INVTRANLIST><DTSTART>20260901<DTEND>20261012\r
        <BUYMF><INVBUY><INVTRAN><FITID>T1<DTTRADE>20260915<MEMO>YOU BOUGHT</INVTRAN><SECID><UNIQUEID>922908769<UNIQUEIDTYPE>CUSIP</SECID><UNITS>2<UNITPRICE>240.00<TOTAL>-480.00<SUBACCTSEC>CASH<SUBACCTFUND>CASH</INVBUY><BUYTYPE>BUY</BUYMF>\r
        <INCOME><INVTRAN><FITID>T2<DTTRADE>20260930</INVTRAN><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><INCOMETYPE>DIV<TOTAL>12.34<SUBACCTSEC>CASH<SUBACCTFUND>CASH</INCOME>\r
        </INVTRANLIST>\r
        <INVPOSLIST>\r
        <POSSTOCK><INVPOS><SECID><UNIQUEID>084670702<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>10.5<UNITPRICE>412.3456<MKTVAL>4329.63<DTPRICEASOF>20261012160000.000[-4:EDT]</INVPOS></POSSTOCK>\r
        <POSMF><INVPOS><SECID><UNIQUEID>922908769<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>212.123456789012<UNITPRICE>245.20<MKTVAL>52012.67<DTPRICEASOF>20261012</INVPOS><REINVDIV>Y<REINVCG>Y</POSMF>\r
        <POSMF><INVPOS><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>100<UNITPRICE>200.00<MKTVAL>20100.00<DTPRICEASOF>20261012</INVPOS></POSMF>\r
        <POSMF><INVPOS><SECID><UNIQUEID>31617H201<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>4210.11<UNITPRICE>1.00<MKTVAL>4210.11<DTPRICEASOF>20261012</INVPOS></POSMF>\r
        <POSDEBT><INVPOS><SECID><UNIQUEID>912828ZZ9<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>10000<UNITPRICE>99.5<MKTVAL>9950.00<DTPRICEASOF>20261012</INVPOS></POSDEBT>\r
        </INVPOSLIST>\r
        <INVBAL><AVAILCASH>4210.11<MARGINBALANCE>0<SHORTBALANCE>0<BUYPOWER>4210.11</INVBAL>\r
        </INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1>\r
        <SECLISTMSGSRSV1><SECLIST>\r
        <STOCKINFO><SECINFO><SECID><UNIQUEID>084670702<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>BERKSHIRE HATHAWAY INC DEL CL B NEW<TICKER>BRK.B<UNITPRICE>412.3456<DTASOF>20261012</SECINFO></STOCKINFO>\r
        <MFINFO><SECINFO><SECID><UNIQUEID>922908769<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>VANGUARD TOTAL STK MKT IDX ETF<TICKER>VTI</SECINFO><MFTYPE>OPENEND</MFINFO>\r
        <MFINFO><SECINFO><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>FIDELITY 500 INDEX FUND<TICKER>FXAIX</SECINFO></MFINFO>\r
        <MFINFO><SECINFO><SECID><UNIQUEID>31617H201<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>FIDELITY GOVERNMENT MONEY MARKET<TICKER>SPAXX</SECINFO></MFINFO>\r
        </SECLIST></SECLISTMSGSRSV1>\r
        </OFX>\r

        """

    /// Schwab-like OFX 2.x (XML): a stock with `&amp;` in its name, an option, cash.
    static let schwab = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <?OFX OFXHEADER="200" VERSION="211" SECURITY="NONE" OLDFILEUID="NONE" NEWFILEUID="NONE"?>
        <OFX>
          <SIGNONMSGSRSV1><SONRS><STATUS><CODE>0</CODE><SEVERITY>INFO</SEVERITY></STATUS><DTSERVER>20261009</DTSERVER>
            <LANGUAGE>ENG</LANGUAGE><FI><ORG>Charles Schwab &amp; Co.</ORG><FID>5104</FID></FI></SONRS></SIGNONMSGSRSV1>
          <INVSTMTMSGSRSV1><INVSTMTTRNRS><TRNUID>1</TRNUID><STATUS><CODE>0</CODE><SEVERITY>INFO</SEVERITY></STATUS>
            <INVSTMTRS><DTASOF>20261009</DTASOF><CURDEF>USD</CURDEF>
              <INVACCTFROM><BROKERID>schwab.com</BROKERID><ACCTID>4455-1234</ACCTID></INVACCTFROM>
              <INVPOSLIST>
                <POSSTOCK><INVPOS><SECID><UNIQUEID>00206R102</UNIQUEID><UNIQUEIDTYPE>CUSIP</UNIQUEIDTYPE></SECID>
                  <HELDINACCT>CASH</HELDINACCT><POSTYPE>LONG</POSTYPE><UNITS>300</UNITS><UNITPRICE>17.0500</UNITPRICE>
                  <MKTVAL>5115.00</MKTVAL><DTPRICEASOF>20261009</DTPRICEASOF></INVPOS></POSSTOCK>
                <POSOPT><INVPOS><SECID><UNIQUEID>AAPL261218C00250000</UNIQUEID><UNIQUEIDTYPE>OTHER</UNIQUEIDTYPE></SECID>
                  <HELDINACCT>CASH</HELDINACCT><POSTYPE>LONG</POSTYPE><UNITS>2</UNITS><UNITPRICE>3.50</UNITPRICE>
                  <MKTVAL>700.00</MKTVAL><DTPRICEASOF>20261009</DTPRICEASOF></INVPOS></POSOPT>
              </INVPOSLIST>
              <INVBAL><AVAILCASH>1523.45</AVAILCASH><MARGINBALANCE>0.00</MARGINBALANCE><SHORTBALANCE>0.00</SHORTBALANCE></INVBAL>
            </INVSTMTRS>
          </INVSTMTTRNRS></INVSTMTMSGSRSV1>
          <SECLISTMSGSRSV1><SECLIST>
            <STOCKINFO><SECINFO><SECID><UNIQUEID>00206R102</UNIQUEID><UNIQUEIDTYPE>CUSIP</UNIQUEIDTYPE></SECID>
              <SECNAME>AT&amp;T INC</SECNAME><TICKER>T</TICKER></SECINFO></STOCKINFO>
            <OPTINFO><SECINFO><SECID><UNIQUEID>AAPL261218C00250000</UNIQUEID><UNIQUEIDTYPE>OTHER</UNIQUEIDTYPE></SECID>
              <SECNAME>CALL APPLE INC $250 EXP 12/18/26</SECNAME><TICKER>AAPL 12/18/2026 250.00 C</TICKER></SECINFO>
              <OPTTYPE>CALL</OPTTYPE><STRIKEPRICE>250.00</STRIKEPRICE><DTEXPIRE>20261218</DTEXPIRE><SHPERCTRCT>100</SHPERCTRCT>
              <SECID><UNIQUEID>037833100</UNIQUEID><UNIQUEIDTYPE>CUSIP</UNIQUEIDTYPE></SECID></OPTINFO>
          </SECLIST></SECLISTMSGSRSV1>
        </OFX>

        """

    /// Vanguard-like OFX 1.x, mixed: a checking statement and two investment accounts (one without DTASOF:
    /// the price date is used), the settlement fund, AVAILCASH 0.
    static let vanguardMixed = """
        OFXHEADER:100
        DATA:OFXSGML
        VERSION:103

        <OFX><SIGNONMSGSRSV1><SONRS><STATUS><CODE>0<SEVERITY>INFO</STATUS><DTSERVER>20261001<LANGUAGE>ENG<FI><ORG>Vanguard<FID>1358</FI></SONRS></SIGNONMSGSRSV1>
        <BANKMSGSRSV1><STMTTRNRS><TRNUID>1<STATUS><CODE>0<SEVERITY>INFO</STATUS><STMTRS><CURDEF>USD<BANKACCTFROM><BANKID>1<ACCTID>55554321<ACCTTYPE>CHECKING</BANKACCTFROM>
        <BANKTRANLIST><DTSTART>20260901<DTEND>20260930<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260915<TRNAMT>-25.00<FITID>B1<NAME>COFFEE</STMTTRN></BANKTRANLIST>
        <LEDGERBAL><BALAMT>975.00<DTASOF>20260930</LEDGERBAL></STMTRS></STMTTRNRS></BANKMSGSRSV1>
        <INVSTMTMSGSRSV1><INVSTMTTRNRS><TRNUID>2<STATUS><CODE>0<SEVERITY>INFO</STATUS>
        <INVSTMTRS><DTASOF>20260930<CURDEF>USD<INVACCTFROM><BROKERID>vanguard.com<ACCTID>99887766</INVACCTFROM>
        <INVPOSLIST>
        <POSMF><INVPOS><SECID><UNIQUEID>922908363<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>40<UNITPRICE>520.10<MKTVAL>20804.00<DTPRICEASOF>20260930</INVPOS></POSMF>
        <POSMF><INVPOS><SECID><UNIQUEID>922906300<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>1500.25<UNITPRICE>1.00<MKTVAL>1500.25<DTPRICEASOF>20260930</INVPOS></POSMF>
        </INVPOSLIST>
        <INVBAL><AVAILCASH>0.00<MARGINBALANCE>0.00<SHORTBALANCE>0.00</INVBAL>
        </INVSTMTRS></INVSTMTTRNRS>
        <INVSTMTTRNRS><TRNUID>3<STATUS><CODE>0<SEVERITY>INFO</STATUS>
        <INVSTMTRS><CURDEF>USD<INVACCTFROM><BROKERID>vanguard.com<ACCTID>11223344</INVACCTFROM>
        <INVPOSLIST>
        <POSMF><INVPOS><SECID><UNIQUEID>92202E805<UNIQUEIDTYPE>CUSIP</SECID><HELDINACCT>CASH<POSTYPE>LONG<UNITS>310.5<UNITPRICE>30.0000<MKTVAL>9315.00<DTPRICEASOF>20260929</INVPOS></POSMF>
        </INVPOSLIST>
        </INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1>
        <SECLISTMSGSRSV1><SECLIST>
        <MFINFO><SECINFO><SECID><UNIQUEID>922908363<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>VANGUARD 500 INDEX ADMIRAL<TICKER>VFIAX</SECINFO></MFINFO>
        <MFINFO><SECINFO><SECID><UNIQUEID>922906300<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>VANGUARD FEDERAL MONEY MARKET FUND<TICKER>VMFXX</SECINFO></MFINFO>
        <MFINFO><SECINFO><SECID><UNIQUEID>92202E805<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>VANGUARD TARGET RETIREMENT 2050 FUND<TICKER>VFIFX</SECINFO></MFINFO>
        </SECLIST></SECLISTMSGSRSV1></OFX>

        """

    private func positions(_ text: String) -> PositionsFile {
        PositionsOFX.parse(data: Data(text.utf8), fileName: "x.ofx", calendar: F.calendar)
    }

    private func bank(_ text: String) throws -> BankFile {
        guard case let .success(table) = ImportReader.read(Data(text.utf8), fileName: "x.ofx") else {
            XCTFail("refused"); throw BankFileError.unreadable
        }
        return try XCTUnwrap(table.bankFile)
    }

    // MARK: - Reading

    /// Table: one case per broker-like file — accounts, rows (symbol, name, text, value, kind), the day.
    func testInvestmentFilesReadToPositions() throws {
        struct Row: Equatable { var symbol: String; var name: String; var quantity: String; var price: String; var value: Decimal; var kind: HoldingKind }
        struct Case {
            var name: String; var text: String; var accountIds: [String]; var accountNames: [String]; var day: String
            var rows: [[Row]]; var totals: [Decimal]; var transactionsNote: Bool; var bankNote: Bool
        }
        let cases = [
            Case(name: "fidelity 1.x", text: Self.fidelity, accountIds: ["5678"], accountNames: ["Fidelity …5678"], day: "2026-10-12",
                 rows: [[
                    Row(symbol: "BRK.B", name: "BERKSHIRE HATHAWAY INC DEL CL B NEW", quantity: "10.5", price: "412.3456", value: dec("4329.63"), kind: .security),
                    Row(symbol: "VTI", name: "VANGUARD TOTAL STK MKT IDX ETF", quantity: "212.123456789012", price: "245.2", value: dec("52012.67"), kind: .security),
                    Row(symbol: "FXAIX", name: "FIDELITY 500 INDEX FUND", quantity: "100", price: "200", value: dec("20100"), kind: .security),
                    Row(symbol: "SPAXX", name: "FIDELITY GOVERNMENT MONEY MARKET", quantity: "4210.11", price: "1", value: dec("4210.11"), kind: .cash),
                    Row(symbol: "", name: "912828ZZ9", quantity: "10000", price: "99.5", value: dec("9950"), kind: .security),
                 ]], totals: [dec("90602.41")], transactionsNote: true, bankNote: false),
            Case(name: "schwab 2.x", text: Self.schwab, accountIds: ["1234"], accountNames: ["Charles Schwab & Co. …1234"], day: "2026-10-09",
                 rows: [[
                    Row(symbol: "T", name: "AT&T INC", quantity: "300", price: "17.05", value: dec("5115"), kind: .security),
                    Row(symbol: "AAPL 12/18/2026 250.00 C", name: "CALL APPLE INC $250 EXP 12/18/26", quantity: "2", price: "3.5", value: dec("700"), kind: .security),
                    Row(symbol: "", name: "Cash", quantity: "", price: "", value: dec("1523.45"), kind: .cash),
                 ]], totals: [dec("7338.45")], transactionsNote: false, bankNote: false),
            Case(name: "vanguard mixed", text: Self.vanguardMixed, accountIds: ["7766", "3344"],
                 accountNames: ["Vanguard …7766", "Vanguard …3344"], day: "2026-09-30",
                 rows: [[
                    Row(symbol: "VFIAX", name: "VANGUARD 500 INDEX ADMIRAL", quantity: "40", price: "520.1", value: dec("20804"), kind: .security),
                    Row(symbol: "VMFXX", name: "VANGUARD FEDERAL MONEY MARKET FUND", quantity: "1500.25", price: "1", value: dec("1500.25"), kind: .cash),
                 ], [
                    Row(symbol: "VFIFX", name: "VANGUARD TARGET RETIREMENT 2050 FUND", quantity: "310.5", price: "30", value: dec("9315"), kind: .security),
                 ]], totals: [dec("22304.25"), dec("9315")], transactionsNote: false, bankNote: true),
        ]
        for c in cases {
            let file = positions(c.text)
            XCTAssertNil(file.failure, c.name)
            XCTAssertEqual(file.preset, .ofx, c.name)
            XCTAssertEqual(file.accounts.map(\.fileAccountId), c.accountIds, c.name)
            XCTAssertEqual(file.accounts.map(\.fileAccountName), c.accountNames, c.name)
            XCTAssertEqual(file.accounts.map(\.maskedId), c.accountIds.map { "…" + $0 }, c.name)
            XCTAssertEqual(file.asOfDate.map(TestSupport.ymd), c.day, c.name)
            XCTAssertEqual(file.asOfDateSource, .content, c.name)
            XCTAssertEqual(file.accounts.map { $0.rows.map { Row(symbol: $0.symbol, name: $0.name, quantity: $0.quantityText,
                                                                  price: $0.priceText, value: $0.value, kind: $0.kind) } }, c.rows, c.name)
            XCTAssertEqual(file.accounts.map(\.total), c.totals, c.name)
            // OFX positions have no cost basis: never guessed.
            XCTAssertTrue(file.accounts.allSatisfy { $0.rows.allSatisfy { $0.costBasisText.isEmpty } }, c.name)
            XCTAssertTrue(file.footnotes.contains(PositionsOFX.costBasisNote), c.name)
            XCTAssertEqual(file.footnotes.contains { $0.contains("investment transaction") }, c.transactionsNote, c.name)
            XCTAssertEqual(file.footnotes.contains(PositionsOFX.bankPartNote), c.bankNote, c.name)
            XCTAssertNil(file.accounts.first?.fileTotal, c.name)
            // Only the last 4 of an account number, anywhere in what is read.
            let everything = "\(try bank(c.text))\(file)"
            for full in ["Z12345678", "4455-1234", "99887766", "11223344", "55554321"] {
                XCTAssertFalse(everything.contains(full), "\(c.name): \(full)")
            }
        }
        XCTAssertEqual(positions(Self.fidelity).footnotes.first, PositionsOFX.transactionsNote(2))
        XCTAssertEqual(PositionsOFX.transactionsNote(1),
                       "The file's 1 investment transaction (buys, sells, dividends) is not imported: only the positions on the file's date are.")
    }

    /// The reader keeps the file's text, the position's kind, line, price date and short flag.
    func testReaderKeepsTheFilesText() throws {
        let file = try bank(Self.fidelity)
        XCTAssertEqual(file.statements, [])
        XCTAssertEqual(file.institution, "Fidelity")
        let s = try XCTUnwrap(file.investments.first)
        XCTAssertEqual(s.lastFour, "5678")
        XCTAssertEqual(s.currency, "USD")
        XCTAssertEqual(s.asOfDate, "2026-10-12")
        XCTAssertEqual(s.availableCashText, "4210.11")
        XCTAssertEqual(s.transactionCount, 2)
        XCTAssertEqual(s.positions.map(\.kind), [.stock, .mutualFund, .mutualFund, .mutualFund, .debt])
        XCTAssertEqual(s.positions.map(\.unitPriceText), ["412.3456", "245.20", "200.00", "1.00", "99.5"], "as written")
        XCTAssertEqual(s.positions.map(\.uniqueId), ["084670702", "922908769", "31617H102", "31617H201", "912828ZZ9"])
        XCTAssertEqual(s.positions.map(\.inSecurityList), [true, true, true, true, false])
        XCTAssertEqual(s.positions.map(\.line), [21, 22, 23, 24, 25], "the line each position starts on")
        XCTAssertEqual(s.positions[0].priceDate, "2026-10-12")
        XCTAssertFalse(s.positions[0].isShort)
        // The underlying's SECID inside OPTINFO isn't the option's.
        let option = try XCTUnwrap(try bank(Self.schwab).investments.first?.positions.last)
        XCTAssertEqual(option.kind, .option)
        XCTAssertEqual(option.sharesPerContract, "100")
        XCTAssertEqual(option.ticker, "AAPL 12/18/2026 250.00 C")
        // Mixed: the bank part is read as in part 1.
        let mixed = try bank(Self.vanguardMixed)
        XCTAssertEqual(mixed.statements.map(\.lastFour), ["4321"])
        XCTAssertEqual(mixed.statements.first?.transactions.count, 1)
        XCTAssertTrue(mixed.hasTransactions)
        XCTAssertTrue(mixed.hasInvestmentPositions)
        XCTAssertEqual(mixed.investments.map(\.asOfDate), ["2026-09-30", nil])
    }

    // MARK: - MKTVAL vs UNITS × UNITPRICE

    /// The file's MKTVAL is the value. It is flagged when it differs from units × price by more than
    /// PositionsCSV's tolerance (max $0.05, 0.1 %; prices are rounded); options × 100 (or SHPERCTRCT),
    /// bonds price % of par. No MKTVAL → units × price, not flagged. Neither → skipped with the reason.
    func testMarketValueUsedAndMismatchFlagged() throws {
        func one(kind: String = "POSSTOCK", units: String, price: String, mkt: String?, info: String = "") -> PositionsFile {
            let mktTag = mkt.map { "<MKTVAL>\($0)" } ?? ""
            return positions("""
                OFXHEADER:100

                <OFX><INVSTMTMSGSRSV1><INVSTMTTRNRS><INVSTMTRS><DTASOF>20261001<CURDEF>USD<INVACCTFROM><ACCTID>A0001111</INVACCTFROM>
                <INVPOSLIST><\(kind)><INVPOS><SECID><UNIQUEID>111111111<UNIQUEIDTYPE>CUSIP</SECID><UNITS>\(units)<UNITPRICE>\(price)\(mktTag)</INVPOS></\(kind)></INVPOSLIST>
                </INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1>
                <SECLISTMSGSRSV1><SECLIST><STOCKINFO><SECINFO><SECID><UNIQUEID>111111111<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>ACME<TICKER>ACME</SECINFO>\(info)</STOCKINFO></SECLIST></SECLISTMSGSRSV1></OFX>
                """)
        }
        struct Case { var name: String; var file: PositionsFile; var value: Decimal?; var flagged: Decimal? }
        let cases = [
            Case(name: "equal", file: one(units: "10", price: "10", mkt: "100.00"), value: 100, flagged: nil),
            Case(name: "rounded price, 3 cents", file: one(units: "1000", price: "12.3456", mkt: "12345.63"), value: dec("12345.63"), flagged: nil),
            Case(name: "over $0.01 but within 0.1 %", file: one(units: "100", price: "200", mkt: "20001.00"), value: 20001, flagged: nil),
            Case(name: "off by $100", file: one(units: "100", price: "200", mkt: "20100.00"), value: 20100, flagged: 100),
            Case(name: "small position off by 6 cents", file: one(units: "1", price: "10", mkt: "10.06"), value: dec("10.06"), flagged: dec("0.06")),
            Case(name: "no MKTVAL", file: one(units: "3", price: "1.255", mkt: nil), value: dec("3.77"), flagged: nil),
            Case(name: "option × 100", file: one(kind: "POSOPT", units: "2", price: "3.5", mkt: "700"), value: 700, flagged: nil),
            Case(name: "option × SHPERCTRCT", file: one(kind: "POSOPT", units: "2", price: "3.5", mkt: nil, info: "<SHPERCTRCT>10"), value: 70, flagged: nil),
            Case(name: "bond % of par", file: one(kind: "POSDEBT", units: "5000", price: "101.25", mkt: nil), value: dec("5062.5"), flagged: nil),
            Case(name: "decimal comma", file: one(units: "2,5", price: "4", mkt: "10,00"), value: 10, flagged: nil),
        ]
        for c in cases {
            let row = c.file.accounts.first?.rows.first
            XCTAssertEqual(row?.value, c.value, c.name)
            let flags = c.file.warningItems.compactMap { item -> Decimal? in
                if case let .priceMismatch(account, holding, difference) = item {
                    XCTAssertEqual(account, "…1111", c.name)
                    XCTAssertEqual(holding, "ACME", c.name)
                    return difference
                }
                return nil
            }
            XCTAssertEqual(flags, c.flagged.map { [$0] } ?? [], c.name)
        }
        XCTAssertEqual(one(units: "2,5", price: "4", mkt: nil).accounts.first?.rows.first?.quantityText, "2.5")
        let flagged = one(units: "100", price: "200", mkt: "20100.00")
        XCTAssertEqual(flagged.warnings, ["…1111 ACME: shares × price differs from the value by $100.00 (file value used)"])

        // Unusable numbers: the position is skipped with its line and reason, nothing guessed.
        let none = one(units: "", price: "", mkt: nil)
        XCTAssertTrue(none.accounts.isEmpty)
        XCTAssertEqual(none.failure, "No positions found in this OFX file.")
        XCTAssertEqual(none.skipped.map(\.reason), ["ACME: no market value (MKTVAL), or units and price"])
        XCTAssertEqual(none.skipped.map(\.row), [4])
        let bad = one(units: "1.234,5", price: "1", mkt: "x")
        XCTAssertEqual(bad.skipped.count, 1)
        XCTAssertTrue(bad.skipped[0].reason.hasPrefix("ACME: UNITS"), bad.skipped[0].reason)
        // A zero position (zero units and value) is left out silently, like a CSV's.
        let zero = one(units: "0", price: "10", mkt: "0")
        XCTAssertEqual(zero.emptyRowCount, 1)
        XCTAssertTrue(zero.skipped.isEmpty)
    }

    // MARK: - SECLIST

    /// A position whose security isn't in SECLIST is named by its CUSIP (no symbol) and flagged; a file
    /// without any SECLIST names every position that way.
    func testMissingSecurityListEntryIsNamedByCUSIPAndFlagged() throws {
        let file = positions(Self.fidelity)
        let bond = try XCTUnwrap(file.accounts.first?.rows.last)
        XCTAssertEqual(bond.symbol, "")
        XCTAssertEqual(bond.name, "912828ZZ9")
        XCTAssertEqual(file.warningItems.filter { if case .notInSecurityList = $0 { return true }; return false },
                       [.notInSecurityList(account: "…5678", id: "912828ZZ9")])
        XCTAssertTrue(file.warnings.contains("…5678 912828ZZ9: not in the file's security list, so it is named by its id (CUSIP). Check it."))

        let withoutList = Self.schwab.replacingOccurrences(
            of: #"<SECLISTMSGSRSV1>[\s\S]*</SECLISTMSGSRSV1>"#, with: "", options: .regularExpression)
        let bare = positions(withoutList)
        XCTAssertEqual(bare.accounts.first?.rows.map(\.name), ["00206R102", "AAPL261218C00250000", "Cash"])
        XCTAssertEqual(bare.accounts.first?.rows.map(\.symbol), ["", "", ""])
        XCTAssertEqual(bare.warningItems.count, 2)
        XCTAssertEqual(bare.accounts.first?.total, dec("7338.45"), "the values are the file's either way")
    }

    // MARK: - Cash

    /// AVAILCASH is a cash line, unless a cash position already holds exactly that amount (Fidelity's core
    /// SPAXX); zero cash adds nothing; a statement with only cash is still an account.
    func testAvailableCashIsOneCashLine() throws {
        XCTAssertEqual(positions(Self.fidelity).accounts[0].rows.filter { $0.kind == .cash }.map(\.symbol), ["SPAXX"],
                       "the same money once")
        let other = positions(Self.fidelity.replacingOccurrences(of: "<AVAILCASH>4210.11", with: "<AVAILCASH>15.00"))
        XCTAssertEqual(other.accounts[0].rows.filter { $0.kind == .cash }.map(\.value), [dec("4210.11"), 15])
        XCTAssertEqual(other.accounts[0].rows.last?.name, "Cash")
        XCTAssertEqual(positions(Self.vanguardMixed).accounts[0].rows.filter { $0.name == "Cash" }, [], "zero cash: no line")
        let cashOnly = positions("""
            OFXHEADER:100

            <OFX><INVSTMTMSGSRSV1><INVSTMTTRNRS><INVSTMTRS><DTASOF>20261001<CURDEF>USD<INVACCTFROM><ACCTID>HSA-0042</INVACCTFROM>
            <INVBAL><AVAILCASH>-12.50</INVBAL></INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1></OFX>
            """)
        XCTAssertEqual(cashOnly.accounts.map(\.fileAccountId), ["0042"])
        XCTAssertEqual(cashOnly.accounts.first?.rows.map(\.value), [dec("-12.5")])
        XCTAssertNotNil(cashOnly.accounts.first?.blockedReason, "a negative total is refused by the plan, as for a CSV")
    }

    // MARK: - Plan (the existing positions pipeline)

    /// The OFX file goes through `PositionsImportPlan` unchanged: key `ofx:<last 4>` (the bank downloads'
    /// scheme), pre-selection by that key, Σ holdings = the value, text and empty cost basis kept, note.
    func testPlanUsesOFXKeyAndKeepsTheText() throws {
        let file = positions(Self.fidelity)
        let fa = try XCTUnwrap(file.accounts.first)
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .ofx, fileAccount: fa), "ofx:5678")
        XCTAssertEqual(PositionsImportPlan.defaultAccountName(fa, preset: .ofx), "Fidelity …5678")
        var noName = fa
        noName.fileAccountName = ""
        XCTAssertEqual(PositionsImportPlan.defaultAccountName(noName, preset: .ofx), "Investments …5678")
        XCTAssertEqual(PositionsImportPlan.noteText(.ofx), "Imported from an OFX file")

        var mine = Account(name: "Brokerage", type: .investment, sortOrder: 0, investmentKindRaw: "brokerage")
        mine.positionsImportKey = "ofx:5678"
        let csvKeyed = Account(name: "Other", type: .investment, sortOrder: 1, positionsImportKey: "fidelity:5678")
        XCTAssertEqual(PositionsImportPlan.suggestedTargets(for: file, accounts: [csvKeyed, mine]), [fa.id: .existing(accountId: mine.id)],
                       "the OFX key, not the CSV preset's key")

        let day = try XCTUnwrap(file.asOfDate)
        let plan = PositionsImportPlan.make(file: file, targets: [fa.id: .newAccount(name: "Fidelity …5678")], day: day,
                                            accounts: [], valuations: [], holdings: [], calendar: F.calendar, now: F.now)
        XCTAssertTrue(plan.canImport)
        XCTAssertEqual(plan.newAccounts.map(\.positionsImportKey), ["ofx:5678"])
        XCTAssertEqual(plan.newAccounts.map(\.investmentKindRaw), ["brokerage"])
        XCTAssertEqual(plan.valuationInserts.map(\.value), [dec("90602.41")])
        XCTAssertEqual(plan.valuationInserts.map(\.note), ["Imported from an OFX file"])
        XCTAssertEqual(plan.holdingInserts.reduce(Decimal(0)) { $0 + $1.value }, plan.valuationInserts[0].value)
        XCTAssertEqual(plan.holdingInserts.map(\.quantityText), ["10.5", "212.123456789012", "100", "4210.11", "10000"])
        XCTAssertEqual(plan.holdingInserts.map(\.costBasisText), ["", "", "", "", ""])
        XCTAssertEqual(PositionsPreset.ofx.rawValue, "ofx")
        XCTAssertNil(PositionsPreset.matching(institution: "OFX download"), "never offered as a brokerage")
    }

    // MARK: - Refusals

    /// Truncated, damaged, other currency, no positions, QIF investment: nothing read.
    func testRefusals() throws {
        let data = Data(Self.fidelity.utf8)
        for cut in [data.count / 3, data.count / 2, data.count - 40] {
            let file = PositionsOFX.parse(data: data.prefix(cut), calendar: F.calendar)
            XCTAssertTrue(file.accounts.isEmpty, "cut at \(cut)")
            XCTAssertEqual(file.failure, ImportRefusal.bankFileUnreadable.message, "cut at \(cut)")
            guard case .failure(.bankFileUnreadable) = ImportReader.read(data.prefix(cut), fileName: "x.qfx") else {
                return XCTFail("a cut-off download is refused")
            }
        }
        // The security list left open at the end (the download stopped before its close tags).
        let open = Self.schwab.replacingOccurrences(of: "</SECLIST></SECLISTMSGSRSV1>\n</OFX>", with: "")
        XCTAssertNotEqual(open, Self.schwab)
        XCTAssertEqual(positions(open).failure, ImportRefusal.bankFileUnreadable.message)

        // Other currency: the statement's CURDEF, or one position priced in another currency.
        let cad = try bank(Self.schwab.replacingOccurrences(of: "<CURDEF>USD</CURDEF>", with: "<CURDEF>CAD</CURDEF>"))
        XCTAssertEqual(cad.investmentForeignCurrency(appCurrency: "USD"), "CAD")
        XCTAssertNil(cad.investmentForeignCurrency(appCurrency: "cad"))
        XCTAssertNil(cad.foreignCurrency(appCurrency: "USD"), "no bank statement")
        let priced = try bank(Self.fidelity.replacingOccurrences(
            of: "<UNITS>10.5<UNITPRICE>412.3456", with: "<UNITS>10.5<UNITPRICE>412.3456<CURRENCY><CURRATE>1.36<CURSYM>cad</CURRENCY>"))
        XCTAssertEqual(priced.investmentForeignCurrency(appCurrency: "USD"), "CAD")
        XCTAssertNil(try bank(Self.fidelity).investmentForeignCurrency(appCurrency: "USD"))

        // No positions and no cash: still an investment download without positions.
        XCTAssertEqual(PositionsOFX.parse(data: try F.data("ofx-investment.ofx")).failure, ImportRefusal.investmentDownload.message)
        XCTAssertTrue(ImportRefusal.investmentDownload.message.contains("positions"))
        // Not OFX at all.
        XCTAssertEqual(PositionsOFX.parse(data: Data("Symbol,Value\nVTI,1\n".utf8)).failure, "This isn't an OFX / QFX download.")
        XCTAssertEqual(PositionsOFX.parse(data: Data("!Type:Bank\nD9/1'25\nT-1\n^\n".utf8)).failure, "This isn't an OFX / QFX download.")
    }

    /// Mutated investment files never crash or hang; whatever reads keeps the file's invariants.
    func testFuzzNeverCrashes() {
        let seeds = [Self.fidelity, Self.schwab, Self.vanguardMixed].map { [UInt8]($0.utf8) }
        let alphabet = Array("<>/POSMFINVUNITSPRICEMKTVAL0123456789.,-SECIDTICKER\r\n ".utf8)
        var rng = ImportFuzzAndPerformanceTests.LCG(state: 2026_11_08_2)
        let start = Date()
        var read = 0
        for _ in 0..<600 {
            var bytes = seeds[rng.int(seeds.count)]
            for _ in 0..<(1 + rng.int(10)) where !bytes.isEmpty {
                let at = rng.int(bytes.count)
                switch rng.int(4) {
                case 0: bytes[at] = UInt8(truncatingIfNeeded: rng.next())
                case 1: bytes.insert(alphabet[rng.int(alphabet.count)], at: at)
                case 2: bytes.remove(at: at)
                default: bytes = Array(bytes.prefix(at))
                }
            }
            let file = PositionsOFX.parse(data: Data(bytes), calendar: F.calendar)
            XCTAssertEqual(file.accounts.isEmpty, file.failure != nil)
            if !file.accounts.isEmpty { read += 1 }
            for a in file.accounts {
                XCTAssertFalse(a.rows.isEmpty)
                XCTAssertLessThanOrEqual(a.fileAccountId.count, 4)
                for r in a.rows {
                    XCTAssertEqual(Valuation.normalize(r.value), r.value)
                    XCTAssertTrue(r.costBasisText.isEmpty)
                }
            }
        }
        XCTAssertGreaterThan(read, 50)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
    }
}
