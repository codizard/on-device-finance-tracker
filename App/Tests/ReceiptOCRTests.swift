import XCTest
import UIKit
import FinanceCore
@testable import FinanceTracker

/// Real on-device OCR (Vision) + `ReceiptParser` on the fixture photos in `App/TestFixtures`.
/// Guards the whole read path, not just the parser: line ordering in `OCRService` matters as much
/// as the parser's heuristics. Add a fixture (scripts/make-receipt-fixtures.swift) for every
/// receipt shape that has ever been misread.
@MainActor
final class ReceiptOCRTests: XCTestCase {
    private func read(_ name: String) async throws -> (lines: [String], guess: ReceiptGuess) {
        // The bundled copy, else the repo file: a missing resource copy once failed a gate run, and
        // the simulator can read the host file system.
        let repoFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../TestFixtures/\(name).png").standardizedFileURL.path
        let bundled = Bundle(for: Self.self).path(forResource: name, ofType: "png")
        if bundled == nil {
            // Visible in the log (verify.sh output): the resource copy is missing from the test bundle.
            print("WARNING: \(name).png not in the test bundle; using the repo copy")
        }
        let path = try XCTUnwrap(bundled ?? (FileManager.default.fileExists(atPath: repoFile) ? repoFile : nil),
                                 "missing \(name)")
        let image = try XCTUnwrap(UIImage(contentsOfFile: path))
        let lines = try await OCRService.recognizeText(in: image)
        let guess = ReceiptParser.parse(lines: lines, calendar: .current, locale: Locale(identifier: "en_US"))
        print("OCR \(name):\n  " + lines.joined(separator: "\n  "))
        return (lines, guess)
    }

    private func day(_ date: Date?) -> String {
        guard let date else { return "nil" }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    func testGroceryReceipt() async throws {
        let (_, guess) = try await read("receipt-grocery")
        XCTAssertEqual(guess.amount, Decimal(string: "23.47"))
        XCTAssertEqual(guess.merchant?.lowercased(), "trader joe's")
        XCTAssertEqual(day(guess.date), "2026-10-4")
    }

    func testCafeReceiptUsesAmountDueNotSubtotalOrTip() async throws {
        let (_, guess) = try await read("receipt-cafe")
        XCTAssertEqual(guess.amount, Decimal(string: "13.03"))
        XCTAssertEqual(guess.merchant?.lowercased(), "blue bottle coffee")
        XCTAssertEqual(day(guess.date), "2026-10-3")
    }
}
