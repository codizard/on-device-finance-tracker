import Foundation

/// "Bank / brokerage" (Accounts & net worth A3, docs/requirements/ACCOUNTS_NET_WORTH.md §5.1,
/// ACC-19…23): the suggestions under the field, the "Chase?" chip of an existing account, the
/// suggested name and the name clash rule. Pure; display only — nothing here writes anything.
public enum Institutions {
    /// The built-in list, in this order (§5.1). No logos (no network, trademarks).
    public static let builtIn = [
        "Chase", "Wells Fargo", "Fidelity", "Bank of America", "Citi", "Capital One", "Charles Schwab", "Vanguard",
        "Robinhood", "American Express", "Discover", "U.S. Bank", "Ally", "SoFi", "Coinbase", "E*TRADE", "Merrill",
    ]

    /// Case-, accent- and punctuation-insensitive words joined by one space ("U.S. Bank" → "u s bank").
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    /// The household's own institutions (non-empty, any account, archived too), most used first; ties
    /// keep the order of `accounts`. Each institution once (folded); the first spelling wins.
    public static func used(by accounts: [Account]) -> [String] {
        var counts: [String: (name: String, count: Int, first: Int)] = [:]
        for (i, a) in accounts.enumerated() {
            let name = a.institution.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = fold(name)
            guard !key.isEmpty else { continue }
            if let c = counts[key] { counts[key] = (c.name, c.count + 1, c.first) } else { counts[key] = (name, 1, i) }
        }
        return counts.values.sorted { ($0.count, -$0.first) > ($1.count, -$1.first) }.map(\.name)
    }

    /// Every candidate: the household's first, then the built-in list; each once (folded).
    static func candidates(used: [String]) -> [String] {
        var seen = Set<String>()
        return (used + builtIn).filter { seen.insert(fold($0)).inserted }
    }

    /// Whether a candidate matches what is typed: its folded name or one of its words starts with it.
    static func matches(_ candidate: String, typed: String) -> Bool {
        let c = fold(candidate)
        return c.hasPrefix(typed) || c.split(separator: " ").contains { $0.hasPrefix(typed) }
    }

    /// The suggestions under the field while typing (ACC-20): "Ch" → Chase, Charles Schwab. The
    /// household's own first, then the built-in list; nothing for an empty field or when the text
    /// already IS a candidate's full name. Free text is always allowed (credit unions, servicers).
    public static func suggestions(typed: String, used: [String], limit: Int = 4) -> [String] {
        let t = fold(typed)
        guard !t.isEmpty else { return [] }
        let all = candidates(used: used)
        if all.contains(where: { fold($0) == t }) { return [] }
        return Array(all.filter { matches($0, typed: t) }.prefix(limit))
    }

    /// The bank name is half-typed: the text is a proper beginning of a known or used name ("Ch",
    /// "Wells"). No name is suggested then (A3: "Ch Checking" would be a wrong suggestion).
    public static func isHalfTyped(_ typed: String, used: [String]) -> Bool {
        let t = fold(typed)
        guard !t.isEmpty else { return false }
        let all = candidates(used: used).map(fold)
        if all.contains(t) { return false }
        return all.contains { $0.hasPrefix(t) }
    }

    /// ACC-23: an existing account with no institution whose name STARTS with a known or used one
    /// ("Chase Checking" → "Chase"). Whole words only ("Citizens" is not "Citi"); the longest match
    /// wins ("Bank of America …" over a shorter one). Nil when the account has an institution.
    public static func chip(accountName: String, institution: String, used: [String]) -> String? {
        guard fold(institution).isEmpty else { return nil }
        let name = fold(accountName)
        return candidates(used: used)
            .filter { let c = fold($0); return !c.isEmpty && (name == c || name.hasPrefix(c + " ")) }
            .max { fold($0).count < fold($1).count }
    }

    /// What the name says after the institution, by type and kind (§5.1): "Checking", "Brokerage",
    /// "401(k)", "Mortgage", …; nil = the institution alone (Other).
    static func nameSuffix(type: AccountType, kindRaw: String) -> String? {
        switch type {
        case .checking: return "Checking"
        case .savings: return "Savings"
        case .creditCard: return "Credit Card"
        case .cash: return "Cash"
        case .other: return nil
        case .investment:
            switch InvestmentKind(rawValue: kindRaw) {
            case .brokerage: return "Brokerage"
            case .retirement401k: return "401(k)"
            case .ira: return "IRA"
            case .rothIRA: return "Roth IRA"
            case .hsa: return "HSA"
            case .plan529: return "529 Plan"
            case .crypto: return "Crypto"
            case .other, .none: return "Investment"
            }
        case .loan:
            switch LoanKind(rawValue: kindRaw) {
            case .mortgage: return "Mortgage"
            case .auto: return "Auto Loan"
            case .student: return "Student Loan"
            case .heloc: return "HELOC"
            case .personal: return "Personal Loan"
            case .other, .none: return "Loan"
            }
        case .property:
            switch PropertyKind(rawValue: kindRaw) {
            case .home: return "Home"
            case .vehicle: return "Vehicle"
            case .other, .none: return "Property"
            }
        }
    }

    /// The suggested name while the user hasn't typed one (ACC-21): institution + kind/type ("Chase
    /// Checking", "Wells Fargo Brokerage", "Fidelity 401(k)"; "Rocket Mortgage" for a mortgage whose
    /// institution already says it). Cash: "Cash" (no institution row). Property: from the KIND only
    /// ("Home") — never from an institution (A3 review). Nil while the bank name is half-typed or
    /// empty (then there is nothing to say yet).
    public static func suggestedName(institution: String, type: AccountType, kindRaw: String, used: [String]) -> String? {
        if type == .property || type == .cash { return nameSuffix(type: type, kindRaw: kindRaw) }
        let inst = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fold(inst).isEmpty, !isHalfTyped(inst, used: used) else { return nil }
        guard let suffix = nameSuffix(type: type, kindRaw: kindRaw) else { return inst }
        let instWords = fold(inst).split(separator: " ")
        let suffixWords = fold(suffix).split(separator: " ")
        // "Rocket Mortgage" + Mortgage → "Rocket Mortgage"; "Ally" + Auto Loan → "Ally Auto Loan".
        if suffixWords.allSatisfy(instWords.contains) { return inst }
        return "\(inst) \(suffix)"
    }

    /// The name equals (folded like imports match names, IMP-7) another account's name — archived
    /// ones too. `excluding`: the account being edited.
    public static func nameClashes(_ name: String, accounts: [Account], excluding id: UUID?) -> Bool {
        let key = ImportPlan.fileAccountKey(name)
        guard !key.isEmpty else { return false }
        return accounts.contains { $0.id != id && ImportPlan.fileAccountKey($0.name) == key }
    }

    /// The hint when a name (suggested or typed) is taken: names stay matchable by imports. The example
    /// fits the type: a property "Lake house", cash "Wallet", every account a bank holds its last 4.
    public static func clashHint(_ name: String, type: AccountType = .checking) -> String {
        let example: String
        switch type {
        case .property: example = "Lake house"
        case .cash: example = "Wallet"
        case .checking, .savings, .creditCard, .investment, .loan, .other: example = "…1234"
        }
        return "You already have \(name) — add something, e.g. \(example)."
    }
}

extension PositionsPreset {
    /// ACC-27: the preset of a brokerage the user names as an institution — folded, its words inside
    /// the institution's ("Charles Schwab" → Schwab, "Fidelity Investments" → Fidelity). Never Other.
    public static func matching(institution: String) -> PositionsPreset? {
        let words = Institutions.fold(institution).split(separator: " ")
        guard !words.isEmpty else { return nil }
        return allCases.first { preset in
            guard preset != .generic, preset.isCSVLayout else { return false }
            let p = Institutions.fold(preset.displayName).split(separator: " ")
            return !p.isEmpty && p.allSatisfy(words.contains)
        }
    }

    /// "Which brokerage?" in this order: the presets of these institutions first (in their order),
    /// then the rest as given. Only an order — the user still taps one (never applied without a tap).
    public static func ordered(_ presets: [PositionsPreset], institutions: [String]) -> [PositionsPreset] {
        var first: [PositionsPreset] = []
        for i in institutions {
            if let p = matching(institution: i), presets.contains(p), !first.contains(p) { first.append(p) }
        }
        return first + presets.filter { !first.contains($0) }
    }
}
