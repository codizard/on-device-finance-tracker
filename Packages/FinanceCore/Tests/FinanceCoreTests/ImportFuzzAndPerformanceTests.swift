import XCTest
@testable import FinanceCore

/// IMP-GR-9 (parser safety: 1,000 seeded random / mutated inputs, within a time bound) and IMP-6
/// (50,000 rows to a plan in bounded time).
final class ImportFuzzAndPerformanceTests: XCTestCase {
    typealias F = ImportFixtures

    /// Deterministic generator (no system randomness).
    struct LCG {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    }

    func testFuzzNeverCrashesOrHangs() throws {
        let seeds = try ["mint.csv", "monarch.csv", "native.csv", "monarch-utf16le.csv", "monarch-cp1252.csv",
                         "positions-fidelity.csv", "monarch-balances.csv"].map { [UInt8](try F.data($0)) }
        let alphabet = Array("\",\r\n;\t-$()0123456789./ abcxyzé€’\u{0}".utf8)
        var rng = LCG(state: 20261016)
        let start = Date()
        var readable = 0
        for i in 0..<1000 {
            var bytes: [UInt8]
            if i % 4 == 3 {
                bytes = (0..<rng.int(400)).map { _ in alphabet[rng.int(alphabet.count)] }
            } else {
                bytes = seeds[rng.int(seeds.count)]
                for _ in 0..<(1 + rng.int(12)) where !bytes.isEmpty {
                    let at = rng.int(bytes.count)
                    switch rng.int(4) {
                    case 0: bytes[at] = UInt8(truncatingIfNeeded: rng.next())
                    case 1: bytes.insert(alphabet[rng.int(alphabet.count)], at: at)
                    case 2: bytes.remove(at: at)
                    default: bytes = Array(bytes.prefix(at))
                    }
                }
            }
            guard case let .success(table) = ImportReader.read(Data(bytes), fileName: "fuzz.csv") else { continue }
            readable += 1
            _ = ImportDetector.decide(ImportDetector.detect(table))
            for format in ImportFormat.all {
                let parsed = ImportParser.parse(table, format: format, calendar: F.calendar, now: F.now)
                let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: ImportExisting(accounts: [], categories: [], transactions: []))
                let plan = ImportPlan.make(format: format, rows: parsed.rows, unreadable: parsed.errors,
                                           choices: ImportPlan.defaultChoices(fileAccounts: accounts),
                                           existing: ImportExisting(accounts: [], categories: [], transactions: []),
                                           calendar: F.calendar, now: F.now)
                XCTAssertTrue(plan.transactions.allSatisfy { $0.amount > 0 })
                XCTAssertLessThanOrEqual(plan.transactions.count, parsed.rows.count)
            }
        }
        XCTAssertGreaterThan(readable, 100)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "1,000 inputs within the time bound")
    }

    /// IMP-6: 50,000 Monarch rows against 10,000 saved ones → a plan, time-bounded (debug build, shared host).
    func testFiftyThousandRowsPlanInBoundedTime() {
        let card = Account(name: "Card", type: .creditCard)
        let checking = Account(name: "Checking", type: .checking)
        var saved: [Transaction] = []
        for i in 0..<10_000 {
            saved.append(Transaction(date: F.day(2020, 1, 1).addingTimeInterval(Double(i % 2000) * 86_400),
                                     amount: Decimal(i % 500 + 1), type: .expense, merchant: "Shop \(i % 300)", accountId: card.id))
        }
        let existing = ImportExisting(accounts: [card, checking], categories: [], transactions: saved)
        var text = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = F.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        var days: [String] = []
        for d in 0..<2000 { days.append(formatter.string(from: F.day(2020, 1, 1).addingTimeInterval(Double(d) * 86_400))) }
        for i in 0..<50_000 {
            let account = i % 3 == 0 ? "Checking" : "Card"
            let category = i % 50 == 0 ? "Transfer" : "Shopping \(i % 40)"
            text += "\(days[i % 2000]),Shop \(i % 300),\(category),\(account),,,-\(i % 500 + 1).00,\n"
        }
        let start = Date()
        let table = F.table(text: text)
        let parsed = ImportParser.parse(table, format: .monarch, calendar: F.calendar, now: F.now)
        XCTAssertEqual(parsed.rows.count, 50_000)
        let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: existing)
        let plan = ImportPlan.make(format: .monarch, rows: parsed.rows, unreadable: parsed.errors,
                                   choices: ImportPlan.defaultChoices(fileAccounts: accounts), existing: existing,
                                   calendar: F.calendar, now: F.now)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(plan.transactions.count, 30_000)
        XCTAssertEqual(plan.transactions.count + plan.notAddedCount, 50_000)
        XCTAssertLessThan(elapsed, 30, "read + parse + plan of 50,000 rows")
    }
}
