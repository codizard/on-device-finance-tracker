import Foundation

// Import I2 (docs/requirements/IMPORT.md IMP-5, §11 "semicolon + decimal comma"): a European
// spreadsheet writes `1.234,56`. The decimal mark is decided over the whole file's amount cells —
// never per cell — and only from evidence; a number that reads differently under the two marks
// and has no evidence is read the US way, as before. Pure; `Decimal` only (IMP-GR-11).

/// The decimal mark of a file's amounts.
public enum ImportDecimalMark: String, Codable, Hashable, Sendable {
    /// `1,234.56`
    case point
    /// `1.234,56`
    case comma
}

public enum ImportNumbers {
    /// Comma when some cell can only be a decimal comma (`5,00`, `1.234,5`) and none can only be a
    /// decimal point (`4.50`, `1,234.5`); else point. Cells like `1,234` or `1.234` are no evidence.
    public static func decideMark(_ texts: [String]) -> ImportDecimalMark {
        var comma = false, point = false
        for raw in texts {
            let digits = raw.filter { $0.isNumber || $0 == "," || $0 == "." }
            guard let last = digits.lastIndex(where: { $0 == "," || $0 == "." }) else { continue }
            let after = digits[digits.index(after: last)...]
            let mark = digits[last]
            let before = digits[..<last]
            let other: Character = mark == "," ? "." : ","
            // `1.234,56` / `1,234.56`: both marks, the last one is the decimal mark.
            if before.contains(other) {
                if mark == "," { comma = true } else { point = true }
                continue
            }
            // One mark with 1–2 digits after it can only be a decimal mark (grouping has 3).
            if (1...2).contains(after.count), after.allSatisfy(\.isNumber) {
                if mark == "," { comma = true } else { point = true }
            }
        }
        return comma && !point ? .comma : .point
    }

    /// What a file's number cells say about the decimal mark.
    public enum MarkDecision: Hashable, Sendable {
        case decided(ImportDecimalMark)
        /// A `;`-separated file (Europe) whose numbers all read both ways (`1.234`, `12.500`): ask once.
        case ask(example: String)
    }

    /// `decideMark`'s evidence first; with none, a `;`-separated file whose number cells have a single
    /// mark followed by exactly three digits asks ("Is 1.234 one thousand two hundred thirty-four or
    /// one point two three four?") — never a guess. Otherwise the US reading.
    public static func markDecision(_ texts: [String], delimiter: Character) -> MarkDecision {
        var comma = false, point = false
        var ambiguous: String?
        for raw in texts {
            let digits = raw.filter { $0.isNumber || $0 == "," || $0 == "." }
            guard let last = digits.lastIndex(where: { $0 == "," || $0 == "." }) else { continue }
            let after = digits[digits.index(after: last)...]
            let mark = digits[last]
            let other: Character = mark == "," ? "." : ","
            if digits[..<last].contains(other) || (1...2).contains(after.count) {
                if mark == "," { comma = true } else { point = true }
            } else if after.count == 3, ambiguous == nil {
                ambiguous = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if comma || point { return .decided(comma && !point ? .comma : .point) }
        if delimiter == ";", let ambiguous { return .ask(example: ambiguous) }
        return .decided(.point)
    }

    /// An amount cell read with `mark`: for `.comma`, `1.234,56` → 1234.56 (grouping dots only in
    /// thousands positions; else nil — never a wrong number); `.point` is `ImportParser.amount`.
    public static func amount(_ raw: String, mark: ImportDecimalMark) -> Decimal? {
        guard mark == .comma else { return ImportParser.amount(raw) }
        guard let swapped = swapToPoint(raw) else { return nil }
        return ImportParser.amount(swapped)
    }

    /// `1.234,56` → `1,234.56` (so the point rules — grouping in thousands positions only — apply).
    /// nil when a dot follows the comma (`1,5.3`).
    public static func swapToPoint(_ raw: String) -> String? {
        if let comma = raw.lastIndex(of: ","), let dot = raw.lastIndex(of: "."), dot > comma { return nil }
        return String(raw.map { $0 == "," ? "." : ($0 == "." ? "," : $0) })
    }

    /// A values-sheet cell (IMP-46) as the canonical text `DecimalText.cell` reads, honouring the mark
    /// and refusing a comma that isn't in a thousands position (`5,00` with a point mark is "not a
    /// number", never 500).
    public static func valueCell(_ raw: String, mark: ImportDecimalMark) -> DecimalText.Cell {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = trimmed
        if mark == .comma {
            guard let swapped = swapToPoint(trimmed) else { return .invalid("Not a number: '\(trimmed)'") }
            text = swapped
        }
        if text.contains(",") {
            let digits = text.filter { $0.isNumber || $0 == "," || $0 == "." }
            let whole = digits.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let groups = whole.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, (1...3).contains(first.count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return .invalid("Not a number: '\(trimmed)'")
            }
            if let dot = digits.firstIndex(of: "."), digits[dot...].contains(",") { return .invalid("Not a number: '\(trimmed)'") }
        }
        if case .invalid = DecimalText.cell(text) { return .invalid("Not a number: '\(trimmed)'") }
        return DecimalText.cell(text)
    }
}
