import Foundation
@testable import FinanceCore

/// On Apple platforms Foundation re-exports the Objective-C runtime's `Category` typedef, which
/// makes a bare `Category` ambiguous in the tests. Module scope wins over imports.
typealias Category = FinanceCore.Category

enum TestSupport {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = h
        return calendar.date(from: c)!
    }

    static func ymd(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func dec(_ s: String) -> Decimal { Decimal(string: s)! }
}
