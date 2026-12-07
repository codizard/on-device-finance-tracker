import Foundation

/// A transactions file layout (IMP-4, IMP-12). Ids are pinned (IMP-GR-7, `WireFormatGoldenTests`):
/// `native`, `monarch`, `mint` are the released `CSVPreset` raw values; new ids are added, never renamed.
/// I3's bank, card and app presets live in `ImportPresets.swift`.
public struct ImportFormat: Hashable, Sendable, Identifiable {
    public let id: String
    /// I3: the user's answer to the one-line sign check of a format whose sign rule is unverified
    /// (IMP-12); nil = the best known rule (`defaultPurchases`).
    public var purchases: ImportPurchaseSign?
    /// I3: the user's answer when a format's date column reads both ways (YNAB, IMP-13); nil = decided
    /// from the file, else the format's prefill.
    public var dateOrder: ImportDateOrder?

    public init(id: String, purchases: ImportPurchaseSign? = nil, dateOrder: ImportDateOrder? = nil) {
        self.id = id
        self.purchases = purchases
        self.dateOrder = dateOrder
    }

    /// This app's own export: `date,type,amount,merchant,category,account,to_account,notes,tags`.
    public static let native = ImportFormat(id: CSVPreset.native.rawValue)
    /// Monarch transactions: `Date, Merchant, Category, Account, Original Statement, Notes, Amount, Tags`; signed.
    public static let monarch = ImportFormat(id: CSVPreset.monarch.rawValue)
    /// Mint: `Date, Description, Original Description, Amount, Transaction Type, Category, Account Name, Labels, Notes`.
    public static let mint = ImportFormat(id: CSVPreset.mint.rawValue)

    /// A layout the user mapped column by column (IMP-33, I2). Pinned id `layout`. Its rows are flagged
    /// for review while a column is still the app's guess (`ImportLayout.guessed`, IMP-29).
    public static let custom = ImportFormat(id: "layout")

    /// I1a's transactions formats (the released `CSVPreset` values).
    public static let all: [ImportFormat] = [.native, .monarch, .mint]

    /// Every transactions format the format list shows, in its order: I1a's, then I3's presets.
    public static let listed: [ImportFormat] = all + presets

    /// The same format without the user's answers (sign, date order).
    public var base: ImportFormat { ImportFormat(id: id) }

    public func with(purchases: ImportPurchaseSign?) -> ImportFormat {
        var copy = self
        copy.purchases = purchases
        return copy
    }

    public func with(dateOrder: ImportDateOrder?) -> ImportFormat {
        var copy = self
        copy.dateOrder = dateOrder
        return copy
    }

    public var displayName: String {
        switch id {
        case "native": return "This app"
        case "monarch": return "Monarch"
        case "mint": return "Mint"
        case "layout": return "Your layout"
        case "ofx": return "Bank download (OFX / QFX)"
        case "qif": return "Quicken (QIF)"
        default: return preset?.name ?? id
        }
    }

    /// False for a "best known layout" not yet checked against a real file from this household
    /// (IMP-40): every row it imports is flagged for review (IMP-29). Only this app's own format is
    /// verified (no real file of any I3 preset has arrived yet).
    public var isVerified: Bool { id == "native" || id == "layout" }

    /// Migration exports name the account on every row; a bank or card download is one account's
    /// (I3): its rows go where "Which account?" says (IMP-9).
    public var isMultiAccount: Bool { preset?.multiAccount ?? true }

    /// An export of another money app (or this one): its categories are the user's own curation and
    /// unmatched ones are created (IMP-18 rule 4). Bank and card downloads (I3) are not: their
    /// categories are the bank's guesses and are never created. A mapped layout (I2) may be either, so
    /// it is treated as a bank's: nothing is created unless the user chooses Create for that category.
    /// QIF (I4) is mostly Quicken's own export: its categories are the user's (an OFX download has none).
    public var isMigrationSource: Bool { ["native", "monarch", "mint", "qif"].contains(id) || preset?.migration == true }

    /// Create "<name>" is offered in the categories list (as the user's choice, never a default).
    public var offersCreate: Bool { isMigrationSource || id == "layout" }

    /// MERCH1: "Clean up names" starts on for bank and card downloads (presets, OFX/QFX, QIF — their
    /// text is the statement's), off for this app's own file and other money apps' exports (their
    /// names are already the user's). nil for a mapped layout: decided from its rows
    /// (`MerchantCleaner.mostlyRaw`).
    public var cleansNamesByDefault: Bool? {
        switch id {
        case "native", "monarch", "mint": return false
        case "layout": return nil
        case "ofx", "qif": return true
        default: return preset.map { !$0.migration } ?? false
        }
    }
}

/// What a file is, after detection: transactions in one of the formats, a positions file (with its
/// brokerage when the layout says so; nil = ask "Which brokerage?"), or a values file (IMP-37).
public enum ImportKind: Hashable, Sendable {
    case transactions(ImportFormat)
    case positions(PositionsPreset?)
    case values(ValuesPreset)
    /// A layout the user mapped (I2): transactions or a wide values sheet (IMP-33, IMP-46).
    case layout(ImportLayout)

    public var displayName: String {
        switch self {
        case let .layout(l): return l.kind == .transactions ? "Your layout" : "Your values sheet"
        case let .transactions(format): return format.displayName
        case let .positions(preset): return preset.map { "\($0.displayName) positions" } ?? "Positions file"
        case let .values(preset): return preset == .native ? "This app's values" : preset.displayName
        }
    }

    /// IMP-39: one line "how to get this file" (from IMPORT.md §3's sources; never a link — no
    /// network). Shown in the format list and in onboarding's "Bring my data".
    public var howToGet: String {
        switch self {
        case .transactions(.native): return "My Private Tally: More → Import / Export → Export transactions (CSV)."
        case .transactions(.monarch):
            return "Monarch: Settings → Data → Download Transactions (one account: the account → Edit → Download transactions)."
        case .transactions(.mint):
            return "Mint closed in March 2024: use the file from \"Export all transactions\" you saved before."
        case .transactions(.ofx): return ImportKind.bankFileHints[0].text
        case .transactions(.qif): return ImportKind.bankFileHints[1].text
        case let .transactions(format): return format.preset?.howToGet ?? ""
        case .layout: return ""
        case .positions:
            return "Fidelity, Schwab, Vanguard and others: download your positions (holdings) as CSV on the brokerage's website."
        case .values(.native): return "My Private Tally: More → Import / Export → Export values (CSV)."
        case .values(.monarchBalances):
            return "Monarch: Accounts → the summary box → Download CSV (one account: Edit → Download balance history)."
        }
    }

    /// IMP-33: the "None of these — tell the app which column is which" footer (the format list) and MOVE1's
    /// spreadsheet step — one text for both.
    public static let mappingHint = "For any bank or card download and any spreadsheet: choose the date, amount and "
        + "description columns once; the app remembers them for the next file like it."
    /// IMP-35: the paste control's footer (the format list and MOVE1's spreadsheet step).
    public static let pasteHint = "Copied cells from Numbers, Excel or Google Sheets? Paste them here."

    /// Every kind the "Which format?" list offers, candidates first (the app sorts).
    public static let choosable: [ImportKind] = ImportFormat.listed.map { .transactions($0) }
        + [.positions(nil), .values(.native), .values(.monarchBalances)]
}

public struct ImportCandidate: Hashable, Sendable {
    public var kind: ImportKind
    /// Every column of the format's signature is there.
    public var strong: Bool
    /// "Has the columns Date, Merchant, Account, Amount and Original Statement".
    public var reason: String
}

/// IMP-4: which layout a file has, from its header (case-, space- and `_`-insensitive, any order,
/// extra columns allowed) and, for positions files, the brokerage markers. Pure.
public enum ImportDetector {
    public enum Decision: Hashable, Sendable {
        /// Exactly one strong match.
        case use(ImportKind)
        /// No strong match, or two that read the file differently: the user chooses. The candidates
        /// come first in the list (empty = "doesn't know this layout").
        case ask([ImportCandidate])
    }

    /// Ranked candidates (strong first).
    public static func detect(_ table: ImportTable, fileName: String = "") -> [ImportCandidate] {
        // I4: an OFX / QFX / QIF download says what it is.
        if let bank = table.bankFile {
            return [ImportCandidate(kind: .transactions(bank.format), strong: true,
                                    reason: bank.kind == .ofx ? "An OFX / QFX bank download" : "A QIF file")]
        }
        let keys = Set(table.headerKeys)
        func has(_ names: String...) -> Bool { names.allSatisfy { keys.contains($0) } }
        var result: [ImportCandidate] = []

        // This app: the type column (expense / income / transfer) gives the direction. (Copilot's export
        // has date, type, amount and account too — with its own `name` and `excluded` columns.)
        if has("date", "type", "amount", "account"), !has("name", "excluded") {
            result.append(ImportCandidate(kind: .transactions(.native), strong: true,
                                          reason: "Has the columns date, type, amount and account"))
        }
        // Monarch: signed amounts; no type column (else it's not Monarch's layout).
        let typeColumn = keys.contains("type") || keys.contains("transactiontype")
        if has("date", "amount", "account"), !typeColumn {
            let strong = has("merchant") && (keys.contains("originalstatement") || keys.contains("tags"))
            result.append(ImportCandidate(kind: .transactions(.monarch), strong: strong,
                                          reason: strong ? "Has the columns Date, Merchant, Account, Amount and Original Statement or Tags"
                                                         : "Has the columns Date, Amount and Account"))
        }
        // Mint: unsigned amounts with debit / credit.
        if has("date", "amount", "transactiontype", "accountname") {
            result.append(ImportCandidate(kind: .transactions(.mint), strong: has("description"),
                                          reason: "Has the columns Date, Amount, Transaction Type and Account Name"))
        }
        // Values files (no amount column: that would be transactions).
        if !keys.contains("amount") {
            if has("date", "account", "value") {
                result.append(ImportCandidate(kind: .values(.native), strong: true,
                                              reason: "Has the columns date, account and value"))
            }
            if has("date", "balance", "account") {
                result.append(ImportCandidate(kind: .values(.monarchBalances), strong: true,
                                              reason: "Has the columns Date, Balance and Account"))
            }
        }
        // I3: bank, card and app presets (IMPORT.md §3), and Wells Fargo's headerless shape.
        result += ImportPresets.detect(table, keys: keys, fileName: fileName)
        // Positions: only when nothing above recognised the header (a positions layout's synonyms
        // also cover columns like "Description" and "Amount").
        if result.isEmpty, let positions = PositionsCSV.detect(text: table.text) {
            result.append(ImportCandidate(kind: .positions(positions.preset), strong: true,
                                          reason: positions.preset.map { "Has \($0.displayName)'s positions columns" }
                                              ?? "Has symbol and value columns"))
        }
        return result.sorted { $0.strong && !$1.strong }
    }

    public static func decide(_ candidates: [ImportCandidate]) -> Decision {
        let strong = candidates.filter(\.strong)
        if strong.count == 1 { return .use(strong[0].kind) }
        return .ask(strong.isEmpty ? candidates : strong)
    }

    /// Bytes → table → decision, in one call (IMP-4's `detect(data:fileName:)`).
    public static func detect(data: Data, fileName: String, sheet: String? = nil) -> Result<(table: ImportTable, decision: Decision), ImportRefusal> {
        ImportReader.read(data, fileName: fileName, sheet: sheet).map { table in (table, decide(detect(table, fileName: fileName))) }
    }
}
