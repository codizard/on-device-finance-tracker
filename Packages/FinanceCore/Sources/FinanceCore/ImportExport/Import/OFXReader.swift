import Foundation

// Import I4 part 1 (IMPORT.md IMP-44): OFX 1.x (SGML: `OFXHEADER:100` header lines, leaf tags not
// closed) and OFX 2.x (XML); QFX is OFX. Own small tag reader — no XML parser, so no DTD or entity
// expansion and the same code reads both. Pure; never throws; bounded (depth, element count).

public enum OFXReader {
    /// Nesting deeper than this is no bank statement.
    static let maxDepth = 64
    /// Elements in one file (20 MB of OFX is far below this).
    static let maxElements = 4_000_000

    /// The aggregates (elements with children) of the parts of OFX that are read. Every other element
    /// is a leaf: in SGML a leaf ends at the next tag (`<NAME>COFFEE<MEMO>…`), in XML at its close tag.
    static let aggregates: Set<String> = [
        "OFX", "SIGNONMSGSRSV1", "SONRS", "STATUS", "FI",
        "BANKMSGSRSV1", "STMTTRNRS", "STMTRS", "BANKACCTFROM", "BANKTRANLIST", "STMTTRN", "LEDGERBAL", "AVAILBAL",
        "CREDITCARDMSGSRSV1", "CCSTMTTRNRS", "CCSTMTRS", "CCACCTFROM", "PAYEE", "BANKACCTTO", "CCACCTTO",
        "CURRENCY", "ORIGCURRENCY", "BALLIST", "BAL", "IMAGEDATA", "MKTGINFO",
        "INVSTMTMSGSRSV1", "INVSTMTTRNRS", "INVSTMTRS", "INVACCTFROM", "INVTRANLIST", "INVPOSLIST", "INVBAL",
        "SECLISTMSGSRSV1", "SECLIST", "SIGNUPMSGSRSV1", "PROFMSGSRSV1",
        // I4 part 2a: positions and the security list (every one of them is closed in 1.x and 2.x). The
        // investment transactions inside `INVTRANLIST` stay flat leaves: they are only counted.
        "POSSTOCK", "POSMF", "POSDEBT", "POSOPT", "POSOTHER", "INVPOS", "SECID",
        "STOCKINFO", "MFINFO", "DEBTINFO", "OPTINFO", "OTHERINFO", "SECINFO",
    ]

    /// The file looks like OFX: an `OFXHEADER:` header (1.x), an XML declaration with an `<?OFX`
    /// processing instruction (2.x), or `<OFX>` near the start.
    public static func looksLikeOFX(_ text: String) -> Bool {
        let head = String(text.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" }).prefix(4096)).uppercased()
        if head.hasPrefix("OFXHEADER") { return true }
        if head.hasPrefix("<?XML") { return head.contains("<?OFX") || head.contains("<OFX>") }
        return head.hasPrefix("<OFX>")
    }

    struct Node {
        var name: String
        var value: String = ""
        var children: [Int] = []
        /// 1-based line of the file the element starts on.
        var line: Int = 1
    }

    /// Text → statements. `.unreadable` for no `<OFX>`, an aggregate left open at the end (a truncated
    /// download), a tag without its `>`, too deep or too many elements; `.investment` when the only
    /// statements are investment ones without a position or cash in them (I4 part 2a: with positions
    /// they are read into `BankFile.investments`).
    public static func read(_ text: String) -> Result<BankFile, BankFileError> {
        let bytes = Array(text.utf8)
        guard let start = find(Array("<OFX>".utf8), in: bytes, caseInsensitive: true) else { return .failure(.unreadable) }
        var nodes = [Node(name: "#root")]
        var stack = [0]
        var i = start
        let n = bytes.count
        func top() -> Int { stack[stack.count - 1] }
        // Lines counted once, up to the element being started (linear over the file).
        var line = 1
        var counted = 0
        func lineAt(_ index: Int) -> Int {
            while counted < index {
                if bytes[counted] == 0x0A { line += 1 }
                counted += 1
            }
            return line
        }
        func isLeaf(_ index: Int) -> Bool { index != 0 && !aggregates.contains(nodes[index].name) }
        while i < n {
            if bytes[i] == UInt8(ascii: "<") {
                // Comments, processing instructions, declarations: skipped.
                if i + 1 < n, bytes[i + 1] == UInt8(ascii: "?") || bytes[i + 1] == UInt8(ascii: "!") {
                    let closer: [UInt8] = bytes[i + 1] == UInt8(ascii: "?") ? Array("?>".utf8)
                        : (i + 3 < n && bytes[i + 2] == UInt8(ascii: "-") && bytes[i + 3] == UInt8(ascii: "-") ? Array("-->".utf8) : [UInt8(ascii: ">")])
                    guard let end = find(closer, in: bytes, from: i + 2) else { return .failure(.unreadable) }
                    i = end + closer.count
                    continue
                }
                guard let gt = bytes[(i + 1)...].firstIndex(of: UInt8(ascii: ">")) else { return .failure(.unreadable) }
                var inner = Array(bytes[(i + 1)..<gt])
                i = gt + 1
                let closing = inner.first == UInt8(ascii: "/")
                if closing { inner.removeFirst() }
                let selfClosing = !closing && inner.last == UInt8(ascii: "/")
                if selfClosing { inner.removeLast() }
                // The name ends at whitespace (OFX has no attributes; anything after it is ignored).
                let nameBytes = inner.prefix { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
                let name = String(decoding: nameBytes, as: UTF8.self).uppercased()
                guard !name.isEmpty else { return .failure(.unreadable) }
                if closing {
                    // Pops everything above the element it closes (SGML leaves end here); a close tag of
                    // an element that isn't open (a leaf already ended) is ignored.
                    if let at = stack.lastIndex(where: { nodes[$0].name == name }), at > 0 { stack.removeSubrange(at...) }
                    continue
                }
                // A leaf ends where the next element starts.
                if isLeaf(top()) { stack.removeLast() }
                guard nodes.count < maxElements, stack.count < maxDepth else { return .failure(.unreadable) }
                let index = nodes.count
                nodes.append(Node(name: name, line: lineAt(gt)))
                nodes[top()].children.append(index)
                if !selfClosing { stack.append(index) }
            } else {
                let end = bytes[i...].firstIndex(of: UInt8(ascii: "<")) ?? n
                let raw = String(decoding: bytes[i..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty, isLeaf(top()) { nodes[top()].value += decodeEntities(raw) }
                i = end
            }
        }
        // Leaves may stay open at the end (SGML); an aggregate may not: the download was cut off.
        while let last = stack.last, isLeaf(last) { stack.removeLast() }
        guard stack == [0] else { return .failure(.unreadable) }
        return statements(nodes)
    }

    // MARK: - Statements

    static func statements(_ nodes: [Node]) -> Result<BankFile, BankFileError> {
        func children(_ i: Int, _ name: String) -> [Int] { nodes[i].children.filter { nodes[$0].name == name } }
        func child(_ i: Int, _ name: String) -> Int? { nodes[i].children.first { nodes[$0].name == name } }
        func value(_ i: Int?, _ name: String) -> String {
            guard let i, let c = child(i, name) else { return "" }
            return nodes[c].value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func all(_ name: String, under i: Int) -> [Int] {
            var out: [Int] = []
            var queue = [i]
            while let next = queue.popLast() {
                for c in nodes[next].children.reversed() {
                    if nodes[c].name == name { out.append(c) } else { queue.append(c) }
                }
            }
            return out.sorted()
        }
        let institution = all("FI", under: 0).first.map { value($0, "ORG") } ?? ""
        var statements: [BankStatement] = []
        var number = 0
        for s in all("STMTRS", under: 0) + all("CCSTMTRS", under: 0) {
            let isCard = nodes[s].name == "CCSTMTRS"
            let account = child(s, isCard ? "CCACCTFROM" : "BANKACCTFROM")
            let kind: BankStatement.AccountKind
            if isCard {
                kind = .creditCard
            } else {
                switch value(account, "ACCTTYPE").uppercased() {
                case "CHECKING": kind = .checking
                case "SAVINGS", "MONEYMRKT", "CD": kind = .savings
                case "CREDITLINE": kind = .other
                default: kind = .checking
                }
            }
            var statement = BankStatement(kind: kind, lastFour: lastFour(value(account, "ACCTID")))
            let currency = value(s, "CURDEF").uppercased()
            statement.currency = currency.isEmpty ? nil : currency
            if let ledger = child(s, "LEDGERBAL"), let balance = BankFileParser.amount(value(ledger, "BALAMT")),
               let day = day(value(ledger, "DTASOF")) {
                statement.ledgerBalance = balance
                statement.ledgerDate = day
            }
            for list in children(s, "BANKTRANLIST") {
                for t in children(list, "STMTTRN") {
                    number += 1
                    let payeeNode = child(t, "PAYEE")
                    var name = value(t, "NAME")
                    if name.isEmpty { name = value(payeeNode, "NAME") }
                    statement.transactions.append(BankTransaction(
                        line: number, dateText: day(value(t, "DTPOSTED")) ?? value(t, "DTPOSTED"), amountText: value(t, "TRNAMT"),
                        payee: name, memo: value(t, "MEMO"), checkNumber: value(t, "CHECKNUM"),
                        type: value(t, "TRNTYPE").uppercased(), fitId: value(t, "FITID")))
                    if number > ImportLimits.maxRows { return .failure(.tooManyRows) }
                }
            }
            // The same account in two statements of one file (overlapping ranges) is one account.
            if let same = statements.firstIndex(where: { $0.kind == statement.kind && $0.lastFour == statement.lastFour }) {
                statements[same].transactions += statement.transactions
                if statements[same].ledgerDate ?? "" < statement.ledgerDate ?? "" {
                    statements[same].ledgerBalance = statement.ledgerBalance
                    statements[same].ledgerDate = statement.ledgerDate
                }
                if statements[same].currency == nil { statements[same].currency = statement.currency }
            } else {
                statements.append(statement)
            }
        }
        let investments: [InvestmentStatement]
        switch investmentStatements(nodes) {
        case let .success(i): investments = i
        case let .failure(e): return .failure(e)
        }
        if statements.isEmpty {
            if investments.contains(where: \.hasPositions) {
                return .success(BankFile(kind: .ofx, institution: institution, statements: [], investments: investments))
            }
            return .failure(all("INVSTMTRS", under: 0).isEmpty ? .unreadable : .investment)
        }
        return .success(BankFile(kind: .ofx, institution: institution, statements: statements,
                                 investments: investments.filter(\.hasPositions)))
    }

    // MARK: - Investment statements (I4 part 2a)

    static let positionKinds: [String: InvestmentPosition.Kind] = [
        "POSSTOCK": .stock, "POSMF": .mutualFund, "POSDEBT": .debt, "POSOPT": .option, "POSOTHER": .other,
    ]

    /// `INVSTMTRS` → positions (`INVPOSLIST`), cash (`INVBAL/AVAILCASH`) and the day (`DTASOF`); names and
    /// tickers from `SECLIST` by `SECID`. Numbers stay text as written; the account id only as its last 4.
    static func investmentStatements(_ nodes: [Node]) -> Result<[InvestmentStatement], BankFileError> {
        func child(_ i: Int?, _ name: String) -> Int? {
            guard let i else { return nil }
            return nodes[i].children.first { nodes[$0].name == name }
        }
        func value(_ i: Int?, _ name: String) -> String {
            guard let c = child(i, name) else { return "" }
            return nodes[c].value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func all(_ names: Set<String>, under i: Int) -> [Int] {
            var out: [Int] = []
            var queue = [i]
            while let next = queue.popLast() {
                for c in nodes[next].children.reversed() {
                    if names.contains(nodes[c].name) { out.append(c) } else { queue.append(c) }
                }
            }
            return out.sorted()
        }
        func key(_ secid: Int?) -> String {
            "\(value(secid, "UNIQUEIDTYPE").uppercased()):\(value(secid, "UNIQUEID").uppercased())"
        }
        // The security list: ticker, name and (options) shares per contract, by SECID.
        struct Security { var ticker: String; var name: String; var sharesPerContract: String }
        var securities: [String: Security] = [:]
        var byId: [String: Security] = [:]
        for list in all(["SECLIST"], under: 0) {
            for info in all(["STOCKINFO", "MFINFO", "DEBTINFO", "OPTINFO", "OTHERINFO"], under: list) {
                guard let secinfo = child(info, "SECINFO"), let secid = child(secinfo, "SECID") else { continue }
                let security = Security(ticker: value(secinfo, "TICKER"), name: value(secinfo, "SECNAME"),
                                        sharesPerContract: value(info, "SHPERCTRCT"))
                if securities[key(secid)] == nil { securities[key(secid)] = security }
                let id = value(secid, "UNIQUEID").uppercased()
                if byId[id] == nil { byId[id] = security }
            }
        }
        var result: [InvestmentStatement] = []
        var count = 0
        for s in all(["INVSTMTRS"], under: 0) {
            let currency = value(s, "CURDEF").uppercased()
            var statement = InvestmentStatement(lastFour: lastFour(value(child(s, "INVACCTFROM"), "ACCTID")),
                                                currency: currency.isEmpty ? nil : currency,
                                                asOfDate: day(value(s, "DTASOF")))
            for list in nodes[s].children where nodes[list].name == "INVPOSLIST" {
                for p in nodes[list].children {
                    guard let kind = positionKinds[nodes[p].name] else { continue }
                    let inv = child(p, "INVPOS")
                    let secid = child(inv, "SECID")
                    let security = securities[key(secid)] ?? byId[value(secid, "UNIQUEID").uppercased()]
                    let money = child(inv, "CURRENCY") ?? child(inv, "ORIGCURRENCY")
                    let positionCurrency = value(money, "CURSYM").uppercased()
                    count += 1
                    if count > PositionsCSV.maxRows { return .failure(.tooManyRows) }
                    statement.positions.append(InvestmentPosition(
                        line: nodes[p].line, kind: kind, uniqueId: value(secid, "UNIQUEID"),
                        uniqueIdType: value(secid, "UNIQUEIDTYPE"), ticker: security?.ticker ?? "",
                        securityName: security?.name ?? "", inSecurityList: security != nil,
                        unitsText: value(inv, "UNITS"), unitPriceText: value(inv, "UNITPRICE"),
                        marketValueText: value(inv, "MKTVAL"), priceDate: day(value(inv, "DTPRICEASOF")),
                        currency: positionCurrency.isEmpty ? nil : positionCurrency,
                        isShort: value(inv, "POSTYPE").uppercased() == "SHORT",
                        sharesPerContract: security?.sharesPerContract ?? ""))
                }
            }
            if let balance = child(s, "INVBAL") {
                let cash = value(balance, "AVAILCASH")
                if !cash.isEmpty { statement.availableCashText = cash }
                statement.cashLine = nodes[balance].line
            }
            for list in nodes[s].children where nodes[list].name == "INVTRANLIST" {
                statement.transactionCount += all(["INVTRAN", "INVBANKTRAN"], under: list).count
            }
            // The same account twice in one file: the newer statement (two days' positions never add up).
            if let same = result.firstIndex(where: { $0.lastFour == statement.lastFour }) {
                let transactions = result[same].transactionCount + statement.transactionCount
                if (result[same].asOfDate ?? "") <= (statement.asOfDate ?? "") { result[same] = statement }
                result[same].transactionCount = transactions
            } else {
                result.append(statement)
            }
        }
        return .success(result)
    }

    /// The account number's last 4 (letters and digits only); nil when shorter. Nothing else is kept.
    static func lastFour(_ accountId: String) -> String? {
        let chars = accountId.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard chars.count >= 4 else { return nil }
        return String(chars.suffix(4))
    }

    /// `YYYYMMDD[HHMMSS[.XXX]][[±h[.mm]][:TZ]]` → `yyyy-MM-dd` (the day as the bank writes it). nil
    /// unless it starts with a real day.
    static func day(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = s.prefix(8)
        guard digits.count == 8, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.suffix(2)),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        // What follows the day must be a time and/or a [timezone] bracket.
        let rest = s.dropFirst(8)
        let allowed = CharacterSet(charactersIn: "0123456789.[]+-:").union(.letters).union(.whitespaces)
        guard rest.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(10).firstIndex(of: ";") {
                let entity = String(s[s.index(after: i)..<semi])
                var replacement: String?
                switch entity.lowercased() {
                case "amp": replacement = "&"
                case "lt": replacement = "<"
                case "gt": replacement = ">"
                case "quot": replacement = "\""
                case "apos": replacement = "'"
                case "nbsp": replacement = " "
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16),
                       let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                    else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()), let u = Unicode.Scalar(v) {
                        replacement = String(Character(u))
                    }
                }
                if let replacement {
                    out += replacement
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    static func find(_ needle: [UInt8], in bytes: [UInt8], from: Int = 0, caseInsensitive: Bool = false) -> Int? {
        guard !needle.isEmpty, bytes.count >= needle.count, from <= bytes.count - needle.count else { return nil }
        func fold(_ b: UInt8) -> UInt8 { caseInsensitive && b >= 0x61 && b <= 0x7A ? b - 0x20 : b }
        let first = fold(needle[0])
        var i = from
        let last = bytes.count - needle.count
        while i <= last {
            if fold(bytes[i]) == first {
                var j = 1
                while j < needle.count && fold(bytes[i + j]) == fold(needle[j]) { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }
}
