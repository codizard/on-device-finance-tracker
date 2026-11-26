import Foundation

/// A transactions file layout (IMP-4, IMP-12). Ids are pinned (IMP-GR-7, `WireFormatGoldenTests`):
/// `native`, `monarch`, `mint` are the released `CSVPreset` raw values; new ids are added, never renamed.
public struct ImportFormat: Hashable, Sendable, Identifiable {
    public let id: String

    public init(id: String) { self.id = id }

    /// This app's own export: `date,type,amount,merchant,category,account,to_account,notes,tags`.
    public static let native = ImportFormat(id: CSVPreset.native.rawValue)
    /// Monarch transactions: `Date, Merchant, Category, Account, Original Statement, Notes, Amount, Tags`; signed.
    public static let monarch = ImportFormat(id: CSVPreset.monarch.rawValue)
    /// Mint: `Date, Description, Original Description, Amount, Transaction Type, Category, Account Name, Labels, Notes`.
    public static let mint = ImportFormat(id: CSVPreset.mint.rawValue)

    /// I1a's transactions formats, in the order the format list shows them.
    public static let all: [ImportFormat] = [.native, .monarch, .mint]

    public var displayName: String {
        switch id {
        case "native": return "This app"
        case "monarch": return "Monarch"
        case "mint": return "Mint"
        default: return id
        }
    }

    /// False for a "best known layout" not yet checked against a real file from this household
    /// (IMP-40): every row it imports is flagged for review (IMP-29). Only this app's own format is
    /// verified in I1a.
    public var isVerified: Bool { id == "native" }

    /// Monarch and Mint export many accounts in one file; every I1a format does.
    public var isMultiAccount: Bool { true }

    /// An export of another money app (or this one): its categories are the user's own curation and
    /// unmatched ones are created (IMP-18 rule 4). Bank and card downloads (I3) are not: their
    /// categories are the bank's guesses and are never created.
    public var isMigrationSource: Bool { ["native", "monarch", "mint"].contains(id) }
}

/// What a file is, after detection: transactions in one of the formats, a positions file (with its
/// brokerage when the layout says so; nil = ask "Which brokerage?"), or a values file (IMP-37).
public enum ImportKind: Hashable, Sendable {
    case transactions(ImportFormat)
    case positions(PositionsPreset?)
    case values(ValuesPreset)

    public var displayName: String {
        switch self {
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
        case .transactions: return ""
        case .positions:
            return "Fidelity, Schwab, Vanguard and others: download your positions (holdings) as CSV on the brokerage's website."
        case .values(.native): return "My Private Tally: More → Import / Export → Export values (CSV)."
        case .values(.monarchBalances):
            return "Monarch: Accounts → the summary box → Download CSV (one account: Edit → Download balance history)."
        }
    }

    /// Every kind the "Which format?" list offers, candidates first (the app sorts).
    public static let choosable: [ImportKind] = ImportFormat.all.map { .transactions($0) }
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
        let keys = Set(table.headerKeys)
        func has(_ names: String...) -> Bool { names.allSatisfy { keys.contains($0) } }
        var result: [ImportCandidate] = []

        // This app: the type column (expense / income / transfer) gives the direction.
        if has("date", "type", "amount", "account") {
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
    public static func detect(data: Data, fileName: String) -> Result<(table: ImportTable, decision: Decision), ImportRefusal> {
        ImportReader.read(data, fileName: fileName).map { table in (table, decide(detect(table, fileName: fileName))) }
    }
}
