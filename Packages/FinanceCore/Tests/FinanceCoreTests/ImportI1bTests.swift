import XCTest
@testable import FinanceCore

/// The app's seeded categories (`DefaultDataSeeder.defaultCategories`, spec §5), as values.
enum DefaultCategories {
    static func make() -> [Category] {
        let tree: [(String, [String])] = [
            ("Housing", ["Mortgage", "HOA", "Utilities"]), ("Food", ["Groceries", "Restaurants", "Coffee"]),
            ("Transportation", ["Gas", "Parking", "Car Maintenance"]), ("Shopping", []), ("Entertainment", []),
            ("Healthcare", []), ("Travel", []), ("Subscriptions", []), ("Income", ["Salary", "Other Income"]),
        ]
        var result: [Category] = []
        for (i, (name, children)) in tree.enumerated() {
            let parent = Category(name: name, symbolName: "sym.\(name)", colorHex: "#00000\(i)", sortOrder: i)
            result.append(parent)
            for (j, child) in children.enumerated() {
                result.append(Category(name: child, parentId: parent.id, symbolName: parent.symbolName,
                                       colorHex: parent.colorHex, sortOrder: j))
            }
        }
        return result
    }

    static func id(_ path: String, in categories: [Category]) -> UUID? {
        if case let .unique(id) = CategoryMapper.match(path, in: categories) { return id }
        return nil
    }
}

/// IMP-18 / IMP-19: category mapping (unique matches only, synonym table, create, bank sources).
final class CategoryMapperTests: XCTestCase {
    typealias F = ImportFixtures
    let defaults = DefaultCategories.make()

    func testFoldIgnoresCaseSpacesAmpersandAndPlural() {
        XCTAssertEqual(CategoryMapper.fold("Restaurants & Bars"), CategoryMapper.fold("restaurant and bar"))
        XCTAssertEqual(CategoryMapper.fold("  Coffee   Shops "), "coffee shop")
        XCTAssertEqual(CategoryMapper.key("Food > Coffee Shops"), "food > coffee shop")
        XCTAssertEqual(CategoryMapper.key("A > B > C").components(separatedBy: " > ").count, 2, "only two levels")
    }

    /// Rule (2): only a unique folded match counts — two categories named alike (one archived) are never
    /// one picked; the rows stay uncategorised with a note (creating would add another alike every import).
    func testOnlyAUniqueCategoryNameMatches() {
        let food = Category(name: "Food")
        let coffeeChild = Category(name: "Coffee", parentId: food.id)
        let coffeeOld = Category(name: "coffee", isArchived: true)
        let categories = [food, coffeeChild, coffeeOld]
        XCTAssertEqual(CategoryMapper.match("Coffee", in: categories), .ambiguous("Coffee"))
        XCTAssertEqual(CategoryMapper.match("Food > Coffee", in: categories), .unique(coffeeChild.id))
        XCTAssertEqual(CategoryMapper.match("food", in: categories), .unique(food.id))
        let d = CategoryMapper.defaultTarget("Coffee", format: .monarch, categories: categories)
        XCTAssertEqual(d.target, ImportCategoryTarget.none)
        XCTAssertEqual(d.note, "More than one category is named Coffee.")
        let plan = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-09-02,Cafe,Coffee,Cash,,,-4.50,\n",
                          .monarch, existing: ImportExisting(accounts: [], categories: categories, transactions: []))
        XCTAssertEqual(plan.newCategories, [])
        XCTAssertNil(plan.transactions[0].categoryId)
        XCTAssertEqual(plan.fileCategories.first?.note, "More than one category is named Coffee.")
    }

    /// Two levels: two parents that fold alike ("Food" / "Foods") and two children that fold alike under
    /// one parent ("Coffee" / "Coffees") are never matched — and never one of them picked.
    func testAmbiguousParentsAndChildrenAreNeverMatched() {
        let food = Category(name: "Food"), foods = Category(name: "Foods")
        let pets = Category(name: "Treats", parentId: food.id)
        let drinks = Category(name: "Drinks")
        let coffee = Category(name: "Coffee", parentId: drinks.id), coffees = Category(name: "Coffees", parentId: drinks.id)
        let categories = [food, foods, pets, drinks, coffee, coffees]
        XCTAssertEqual(CategoryMapper.match("Food > Treats", in: categories), .ambiguous("Food"))
        XCTAssertEqual(CategoryMapper.match("Drinks > Coffee", in: categories), .ambiguous("Coffee"))
        XCTAssertEqual(CategoryMapper.match("Drinks", in: categories), .unique(drinks.id))
        for path in ["Food > Treats", "Drinks > Coffee"] {
            let d = CategoryMapper.defaultTarget(path, format: .native, categories: categories)
            XCTAssertEqual(d.target, ImportCategoryTarget.none, path)
            XCTAssertNotNil(d.note)
        }
        let text = "date,type,amount,merchant,category,account,to_account,notes,tags\n"
            + "2025-09-02,expense,5,Shop,Food > Treats,Cash,,,\n2025-09-03,expense,3,Cafe,Drinks > Coffee,Cash,,,\n"
        let plan = F.plan(text, .native, existing: ImportExisting(accounts: [], categories: categories, transactions: []))
        XCTAssertEqual(plan.newCategories, [])
        XCTAssertTrue(plan.transactions.allSatisfy { $0.categoryId == nil })
    }

    /// An ambiguous PARENT ("Food" twice): its rows default to Leave uncategorised with the note, so an
    /// import and then a second, overlapping import add no new "Food" (one more each time before).
    func testAmbiguousParentAddsNoNewParentOnReimport() {
        let food1 = Category(name: "Food"), food2 = Category(name: "food")
        let start = ImportExisting(accounts: [], categories: [food1, food2], transactions: [])
        let header = "date,type,amount,merchant,category,account,to_account,notes,tags\n"
        let first = F.plan(header + "2025-09-02,expense,5,Shop,Food > Treats,Cash,,,\n", .native, existing: start)
        XCTAssertEqual(first.newCategories, [])
        XCTAssertEqual(first.fileCategories.map(\.note), ["More than one category is named Food."])
        XCTAssertEqual(first.fileCategories.map(\.defaultTarget), [ImportCategoryTarget.none])
        let after = F.applied(first, to: start)
        let second = F.plan(header + "2025-09-02,expense,5,Shop,Food > Treats,Cash,,,\n2025-09-04,expense,7,Shop,Food > Treats,Cash,,,\n",
                            .native, existing: after)
        XCTAssertEqual(second.transactions.count, 1, "the overlap is already there")
        XCTAssertEqual(second.newCategories, [])
        XCTAssertEqual(F.applied(second, to: after).categories.filter(\.isParent).count, 2, "still the user's two")
    }

    /// Every synonym target is one of the app's seeded categories, uniquely (a typo would silently
    /// create instead of map).
    func testEverySynonymTargetResolvesInTheDefaultCategories() {
        for (source, table) in CategoryMapper.synonyms {
            for (name, target) in table {
                XCTAssertNotNil(DefaultCategories.id(target, in: defaults), "\(source): \(name) → \(target)")
            }
        }
    }

    /// Mint's and Monarch's default category lists: every one maps to one of ours or is created —
    /// none is dropped, none is left uncategorised; the obvious pairs are suggested (✨).
    func testMintAndMonarchDefaultListsAreFullyMappedOrCreated() {
        let mint = ["Auto & Transport", "Auto Insurance", "Auto Payment", "Gas & Fuel", "Parking", "Public Transportation",
                    "Service & Parts", "Bills & Utilities", "Home Phone", "Internet", "Mobile Phone", "Television", "Utilities",
                    "Education", "Entertainment", "Amusement", "Arts", "Movies & DVDs", "Music", "Fees & Charges",
                    "Food & Dining", "Alcohol & Bars", "Coffee Shops", "Fast Food", "Groceries", "Restaurants",
                    "Gifts & Donations", "Health & Fitness", "Dentist", "Doctor", "Eyecare", "Gym", "Pharmacy",
                    "Home", "Furnishings", "Home Improvement", "Mortgage & Rent", "Income", "Bonus", "Interest Income",
                    "Paycheck", "Reimbursement", "Rental Income", "Kids", "Personal Care", "Pets", "Shopping", "Books",
                    "Clothing", "Electronics & Software", "Hobbies", "Sporting Goods", "Taxes", "Travel", "Air Travel",
                    "Hotel", "Rental Car & Taxi", "Vacation", "Uncategorized", "Cash & ATM"]
        let monarch = ["Paychecks", "Interest", "Business Income", "Other Income", "Gift", "Charity", "Auto Payment",
                       "Public Transit", "Gas", "Auto Maintenance", "Parking & Tolls", "Taxi & Ride Shares", "Mortgage", "Rent",
                       "Home Improvement", "Garbage", "Water", "Gas & Electric", "Internet & Cable", "Phone", "Groceries",
                       "Restaurants & Bars", "Coffee Shops", "Travel & Vacation", "Entertainment & Recreation", "Personal",
                       "Pets", "Fun Money", "Shopping", "Clothing", "Furniture & Housewares", "Electronics", "Child Care",
                       "Education", "Medical", "Dentist", "Fitness", "Loan Repayment", "Financial Fees", "Cash & ATM",
                       "Insurance", "Taxes", "Uncategorized", "Check", "Miscellaneous"]
        for (format, list) in [(ImportFormat.mint, mint), (.monarch, monarch)] {
            for name in list {
                let d = CategoryMapper.defaultTarget(name, format: format, categories: defaults)
                XCTAssertNotEqual(d.target, .none, "\(format.id): \(name)")
            }
        }
        let gas = CategoryMapper.defaultTarget("Gas & Fuel", format: .mint, categories: defaults)
        XCTAssertEqual(gas.target, .existing(DefaultCategories.id("Transportation > Gas", in: defaults)!))
        XCTAssertTrue(gas.suggested)
        let bars = CategoryMapper.defaultTarget("Restaurants & Bars", format: .monarch, categories: defaults)
        XCTAssertEqual(bars.target, .existing(DefaultCategories.id("Food > Restaurants", in: defaults)!))
        let paychecks = CategoryMapper.defaultTarget("Paychecks", format: .monarch, categories: defaults)
        XCTAssertEqual(paychecks.target, .existing(DefaultCategories.id("Income > Salary", in: defaults)!))
        // An exact match is not a suggestion.
        let groceries = CategoryMapper.defaultTarget("Groceries", format: .monarch, categories: defaults)
        XCTAssertEqual(groceries.target, .existing(DefaultCategories.id("Food > Groceries", in: defaults)!))
        XCTAssertFalse(groceries.suggested)
        XCTAssertEqual(CategoryMapper.defaultTarget("Gym", format: .mint, categories: defaults).target, .create,
                       "ambiguous pairs are not in the table")
    }

    /// The rule order on a whole plan: transfer markers get no category; exact matches aren't flagged;
    /// synonyms are flagged (✨) until the user picks the target; unmatched ones are created.
    func testRuleOrderAndReviewFlags() throws {
        let existing = ImportExisting(accounts: [], categories: defaults, transactions: [])
        let text = String(decoding: try F.data("mint.csv"), as: UTF8.self)
        let plan = F.plan(text, .mint, existing: existing, flagsEveryRow: false)
        func row(_ merchant: String) -> Transaction? { plan.transactions.first { $0.merchant == merchant } }
        let gas = try XCTUnwrap(row("Shell"))
        XCTAssertEqual(gas.categoryId, DefaultCategories.id("Transportation > Gas", in: defaults))
        XCTAssertTrue(gas.needsReview, "a suggested category is flagged")
        let costco = try XCTUnwrap(plan.transactions.first { $0.merchant == "Costco" && $0.amount == 80 })
        XCTAssertEqual(costco.categoryId, DefaultCategories.id("Food > Groceries", in: defaults))
        XCTAssertFalse(costco.needsReview, "an exact match is not a guess")
        XCTAssertTrue(plan.transactions.filter { $0.type == .transfer }.allSatisfy { $0.categoryId == nil })
        XCTAssertEqual(plan.newCategories.map(\.name), [], "Home → Housing, Paycheck → Salary, Coffee Shops → Coffee")
        XCTAssertEqual(plan.suggestedCategoryRows, plan.transactions.filter(\.needsReview).count)
        let gasRow = try XCTUnwrap(plan.fileCategories.first { $0.name == "Gas & Fuel" })
        XCTAssertTrue(gasRow.suggested)
        XCTAssertEqual(gasRow.rowCount, 1)
        XCTAssertEqual(plan.fileCategories.first { $0.name == "Paycheck" }?.mostlyIncome, true)

        // The user confirms the suggestion: same category, no longer flagged.
        let confirmed = F.plan(text, .mint, existing: existing, flagsEveryRow: false) { c, _ in
            c.categoryTargets[gasRow.id] = gasRow.defaultTarget
        }
        XCTAssertFalse(try XCTUnwrap(confirmed.transactions.first { $0.merchant == "Shell" }).needsReview)
    }

    /// IMP-19: changing one file category's target moves all of its rows; Leave uncategorised; Create.
    func testChangingAMappingChangesAllItsRows() throws {
        let existing = ImportExisting(accounts: [], categories: defaults, transactions: [])
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-02,A,Fun Money,Cash,,,-1,
        2025-09-03,B,Fun Money,Cash,,,-2,
        2025-09-04,C,Groceries,Cash,,,-3,
        """
        let base = F.plan(text, .monarch, existing: existing)
        let fun = try XCTUnwrap(base.fileCategories.first { $0.name == "Fun Money" })
        XCTAssertEqual(fun.defaultTarget, .create)
        XCTAssertEqual(fun.rowCount, 2)
        XCTAssertEqual(base.newCategories.map(\.name), ["Fun Money"])
        let entertainment = try XCTUnwrap(DefaultCategories.id("Entertainment", in: defaults))
        let moved = F.plan(text, .monarch, existing: existing) { c, _ in c.categoryTargets[fun.id] = .existing(entertainment) }
        XCTAssertEqual(moved.transactions.filter { $0.categoryId == entertainment }.count, 2)
        XCTAssertEqual(moved.newCategories, [])
        XCTAssertEqual(moved.matchedCategoryCount, 2)
        let left = F.plan(text, .monarch, existing: existing) { c, _ in c.categoryTargets[fun.id] = ImportCategoryTarget.none }
        XCTAssertEqual(left.transactions.filter { $0.categoryId == nil }.count, 2)
        XCTAssertEqual(left.newCategories, [])
    }

    /// Created categories: a child under its parent with the parent's look; income-used ones show for
    /// income (`CategoryScope`), expense ones for expenses.
    func testCreatedCategoriesLookAndScope() throws {
        let existing = ImportExisting(accounts: [], categories: defaults, transactions: [])
        let text = """
        date,type,amount,merchant,category,account,to_account,notes,tags
        2025-09-02,expense,5,Vet,Food > Pet food,Cash,,,
        2025-09-03,income,50,Side gig,Gigs,Cash,,,
        2025-09-04,expense,7,Toy,Kids > Toys,Cash,,,
        """
        let plan = F.plan(text, .native, existing: existing)
        let food = try XCTUnwrap(defaults.first { $0.name == "Food" })
        let pet = try XCTUnwrap(plan.newCategories.first { $0.name == "Pet food" })
        XCTAssertEqual(pet.parentId, food.id)
        XCTAssertEqual(pet.symbolName, food.symbolName)
        XCTAssertEqual(pet.colorHex, food.colorHex)
        let kids = try XCTUnwrap(plan.newCategories.first { $0.name == "Kids" })
        XCTAssertEqual([kids.symbolName, kids.colorHex], ["tag", "#8E8E93"])
        XCTAssertEqual(plan.newCategories.first { $0.name == "Toys" }?.parentId, kids.id)
        let all = defaults + plan.newCategories
        let gigs = try XCTUnwrap(plan.newCategories.first { $0.name == "Gigs" })
        XCTAssertTrue(CategoryScope.split(categories: all, type: .income, history: plan.transactions).fitting.contains(gigs.id))
        XCTAssertFalse(CategoryScope.split(categories: all, type: .income, history: plan.transactions).fitting.contains(kids.id))
    }

    /// Rule (5): a bank source never creates categories; its rows get the user's own history or a
    /// keyword guess, both flagged as suggestions.
    func testBankSourcesNeverCreateCategories() throws {
        let bank = ImportFormat(id: "chase-card")
        XCTAssertFalse(bank.isMigrationSource)
        XCTAssertEqual(CategoryMapper.defaultTarget("Food & Drink", format: bank, categories: defaults).target, .none)
        let cash = Account(name: "Cash", type: .cash)
        let coffee = try XCTUnwrap(DefaultCategories.id("Food > Coffee", in: defaults))
        let typed = Transaction(date: F.day(2025, 8, 1), amount: 4, type: .expense, categoryId: coffee, merchant: "Joe's Beans",
                                accountId: cash.id)
        func row(_ line: Int, _ description: String, _ category: String) -> ImportedRow {
            ImportedRow(line: line, date: F.day(2025, 9, line), amount: 10, type: .expense, description: description,
                        categoryPath: category, accountName: "Cash", toAccountName: "", notes: "", tags: [], marker: nil, owner: "")
        }
        let rows = [row(2, "JOE'S BEANS", "Food & Drink"), row(3, "Shell Oil", "Gas"), row(4, "Zzyzx Ltd", "Misc Bank Category")]
        let existing = ImportExisting(accounts: [cash], categories: defaults, transactions: [typed])
        let plan = ImportPlan.make(files: [ImportPlanFile(name: "bank.csv", format: bank, rows: rows, unreadable: [])],
                                   choices: ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: rows, existing: existing)),
                                   existing: existing, calendar: F.calendar, now: F.now, flagsEveryRow: false)
        XCTAssertEqual(plan.newCategories, [], "bank categories are never created")
        XCTAssertEqual(plan.transactions[0].categoryId, coffee, "the user's own history for the description")
        XCTAssertTrue(plan.transactions[0].needsReview)
        XCTAssertEqual(plan.transactions[1].categoryId, DefaultCategories.id("Transportation > Gas", in: defaults),
                       "an exact match of the bank's category")
        XCTAssertFalse(plan.transactions[1].needsReview)
        XCTAssertNil(plan.transactions[2].categoryId, "no evidence → uncategorised")
    }
}

/// IMP-45: several files at once = one plan.
final class ImportSeveralFilesTests: XCTestCase {
    typealias F = ImportFixtures
    let header = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"

    func file(_ index: Int, _ text: String, _ format: ImportFormat = .monarch, name: String? = nil) -> ImportPlanFile {
        let parsed = ImportParser.parse(F.table(text: text), format: format, calendar: F.calendar, now: F.now, file: index)
        return ImportPlanFile(name: name ?? "f\(index).csv", format: format, rows: parsed.rows, unreadable: parsed.errors)
    }

    func plan(_ files: [ImportPlanFile], existing: ImportExisting = ImportExisting(accounts: [], categories: [], transactions: []),
              balances: [ImportBalanceRow] = [], choices: ((inout ImportChoices, [ImportFileAccount]) -> Void)? = nil) -> ImportPlan {
        var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: files.flatMap(\.rows), existing: existing))
        choices?(&c, ImportPlan.fileAccounts(rows: files.flatMap(\.rows), existing: existing))
        return ImportPlan.make(files: files, balances: balances, choices: c, existing: existing, calendar: F.calendar, now: F.now)
    }

    /// Two overlapping Monarch downloads: each duplicate key adds the largest count found in any one
    /// file minus what the app has — never the sum.
    func testOverlappingFilesAddNoDoubles() throws {
        let a = header + """
        2025-09-01,Coffee,,Cash,,,-4.50,
        2025-09-01,Coffee,,Cash,,,-4.50,
        2025-09-02,Lunch,,Cash,,,-12,
        2025-09-03,Books,,Cash,,,-20,
        """
        let b = header + """
        2025-09-01,Coffee,,Cash,,,-4.50,
        2025-09-03,Books,,Cash,,,-20,
        2025-09-04,Dinner,,Cash,,,-30,
        """
        let p = plan([file(0, a), file(1, b)])
        XCTAssertEqual(p.transactions.map(\.merchant), ["Coffee", "Coffee", "Lunch", "Books", "Dinner"])
        XCTAssertEqual(p.inOtherFile.count, 2)
        XCTAssertEqual(p.inOtherFile.map(\.file), [1, 1])
        XCTAssertEqual(p.notAddedCount, 2)
        // The second file has MORE of a key: its rows win (3 coffees: max(2, 3) = 3).
        let c = header + "2025-09-01,Coffee,,Cash,,,-4.50,\n2025-09-01,Coffee,,Cash,,,-4.50,\n2025-09-01,Coffee,,Cash,,,-4.50,\n"
        XCTAssertEqual(plan([file(0, a), file(1, c)]).transactions.filter { $0.merchant == "Coffee" }.count, 3)
        // …minus what the app has: one coffee saved → 3 − 1 = 2.
        let cash = Account(name: "Cash", type: .cash)
        let saved = Transaction(date: F.day(2025, 9, 1), amount: F.dec("4.50"), type: .expense, merchant: "Coffee", accountId: cash.id)
        let withSaved = plan([file(0, a), file(1, c)], existing: ImportExisting(accounts: [cash], categories: [], transactions: [saved]))
        XCTAssertEqual(withSaved.transactions.filter { $0.merchant == "Coffee" }.count, 2)
        // Importing both again after applying adds nothing.
        let after = F.applied(plan([file(0, a), file(1, b)]), to: ImportExisting(accounts: [], categories: [], transactions: []))
        XCTAssertEqual(plan([file(0, a), file(1, b)], existing: after).transactions.count, 0)
    }

    /// Across files the duplicate key includes the FILE account: two family cards mapped into one app
    /// account, each with NETFLIX 15.49 on the same day, are two purchases — both added.
    func testSamePurchaseOnTwoFileAccountsIntoOneAccountIsAddedTwice() throws {
        let family = Account(name: "Family Card", type: .creditCard)
        let existing = ImportExisting(accounts: [family], categories: [], transactions: [])
        let a = header + "2025-09-05,NETFLIX,,Card Alex,,,-15.49,\n"
        let b = header + "2025-09-05,NETFLIX,,Card Sam,,,-15.49,\n"
        let p = plan([file(0, a), file(1, b)], existing: existing) { c, accounts in
            for fa in accounts { c.targets[fa.id] = .existing(family.id) }
        }
        XCTAssertEqual(p.transactions.count, 2)
        XCTAssertEqual(p.inOtherFile, [])
        // The same file account in both files still overlaps.
        let again = plan([file(0, a), file(1, a)], existing: existing) { c, accounts in
            for fa in accounts { c.targets[fa.id] = .existing(family.id) }
        }
        XCTAssertEqual(again.transactions.count, 1)
    }

    /// A checking file and a card file together: the card payment's two sides pair across the files
    /// into ONE transfer.
    func testCheckingAndCardFilesPairPaymentsAcrossFiles() throws {
        let checking = header + "2025-09-12,Chase Card Payment,Credit Card Payment,Chase Checking,,,-500.00,\n"
            + "2025-09-05,Employer,Paychecks,Chase Checking,,,3200,\n"
        let card = header + "2025-09-10,Payment Thank You,Credit Card Payment,Chase Sapphire,,,500.00,\n"
            + "2025-09-08,Shell,Gas,Chase Sapphire,,,-45.12,\n"
        let p = plan([file(0, checking), file(1, card)])
        let transfers = p.transactions.filter { $0.type == .transfer }
        XCTAssertEqual(transfers.count, 1)
        XCTAssertEqual(p.summary.spending, F.dec("45.12"), "the payment isn't spending")
        XCTAssertEqual(p.summary.income, 3200, "…nor income")
        XCTAssertEqual(p.unpairedGroups.count, 0)
        let names = Dictionary(p.newAccounts.map { ($0.account.id, $0.account.name) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(names[transfers[0].accountId], "Chase Checking")
        XCTAssertEqual(names[transfers[0].toAccountId!], "Chase Sapphire")
    }

    /// Rows of different files never share an identity: "Add anyway" on file 2's line 2 adds exactly
    /// that row, not file 1's line 2; unreadable rows say which file they are in.
    func testRowsOfDifferentFilesKeepTheirIdentity() throws {
        let cash = Account(name: "Cash", type: .cash)
        let typed = Transaction(date: F.day(2025, 9, 2), amount: 9, type: .expense, merchant: "Typed", accountId: cash.id)
        let typed2 = Transaction(date: F.day(2025, 9, 20), amount: 7, type: .expense, merchant: "Typed too", accountId: cash.id)
        let existing = ImportExisting(accounts: [cash], categories: [], transactions: [typed, typed2])
        let one = header + "2025-09-03,LOOKS LIKE TYPED,,Cash,,,-9,\nbad,X,,Cash,,,-1,\n"
        let two = header + "2025-09-21,ALSO LOOKS,,Cash,,,-7,\n"
        let base = plan([file(0, one), file(1, two)], existing: existing)
        XCTAssertEqual(base.lookAlikes.map(\.line), [2, ImportRef.make(file: 1, line: 2)])
        XCTAssertEqual(base.unreadable.map(\.file), [0])
        let chosen = plan([file(0, one), file(1, two)], existing: existing) { c, _ in c.addAnyway = [ImportRef.make(file: 1, line: 2)] }
        XCTAssertEqual(chosen.transactions.map(\.merchant), ["ALSO LOOKS"])
        XCTAssertTrue(chosen.transactions[0].needsReview)
    }

    /// One file of this app's own format (verified) and one Monarch file (best known layout): only
    /// the Monarch rows are flagged for review.
    func testReviewFlagsFollowEachFilesFormat() {
        let native = "date,type,amount,merchant,category,account,to_account,notes,tags\n2025-09-02,expense,5,Mine,,Cash,,,\n"
        let monarch = header + "2025-09-03,Theirs,,Cash,,,-6,\n"
        let p = plan([file(0, native, .native), file(1, monarch)])
        XCTAssertEqual(p.transactions.map(\.merchant), ["Mine", "Theirs"])
        XCTAssertEqual(p.transactions.map(\.needsReview), [false, true])
        XCTAssertEqual(p.formats.map(\.id), ["native", "monarch"])
        XCTAssertTrue(p.flagsEveryRow)
    }
}

/// IMP-38: a Monarch balances file picked with the transactions sets the starting balance of every
/// account the import creates (not only investments); nothing else.
final class ImportBalancesTests: XCTestCase {
    typealias F = ImportFixtures
    let header = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"

    func balances(_ text: String) -> [ImportBalanceRow] {
        ImportParser.balances(F.table(text: text), calendar: F.calendar, now: F.now, file: 1).rows
    }

    func plan(_ transactions: String, _ balanceRows: [ImportBalanceRow], existing: ImportExisting = ImportExisting(accounts: [], categories: [], transactions: []),
              choices: ((inout ImportChoices, [ImportFileAccount]) -> Void)? = nil) -> ImportPlan {
        let parsed = F.parse(transactions, .monarch)
        var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: parsed.rows, existing: existing))
        choices?(&c, ImportPlan.fileAccounts(rows: parsed.rows, existing: existing))
        return ImportPlan.make(files: [ImportPlanFile(name: "t.csv", format: .monarch, rows: parsed.rows, unreadable: parsed.errors)],
                               balances: balanceRows, choices: c, existing: existing, calendar: F.calendar, now: F.now)
    }

    func testBalancesFileReadsNegativeBalancesAndListsBadRows() throws {
        let text = "Date,Balance,Account\n2025-09-01,\"-1,250.10\",Chase Sapphire\n2025-09-02,n/a,Chase Sapphire\n2099-01-01,5,X\n"
        let read = ImportParser.balances(F.table(text: text), calendar: F.calendar, now: F.now, file: 1)
        XCTAssertEqual(read.rows.map(\.balance), [F.dec("-1250.10")])
        XCTAssertEqual(read.rows.first?.file, 1)
        XCTAssertEqual(read.errors.map(\.line), [3, 4])
        let fixture = ImportParser.balances(try F.table("monarch-balances.csv"), calendar: F.calendar, now: F.now)
        XCTAssertEqual(fixture.rows.map(\.accountName), ["Brokerage", "Savings"])
    }

    /// Checking and a card created by the import: opening = the oldest balance row − the imported rows
    /// up to that day (exact Decimal); today = opening + every imported row.
    func testOldestBalanceRowSetsTheStartingBalanceOfCreatedAccounts() throws {
        let t = header + """
        2025-09-05,Employer,Paychecks,Chase Checking,,,"3,200.00",
        2025-09-12,Rent,Rent,Chase Checking,,,-1800.10,
        2025-09-08,Shell,Gas,Chase Sapphire,,,-45.12,
        """
        let b = balances("""
        Date,Balance,Account
        2025-09-30,"1,500.00",Chase Checking
        2025-09-05,"4,200.00",Chase Checking
        2025-09-01,-250.00,Chase Sapphire
        """)
        let p = plan(t, b)
        let checking = try XCTUnwrap(p.newAccounts.first { $0.account.name == "Chase Checking" })
        XCTAssertEqual(checking.account.openingBalance, 1000, "4,200 on Sep 5 minus Sep 5's 3,200")
        XCTAssertEqual(checking.balanceToday, F.dec("2399.90"))
        XCTAssertEqual(checking.balanceFromFile.map { TestSupport.ymd($0.date) }, "2025-09-05")
        let card = try XCTUnwrap(p.newAccounts.first { $0.account.name == "Chase Sapphire" })
        XCTAssertEqual(card.account.openingBalance, -250, "liabilities stay negative")
        XCTAssertEqual(card.balanceToday, F.dec("-295.12"))
        XCTAssertEqual(p.unusedBalances.total, 0)
        // A typed "Balance today" doesn't override the file's balance (IMP-10 a before b).
        let typed = plan(t, b) { c, accounts in
            for a in accounts { c.newAccounts[a.id]?.balanceToday = 99 }
        }
        XCTAssertEqual(typed.newAccounts.first { $0.account.name == "Chase Checking" }?.account.openingBalance, 1000)
    }

    /// Rows for investment accounts, accounts the user already has, and accounts not in the
    /// transactions file set nothing — counted, never applied.
    func testBalancesOfOtherAccountsChangeNothing() throws {
        let mine = Account(name: "Chase Checking", type: .checking, openingBalance: 77)
        let t = header + "2025-09-05,Employer,Paychecks,Chase Checking,,,100,\n2025-09-06,Buy,,Fidelity Brokerage,,,-5,\n"
        let b = balances("""
        Date,Balance,Account
        2025-09-01,5000,Chase Checking
        2025-09-01,9000,Fidelity Brokerage
        2025-09-01,12,Somewhere Else
        """)
        let p = plan(t, b, existing: ImportExisting(accounts: [mine], categories: [], transactions: []))
        XCTAssertEqual(p.unusedBalances.existing, 1)
        XCTAssertEqual(p.unusedBalances.investment, 1)
        XCTAssertEqual(p.unusedBalances.other, 1)
        XCTAssertEqual(p.unusedBalances.otherLooksLikeInvestment, 0)
        let brokerageOnly = plan(header + "2025-09-05,Employer,Paychecks,Chase Checking,,,100,\n",
                                 balances("Date,Balance,Account\n2025-09-01,9000,Fidelity Brokerage\n"))
        XCTAssertEqual(brokerageOnly.unusedBalances, ImportPlan.UnusedBalances(other: 1, otherLooksLikeInvestment: 1))
        XCTAssertEqual(p.openingBalanceChanges.map(\.to), [77 - 100], "only Keep today's balance; never the file's 5,000")
        let brokerage = try XCTUnwrap(p.newAccounts.first { $0.account.name == "Fidelity Brokerage" })
        XCTAssertEqual(brokerage.account.type, .investment)
        XCTAssertEqual(brokerage.account.openingBalance, 0, "investments get their value from the values import")
        XCTAssertNil(brokerage.balanceFromFile)
    }
}

/// IMP-39: every format the list offers has a one-line "how to get this file" — words, never a link.
final class ImportHowToGetTests: XCTestCase {
    func testEveryChoosableKindHasAHintAndNoLink() {
        for kind in ImportKind.choosable {
            XCTAssertFalse(kind.howToGet.isEmpty, "\(kind)")
            XCTAssertFalse(kind.howToGet.lowercased().contains("http"), "\(kind)")
            XCTAssertFalse(kind.howToGet.contains("\n"), "one line: \(kind)")
        }
        XCTAssertTrue(ImportKind.transactions(.monarch).howToGet.hasPrefix("Monarch: Settings → Data → Download Transactions"))
    }
}

/// Transaction notes are kept exactly as written (spaces, line breaks); whitespace only = no note —
/// export → import round trip (as values notes, GR-14).
final class ImportNotesTests: XCTestCase {
    func testNotesRoundTripExactly() throws {
        let cash = Account(name: "Cash", type: .cash)
        let notes = ["  padded  ", "line\n", "two\nlines", "   ", "plain"]
        let original = notes.enumerated().map { i, n in
            Transaction(date: TestSupport.date(2025, 9, i + 1), amount: Decimal(i + 1), type: .expense, merchant: "M\(i)",
                        accountId: cash.id, notes: n)
        }
        let csv = TransactionCSV.export(transactions: original, accounts: [cash], categories: [], calendar: TestSupport.calendar)
        let plan = ImportFixtures.plan(csv, .native, existing: ImportExisting(accounts: [cash], categories: [], transactions: []))
        XCTAssertEqual(plan.transactions.map(\.notes), ["  padded  ", "line\n", "two\nlines", "", "plain"])
        // Monarch / Mint notes the same way.
        let monarch = ImportFixtures.parse("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
                                           + "2025-09-02,A,,Cash,,\"  keep me \",-1,\n2025-09-03,B,,Cash,,\" \",-1,\n", .monarch)
        XCTAssertEqual(monarch.rows.map(\.notes), ["  keep me ", ""])
    }
}
