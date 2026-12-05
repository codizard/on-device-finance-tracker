import XCTest
@testable import FinanceCore

/// MERCH1: statement text → readable names. The table holds realistic strings in the shapes Chase,
/// Wells Fargo, Amex, Bank of America, Citi, Capital One and Discover downloads write.
final class MerchantCleanerTests: XCTestCase {
    static let cases: [(String, String)] = [
        // Chase (card and checking)
        ("AMZN Mktp US*2K3AB1CD0", "Amazon"),
        ("AMZN Mktp US*RT4YH7J21", "Amazon"),
        ("Amazon.com*2K3AB1CD0", "Amazon"),
        ("AMAZON.COM*MK1234AB2 AMZN.COM/BILLWA", "Amazon"),
        ("AMAZON MKTPL*ZX12345Y0", "Amazon"),
        ("AMZN Digital*2K3AB1CD0", "Amazon"),
        ("Prime Video*2K3AB1CD0", "Amazon Prime"),
        ("AMAZON PRIME*2K3AB1CD0", "Amazon Prime"),
        ("Audible*2K3AB1CD0", "Audible"),
        ("Kindle Svcs*2K3AB1CD0", "Kindle"),
        ("UBER *TRIP", "Uber"),
        ("UBER *TRIP HELP.UBER.COM CA", "Uber"),
        ("UBER   *EATS", "Uber Eats"),
        ("UBER EATS PENDING", "Uber Eats"),
        ("LYFT *RIDE SUN 4PM", "Lyft"),
        ("LYFT   *RIDE THU 8AM", "Lyft"),
        ("APPLE.COM/BILL", "Apple"),
        ("APPLE.COM/BILL 866-712-7753 CA", "Apple"),
        ("APL*ITUNES.COM/BILL", "Apple"),
        ("GOOGLE *YouTube", "YouTube"),
        ("GOOGLE *YouTubePremium g.co/helppay#", "YouTube"),
        ("GOOGLE *Google Storage", "Google Storage"),
        ("GOOGLE *GOOGLE ONE", "Google One"),
        ("NETFLIX.COM", "Netflix"),
        ("NETFLIX.COM NETFLIX.COM CA", "Netflix"),
        ("Netflix 1234567890", "Netflix"),
        ("SPOTIFY USA", "Spotify"),
        ("Spotify P1A2B3C4D5", "Spotify"),
        ("HULU 877-8244858 CA", "Hulu"),
        ("DISNEY PLUS 888-905-7888 CA", "Disney+"),
        ("DD *DOORDASH CHIPOTLE", "DoorDash"),
        ("DD *DOORDASHDASHPASS", "DoorDash"),
        ("DOORDASH*SWEETGREEN", "DoorDash"),
        ("SQ *BLUE BOTTLE COFFEE", "Blue Bottle Coffee"),
        ("SQ *BLUE BOTTLE COFFEE Oakland CA", "Blue Bottle Coffee"),
        ("SQ *FARMERS MARKET STAND", "Farmers Market Stand"),
        ("TST* SHAKE SHACK 1234", "Shake Shack"),
        ("TST* JOES PIZZA BROOKLYN NY", "Joes Pizza"),
        ("TST*TACOS EL GORDO", "Tacos El Gordo"),
        ("SP AFFORDABLE SOAPS", "Affordable Soaps"),
        ("SP * ALLBIRDS", "Allbirds"),
        ("PAYPAL *NETFLIX", "Netflix"),
        ("PAYPAL *STEAM GAMES", "Steam"),
        ("PAYPAL *JOHNSMITH", "Johnsmith"),
        ("STARBUCKS STORE 12345", "Starbucks"),
        ("STARBUCKS 800-782-7282 WA", "Starbucks"),
        ("WHOLEFDS MKT #10234 SEATTLE WA", "Whole Foods"),
        ("TRADER JOE'S #123 SEATTLE WA", "Trader Joe's"),
        ("TARGET 00012345 MINNEAPOLIS MN", "Target"),
        ("TARGET.COM * 800-591-3869 MN", "Target"),
        ("COSTCO WHSE #0001 SEATTLE WA", "Costco"),
        ("COSTCO GAS #0001 ISSAQUAH WA", "Costco"),
        ("WAL-MART #1234 BENTONVILLE AR", "Walmart"),
        ("WM SUPERCENTER #1234 DALLAS TX", "Walmart"),
        ("CVS/PHARMACY #01234 BOSTON MA", "CVS"),
        ("WALGREENS #1234 CHICAGO IL", "Walgreens"),
        ("THE HOME DEPOT #4710 SEATTLE WA", "The Home Depot"),
        ("LOWES #01234* ATLANTA GA", "Lowe's"),
        ("BEST BUY 00012345 RICHFIELD MN", "Best Buy"),
        ("IKEA RENTON RENTON WA", "IKEA"),
        ("SHELL OIL 57444212500 HOUSTON TX", "Shell"),
        ("CHEVRON 0123456 SAN JOSE CA", "Chevron"),
        ("EXXONMOBIL 47123456 AUSTIN TX", "ExxonMobil"),
        ("7-ELEVEN 12345 DALLAS TX", "7-Eleven"),
        ("MCDONALD'S F12345 CHICAGO IL", "McDonald's"),
        ("CHIPOTLE 1234 DENVER CO", "Chipotle"),
        ("CHICK-FIL-A #01234 ATLANTA GA", "Chick-fil-A"),
        ("BLUE APRON 888-278-4349 NY", "Blue Apron"),
        // Wells Fargo checking
        ("PURCHASE AUTHORIZED ON 10/12 SAFEWAY #1234 SEATTLE WA S382285123456789 CARD 1234", "Safeway"),
        ("PURCHASE AUTHORIZED ON 10/12 STARBUCKS STORE 12345 SEATTLE WA S462285987654321 CARD 1234", "Starbucks"),
        ("PURCHASE AUTHORIZED ON 09/30 UBER *TRIP HELP.UBER.COM CA S302273123456789 CARD 1234", "Uber"),
        ("PURCHASE AUTHORIZED ON 10/02 BLUE BOTTLE COFFEE OAKLAND CA S582275123456789 CARD 1234", "Blue Bottle Coffee"),
        ("RECURRING PAYMENT AUTHORIZED ON 10/01 NETFLIX.COM CA S302274123456789 CARD 1234", "Netflix"),
        ("PURCHASE AUTHORIZED ON 10/05 TRADER JOE S #123 PORTLAND OR S382278123456789 CARD 1234", "Trader Joe's"),
        ("PURCHASE AUTHORIZED ON 10/07 IN N OUT BURGER 123 IRVINE CA S302280123456789 CARD 1234", "In-N-Out Burger"),
        ("PURCHASE RETURN AUTHORIZED ON 10/08 TARGET T-1234 SEATTLE WA S612281123456789 CARD 1234", "Target"),
        ("PURCHASE AUTHORIZED ON 10/09 SQ *LOCAL BAKERY SEATTLE WA S382282123456789 CARD 1234", "Local Bakery"),
        ("PURCHASE AUTHORIZED ON 10/11 WAL-MART #5678 SAN ANTONIO TX S302284123456789 CARD 1234", "Walmart"),
        ("NON-VISA PURCHASE AUTHORIZED ON 10/13 FRED MEYER #0123 TACOMA WA P000000123456789 CARD 1234", "Fred Meyer"),
        // Bank of America
        ("CHECKCARD 1012 SAFEWAY #1234 SEATTLE WA 24431064286200123456789", "Safeway"),
        ("CHECKCARD 1010 AMAZON.COM*2K3AB1CD0 AMZN.COM/BILLWA 24692164283100123456789", "Amazon"),
        ("CHECKCARD 0930 SQ *ROASTERY SEATTLE WA 24055394273000123456789", "Roastery"),
        ("CHECKCARD 1005 CHIPOTLE ONLINE 1234 NEWPORT BEACH CA", "Chipotle"),
        ("CHECK CARD PURCHASE ALDI 12345 BATAVIA IL", "Aldi"),
        ("PURCHASE 1012 KROGER #123 CINCINNATI OH", "Kroger"),
        ("BKOFAMERICA ATM 10/12 #000001234 WITHDRWL SEATTLE WA", "Bkofamerica ATM"),
        ("DEBIT CARD PURCHASE - PUBLIX #1234 TAMPA FL", "Publix"),
        ("POS DEBIT WEGMANS #12 ROCHESTER NY", "Wegmans"),
        ("POS PURCHASE 1234 ALBERTSONS #123 BOISE ID", "Albertsons"),
        ("POS DEBIT - VISA CHECK CARD 1234 - HEB #123 AUSTIN TX", "H-E-B"),
        // Amex
        ("AMAZON MARKETPLACE NA PA AMZN.COM/BILL WA", "Amazon"),
        ("WHOLEFDS MKT 10234 SEATTLE WA", "Whole Foods"),
        ("UBER TRIP HELP.UBER.COM CA", "Uber"),
        ("DELTA AIR LINES ATLANTA GA", "Delta"),
        ("MARRIOTT HOTEL SAN FRANCISCO SAN FRANCISCO CA", "Marriott"),
        ("AIRBNB * HMABC12345 SAN FRANCISCO CA", "Airbnb"),
        ("SWEETGREEN NOMAD NEW YORK NY", "Sweetgreen"),
        ("SOUTHWES 5262123456789 DALLAS TX", "Southwest"),
        ("EXPEDIA 72123456789123 EXPEDIA.COM WA", "Expedia"),
        ("ETSY.COM - SHOPNAME BROOKLYN NY", "Etsy"),
        // Citi
        ("NORDSTROM #0123 SEATTLE WA", "Nordstrom"),
        ("SEPHORA.COM 877-737-4672 CA", "Sephora"),
        ("TJMAXX #1234 FRAMINGHAM MA", "TJ Maxx"),
        ("MACYS .COM 800-289-6229 OH", "Macy's"),
        ("VERIZON WRLS P1234-01 800-922-0204 NJ", "Verizon"),
        ("COMCAST CABLE COMM 800-COMCAST PA", "Xfinity"),
        ("ATT*BILL PAYMENT 800-331-0500 TX", "AT&T"),
        ("T-MOBILE*AUTO PAY 800-937-8997 WA", "T-Mobile"),
        ("GEICO *AUTO 800-841-3000 DC", "GEICO"),
        ("STATE FARM INSURANCE 800-956-6310 IL", "State Farm"),
        // Capital One
        ("UBER EATS", "Uber Eats"),
        ("STARBUCKS", "Starbucks"),
        ("SPOTIFY", "Spotify"),
        ("INSTACART", "Instacart"),
        ("INSTACART*SUBSCRIPTION", "Instacart"),
        ("GRUBHUB*JOESDINER", "Grubhub"),
        ("PANERA BREAD #601234 K", "Panera Bread"),
        ("DUNKIN #123456 Q35 BOSTON MA", "Dunkin'"),
        ("PLANET FITNESS 844-880-7180 NH", "Planet Fitness"),
        ("USPS PO 1234567890 SEATTLE WA", "USPS"),
        ("FEDEX OFFICE 1234 SEATTLE WA", "FedEx"),
        ("ADOBE *CREATIVE CLD 408-536-6000 CA", "Adobe"),
        ("MICROSOFT*XBOX 800-642-7676 WA", "Microsoft"),
        ("DROPBOX*ABC12DEF3G 415-857-6800 CA", "Dropbox"),
        ("ZOOM.US 888-799-9666 CA", "Zoom"),
        // Discover
        ("TRADER JOE S #123 QPS SEATTLE WA", "Trader Joe's"),
        ("SAFEWAY #1234 BELLEVUE WA", "Safeway"),
        ("KROGER #0123 COLUMBUS OH", "Kroger"),
        ("PUBLIX SUPER MAR 1234 MIAMI FL", "Publix"),
        ("SAMSCLUB #1234 HOUSTON TX", "Sam's Club"),
        ("WAWA 123 00001234 PHILADELPHIA PA", "Wawa"),
        ("SHEETZ 0123 00012345 ALTOONA PA", "Sheetz"),
        ("CHEWY.COM 800-672-4399 FL", "Chewy"),
        ("WAYFAIR*WAYFAIR4567 800-822-2632 MA", "Wayfair"),
        ("EBAY O*12-34567-89012 SAN JOSE CA", "eBay"),
        ("PELOTON* MEMBERSHIP NEW YORK NY", "Peloton"),
        ("PATREON* MEMBERSHIP SAN FRANCISCO CA", "Patreon"),
        ("LOCAL HARDWARE STORE PORTLAND OR", "Local Hardware Store"),
        ("RITE AID STORE - 1234 PHILADELPHIA PA", "Rite Aid"),
        ("H&M 0123 NEW YORK NY", "H&M"),
        ("OLD NAVY ON-LINE 800-653-6289 OH", "Old Navy"),
        // Already clean, or not sure — kept (Title-Cased when ALL CAPS).
        ("Blue Bottle Coffee", "Blue Bottle Coffee"),
        ("Costco Gas", "Costco Gas"),
        ("Joe's Café", "Joe's Café"),
        ("Trader Joe's", "Trader Joe's"),
        ("Rent", "Rent"),
        ("Paycheck", "Paycheck"),
        ("rent", "rent"),
        ("  Whole   Foods  ", "Whole Foods"),
        ("RENT PAYMENT", "Rent Payment"),
        ("ACME CORP PAYROLL", "Acme Corp Payroll"),
        ("BANK OF AMERICA", "Bank of America"),
        ("ATM WITHDRAWAL", "ATM Withdrawal"),
        ("INTEREST PAYMENT", "Interest Payment"),
        ("12345678", "12345678"),
        ("#1234", "#1234"),
        ("*", "*"),
        ("CA", "CA"),
        ("WA 98101", "Wa 98101"),
        ("PURCHASE AUTHORIZED ON 10/12", "Purchase Authorized on 10/12"),
    ]

    func testStatementTextBecomesReadable() {
        XCTAssertGreaterThanOrEqual(Self.cases.count, 120)
        var failures: [String] = []
        for (raw, expected) in Self.cases {
            let got = MerchantCleaner.clean(raw)
            if got != expected { failures.append("\(raw) → \(got) (expected \(expected))") }
        }
        XCTAssertTrue(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    func testNeverEmptyAndIdempotent() {
        for (raw, _) in Self.cases {
            let once = MerchantCleaner.clean(raw)
            XCTAssertFalse(once.trimmingCharacters(in: .whitespaces).isEmpty, raw)
            XCTAssertEqual(MerchantCleaner.clean(once), once, "cleaning twice changes \(raw)")
        }
        XCTAssertEqual(MerchantCleaner.clean(""), "")
        XCTAssertEqual(MerchantCleaner.clean("   "), "   ")
    }

    func testLooksRawAndMostlyRaw() {
        XCTAssertTrue(MerchantCleaner.looksRaw("SQ *BLUE BOTTLE COFFEE"))
        XCTAssertFalse(MerchantCleaner.looksRaw("Blue Bottle Coffee"))
        XCTAssertFalse(MerchantCleaner.looksRaw(""))
        XCTAssertTrue(MerchantCleaner.mostlyRaw(["AMZN Mktp US*2K3AB1", "UBER *TRIP", "NETFLIX.COM", "Rent"]))
        XCTAssertFalse(MerchantCleaner.mostlyRaw(["Amazon", "Uber", "Netflix", "Rent"]))
        // Fewer than three raw names is never "mostly raw".
        XCTAssertFalse(MerchantCleaner.mostlyRaw(["UBER *TRIP", "NETFLIX.COM"]))
    }

    func testProposalsSkipTransfersAndUnchangedNames() {
        let account = UUID()
        let a = Transaction(date: Date(), amount: 5, type: .expense, merchant: "SQ *BLUE BOTTLE COFFEE", accountId: account)
        let b = Transaction(date: Date(), amount: 5, type: .expense, merchant: "Blue Bottle Coffee", accountId: account)
        let c = Transaction(date: Date(), amount: 5, type: .transfer, merchant: "ONLINE TRANSFER TO SAV 1234",
                            accountId: account, toAccountId: UUID())
        let d = Transaction(date: Date(), amount: 5, type: .income, merchant: "ACME CORP PAYROLL 1234567", accountId: account)
        let p = MerchantCleaner.proposals(for: [a, b, c, d])
        XCTAssertEqual(p.map(\.id), [a.id, d.id])
        XCTAssertEqual(p.map(\.to), ["Blue Bottle Coffee", "Acme Corp Payroll"])
        XCTAssertEqual(p[0].from, "SQ *BLUE BOTTLE COFFEE")
    }
}
