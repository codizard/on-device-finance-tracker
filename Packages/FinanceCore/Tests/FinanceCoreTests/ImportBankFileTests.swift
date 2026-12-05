import XCTest
@testable import FinanceCore

/// Import I4 part 1 (IMPORT.md IMP-44, IMP-10, IMP-13, IMP-16, IMP-20, IMP-GR-9): OFX 1.x / 2.x, QFX and
/// QIF read into the same rows and plans as every other file; malformed, investment, huge and
/// other-currency files refused with nothing read.
final class ImportBankFileTests: XCTestCase {
    typealias F = ImportFixtures

    private func bank(_ name: String) throws -> (ImportTable, BankFile) {
        let table = try F.table(name)
        return (table, try XCTUnwrap(table.bankFile, name))
    }

    private func parse(_ name: String, format: ImportFormat? = nil, names: [String] = []) throws -> ImportParseResult {
        let (_, file) = try bank(name)
        return BankFileParser.parse(file, format: format ?? file.format, accountNames: names, fileName: name,
                                    calendar: F.calendar, now: F.now)
    }

    // MARK: - OFX / QFX

    func testOFXFilesReadToStatements() throws {
        struct Case { var file: String; var kind: BankStatement.AccountKind; var lastFour: String; var institution: String
            var rows: Int; var ledger: Decimal; var ledgerDate: String; var name: String; var key: String }
        let cases = [
            Case(file: "ofx1-checking.ofx", kind: .checking, lastFour: "6789", institution: "Wells Fargo", rows: 6,
                 ledger: Decimal(string: "4321.05")!, ledgerDate: "2025-09-30", name: "Wells Fargo checking …6789", key: "ofx:6789"),
            Case(file: "ofx2-card.ofx", kind: .creditCard, lastFour: "5678", institution: "Citi", rows: 4,
                 ledger: Decimal(string: "-1250.40")!, ledgerDate: "2025-10-01", name: "Citi card …5678", key: "ofx:5678"),
            Case(file: "chase-card.qfx", kind: .creditCard, lastFour: "9012", institution: "B1", rows: 3,
                 ledger: Decimal(string: "-358.70")!, ledgerDate: "2025-09-30", name: "B1 card …9012", key: "ofx:9012"),
        ]
        for c in cases {
            let (table, file) = try bank(c.file)
            XCTAssertEqual(table.encoding, .ofx, c.file)
            XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(table, fileName: c.file)), .use(.transactions(.ofx)), c.file)
            XCTAssertEqual(file.kind, .ofx)
            XCTAssertEqual(file.institution, c.institution, c.file)
            XCTAssertEqual(file.statements.count, 1, c.file)
            let s = file.statements[0]
            XCTAssertEqual(s.kind, c.kind, c.file)
            XCTAssertEqual(s.lastFour, c.lastFour, c.file)
            XCTAssertEqual(s.currency, "USD", c.file)
            XCTAssertEqual(s.transactions.count, c.rows, c.file)
            XCTAssertEqual(s.ledgerBalance, c.ledger, c.file)
            XCTAssertEqual(s.ledgerDate, c.ledgerDate, c.file)
            XCTAssertEqual(s.defaultName(institution: file.institution, fileName: c.file), c.name, c.file)
            XCTAssertEqual(file.sourceKey(s, fileName: c.file), c.key, c.file)
            // Never the full account number.
            XCTAssertFalse("\(file)".contains("123456789"), c.file)
            XCTAssertFalse("\(file)".contains("4111111111115678"), c.file)
        }
    }

    func testOFXCheckingRows() throws {
        let parsed = try parse("ofx1-checking.ofx", names: ["Checking"])
        XCTAssertEqual(parsed.rows.map(\.description), ["ACME CORP PAYROLL", "SAFEWAY #1234", "CHECK 1043",
                                                        "ONLINE TRANSFER TO SAVINGS", "BEN & JERRY'S"])
        XCTAssertEqual(parsed.rows.map(\.signedAmount), [2500, Decimal(string: "-54.20")!, -1200, -300, Decimal(string: "-18.75")!])
        XCTAssertEqual(parsed.rows.map(\.type), [.income, .expense, .expense, .expense, .expense])
        XCTAssertEqual(parsed.rows.map(\.date), [F.day(2025, 9, 1), F.day(2025, 9, 3), F.day(2025, 9, 10), F.day(2025, 9, 15),
                                                 F.day(2025, 9, 20)], "the day as the bank writes it")
        XCTAssertTrue(parsed.rows.allSatisfy { $0.accountName == "Checking" })
        XCTAssertEqual(parsed.rows[0].notes, "DIRECT DEP")
        XCTAssertEqual(parsed.rows[2].notes, "Check 1043")
        XCTAssertEqual(parsed.rows[3].marker, .transfer, "XFER")
        XCTAssertEqual(parsed.rows[4].notes, "Café visit", "Windows-1252 read right")
        // FITID: the repeated transaction is added once and listed.
        XCTAssertEqual(parsed.errors.count, 1)
        XCTAssertEqual(parsed.errors[0].line, 6)
        XCTAssertTrue(parsed.errors[0].reason.contains("twice"), parsed.errors[0].reason)
        // LEDGERBAL on the newest row's day → that row's balance after.
        XCTAssertEqual(parsed.rows.last?.balanceAfter, Decimal(string: "4321.05"))
        XCTAssertEqual(parsed.rows.dropLast().compactMap(\.balanceAfter), [])
        XCTAssertNil(parsed.dateQuestion)
    }

    /// Guardrails B2: banks reuse FITIDs (per-day sequences, pending → posted, reversals). Only a twin with
    /// the same date, amount and payee is skipped; the same id with other details keeps both, flagged.
    func testSameFITIDDifferentDetailsKeepsBothFlagged() throws {
        func ofx(_ trns: [(amount: String, name: String)]) -> String {
            let body = trns.map { t in
                "<STMTTRN>\n<TRNTYPE>DEBIT\n<DTPOSTED>20250920\n<TRNAMT>\(t.amount)\n<FITID>SEQ1\n<NAME>\(t.name)\n</STMTTRN>"
            }.joined(separator: "\n")
            return """
            OFXHEADER:100
            DATA:OFXSGML
            VERSION:102

            <OFX>
            <BANKMSGSRSV1><STMTTRNRS><STMTRS>
            <CURDEF>USD
            <BANKACCTFROM>
            <BANKID>121000248
            <ACCTID>000123456789
            <ACCTTYPE>CHECKING
            </BANKACCTFROM>
            <BANKTRANLIST>
            \(body)
            </BANKTRANLIST>
            </STMTRS></STMTTRNRS></BANKMSGSRSV1>
            </OFX>
            """
        }
        func parse(_ text: String) throws -> ImportParseResult {
            guard case let .success(table) = ImportReader.read(Data(text.utf8), fileName: "x.ofx") else {
                XCTFail("refused"); throw CocoaError(.fileReadCorruptFile)
            }
            let file = try XCTUnwrap(table.bankFile)
            return BankFileParser.parse(file, format: file.format, accountNames: ["Checking"], fileName: "x.ofx",
                                        calendar: F.calendar, now: F.now)
        }
        // Same id, other amount: two transactions, both flagged with the reason, nothing listed as a repeat.
        let differ = try parse(ofx([("-10.00", "SAFEWAY"), ("-25.00", "SAFEWAY")]))
        XCTAssertEqual(differ.rows.map(\.signedAmount), [-10, -25])
        XCTAssertEqual(differ.rows.map(\.reviewReason), [BankFileParser.sameIdDifferentDetails, BankFileParser.sameIdDifferentDetails])
        XCTAssertEqual(BankFileParser.sameIdDifferentDetails, "Same bank id as another row, different details — check it")
        XCTAssertEqual(differ.errors, [])
        // …and the plan adds both, flagged for review, the reason listed.
        let plan = ImportPlan.make(format: .ofx, rows: differ.rows, unreadable: differ.errors,
                                   choices: ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(
                                       rows: differ.rows, existing: ImportExisting(accounts: [], categories: [], transactions: []))),
                                   existing: ImportExisting(accounts: [], categories: [], transactions: []),
                                   calendar: F.calendar, now: F.now, flagsEveryRow: false)
        XCTAssertEqual(plan.transactions.count, 2)
        XCTAssertTrue(plan.transactions.allSatisfy(\.needsReview))
        XCTAssertEqual(plan.warnings.filter { $0.contains(BankFileParser.sameIdDifferentDetails) }.count, 2, "\(plan.warnings)")
        // Same id, other payee: also both.
        let otherPayee = try parse(ofx([("-10.00", "SAFEWAY"), ("-10.00", "SHELL")]))
        XCTAssertEqual(otherPayee.rows.count, 2)
        XCTAssertTrue(otherPayee.rows.allSatisfy { $0.reviewReason != nil })
        // An identical twin: one row, the repeat listed with the old reason, no flag.
        let twin = try parse(ofx([("-10.00", "SAFEWAY"), ("-10.00", "SAFEWAY")]))
        XCTAssertEqual(twin.rows.count, 1)
        XCTAssertNil(twin.rows[0].reviewReason)
        XCTAssertEqual(twin.errors.count, 1)
        XCTAssertTrue(twin.errors[0].reason.contains("the bank lists this transaction twice"), twin.errors[0].reason)
        XCTAssertTrue(twin.errors[0].reason.contains("it's added once"), twin.errors[0].reason)
    }

    func testCardSignsAsGivenAndPaymentsMarked() throws {
        for name in ["ofx2-card.ofx", "chase-card.qfx"] {
            let parsed = try parse(name, names: ["Card"])
            XCTAssertEqual(parsed.errors, [], name)
            let payment = try XCTUnwrap(parsed.rows.first { $0.amount == 500 }, name)
            XCTAssertEqual(payment.type, .income, name)
            XCTAssertEqual(payment.marker, .cardPayment, name)
            XCTAssertTrue(parsed.rows.filter { $0.marker == nil }.allSatisfy { ($0.type == .expense) == ($0.description.contains("REFUND") == false) }, name)
        }
        let citi = try parse("ofx2-card.ofx")
        XCTAssertEqual(citi.rows.map(\.signedAmount), [Decimal(string: "-89.99")!, 25, 500, Decimal(string: "-2.50")!])
        XCTAssertEqual(citi.rows[3].description, "FOREIGN TRANSACTION FEE", "PAYEE/NAME")
        XCTAssertEqual(citi.rows[3].notes, "FX fee")
        // LEDGERBAL dated after the newest row (Oct 1 > Sep 28) still is the newest row's end-of-day balance.
        XCTAssertEqual(citi.rows[3].balanceAfter, Decimal(string: "-1250.40"))
        XCTAssertEqual(citi.rows[0].accountName, "Citi card …5678", "default name without an answer")
    }

    func testTwoAccountsInOneOFXPairTheTransfer() throws {
        let (_, file) = try bank("ofx1-two-accounts.ofx")
        XCTAssertEqual(file.statements.map(\.kind), [.checking, .savings])
        XCTAssertEqual(file.statements.map(\.lastFour), ["1111", "2222"])
        XCTAssertEqual(file.statements.map { file.sourceKey($0, fileName: "x.ofx") }, ["ofx:1111", "ofx:2222"])
        let parsed = BankFileParser.parse(file, format: .ofx, accountNames: ["BofA checking", "BofA savings"],
                                          calendar: F.calendar, now: F.now)
        XCTAssertEqual(parsed.rows.map(\.accountName), ["BofA checking", "BofA checking", "BofA savings", "BofA savings"])
        XCTAssertEqual(parsed.rows[0].description, "PG&E WEB ONLINE")
        let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: ImportExisting(accounts: [], categories: [], transactions: []))
        let plan = ImportPlan.make(format: .ofx, rows: parsed.rows, unreadable: parsed.errors,
                                   choices: ImportPlan.defaultChoices(fileAccounts: accounts),
                                   existing: ImportExisting(accounts: [], categories: [], transactions: []), calendar: F.calendar, now: F.now)
        XCTAssertEqual(plan.transactions.filter { $0.type == .transfer }.count, 1, "both sides in one file → one transfer")
        XCTAssertEqual(plan.transactions.count, 3)
        // IMP-10a: starting balance = ledger − the imported rows.
        let byName = Dictionary(uniqueKeysWithValues: plan.newAccounts.map { ($0.account.name, $0) })
        XCTAssertEqual(byName["BofA checking"]?.account.openingBalance, 2000)
        XCTAssertEqual(byName["BofA savings"]?.account.openingBalance, 5000)
        XCTAssertNotNil(byName["BofA checking"]?.balanceFromFile)
    }

    // MARK: - QIF

    func testQIFBankAndCard() throws {
        let (table, file) = try bank("qif-bank.qif")
        XCTAssertEqual(table.encoding, .qif)
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(table)), .use(.transactions(.qif)))
        XCTAssertEqual(file.statements.count, 1)
        XCTAssertEqual(file.sourceKey(file.statements[0], fileName: "Checking1234.qif"), "qif:1234")
        XCTAssertEqual(file.sourceKey(file.statements[0], fileName: "export.qif"), "qif")
        let parsed = try parse("qif-bank.qif", names: ["Checking"])
        XCTAssertEqual(parsed.errors, [])
        XCTAssertNil(parsed.dateQuestion, "9/15 proves month first")
        XCTAssertEqual(parsed.rows.map(\.date), [F.day(2025, 9, 1), F.day(2025, 9, 3), F.day(2025, 9, 10), F.day(2025, 9, 15)])
        XCTAssertEqual(parsed.rows.map(\.signedAmount), [2500, Decimal(string: "-54.20")!, -1200, -300])
        XCTAssertEqual(parsed.rows.map(\.categoryPath), ["Salary", "Groceries", "Housing > Rent", ""])
        XCTAssertEqual(parsed.rows[1].notes, "Weekly shop")
        XCTAssertEqual(parsed.rows[2].notes, "Check 1043")
        XCTAssertEqual(parsed.rows[3].marker, .transfer, "L[Savings]")
        XCTAssertEqual(parsed.rows.map(\.line), [2, 7, 14, 20])

        let card = try parse("qif-card.qif")
        XCTAssertEqual(try bank("qif-card.qif").1.statements[0].kind, .creditCard)
        XCTAssertEqual(card.rows.map(\.signedAmount), [Decimal(string: "-89.99")!, 25, 500])
        XCTAssertEqual(card.rows[2].marker, .cardPayment, "money in from [Checking] on a card")
        XCTAssertEqual(card.rows[0].categoryPath, "Shopping")
    }

    func testQIFSplitsAreOneRowEach() throws {
        let parsed = try parse("qif-splits.qif", names: ["Checking"])
        XCTAssertEqual(parsed.errors, [])
        XCTAssertEqual(parsed.rows.count, 4)
        XCTAssertEqual(parsed.rows.prefix(3).map(\.signedAmount), [-100, -35, -15])
        XCTAssertEqual(parsed.rows.prefix(3).map(\.description), ["COSTCO", "COSTCO", "COSTCO"])
        XCTAssertEqual(parsed.rows.prefix(3).map(\.categoryPath), ["Groceries", "Household > Supplies", ""])
        XCTAssertEqual(parsed.rows.prefix(3).map(\.notes), ["Food", "Big shop", "Moved to savings"])
        XCTAssertEqual(parsed.rows[2].marker, .transfer)
        XCTAssertEqual(Set(parsed.rows.map(\.ref)).count, 4, "every split has its own ref")
    }

    /// Guardrails review: a QIF record whose parts don't add up to its `T` is never added silently —
    /// every part of THAT record is flagged with the reason; a record that adds up is not.
    func testQIFSplitsNotAddingUpToTheTotalAreFlagged() throws {
        let text = """
        !Type:Bank
        D9/20'25
        T-150.00
        PCOSTCO
        SGroceries
        $-100.00
        SHousehold
        $-40.00
        ^
        D9/21'25
        T-50.00
        PTARGET
        SGroceries
        $-30.00
        SHousehold
        $-20.00
        ^
        D9/22'25
        T-12.00
        PCAFE
        LDining
        ^
        """
        guard case let .success(table) = ImportReader.read(Data(text.utf8), fileName: "x.qif") else { return XCTFail("refused") }
        let file = try XCTUnwrap(table.bankFile)
        let parsed = BankFileParser.parse(file, format: file.format, accountNames: ["Checking"], fileName: "x.qif",
                                          calendar: F.calendar, now: F.now)
        XCTAssertEqual(parsed.errors, [])
        XCTAssertEqual(parsed.rows.map(\.signedAmount), [-100, -40, -30, -20, -12], "every part is still added")
        let reason = "The parts don't add up to the total in the file (-$140.00 vs -$150.00)"
        XCTAssertEqual(parsed.rows.map(\.reviewReason), [reason, reason, nil, nil, nil])
        // The plan flags exactly those two rows and lists why.
        let existing = ImportExisting(accounts: [], categories: [], transactions: [])
        let plan = ImportPlan.make(format: file.format, rows: parsed.rows, unreadable: parsed.errors,
                                   choices: ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: parsed.rows, existing: existing)),
                                   existing: existing, calendar: F.calendar, now: F.now, flagsEveryRow: false)
        XCTAssertEqual(plan.transactions.count, 5)
        XCTAssertEqual(plan.transactions.filter(\.needsReview).map(\.amount).sorted(), [40, 100])
        XCTAssertEqual(plan.warnings.filter { $0.contains(reason) }.count, 2, "\(plan.warnings)")
        // The fixture whose parts add up: nothing flagged.
        XCTAssertTrue(try parse("qif-splits.qif", names: ["Checking"]).rows.allSatisfy { $0.reviewReason == nil })
    }

    func testQIFAllAccountsExportOneSourceKeyEach() throws {
        let (_, file) = try bank("qif-all-accounts.qif")
        XCTAssertEqual(file.statements.map(\.accountName), ["Checking", "Visa"], "the AutoSwitch list and categories are no rows")
        XCTAssertEqual(file.statements.map(\.kind), [.checking, .creditCard])
        XCTAssertEqual(file.statements.map { file.sourceKey($0, fileName: "all.qif") }, ["qif:checking", "qif:visa"])
        let parsed = BankFileParser.parse(file, format: .qif, calendar: F.calendar, now: F.now)
        XCTAssertEqual(parsed.rows.map(\.accountName), ["Checking", "Checking", "Visa", "Visa"])
        let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: ImportExisting(accounts: [], categories: [], transactions: []))
        let plan = ImportPlan.make(format: .qif, rows: parsed.rows, unreadable: [], choices: ImportPlan.defaultChoices(fileAccounts: accounts),
                                   existing: ImportExisting(accounts: [], categories: [], transactions: []), calendar: F.calendar, now: F.now)
        XCTAssertEqual(plan.transactions.filter { $0.type == .transfer }.count, 1, "the payment's two sides are one transfer")
        XCTAssertEqual(plan.transactions.count, 3)
        XCTAssertEqual(Set(plan.newCategories.map(\.name)).isSuperset(of: ["Salary"]) || plan.matchedCategoryCount > 0, true,
                       "QIF categories are the user's own (created or matched)")
    }

    func testQIFDatesDecidedOverTheFile() throws {
        let dayFirst = try parse("qif-day-first.qif")
        XCTAssertNil(dayFirst.dateQuestion)
        XCTAssertEqual(dayFirst.rows.map(\.date), [F.day(2025, 9, 3), F.day(2025, 9, 13)])

        let ambiguous = try parse("qif-ambiguous.qif")
        XCTAssertEqual(ambiguous.dateQuestion, "03/04/2025")
        XCTAssertEqual(ambiguous.rows.map(\.date), [F.day(2025, 3, 4), F.day(2025, 5, 6)], "month first until answered")
        let answered = try parse("qif-ambiguous.qif", format: ImportFormat.qif.with(dateOrder: .dayFirst))
        XCTAssertEqual(answered.rows.map(\.date), [F.day(2025, 4, 3), F.day(2025, 6, 5)])
        XCTAssertEqual(answered.dateQuestion, "03/04/2025", "still shown, with the answer")

        XCTAssertEqual(QIFReader.normalizedDate("1/15'26"), "1/15/2026")
        XCTAssertEqual(QIFReader.normalizedDate(" 1/ 5' 6"), "1/5/2006")
        XCTAssertEqual(QIFReader.normalizedDate("01/15/2026"), "01/15/2026")
    }

    // MARK: - Refusals (nothing read)

    func testRefusals() throws {
        func refusal(_ data: Data, _ name: String) -> ImportRefusal? {
            if case let .failure(r) = ImportReader.read(data, fileName: name) { return r }
            return nil
        }
        let checking = try F.data("ofx1-checking.ofx")
        // Truncated: the download was cut off (aggregates left open).
        XCTAssertEqual(refusal(checking.prefix(checking.count / 2), "cut.ofx"), .bankFileUnreadable)
        XCTAssertEqual(refusal(Data("OFXHEADER:100\r\n\r\n<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST><STMTTRN><TRNAMT".utf8),
                               "cut.ofx"), .bankFileUnreadable, "a tag without its >")
        let qif = try F.data("qif-bank.qif")
        XCTAssertEqual(refusal(qif.prefix(qif.count - 4), "cut.qif"), .bankFileUnreadable, "a record without its ^")
        // Not really a bank file.
        XCTAssertEqual(refusal(Data("Date,Amount\n2025-09-01,1\n".utf8), "statement.qfx"), .bankFileUnreadable)
        XCTAssertEqual(refusal(Data("<OFX></OFX>".utf8), "x.ofx"), .bankFileUnreadable, "no statement")
        // Binary.
        XCTAssertEqual(refusal(Data([0x4F, 0x46, 0x58, 0x00, 0x01, 0xFF]), "x.ofx"), .notText)
        // Huge: refused by size before reading.
        XCTAssertEqual(ImportReader.refusal(fileName: "x.qfx", byteCount: ImportLimits.maxBytes + 1), .tooLarge)
        XCTAssertEqual(refusal(Data(count: ImportLimits.maxBytes + 1), "x.ofx"), .tooLarge)
        // Investment statements only.
        XCTAssertEqual(refusal(try F.data("ofx-investment.ofx"), "x.ofx"), .investmentDownload)
        XCTAssertEqual(refusal(Data("!Type:Invst\nD9/1'25\nNBuy\nYVTI\nI100\nQ1\nT100\n^\n".utf8), "x.qif"), .investmentDownload)
        // Statements without transactions.
        XCTAssertEqual(refusal(Data("!Type:Bank\n".utf8), "x.qif"), .empty)
        // Too deep.
        let deep = "<OFX>" + String(repeating: "<STMTRS>", count: 100)
        XCTAssertEqual(refusal(Data(deep.utf8), "x.ofx"), .bankFileUnreadable)
        // Messages are calm and say what to do.
        XCTAssertTrue(ImportRefusal.bankFileUnreadable.message.contains("Download it again"))
    }

    func testOtherCurrencyIsDetectedNotConverted() throws {
        let (_, eur) = try bank("ofx-eur.ofx")
        XCTAssertEqual(eur.foreignCurrency(appCurrency: "USD"), "EUR")
        XCTAssertNil(eur.foreignCurrency(appCurrency: "EUR"), "the app's own currency is fine")
        XCTAssertEqual(eur.statements[0].lastFour, "1234")
        let parsed = BankFileParser.parse(eur, format: .ofx, calendar: F.calendar, now: F.now)
        XCTAssertEqual(parsed.rows.first?.amount, Decimal(string: "12.50"), "decimal comma")
        XCTAssertNil(try bank("ofx2-card.ofx").1.foreignCurrency(appCurrency: "USD"))
        XCTAssertTrue(ImportRefusal.otherCurrency(file: "EUR", app: "USD").message.contains("EUR"))
    }

    func testOFXDates() {
        XCTAssertEqual(OFXReader.day("20250901"), "2025-09-01")
        XCTAssertEqual(OFXReader.day("20250901120000.000[-7:PDT]"), "2025-09-01")
        XCTAssertEqual(OFXReader.day("20250901120000[+5.30:IST]"), "2025-09-01")
        XCTAssertNil(OFXReader.day("2025-09-01"))
        XCTAssertNil(OFXReader.day("20251301"))
        XCTAssertNil(OFXReader.day("2025090"))
        XCTAssertEqual(OFXReader.lastFour("000123456789"), "6789")
        XCTAssertNil(OFXReader.lastFour("12"))
    }

    // MARK: - IMP-GR-9

    func testFuzzNeverCrashesOrHangs() throws {
        let seeds = try ["ofx1-checking.ofx", "ofx2-card.ofx", "chase-card.qfx", "ofx1-two-accounts.ofx", "qif-bank.qif",
                         "qif-splits.qif", "qif-all-accounts.qif"].map { (name: $0, bytes: [UInt8](try F.data($0))) }
        let alphabet = Array("<>/!^$[]:'\r\nSDTPLMNE0123456789.-+ ABCOFXSTMTRN".utf8)
        var rng = ImportFuzzAndPerformanceTests.LCG(state: 20261108)
        let start = Date()
        var readable = 0
        for _ in 0..<1000 {
            let seed = seeds[rng.int(seeds.count)]
            var bytes = seed.bytes
            for _ in 0..<(1 + rng.int(12)) where !bytes.isEmpty {
                let at = rng.int(bytes.count)
                switch rng.int(4) {
                case 0: bytes[at] = UInt8(truncatingIfNeeded: rng.next())
                case 1: bytes.insert(alphabet[rng.int(alphabet.count)], at: at)
                case 2: bytes.remove(at: at)
                default: bytes = Array(bytes.prefix(at))
                }
            }
            guard case let .success(table) = ImportReader.read(Data(bytes), fileName: seed.name), let bank = table.bankFile else { continue }
            readable += 1
            let parsed = BankFileParser.parse(bank, format: bank.format, calendar: F.calendar, now: F.now)
            XCTAssertTrue(parsed.rows.allSatisfy { $0.amount > 0 })
            let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: ImportExisting(accounts: [], categories: [], transactions: []))
            let plan = ImportPlan.make(format: bank.format, rows: parsed.rows, unreadable: parsed.errors,
                                       choices: ImportPlan.defaultChoices(fileAccounts: accounts),
                                       existing: ImportExisting(accounts: [], categories: [], transactions: []), calendar: F.calendar, now: F.now)
            XCTAssertLessThanOrEqual(plan.transactions.count, parsed.rows.count)
        }
        XCTAssertGreaterThan(readable, 100)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
    }
}
