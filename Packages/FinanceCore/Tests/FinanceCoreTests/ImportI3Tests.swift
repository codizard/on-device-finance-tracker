import Foundation
import XCTest
@testable import FinanceCore

/// Import I3 "Zero decisions", part 1 (IMP-5): the header may sit below a title row or a bank's
/// preamble anywhere in the first 50 rows; a headerless file and a header without a date column keep
/// row 0.
final class ImportHeaderSearchTests: XCTestCase {
    func testHeaderBelowBofAPreambleIsFound() throws {
        let t = try ImportFixtures.table("bofa-checking.csv")
        XCTAssertEqual(t.headerKeys, ["date", "description", "amount", "runningbal."])
        XCTAssertEqual(t.preambleRows, 5)
        // Rows keep the line a text editor shows (the blank line 6 is not a row).
        XCTAssertEqual(t.rows.first?.line, 7)
        XCTAssertEqual(t.rows[1].line, 8)
        XCTAssertEqual(t.delimiter, ",")
    }

    func testTitleRowAboveTheHeader() {
        let t = ImportFixtures.table(text: "My spending 2025\n\nDate,Item,Amount\n2025-01-03,Coffee,-4.50\n")
        XCTAssertEqual(t.headerKeys, ["date", "item", "amount"])
        XCTAssertEqual(t.preambleRows, 1)
        // A title line without a delimiter doesn't decide the delimiter: tab from the header line.
        let tabs = ImportFixtures.table(text: "Household budget\nPosted Date\tPayee\tAmount\n09/02/2025\tCOFFEE\t-4.50\n")
        XCTAssertEqual(tabs.delimiter, "\t")
        XCTAssertEqual(tabs.headerKeys, ["posteddate", "payee", "amount"])
        // Two title lines and a wide values sheet's header.
        let wide = ImportFixtures.table(text: "Net worth\nkept by me,2025\nDate,Fidelity 401k,Savings\n1/31/2025,52100,15000\n")
        XCTAssertEqual(wide.headerKeys, ["date", "fidelity401k", "savings"])
    }

    func testRowZeroIsKeptWithoutEvidence() throws {
        // Headerless (Wells Fargo): every row has numbers.
        let wf = ImportFixtures.table(text: "\"09/02/2025\",\"-12.07\",\"*\",\"\",\"COFFEE\"\n\"09/03/2025\",\"100.00\",\"*\",\"\",\"DEPOSIT\"\n")
        XCTAssertEqual(wf.preambleRows, 0)
        XCTAssertEqual(wf.rows.count, 2)
        // A header without a date column (positions, non-financial).
        XCTAssertEqual(try ImportFixtures.table("positions-fidelity.csv").preambleRows, 0)
        XCTAssertEqual(try ImportFixtures.table("non-financial.csv").preambleRows, 0)
        // A header-looking row the next row doesn't prove (no date under "Date") is not taken.
        let unproven = ImportFixtures.table(text: "Notes,,\nDate,Description,Amount\nsoon,Coffee,-4.50\n")
        XCTAssertEqual(unproven.preambleRows, 0)
        // Only the first 50 rows are searched.
        let late = String(repeating: "Some text,more text\n", count: ImportReader.headerSearchRows)
            + "Date,Description,Amount\n2025-01-03,Coffee,-4.50\n"
        XCTAssertEqual(ImportFixtures.table(text: late).preambleRows, 0)
        let inTime = String(repeating: "Some text,more text\n", count: ImportReader.headerSearchRows - 2)
            + "Date,Description,Amount\n2025-01-03,Coffee,-4.50\n"
        XCTAssertEqual(ImportFixtures.table(text: inTime).preambleRows, ImportReader.headerSearchRows - 2)
        // A normal header stays where it is.
        XCTAssertEqual(try ImportFixtures.table("monarch.csv").preambleRows, 0)
    }

    /// A preamble doesn't stop a known layout from being recognised (and the mapping reads the same rows).
    func testPreambleFileStillMapsAndDetects() {
        let text = "Account activity\nDownloaded 10/01/2025,,\nPosted Date,Payee,Amount\n09/02/2025,COFFEE,-4.50\n"
        let t = ImportFixtures.table(text: text)
        XCTAssertEqual(t.headerKeys, ["posteddate", "payee", "amount"])
        let layout = ImportLayout.suggest(for: t, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(layout.column(.date), 0)
        XCTAssertEqual(layout.column(.amount), 2)
    }
}

/// I3 part 2: bank, card and app presets (IMP-4 detection, IMP-12 signs, IMP-14 pending, IMP-16/17
/// YNAB, IMP-20 bank markers, IMP-23, IMP-29 review flags, IMP-13 Excel serials).
final class ImportPresetTests: XCTestCase {
    let fixtures: [(String, ImportFormat)] = [
        ("chase-card.csv", .chaseCard), ("chase-checking.csv", .chaseChecking), ("wells-fargo.csv", .wellsFargo),
        ("amex.csv", .amex), ("citi.csv", .citi), ("bofa-checking.csv", .bofaChecking), ("bofa-card.csv", .bofaCard),
        ("capital-one.csv", .capitalOne), ("discover.csv", .discover), ("ynab.csv", .ynab), ("copilot.csv", .copilot),
        ("rocket-money.csv", .rocketMoney), ("empower.csv", .empower),
    ]

    func parse(_ file: String, _ format: ImportFormat, account: String = "Card") throws -> ImportParseResult {
        ImportParser.parse(try ImportFixtures.table(file), format: format, calendar: ImportFixtures.calendar,
                           now: ImportFixtures.now, singleAccountName: format.isMultiAccount ? "" : account)
    }

    func testEveryPresetFixtureDetectsToItsFormat() throws {
        for (file, format) in fixtures {
            let t = try ImportFixtures.table(file)
            XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(t, fileName: file)), .use(.transactions(format)), file)
        }
        // The I1a fixtures still detect as before (Copilot's type + account columns don't make it "This app").
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(try ImportFixtures.table("native.csv"))), .use(.transactions(.native)))
        // Plain Date, Description, Amount is any bank's: nothing, unless the name says Amex (weak → ask).
        let plain = ImportFixtures.table(text: "Date,Description,Amount\n09/02/2025,COFFEE,4.50\n")
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(plain, fileName: "download.csv")), .ask([]))
        guard case let .ask(c) = ImportDetector.decide(ImportDetector.detect(plain, fileName: "activity.csv")) else { return XCTFail() }
        XCTAssertEqual(c.map(\.kind), [.transactions(.amex)])
        XCTAssertFalse(c[0].strong)
        // Five columns that aren't Wells Fargo's shape (no "*").
        let five = ImportFixtures.table(text: "09/02/2025,-12.07,x,,COFFEE\n09/03/2025,1.00,x,,TEA\n")
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(five)), .ask([]))
        XCTAssertEqual(Set(ImportFormat.presets.map(\.id)).count, 13)
        for f in ImportFormat.presets { XCTAssertFalse(f.isVerified, f.id); XCTAssertFalse(f.preset!.howToGet.isEmpty, f.id) }
    }

    /// IMP-12: a purchase, a refund, a payment and a fee per format, with each format's sign rule.
    func testSignAndTypePerPreset() throws {
        typealias R = (String, TransactionType, Double, TransferMarker?)
        let expected: [String: [R]] = [
            "chase-card.csv": [("AUTOMATIC PAYMENT - THANK", .income, 500, .cardPayment), ("WHOLEFDS SJC #10234", .expense, 54.2, nil),
                               ("AMAZON MKTPL*RETURN", .income, 19.99, nil), ("LATE FEE", .expense, 29, nil),
                               ("STARBUCKS STORE 123", .expense, 4.5, nil)],
            "chase-checking.csv": [("Payment to Chase card ending in 1234 09/25", .expense, 500, .cardPayment),
                                   ("ACME CORP PAYROLL PPD ID: 123", .income, 2500, nil), ("COMCAST AUTOPAY", .expense, 80, nil),
                                   ("ONLINE TRANSFER TO SAV ...9876", .expense, 100, .transfer), ("MONTHLY SERVICE FEE", .expense, 12, nil)],
            "wells-fargo.csv": [("PURCHASE AUTHORIZED ON 09/01 SAFEWAY #123", .expense, 12.07, nil), ("ACME CORP PAYROLL", .income, 2500, nil),
                                ("CHECK # 1234", .expense, 150, nil), ("ONLINE TRANSFER TO SMITH J SAVINGS REF #IBE", .expense, 200, .transfer),
                                ("CHASE CREDIT CRD AUTOPAY 250914", .expense, 300, .cardPayment), ("REFUND SAFEWAY #123", .income, 15, nil)],
            "amex.csv": [("BLUE BOTTLE COFFEE", .expense, 4.5, nil), ("AUTOPAY PAYMENT - THANK YOU", .income, 250, .cardPayment),
                         ("AMAZON.COM REFUND", .income, 19.99, nil), ("ANNUAL MEMBERSHIP FEE", .expense, 95, nil)],
            "citi.csv": [("TRADER JOE'S #555", .expense, 31.2, nil), ("ONLINE PAYMENT, THANK YOU", .income, 400, .cardPayment),
                         ("TARGET REFUND", .income, 12, nil), ("LATE FEE", .expense, 25, nil), ("SHELL OIL 123", .expense, 40, nil)],
            "bofa-checking.csv": [("TRADER JOE S #555 09/01 PURCHASE SAN JOSE CA", .expense, 54.32, nil),
                                  ("ACME CORP DES:PAYROLL ID:XXXXX12345", .income, 2500, nil),
                                  ("Online Banking transfer to SAV 9876 Confirmation# 1234567890", .expense, 500, .transfer),
                                  ("CHASE CREDIT CRD DES:AUTOPAY ID:XXXXX", .expense, 600, .cardPayment)],
            "bofa-card.csv": [("SAFEWAY #1234", .expense, 45.1, nil), ("PAYMENT - THANK YOU", .income, 300, .cardPayment),
                              ("REI REFUND", .income, 20, nil), ("FOREIGN TRANSACTION FEE", .expense, 1.35, nil)],
            "capital-one.csv": [("STARBUCKS", .expense, 4.5, nil), ("CAPITAL ONE AUTOPAY PYMT", .income, 250, .cardPayment),
                                ("AMAZON REFUND", .income, 19.99, nil), ("PAST DUE FEE", .expense, 35, nil)],
            "discover.csv": [("SAFEWAY 1234", .expense, 45.1, nil), ("INTERNET PAYMENT - THANK YOU", .income, 300, .cardPayment),
                             ("REI REFUND", .income, 20, nil), ("LATE FEE", .expense, 29, nil)],
            "empower.csv": [("Blue Bottle", .expense, 4.5, nil), ("Payment Thank You", .income, 250, .cardPayment),
                            ("Chase Credit Card Payment", .expense, 250, .cardPayment), ("Amazon Refund", .income, 19.99, nil),
                            ("Monthly Fee", .expense, 12, nil)],
        ]
        for (file, format) in fixtures {
            guard let rows = expected[file] else { continue }
            let r = try parse(file, format)
            XCTAssertEqual(r.errors, [], file)
            XCTAssertEqual(r.rows.map(\.description), rows.map(\.0), file)
            XCTAssertEqual(r.rows.map(\.type), rows.map(\.1), file)
            XCTAssertEqual(r.rows.map(\.amount), rows.map { Decimal(string: "\($0.2)")! }, file)
            XCTAssertEqual(r.rows.map(\.marker), rows.map(\.3), file)
            if !format.isMultiAccount { XCTAssertTrue(r.rows.allSatisfy { $0.accountName == "Card" }, file) }
            // A marked row never carries a category (IMP-18 rule 1).
            XCTAssertTrue(r.rows.filter { $0.marker != nil }.allSatisfy { $0.categoryPath.isEmpty }, file)
        }
        // Running balances and notes.
        XCTAssertEqual(try parse("chase-checking.csv", .chaseChecking).rows.map(\.balanceAfter), [2000, 2500, 0, 80, 180])
        XCTAssertEqual(try parse("bofa-checking.csv", .bofaChecking).rows.first?.balanceAfter, Decimal(string: "945.68"))
        XCTAssertEqual(try parse("chase-card.csv", .chaseCard).rows.last?.notes, "coffee with Sam")
        XCTAssertEqual(try parse("chase-card.csv", .chaseCard).rows[1].categoryPath, "Groceries")
        XCTAssertEqual(try parse("amex.csv", .amex).rows.first?.owner, "PRIYA SHAH")
    }

    /// The unverified sign rule (Discover, Copilot, Rocket Money, Empower) shows the one-line check; the
    /// user's answer flips the reading. Verified-from-sources rules (Chase, Amex, …) show none.
    func testUnverifiedSignIsAskedAndTheAnswerIsUsed() throws {
        XCTAssertEqual(ImportFormat.presets.filter(\.showsSignCheck).map(\.id).sorted(), ["copilot", "discover", "empower", "rocketMoney"])
        let flipped = try parse("discover.csv", ImportFormat.discover.with(purchases: .negative))
        XCTAssertEqual(flipped.rows.map(\.type), [.income, .expense, .expense, .income])
        XCTAssertEqual(ImportFormat.discover.with(purchases: .negative).base, .discover)
        XCTAssertNotEqual(ImportFormat.discover.with(purchases: .negative), .discover)
    }

    func testPendingAndExcludedRows() throws {
        let citi = try parse("citi.csv", .citi)
        XCTAssertEqual(citi.rows.map(\.pending), [false, false, false, false, true])
        let copilot = try parse("copilot.csv", .copilot)
        XCTAssertEqual(copilot.rows.filter(\.pending).map(\.description), ["Shell"])
        XCTAssertEqual(copilot.rows.filter(\.excluded).map(\.description), ["Rent split with roommate"])
        XCTAssertEqual(copilot.rows.first?.categoryPath, "Food > Coffee")
        XCTAssertEqual(copilot.rows.filter { $0.marker == .transfer }.count, 2)
        XCTAssertEqual(copilot.rows.last?.type, .income)
        XCTAssertEqual(copilot.rows.last?.notes, "payday")
        XCTAssertEqual(copilot.rows.last?.tags, ["work"])
        let rocket = try parse("rocket-money.csv", .rocketMoney)
        XCTAssertEqual(rocket.rows.first?.description, "Starbucks")
        XCTAssertEqual(rocket.rows.filter(\.excluded).map(\.description), ["VENMO"])
        XCTAssertEqual(rocket.rows.map(\.accountName), ["Sapphire", "Sapphire", "Checking", "Sapphire", "Checking"])

        // Plan: excluded left out and counted; "Add anyway" adds it flagged; pending never added.
        let table = try ImportFixtures.table("copilot.csv")
        let parsed = ImportParser.parse(table, format: .copilot, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        let existing = ImportExisting(accounts: [], categories: [], transactions: [])
        let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: existing)
        var choices = ImportPlan.defaultChoices(fileAccounts: accounts)
        let plan = ImportPlan.make(format: .copilot, rows: parsed.rows, unreadable: [], choices: choices, existing: existing,
                                   calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(plan.excluded.map(\.description), ["Rent split with roommate"])
        XCTAssertEqual(plan.pending.count, 1)
        XCTAssertEqual(plan.summary.transferCount, 1)
        XCTAssertEqual(plan.transactions.count, 4)
        XCTAssertTrue(plan.transactions.allSatisfy(\.needsReview))
        choices.addAnyway.insert(plan.excluded[0].ref)
        let added = ImportPlan.make(format: .copilot, rows: parsed.rows, unreadable: [], choices: choices, existing: existing,
                                    calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(added.excluded, [])
        XCTAssertEqual(added.excludedAdded.count, 1)
        XCTAssertEqual(added.transactions.count, 5)
        XCTAssertEqual(added.notAddedCount, plan.notAddedCount - 1)
    }

    /// IMP-16/17 for YNAB: two-level categories, splits stay rows with their memo, flag → tag, transfers by
    /// payee, "Inflow: Ready to Assign" is no category, Starting Balance is a starting balance (not income).
    func testYNABRegister() throws {
        let r = try parse("ynab.csv", .ynab)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(r.rows.map(\.description), ["Trader Joe's", "Trader Joe's", "Transfer : Visa", "Transfer : Checking", "Acme Corp", "REI"])
        XCTAssertEqual(r.rows.map(\.categoryPath), ["Everyday > Groceries", "Everyday > Household", "", "", "", "Fun > Gear"])
        XCTAssertEqual(r.rows.map(\.notes), ["Split (1/2) food", "Split (2/2) soap", "", "", "", "refund"])
        XCTAssertEqual(r.rows[0].tags, ["flag-red"])
        XCTAssertEqual(r.rows.map(\.marker), [nil, nil, .transfer, .transfer, nil, nil])
        XCTAssertEqual(r.rows.map(\.type), [.expense, .expense, .expense, .income, .income, .income])
        XCTAssertEqual(r.balances.map(\.balance), [1000])
        XCTAssertEqual(r.balances.first?.date, ImportFixtures.day(2025, 8, 31))
        XCTAssertNil(r.dateQuestion)
        let plan = ImportPlan.make(files: [ImportPlanFile(name: "ynab.csv", format: .ynab, rows: r.rows, unreadable: [])],
                                   balances: r.balances,
                                   choices: ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: r.rows, existing: .init(accounts: [], categories: [], transactions: []))),
                                   existing: .init(accounts: [], categories: [], transactions: []),
                                   calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(plan.summary.income, 2520)
        XCTAssertEqual(plan.summary.transferCount, 1)
        let checking = try XCTUnwrap(plan.newAccounts.first { $0.account.name == "Checking" })
        XCTAssertEqual(checking.account.openingBalance, 1000)
        XCTAssertEqual(Set(plan.newCategories.map(\.name)), ["Everyday", "Groceries", "Household", "Fun", "Gear"])

        // Dates that read both ways (a European YNAB setting): read with the prefill, asked in the preview.
        let eu = "Account,Flag,Date,Payee,Category Group,Category,Memo,Outflow,Inflow,Cleared\n"
            + "Giro,,03.04.2025,REWE,Food,Groceries,,\"12,50 €\",,Cleared\nGiro,,05.06.2025,REWE,Food,Groceries,,\"1,00 €\",,Cleared\n"
        let a = ImportParser.parse(ImportFixtures.table(text: eu), format: .ynab, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(a.dateQuestion, "03.04.2025")
        XCTAssertEqual(a.rows.first?.date, ImportFixtures.day(2025, 4, 3))
        XCTAssertEqual(a.rows.first?.amount, Decimal(string: "12.5"))
        let us = ImportParser.parse(ImportFixtures.table(text: eu), format: ImportFormat.ynab.with(dateOrder: .monthFirst),
                                    calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(us.rows.first?.date, ImportFixtures.day(2025, 3, 4))
    }

    /// IMP-20 bank markers: on a card only money in is a payment; on checking "AUTOPAY" only with a card word.
    func testBankDescriptionMarkers() {
        XCTAssertEqual(ImportPresets.bankMarker(description: "AUTOPAY PAYMENT - THANK YOU", type: .income, isCard: true), .cardPayment)
        XCTAssertNil(ImportPresets.bankMarker(description: "NETFLIX AUTOPAY", type: .expense, isCard: true))
        XCTAssertNil(ImportPresets.bankMarker(description: "COMCAST AUTOPAY", type: .expense, isCard: false))
        XCTAssertEqual(ImportPresets.bankMarker(description: "CHASE CREDIT CRD AUTOPAY", type: .expense, isCard: false), .cardPayment)
        XCTAssertEqual(ImportPresets.bankMarker(description: "ONLINE TRANSFER FROM SAVINGS", type: .income, isCard: false), .transfer)
        XCTAssertNil(ImportPresets.bankMarker(description: "TRANSFERWISE", type: .expense, isCard: false))
    }

    func testSingleAccountLastFourAndKnownRows() throws {
        XCTAssertEqual(ImportPresets.lastFour(try ImportFixtures.table("capital-one.csv"), format: .capitalOne), "4321")
        XCTAssertEqual(ImportPresets.lastFour(try ImportFixtures.table("amex.csv"), format: .amex), "1005")
        XCTAssertNil(ImportPresets.lastFour(try ImportFixtures.table("citi.csv"), format: .citi))
        XCTAssertFalse(ImportFormat.chaseCard.isMultiAccount)
        XCTAssertTrue(ImportFormat.ynab.isMultiAccount && ImportFormat.ynab.isMigrationSource)
        XCTAssertFalse(ImportFormat.amex.isMigrationSource || ImportFormat.amex.offersCreate)
        // BofA's "Beginning balance as of" row is skipped silently; an unknown trailing line is listed.
        let bofa = try parse("bofa-checking.csv", .bofaChecking)
        XCTAssertEqual(bofa.rows.count, 4)
        XCTAssertEqual(bofa.errors, [])
        let withFooter = try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "bofa-checking", withExtension: "csv",
                                                                         subdirectory: "Fixtures/import")), encoding: .utf8)
            + "Something else entirely,,\r\n"
        let listed = ImportParser.parse(ImportFixtures.table(text: withFooter), format: .bofaChecking, calendar: ImportFixtures.calendar,
                                        now: ImportFixtures.now, singleAccountName: "Checking")
        XCTAssertEqual(listed.errors.map(\.reason), ["the date 'Something else entirely' isn't a date"])
        // Missing columns name the format's own columns.
        let missing = ImportParser.parse(ImportFixtures.table(text: "Transaction Date,Post Date,Description,Type\n09/02/2025,x,y,Sale\n"),
                                         format: .chaseCard, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(missing.missingColumns, ["Amount"])
    }

    /// IMP-23: a card file's payment whose other side the app already has as a transfer is already there;
    /// a saved expense/income is a look-alike and is never converted; 5 days apart is no match.
    func testOtherSideAlreadySaved() throws {
        let checking = Account(name: "Chase Checking", type: .checking)
        let card = Account(name: "Chase card …1234", type: .creditCard)
        func existing(_ t: [Transaction]) -> ImportExisting { ImportExisting(accounts: [checking, card], categories: [], transactions: t) }
        let saved = Transaction(date: ImportFixtures.day(2025, 9, 25), amount: 500, type: .transfer, merchant: "Payment to Chase card",
                                accountId: checking.id, toAccountId: card.id)
        let r = try parse("chase-card.csv", .chaseCard, account: "Chase card …1234")
        func plan(_ e: ImportExisting) -> ImportPlan {
            var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: r.rows, existing: e))
            c.targets[ImportPlan.fileAccountKey("Chase card …1234")] = .existing(card.id)
            return ImportPlan.make(format: .chaseCard, rows: r.rows, unreadable: [], choices: c, existing: e,
                                   calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        }
        let p = plan(existing([saved]))
        XCTAssertEqual(p.alreadyThere.map(\.description), ["AUTOMATIC PAYMENT - THANK"])
        XCTAssertEqual(p.unpairedGroups, [])
        XCTAssertEqual(p.transactions.count, 4)
        // Five days apart: not the same payment → the usual "no other side" group.
        var far = saved
        far.date = ImportFixtures.day(2025, 9, 23)
        XCTAssertEqual(plan(existing([far])).alreadyThere, [])
        XCTAssertEqual(plan(existing([far])).unpairedGroups.count, 1)
        // The wrong direction (card → checking) is not it either.
        var reverse = saved
        reverse.accountId = card.id
        reverse.toAccountId = checking.id
        XCTAssertEqual(plan(existing([reverse])).alreadyThere, [])
        // Typed by hand as income on the card: a look-alike, not converted, not added.
        let typed = Transaction(date: ImportFixtures.day(2025, 9, 28), amount: 500, type: .income, merchant: "Card payment",
                                accountId: card.id)
        let look = plan(existing([typed]))
        XCTAssertEqual(look.lookAlikes.map(\.saved.id), [typed.id])
        XCTAssertFalse(look.transactions.contains { $0.amount == 500 })
    }

    /// Bank categories are never created; the user's own history wins over the bank's category (✨).
    func testBankCategoriesAreSuggestionsOnly() throws {
        let food = Category(name: "Food", symbolName: "fork.knife", colorHex: "#000000", sortOrder: 0)
        let groceries = Category(name: "Groceries", parentId: food.id, symbolName: "cart", colorHex: "#000000", sortOrder: 0)
        let household = Category(name: "Household", symbolName: "house", colorHex: "#000000", sortOrder: 1)
        let card = Account(name: "Card", type: .creditCard)
        let history = Transaction(date: ImportFixtures.day(2025, 8, 1), amount: 10, type: .expense, categoryId: household.id,
                                  merchant: "STARBUCKS STORE 123", accountId: card.id)
        let e = ImportExisting(accounts: [card], categories: [food, groceries, household], transactions: [history])
        let r = try parse("chase-card.csv", .chaseCard)
        var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: r.rows, existing: e))
        c.targets[ImportPlan.fileAccountKey("Card")] = .existing(card.id)
        let p = ImportPlan.make(format: .chaseCard, rows: r.rows, unreadable: [], choices: c, existing: e,
                                calendar: ImportFixtures.calendar, now: ImportFixtures.now)
        XCTAssertEqual(p.newCategories, [])
        // "Food & Drink" → Food only through the table (✨): the user's own history for the text wins.
        XCTAssertEqual(p.transactions.first { $0.merchant == "Starbucks" }?.categoryId, household.id)
        // "Groceries" is the user's own category name (rule 2).
        XCTAssertEqual(p.transactions.first { $0.merchant == "Whole Foods" }?.categoryId, groceries.id)
        XCTAssertTrue(p.transactions.allSatisfy(\.needsReview))
    }

    /// IMP-13 (I3): Excel serial numbers as dates; small numbers never.
    func testExcelSerialDates() {
        let cal = ImportFixtures.calendar, now = ImportFixtures.now
        XCTAssertEqual(ImportParser.day("45931", calendar: cal, now: now), ImportFixtures.day(2025, 10, 1))
        XCTAssertEqual(ImportParser.day("45931.75", calendar: cal, now: now), ImportFixtures.day(2025, 10, 1))
        XCTAssertNil(ImportParser.day("1234", calendar: cal, now: now))
        XCTAssertNil(ImportParser.day("12345", calendar: cal, now: now))
        XCTAssertEqual(ExcelDates.isoDay("1", date1904: false), "1900-01-01")
        XCTAssertEqual(ExcelDates.isoDay("59", date1904: false), "1900-02-28")
        XCTAssertNil(ExcelDates.isoDay("60", date1904: false))
        XCTAssertEqual(ExcelDates.isoDay("61", date1904: false), "1900-03-01")
        XCTAssertEqual(ExcelDates.isoDay("44469", date1904: true), "2025-10-01")
        XCTAssertEqual(ExcelDates.isoDay("45931", date1904: false), "2025-10-01")
    }
}
