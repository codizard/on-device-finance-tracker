import XCTest
@testable import FinanceCore

/// Hand-written fixtures per preset, from docs/requirements/PORTFOLIO.md §14.6 ("best known
/// layout", OQ-P2-1); sanitized real exports join them before sign-off (PORT-P2-30).
enum PositionsFixtures {
    /// Two accounts, SPAXX**, Pending Activity, `--` cells, trailing commas, a quoted comma in a
    /// name, a zero row, a bad row, a shares × price mismatch, disclaimer + "Date downloaded".
    static let fidelity = """
    Account Number,Account Name,Symbol,Description,Quantity,Last Price,Last Price Change,Current Value,Today's Gain/Loss Dollar,Today's Gain/Loss Percent,Total Gain/Loss Dollar,Total Gain/Loss Percent,Percent Of Account,Cost Basis Total,Average Cost Basis,Type,
    Z12345678,Individual,SPAXX**,HELD IN MONEY MARKET,,,,$4210.11,,,,,5.44%,,,Cash,
    Z12345678,Individual,VTI,VANGUARD INDEX FDS TOTAL STK MKT,212.5,$245.20,+$1.10,"$52,105.00",+$233.75,+0.45%,+$10105.00,+24.06%,67.38%,"$42,000.00",$197.65,Cash,
    Z12345678,Individual,VXUS,VANGUARD TOTAL INTL STOCK ETF,331.12345678,$61.34,-$0.12,"$20,311.11",-$39.73,-0.20%,+$311.11,+1.55%,26.27%,"$20,000.00",$60.40,Cash,
    Z12345678,Individual,BRK.B,"BERKSHIRE HATHAWAY INC, CLASS B",2,$410.00,--,$821.00,--,--,--,--,1.06%,--,--,Margin,
    Z12345678,Individual,Pending Activity,,,,,-$120.00,,,,,,,,,
    Z87659012,ROTH IRA,FCASH**,CASH,,,,$500.00,,,,,2.44%,,,Cash,
    Z87659012,ROTH IRA,FXAIX,FIDELITY 500 INDEX FUND,100,$200.00,--,"$20,000.00",--,--,--,--,97.56%,--,--,Cash,
    Z87659012,ROTH IRA,OLD,OLD POSITION,0,$1.00,,$0.00,,,,,,,,Cash,
    Z87659012,ROTH IRA,BAD,BAD FUND,abc,$1.00,,$5.00,,,,,,,,Cash,

    "The data and information in this spreadsheet is provided to you solely for your use and is not for distribution. The information is not intended to provide tax, legal or investment advice."
    "Brokerage services are provided by Fidelity Brokerage Services LLC (FBS), 900 Salem Street, Smithfield, RI 02917."

    "Date downloaded Oct-12-2026 10:15 a.m ET"
    """

    /// An older header (no Average Cost Basis, no Type) after two preamble lines; no date.
    static let fidelityOlder = """
    Brokerage positions
    As requested

    Account Number,Account Name,Symbol,Description,Quantity,Last Price,Last Price Change,Current Value,Today's Gain/Loss Dollar,Today's Gain/Loss Percent,Total Gain/Loss Dollar,Total Gain/Loss Percent,Percent Of Account,Cost Basis Total
    X11112222,Individual,AAPL,APPLE INC,10,$250.00,+$1.00,"$2,500.00",+$10.00,+0.40%,+$500.00,+25.00%,100.00%,"$2,000.00"
    """

    static let schwabSingle = """
    "Positions for account Individual ...123 as of 10:15 AM ET, 10/12/2026"

    "Symbol","Description","Quantity","Price","Price Change %","Price Change $","Market Value","Day Change %","Day Change $","Cost Basis","Gain/Loss %","Gain/Loss $","Ratings","Reinvest Dividends?","Capital Gains?","% Of Account","Security Type",
    "SCHB","SCHWAB US BROAD MARKET ETF","100","$60.00","0.5%","$0.30","$6,000.00","0.5%","$30.00","$5,000.00","20%","$1,000.00","--","No","N/A","57.14%","ETF",
    "MSFT","MICROSOFT CORP","10","$400.00","-0.2%","-$0.80","$4,000.00","-0.2%","-$8.00","$3,000.00","33.33%","$1,000.00","A","No","N/A","38.1%","Equity",
    "Cash & Cash Investments","--","--","--","--","--","$500.00","--","--","--","--","--","--","--","--","4.76%","Cash and Money Market",
    "Account Total","--","--","--","--","--","$10,500.00","--","--","$8,000.00","--","--","--","--","--","--","--",
    """

    /// All-accounts: the newer header variant, unquoted title with a comma, 3 accounts, the third
    /// with a file total that doesn't match its rows.
    static let schwabAll = """
    Positions for All-Accounts as of 09:00 PM ET, 10/11/2026

    Individual ...123
    Symbol,Description,Qty (Quantity),Price,Mkt Val (Market Value),Cost Basis,Security Type
    SCHB,SCHWAB US BROAD MARKET ETF,100,$60.00,"$6,000.00","$5,000.00",ETF
    Cash & Cash Investments,--,--,--,$500.00,--,Cash and Money Market
    Account Total,--,--,--,"$6,500.00",--,

    Roth IRA ...456
    Symbol,Description,Qty (Quantity),Price,Mkt Val (Market Value),Cost Basis,Security Type
    SWVXX,SCHWAB VALUE ADVANTAGE MONEY INV,1000,$1.00,"$1,000.00",--,Money Market
    Account Total,--,--,--,"$1,000.00",--,

    Joint ...789
    Symbol,Description,Qty (Quantity),Price,Mkt Val (Market Value),Cost Basis,Security Type
    AAPL,APPLE INC,10,$250.00,"$2,500.00","$2,000.00",Equity
    Account Total,--,--,--,"$2,600.00",--,
    """

    static let vanguard = """
    Account Number,Investment Name,Symbol,Shares,Share Price,Total Value,
    12345678,VANGUARD FEDERAL MONEY MARKET INVESTOR CL,VMFXX,1520.33,1,1520.33,
    12345678,VANGUARD TOTAL STOCK MARKET INDEX ADMIRAL,VTSAX,100.5,120.10,12070.05,
    87654321,VANGUARD 500 INDEX ADMIRAL,VFIAX,10,500,5000,



    Account Number,Trade Date,Settlement Date,Transaction Type,Transaction Description,Investment Name,Symbol,Shares,Share Price,Principal Amount,Commission Fees,Net Amount,Accrued Interest,Account Type,
    12345678,2026-10-01,2026-10-02,Buy,Buy,VANGUARD TOTAL STOCK MARKET INDEX ADMIRAL,VTSAX,1,120,-120,0,-120,0,CASH,
    """

    /// 401(k)-style: synonyms everywhere, a fund without a symbol, a value-only row, a date column.
    static let genericSynonyms = """
    Plan_Name,Fund,Ticker,Units,NAV,Ending Balance,As Of
    401k Plan,Target Date 2050 Trust,,1000.123,25.50,25503.14,10/10/2026
    401k Plan,Stable Value Fund,,,,1200.00,10/10/2026
    """
}

final class PositionsCSVTests: XCTestCase {
    private let cal = TestSupport.calendar
    private func dec(_ s: String) -> Decimal { TestSupport.dec(s) }

    // MARK: Fidelity

    func testFidelityMultiAccount() throws {
        let f = PositionsCSV.parse(text: PositionsFixtures.fidelity, preset: .fidelity, calendar: cal)
        XCTAssertNil(f.failure)
        XCTAssertEqual(f.accounts.map(\.fileAccountId), ["Z12345678", "Z87659012"])
        XCTAssertEqual(f.accounts.map(\.fileAccountName), ["Individual", "ROTH IRA"])
        XCTAssertEqual(f.accounts.map(\.maskedId), ["…5678", "…9012"])
        let a = f.accounts[0]
        XCTAssertEqual(a.rows.map(\.symbol), ["SPAXX", "VTI", "VXUS", "BRK.B", "Pending Activity"])
        XCTAssertEqual(a.rows.map(\.kind), [.cash, .security, .security, .security, .pending])
        XCTAssertEqual(a.rows.map(\.value), [dec("4210.11"), dec("52105"), dec("20311.11"), dec("821"), dec("-120")])
        XCTAssertEqual(a.rows[1].quantityText, "212.5")
        XCTAssertEqual(a.rows[1].priceText, "245.2")
        XCTAssertEqual(a.rows[1].costBasisText, "42000")
        XCTAssertEqual(a.rows[2].quantityText, "331.12345678")
        XCTAssertEqual(a.rows[3].name, "BERKSHIRE HATHAWAY INC, CLASS B")
        XCTAssertEqual(a.rows[3].costBasisText, "")     // "--"
        XCTAssertEqual(a.rows[0].quantityText, "")
        XCTAssertEqual(a.rows[0].name, "HELD IN MONEY MARKET")
        XCTAssertEqual(a.rows[4].quantityText, "")
        XCTAssertEqual(a.total, dec("77327.22"))
        XCTAssertNil(a.fileTotal)
        XCTAssertEqual(a.rows.map(\.line), [2, 3, 4, 5, 6])

        let b = f.accounts[1]
        XCTAssertEqual(b.rows.map(\.symbol), ["FCASH", "FXAIX"])
        XCTAssertEqual(b.rows.map(\.kind), [.cash, .security])
        XCTAssertEqual(b.total, dec("20500"))
        XCTAssertEqual(f.emptyRowCount, 1)              // OLD: zero value, zero shares
        XCTAssertEqual(f.skipped, [SkippedRow(row: 10, reason: "Quantity: Not a number: 'abc'")])

        // BRK.B: 2 × 410 = 820 vs file 821 → warning; VTI etc. match.
        XCTAssertEqual(f.warnings, ["…5678 BRK.B: shares × price differs from the value by $1.00 (file value used)"])
        XCTAssertEqual(a.warnings, f.warnings)

        XCTAssertEqual(f.asOfDateSource, .content)
        XCTAssertEqual(TestSupport.ymd(try XCTUnwrap(f.asOfDate)), "2026-10-12")
        XCTAssertTrue(f.columnMapping.contains(PositionsColumnMatch(field: "Value", header: "Current Value")))
    }

    /// Sign-off finding 2: description words make a row cash only without a real share price.
    func testCashWordsNeedNoSharePrice() {
        let text = """
        Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value
        Z1,Individual,COWZ,PACER US CASH COWS 100 ETF,10,$55.00,$550.00
        Z1,Individual,XYZ,CASH RESERVE,,,$100.00
        Z1,Individual,MMF,TREASURY SWEEP,250,$1.00,$250.00
        Z1,Individual,SPAXX**,ANYTHING,,,$10.00
        """
        let f = PositionsCSV.parse(text: text, preset: .fidelity, calendar: cal)
        XCTAssertEqual(f.accounts[0].rows.map(\.symbol), ["COWZ", "XYZ", "MMF", "SPAXX"])
        XCTAssertEqual(f.accounts[0].rows.map(\.kind), [.security, .cash, .cash, .cash])
        XCTAssertEqual(f.accounts[0].rows[0].quantityText, "10")
        let generic = PositionsCSV.parse(text: PositionsFixtures.genericSynonyms, preset: .generic, calendar: cal)
        XCTAssertEqual(generic.columnMapping.filter { $0.header == "Plan_Name" }.map(\.field), ["Account"], "no duplicate line")
        // Warnings carry their amounts (sign-off finding 4).
        let mismatch = PositionsCSV.parse(text: "Account Number,Symbol,Quantity,Last Price,Current Value\nZ1,A,2,$410,$821\n",
                                          preset: .fidelity, calendar: cal)
        XCTAssertEqual(mismatch.warningItems, [.priceMismatch(account: "…Z1", holding: "A", difference: 1)])
        XCTAssertEqual(mismatch.warningItems[0].text(money: { "€\($0)" }), "…Z1 A: shares × price differs from the value by €1 (file value used)")
    }

    func testFidelityOlderHeaderAfterPreamble() {
        let f = PositionsCSV.parse(text: PositionsFixtures.fidelityOlder, preset: .fidelity, calendar: cal)
        XCTAssertEqual(f.accounts.count, 1)
        XCTAssertEqual(f.accounts[0].rows.map(\.symbol), ["AAPL"])
        XCTAssertEqual(f.accounts[0].rows[0].costBasisText, "2000")
        XCTAssertEqual(f.accounts[0].rows[0].line, 5)
        XCTAssertNil(f.asOfDate)
        XCTAssertEqual(f.asOfDateSource, PositionsDateSource.none)
        XCTAssertEqual(f.skipped, [])
    }

    func testFidelityWithoutBlankBeforeDisclaimerStopsAtProse() {
        let text = PositionsFixtures.fidelityOlder + "\n\"The data and information in this spreadsheet is provided to you solely for your use.\"\n"
        let f = PositionsCSV.parse(text: text, preset: .fidelity, calendar: cal)
        XCTAssertEqual(f.accounts.map(\.rows.count), [1])
        XCTAssertEqual(f.skipped, [])
    }

    // MARK: Schwab

    func testSchwabSingleAccount() throws {
        let f = PositionsCSV.parse(text: PositionsFixtures.schwabSingle, preset: .schwab, calendar: cal)
        XCTAssertEqual(f.accounts.count, 1)
        let a = f.accounts[0]
        XCTAssertEqual(a.fileAccountId, "123")
        XCTAssertEqual(a.fileAccountName, "Individual")
        XCTAssertEqual(a.rows.map(\.symbol), ["SCHB", "MSFT", "Cash & Cash Investments"])
        XCTAssertEqual(a.rows.map(\.kind), [.security, .security, .cash])
        XCTAssertEqual(a.rows[0].costBasisText, "5000")
        XCTAssertEqual(a.fileTotal, 10500)
        XCTAssertEqual(a.total, 10500)
        XCTAssertEqual(f.warnings, [])
        XCTAssertEqual(TestSupport.ymd(try XCTUnwrap(f.asOfDate)), "2026-10-12")
        XCTAssertEqual(f.asOfDateSource, .content)
    }

    func testSchwabAllAccountsBothVariantsAndTotalMismatch() throws {
        let f = PositionsCSV.parse(text: PositionsFixtures.schwabAll, preset: .schwab, calendar: cal)
        XCTAssertEqual(f.accounts.map(\.fileAccountId), ["123", "456", "789"])
        XCTAssertEqual(f.accounts.map(\.fileAccountName), ["Individual", "Roth IRA", "Joint"])
        XCTAssertEqual(f.accounts.map(\.total), [6500, 1000, 2500])
        XCTAssertEqual(f.accounts.map(\.fileTotal), [6500, 1000, 2600])
        XCTAssertEqual(f.accounts[1].rows[0].kind, .cash)   // SWVXX
        XCTAssertEqual(f.accounts[0].rows[1].kind, .cash)
        XCTAssertEqual(f.warnings, ["…789: Rows add up to $2,500.00; the file says $2,600.00"])
        XCTAssertEqual(TestSupport.ymd(try XCTUnwrap(f.asOfDate)), "2026-10-11")
        XCTAssertTrue(f.columnMapping.contains(PositionsColumnMatch(field: "Quantity", header: "Qty (Quantity)")))
        XCTAssertTrue(f.columnMapping.contains(PositionsColumnMatch(field: "Value", header: "Mkt Val (Market Value)")))
    }

    func testSchwabWithoutTitleIsOneUnnamedAccount() {
        let text = "Symbol,Description,Quantity,Price,Market Value\nVTI,VANGUARD,1,$10.00,$10.00\n"
        let f = PositionsCSV.parse(text: text, preset: .schwab, calendar: cal)
        XCTAssertEqual(f.accounts.count, 1)
        XCTAssertEqual(f.accounts[0].fileAccountId, "")
        XCTAssertEqual(f.accounts[0].maskedId, "")
        XCTAssertNil(PositionsImportPlan.importKey(preset: .schwab, fileAccountId: f.accounts[0].fileAccountId))
    }

    // MARK: Vanguard

    func testVanguardSecondBlockIgnoredAndCRLF() {
        let crlf = PositionsFixtures.vanguard.replacingOccurrences(of: "\n", with: "\r\n")
        for text in [PositionsFixtures.vanguard, crlf] {
            let f = PositionsCSV.parse(text: text, preset: .vanguard, calendar: cal)
            XCTAssertEqual(f.accounts.map(\.fileAccountId), ["12345678", "87654321"])
            XCTAssertEqual(f.accounts.map(\.fileAccountName), ["Vanguard …5678", "Vanguard …4321"])
            XCTAssertEqual(f.accounts[0].rows.map(\.kind), [.cash, .security])
            XCTAssertEqual(f.accounts[0].rows.map(\.value), [dec("1520.33"), dec("12070.05")])
            XCTAssertEqual(f.accounts[0].rows[1].quantityText, "100.5")
            XCTAssertEqual(f.accounts[0].rows[1].priceText, "120.1")
            XCTAssertEqual(f.accounts[1].total, 5000)
            XCTAssertNil(f.asOfDate)
            XCTAssertEqual(f.skipped, [])
            XCTAssertEqual(f.warnings, [])
        }
    }

    // MARK: Generic

    func testGenericSynonymsMappingAndDate() throws {
        let f = PositionsCSV.parse(text: PositionsFixtures.genericSynonyms, preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts.count, 1)
        let a = f.accounts[0]
        XCTAssertEqual(a.fileAccountId, "401k Plan")
        XCTAssertEqual(a.rows.map(\.name), ["Target Date 2050 Trust", "Stable Value Fund"])
        XCTAssertEqual(a.rows.map(\.symbol), ["", ""])
        XCTAssertEqual(a.rows.map(\.value), [dec("25503.14"), dec("1200")])
        XCTAssertEqual(a.rows[0].quantityText, "1000.123")
        XCTAssertEqual(a.rows[0].priceText, "25.5")
        XCTAssertEqual(TestSupport.ymd(try XCTUnwrap(f.asOfDate)), "2026-10-10")
        let mapping = Dictionary(uniqueKeysWithValues: f.columnMapping.map { ($0.field, $0.header) })
        XCTAssertEqual(mapping["Value"], "Ending Balance")
        XCTAssertEqual(mapping["Quantity"], "Units")
        XCTAssertEqual(mapping["Price"], "NAV")
        XCTAssertEqual(mapping["Name"], "Fund")
        XCTAssertEqual(mapping["Symbol"], "Ticker")
        XCTAssertEqual(mapping["Account"], "Plan_Name")
        XCTAssertEqual(mapping["Date"], "As Of")
    }

    func testGenericBalanceOnlyNoAccountColumn() {
        let f = PositionsCSV.parse(text: "Name,Balance\nBitcoin,0.5\nEthereum,2\n", preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts.count, 1)
        XCTAssertEqual(f.accounts[0].fileAccountId, "")
        XCTAssertEqual(f.accounts[0].rows.map(\.value), [dec("0.5"), 2])
        // The mapping makes a wrong guess visible (coins read as dollars).
        XCTAssertEqual(f.columnMapping, [PositionsColumnMatch(field: "Name", header: "Name"),
                                         PositionsColumnMatch(field: "Value", header: "Balance")])
    }

    func testGenericQuantityTimesPriceWhenNoValue() {
        let f = PositionsCSV.parse(text: "Symbol,Shares,Price\nVTI,10.5,245.123\nVXUS,1,--\n", preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts[0].rows.map(\.value), [dec("2573.79")])   // 2573.7915 → .plain
        XCTAssertEqual(f.skipped, [SkippedRow(row: 3, reason: "No value or quantity and price")])
    }

    func testNegativeAndParenthesisedValuesAndNegativeTotalBlocks() {
        let f = PositionsCSV.parse(text: "Symbol,Value\nAAA,(500.00)\nBBB,100.00-\nCCC,$50\n", preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts[0].rows.map(\.value), [-500, -100, 50])
        XCTAssertEqual(f.accounts[0].total, -550)
        XCTAssertEqual(f.accounts[0].blockedReason, "The total is negative (-$550.00); a value can't be below zero.")
    }

    func testGenericSkipsRowsWithoutSymbolOrName() {
        let f = PositionsCSV.parse(text: "Symbol,Name,Value\n,,12\nX,,1\n", preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts[0].rows.map(\.symbol), ["X"])
        XCTAssertEqual(f.skipped, [SkippedRow(row: 2, reason: "No symbol or name")])
    }

    // MARK: Decoding

    func testBOMAndLatin1() {
        let bom = PositionsCSV.parse(text: "\u{FEFF}" + PositionsFixtures.schwabSingle, preset: .schwab, calendar: cal)
        XCTAssertEqual(bom.accounts.first?.rows.count, 3)
        var bomData = Data([0xEF, 0xBB, 0xBF])
        bomData.append(Data(PositionsFixtures.fidelityOlder.utf8))
        XCTAssertEqual(PositionsCSV.parse(data: bomData, preset: .fidelity, calendar: cal).accounts.first?.rows.count, 1)

        let latin1 = "Symbol,Name,Value\nGLE,Soci\u{E9}t\u{E9} G\u{E9}n\u{E9}rale,100\n"
        let data = latin1.data(using: .isoLatin1)!
        XCTAssertNil(String(data: data, encoding: .utf8))
        let f = PositionsCSV.parse(data: data, preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts.first?.rows.first?.name, "Soci\u{E9}t\u{E9} G\u{E9}n\u{E9}rale")
    }

    // MARK: Failures and limits

    func testNoHeaderGivesOneReason() {
        let f = PositionsCSV.parse(text: PositionsFixtures.vanguard, preset: .schwab, calendar: cal)
        XCTAssertEqual(f.accounts, [])
        XCTAssertEqual(f.failure, "No positions found in this file for the Schwab format. Try Other.")
        XCTAssertEqual(f.skipped.count, 1)
        XCTAssertEqual(PositionsCSV.parse(text: "", preset: .generic, calendar: cal).accounts, [])
    }

    func testHeaderAfterLine50IsNotFound() {
        let text = String(repeating: "preamble\n", count: 50) + PositionsFixtures.fidelityOlder
        XCTAssertNotNil(PositionsCSV.parse(text: text, preset: .fidelity, calendar: cal).failure)
        let ok = String(repeating: "preamble\n", count: 45) + PositionsFixtures.fidelityOlder
        XCTAssertEqual(PositionsCSV.parse(text: ok, preset: .fidelity, calendar: cal).accounts.count, 1)
    }

    func testSizeLimitsRefuse() {
        let big = String(repeating: "x", count: PositionsCSV.maxBytes + 1)
        let f = PositionsCSV.parse(text: big, preset: .generic, calendar: cal)
        XCTAssertEqual(f.accounts, [])
        XCTAssertTrue(f.failure?.contains("5 MB") == true)
        XCTAssertTrue(PositionsCSV.parse(data: Data(big.utf8), preset: .generic, calendar: cal).failure?.contains("5 MB") == true)
        let rows = "Symbol,Value\n" + String(repeating: "A,1\n", count: PositionsCSV.maxRows)
        XCTAssertTrue(PositionsCSV.parse(text: rows, preset: .generic, calendar: cal).failure?.contains("20,000") == true)
        let fewer = "Symbol,Value\n" + String(repeating: "A,1\n", count: PositionsCSV.maxRows - 1)
        XCTAssertEqual(PositionsCSV.parse(text: fewer, preset: .generic, calendar: cal).accounts.first?.rows.count,
                       PositionsCSV.maxRows - 1)
    }

    func testDateFromFileName() {
        func ymd(_ name: String) -> String? { PositionsCSV.dateFromFileName(name, calendar: cal).map(TestSupport.ymd) }
        XCTAssertEqual(ymd("Portfolio_Positions_Oct-12-2026.csv"), "2026-10-12")
        XCTAssertEqual(ymd("Individual-Positions-2026-10-11-101500.csv"), "2026-10-11")
        XCTAssertEqual(ymd("positions 10-09-2026.csv"), "2026-10-09")
        XCTAssertNil(ymd("OfxDownload.csv"))
        XCTAssertNil(ymd("Positions_Feb-30-2026.csv"))
    }

    // MARK: Fuzz (P2-GR-15)

    /// 1,000 seeded mutations of every fixture plus random bytes: no crash, no hang, invariants hold.
    func testFuzzNeverCrashes() {
        var rng = SplitMix64(seed: 0xF022_2026)
        let fixtures = [PositionsFixtures.fidelity, PositionsFixtures.fidelityOlder, PositionsFixtures.schwabSingle,
                        PositionsFixtures.schwabAll, PositionsFixtures.vanguard, PositionsFixtures.genericSynonyms]
        let alphabet = Array("\",\n\r$()-+%.0123456789--n/a*\u{FEFF}\u{0}é€£ \tTotalPending Activity**CASH...")
        let started = Date()
        for i in 0..<1000 {
            var input: [Character]
            if i % 10 == 9 {
                input = (0..<rng.int(0...400)).map { _ in alphabet[rng.int(0...(alphabet.count - 1))] }
            } else {
                input = Array(fixtures[i % fixtures.count])
                for _ in 0..<rng.int(1...12) {
                    guard !input.isEmpty else { break }
                    let at = rng.int(0...(input.count - 1))
                    switch rng.int(0...4) {
                    case 0: input.insert(alphabet[rng.int(0...(alphabet.count - 1))], at: at)
                    case 1: input.remove(at: at)
                    case 2: input.removeSubrange(at..<min(input.count, at + rng.int(1...40)))
                    case 3: input.insert(contentsOf: input[at..<min(input.count, at + rng.int(1...80))], at: at)
                    default: input[at] = alphabet[rng.int(0...(alphabet.count - 1))]
                    }
                }
            }
            let text = String(input)
            let preset = PositionsPreset.allCases[i % 4]
            let f = PositionsCSV.parse(text: text, preset: preset, calendar: cal)
            XCTAssertEqual(f.accounts.isEmpty, f.failure != nil)
            for a in f.accounts {
                XCTAssertFalse(a.rows.isEmpty)
                for r in a.rows { XCTAssertEqual(Valuation.normalize(r.value), r.value) }
            }
            // Random bytes through the Data entry point too.
            let bytes = Data((0..<rng.int(0...200)).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            _ = PositionsCSV.parse(data: bytes, preset: preset, calendar: cal)
            // And the plan over whatever came out.
            let targets = Dictionary(uniqueKeysWithValues: f.accounts.map { ($0.id, PositionsImportTarget.newAccount(name: $0.fileAccountName)) })
            let plan = PositionsImportPlan.make(file: f, targets: targets, day: TestSupport.date(2026, 10, 12),
                                                accounts: [], valuations: [], holdings: [], calendar: cal,
                                                now: TestSupport.date(2026, 10, 13))
            for v in plan.valuationInserts {
                let sum = plan.holdingInserts.filter { $0.valuationId == v.id }.reduce(Decimal(0)) { $0 + $1.value }
                XCTAssertEqual(sum, v.value)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 30, "fuzz must stay time-bounded")
    }

    /// Wells Fargo and Chase (the household's brokers) read with the generic rules under their own
    /// id, so the remembered mapping is per broker; messages and notes name the broker.
    func testWellsFargoAndChaseUseGenericRulesWithTheirOwnId() {
        let text = """
        Account Number,Symbol,Description,Quantity,Price,Market Value
        WF-00981234,VTI,VANGUARD TOTAL STOCK MKT ETF,10,250.00,2500.00
        WF-00981234,COWZ,PACER US CASH COWS 100 ETF,2,55.00,110.00
        """
        for preset in [PositionsPreset.wellsFargo, .chase] {
            XCTAssertTrue(preset.usesGenericRules)
            let f = PositionsCSV.parse(text: text, preset: preset, calendar: cal)
            XCTAssertEqual(f.accounts.count, 1, "\(preset)")
            XCTAssertEqual(f.accounts.first?.rows.map(\.symbol), ["VTI", "COWZ"])
            XCTAssertEqual(f.accounts.first?.total, 2610)
            XCTAssertEqual(PositionsImportPlan.importKey(preset: preset, fileAccount: f.accounts[0]),
                           "\(preset.rawValue):1234")
            XCTAssertEqual(PositionsImportPlan.noteText(preset), "Imported from \(preset.displayName) file")
        }
        XCTAssertFalse(PositionsPreset.fidelity.usesGenericRules)
        XCTAssertEqual(PositionsPreset.generic.displayName, "Other")
    }
}
