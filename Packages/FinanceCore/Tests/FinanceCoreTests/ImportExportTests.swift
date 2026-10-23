import XCTest
@testable import FinanceCore

final class CSVCodecTests: XCTestCase {
    func testWriterQuotesOnlyWhenNeededAndUsesCRLF() {
        let out = CSVCodec.encode([["a", "b,c", "say \"hi\""], ["line1\nline2", "", " pad"]])
        XCTAssertEqual(out, "a,\"b,c\",\"say \"\"hi\"\"\"\r\n\"line1\nline2\",,\" pad\"\r\n")
    }

    func testReaderHandlesQuotesEmbeddedNewlinesAndEscapes() {
        let text = "name,notes\r\n\"Smith, J\",\"He said \"\"ok\"\"\nnext line\"\r\nplain,\r\n"
        XCTAssertEqual(CSVCodec.decode(text), [["name", "notes"], ["Smith, J", "He said \"ok\"\nnext line"], ["plain", ""]])
    }

    func testReaderBOMAndMixedLineEndingsAndNoTrailingNewline() {
        let text = "\u{FEFF}a,b\nc,d\re,f\r\n\r\ng,h"
        XCTAssertEqual(CSVCodec.decode(text), [["a", "b"], ["c", "d"], ["e", "f"], ["g", "h"]])
    }

    func testReaderLenientOnMalformedInput() {
        XCTAssertEqual(CSVCodec.decode("ab\"c,d"), [["ab\"c", "d"]]) // stray quote kept
        XCTAssertEqual(CSVCodec.decode("\"unterminated,x\ny"), [["unterminated,x\ny"]])
        XCTAssertEqual(CSVCodec.decode(""), [])
        XCTAssertEqual(CSVCodec.decode("\"\""), [[""]])
        XCTAssertEqual(CSVCodec.decode(",,"), [["", "", ""]])
    }

    func testRoundTripArbitraryFields() {
        let rows = [["Ünïcødé 🍕", "a\r\nb", "\"", ",", "x\"y\"z"], ["", "", "", "", ""], ["1", "2", "3", "4", "5"]]
        XCTAssertEqual(CSVCodec.decode(CSVCodec.encode(rows)), rows)
    }
}

final class TransactionCSVTests: XCTestCase {
    let cal = TestSupport.calendar
    let checking = Account(name: "Checking", type: .checking)
    let card = Account(name: "Chase Card", type: .creditCard)
    let food = Category(name: "Food")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)

    func testExportFormat() {
        let t1 = Transaction(date: TestSupport.date(2026, 10, 4), amount: TestSupport.dec("24.82"), type: .expense,
                             categoryId: groceries.id, merchant: "Whole Foods, Inc", accountId: card.id,
                             notes: "milk \"2%\"", tags: ["family", "weekly"])
        let t2 = Transaction(date: TestSupport.date(2026, 10, 5), amount: 500, type: .transfer, merchant: "",
                             accountId: checking.id, toAccountId: card.id)
        let t3 = Transaction(date: TestSupport.date(2026, 10, 6), amount: TestSupport.dec("3000.10"), type: .income,
                             categoryId: food.id, merchant: "ACME", accountId: checking.id)
        let csv = TransactionCSV.export(transactions: [t1, t2, t3], accounts: [checking, card],
                                        categories: [food, groceries], calendar: cal)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "date,type,amount,merchant,category,account,to_account,notes,tags")
        XCTAssertEqual(lines[1], "2026-10-04,expense,24.82,\"Whole Foods, Inc\",Food > Groceries,Chase Card,,\"milk \"\"2%\"\"\",family;weekly")
        XCTAssertEqual(lines[2], "2026-10-05,transfer,500,,,Checking,Chase Card,,")
        XCTAssertEqual(lines[3], "2026-10-06,income,3000.1,ACME,Food,Checking,,,")
        XCTAssertEqual(lines.count, 5) // trailing CRLF
    }

    // The old `TransactionCSV.import` is gone (I1b): every import goes through ImportReader →
    // ImportParser → ImportPlan. These tests keep its intent (round trip, created accounts and
    // categories, bad rows listed, each format's columns); messages are §6.3's.
    private func plan(_ csv: String, _ format: ImportFormat, accounts: [Account], categories: [Category]) -> ImportPlan {
        ImportFixtures.plan(csv, format, existing: ImportExisting(accounts: accounts, categories: categories, transactions: []))
    }

    func testNativeRoundTrip() {
        let original = [
            Transaction(date: TestSupport.date(2026, 10, 4), amount: TestSupport.dec("1234.56"), type: .expense,
                        categoryId: groceries.id, merchant: "Costco Wholesale", accountId: card.id,
                        notes: "a,b", tags: ["x", "y z"]),
            Transaction(date: TestSupport.date(2026, 10, 5), amount: TestSupport.dec("0.01"), type: .transfer,
                        accountId: checking.id, toAccountId: card.id),
        ]
        let csv = TransactionCSV.export(transactions: original, accounts: [checking, card], categories: [food, groceries], calendar: cal)
        let r = plan(csv, .native, accounts: [checking, card], categories: [food, groceries])
        XCTAssertEqual(r.unreadable, [])
        XCTAssertEqual(r.newAccounts.count, 0)
        XCTAssertEqual(r.newCategories, [])
        XCTAssertEqual(r.transactions.count, 2)
        XCTAssertFalse(r.flagsEveryRow, "this app's own format is verified")
        for (a, b) in zip(original, r.transactions) {
            XCTAssertEqual(TestSupport.ymd(a.date), TestSupport.ymd(b.date))
            XCTAssertEqual(a.amount, b.amount)
            XCTAssertEqual(a.type, b.type)
            XCTAssertEqual(a.categoryId, b.categoryId)
            XCTAssertEqual(a.merchant, b.merchant)
            XCTAssertEqual(a.accountId, b.accountId)
            XCTAssertEqual(a.toAccountId, b.toAccountId)
            XCTAssertEqual(a.notes, b.notes)
            XCTAssertEqual(a.tags, b.tags)
            XCTAssertTrue(Validation.isValid(b))
        }
    }

    func testNativeImportCreatesMissingAccountsAndCategoriesAndListsBadRows() {
        let csv = """
        Date,Type,Amount,Merchant,Category,Account,To_Account,Notes,Tags
        2026-10-01,expense,"$1,234.50",Apple,Tech > Gadgets,Amex Gold,,new phone,gift;#tech
        2026-10-02,expense,12,Cafe,tech > coffee,amex gold,,,
        2026-10-03,EXPENSE,9.99,Netflix,Food,Checking,,,
        2026-13-01,expense,5,Bad date,,Checking,,,
        2026-10-04,refund,5,Bad type,,Checking,,,
        2026-10-04,expense,abc,Bad amount,,Checking,,,
        2026-10-04,expense,0,Zero,,Checking,,,
        2026-10-04,transfer,50,,,Checking,,,
        2026-10-04,transfer,50,,,Checking,checking,,
        2026-10-04,expense,5,No account,,,,,
        ,,,,,,,,
        2026-10-05,transfer,200,,Ignored,Checking,Ally Savings,,
        """
        let r = plan(csv, .native, accounts: [checking], categories: [food, groceries])
        XCTAssertEqual(r.transactions.count, 4)
        XCTAssertEqual(r.unreadable.map(\.line), [5, 6, 7, 8, 9, 10, 11])
        XCTAssertEqual(r.unreadable.map(\.text), [
            "Row 5: the date '2026-13-01' isn't a date.", "Row 6: the type 'refund' isn't expense, income or transfer.",
            "Row 7: the amount 'abc' isn't a number.", "Row 8: the amount is 0.", "Row 9: a transfer needs a to_account.",
            "Row 10: a transfer to the same account.", "Row 11: no account.",
        ])
        XCTAssertEqual(r.newAccounts.map(\.account.name), ["Amex Gold", "Ally Savings"])
        XCTAssertEqual(r.newAccounts.map(\.account.type), [.creditCard, .savings])
        XCTAssertEqual(r.newCategories.map(\.name), ["Tech", "Gadgets", "coffee"])
        XCTAssertEqual(r.transactions[0].amount, TestSupport.dec("1234.50"))
        XCTAssertEqual(r.transactions[0].tags, ["gift", "tech"])
        XCTAssertEqual(r.transactions[0].notes, "new phone")

        let t2 = r.transactions[1]
        XCTAssertEqual(t2.accountId, r.newAccounts[0].account.id) // case-insensitive account reuse
        let coffee = r.newCategories.first { $0.name == "coffee" }!
        XCTAssertEqual(t2.categoryId, coffee.id)
        XCTAssertEqual(coffee.parentId, r.newCategories.first { $0.name == "Tech" }?.id) // case-insensitive parent reuse
        XCTAssertEqual(r.transactions[2].categoryId, food.id)
        XCTAssertEqual(r.transactions[2].type, .expense)
        let transfer = r.transactions[3]
        XCTAssertEqual(transfer.type, .transfer)
        XCTAssertNil(transfer.categoryId)
        XCTAssertEqual(transfer.toAccountId, r.newAccounts[1].account.id)
        XCTAssertTrue(r.transactions.allSatisfy(Validation.isValid))
    }

    func testNativeQuotedAmountAndTags() {
        let csv = "date,type,amount,merchant,category,account,to_account,notes,tags\n" +
            "2026-10-01,expense,\"$1,234.50\",Apple,Tech > Gadgets,Checking,,,\"gift; #tech;gift\"\n"
        let r = plan(csv, .native, accounts: [checking], categories: [])
        XCTAssertEqual(r.unreadable, [])
        XCTAssertEqual(r.transactions[0].amount, TestSupport.dec("1234.50"))
        XCTAssertEqual(r.transactions[0].tags, ["gift", "tech"])
        XCTAssertEqual(r.newCategories.map(\.name), ["Tech", "Gadgets"])
        XCTAssertNil(r.newCategories[0].parentId)
        XCTAssertEqual(r.newCategories[1].parentId, r.newCategories[0].id)
        XCTAssertEqual(r.transactions[0].categoryId, r.newCategories[1].id)
    }

    func testMonarchPreset() {
        let csv = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2026-10-03,Whole Foods,Groceries,Chase Card,WHOLEFDS #123,,-82.17,"family, weekly"
        2026-10-01,Acme Corp,Paychecks,Checking,ACME PAYROLL,Oct,"3,500.00",
        2026-10-02,,Shopping,Checking,AMZN MKTP US,,-19.99,
        2026-10-02,Zero,Shopping,Checking,,,0,
        bad,X,Shopping,Checking,,,-1,
        """
        let r = plan(csv, .monarch, accounts: [checking, card], categories: [food, groceries])
        XCTAssertEqual(r.transactions.count, 3)
        XCTAssertEqual(r.unreadable.map(\.line), [5, 6])
        let wf = r.transactions[0]
        XCTAssertEqual(wf.type, .expense)
        XCTAssertEqual(wf.amount, TestSupport.dec("82.17"))
        XCTAssertEqual(wf.categoryId, groceries.id) // single name matched an existing child
        XCTAssertEqual(wf.accountId, card.id)
        XCTAssertEqual(wf.tags, ["family", "weekly"])
        XCTAssertEqual(r.transactions[1].type, .income)
        XCTAssertEqual(r.transactions[1].amount, 3500)
        XCTAssertEqual(r.transactions[1].notes, "Oct")
        XCTAssertEqual(r.transactions[2].merchant, "AMZN MKTP US") // falls back to Original Statement
        // No Income > Salary here: the synonym doesn't resolve, so Monarch's own category is created.
        XCTAssertEqual(Set(r.newCategories.map(\.name)), ["Paychecks", "Shopping"])
        XCTAssertTrue(r.newCategories.allSatisfy(\.isParent))
        XCTAssertEqual(r.newAccounts.count, 0)
        XCTAssertTrue(r.transactions.allSatisfy(\.needsReview), "best known layout")
    }

    func testMintPreset() {
        let csv = """
        "Date","Description","Original Description","Amount","Transaction Type","Category","Account Name","Labels","Notes"
        "10/04/2026","Shell","SHELL OIL 1234","45.12","debit","Gas & Fuel","Visa Signature","road trip","fill up"
        "1/15/2026","Employer","PAYROLL","2,000.00","credit","Paycheck","Checking","",""
        "2/30/2026","Bad","","1.00","debit","","Checking","",""
        "10/04/2026","Bad type","","1.00","pending","","Checking","",""
        """
        let r = plan(csv, .mint, accounts: [checking], categories: [])
        XCTAssertEqual(r.transactions.count, 2)
        XCTAssertEqual(r.unreadable.map(\.line), [4, 5])
        let gas = r.transactions[0]
        XCTAssertEqual(TestSupport.ymd(gas.date), "2026-10-04")
        XCTAssertEqual(gas.type, .expense)
        XCTAssertEqual(gas.amount, TestSupport.dec("45.12"))
        XCTAssertEqual(gas.tags, ["road", "trip"])
        XCTAssertEqual(gas.notes, "fill up")
        XCTAssertEqual(r.newAccounts.map(\.account.name), ["Visa Signature"])
        XCTAssertEqual(r.newAccounts[0].account.type, .creditCard)
        XCTAssertEqual(r.transactions[1].type, .income)
        XCTAssertEqual(TestSupport.ymd(r.transactions[1].date), "2026-01-15")
    }

    func testMissingColumnsAndEmptyFile() {
        let missing = ImportFixtures.parse("foo,bar\n1,2\n", .native)
        XCTAssertEqual(missing.rows, [])
        XCTAssertEqual(missing.missingColumns, ["date", "type", "amount", "account"])
        for data in [Data(), Data("\n\n".utf8)] {
            guard case .failure(.empty) = ImportReader.read(data, fileName: "x.csv") else { return XCTFail("not refused as empty") }
        }
    }
}
