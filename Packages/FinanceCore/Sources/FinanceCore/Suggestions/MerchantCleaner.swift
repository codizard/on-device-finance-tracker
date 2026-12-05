import Foundation

/// MERCH1 "Readable merchant names": bank statement text → the name a person would write.
///
/// `"AMZN Mktp US*2K3AB1"` → "Amazon", `"SQ *BLUE BOTTLE COFFEE"` → "Blue Bottle Coffee",
/// `"PURCHASE AUTHORIZED ON 10/12 SAFEWAY #1234 SEATTLE WA S382285123456789 CARD 1234"` → "Safeway".
///
/// Pure, offline, deterministic. Conservative by design:
/// - text that doesn't look like statement text (mixed case without digits, `*`, `#` or a web
///   address — e.g. "Costco Gas", "Joe's Café") is returned unchanged (only spaces collapsed);
/// - it never returns an empty name: when cleaning would leave too little, the original comes back,
///   Title-Cased when it was ALL CAPS;
/// - the built-in table (~90 common US merchants) is used only for text that looks like statement text.
///
/// Cleaning is for DISPLAY and what an import writes; duplicate keys, file fingerprints and the
/// unpaired-transfer groups of an import keep the original text (IMPORT.md IMP-47).
public enum MerchantCleaner {
    /// The readable name for `raw` (see the type's rules).
    public static func clean(_ raw: String) -> String {
        let original = MerchantSuggester.collapse(raw)
        guard !original.isEmpty else { return raw }
        guard looksLikeStatementText(original) else { return original }

        var s = original.replacingOccurrences(of: "\u{2019}", with: "'")
        s = strip(s, prefixes: noisePrefixes)
        s = strip(s, suffixes: noiseSuffixes)
        s = s.replacingOccurrences(of: #"^(?i)www\."#, with: "", options: .regularExpression)
        if let known = tableName(s) { return known }

        // Payment processors in front of the real name ("SQ *", "TST* ", "PAYPAL *", "SP ").
        let afterProcessor = strip(s, prefixes: processorPrefixes)
        if afterProcessor != s, !afterProcessor.trimmingCharacters(in: .whitespaces).isEmpty {
            s = afterProcessor
            if let known = tableName(s) { return known }
        }

        s = genericClean(s)
        if let known = tableName(s) { return known }
        let result = titleCaseIfAllCaps(s)
        let words = result.lowercased().split(separator: " ").map(String.init)
        guard result.filter(\.isLetter).count >= 2, !words.allSatisfy(noiseWords.contains),
              !(words.count == 1 && states.contains(words[0].uppercased()) && tableKey(original).count > 1)
        else { return titleCaseIfAllCaps(original) }
        return result
    }

    /// True when `clean` would change the name (beyond collapsing spaces).
    public static func looksRaw(_ name: String) -> Bool {
        let c = MerchantSuggester.collapse(name)
        return !c.isEmpty && clean(c) != c
    }

    /// True when at least `share` of the non-empty names (and at least 3 of them) look raw: a file or
    /// an account whose names are bank text, not names someone typed.
    public static func mostlyRaw(_ names: [String], share: Double = 0.3) -> Bool {
        let nonEmpty = names.filter { !MerchantSuggester.collapse($0).isEmpty }
        guard !nonEmpty.isEmpty else { return false }
        var cache: [String: Bool] = [:]
        var raw = 0
        for n in nonEmpty {
            if let known = cache[n] { raw += known ? 1 : 0; continue }
            let r = looksRaw(n)
            cache[n] = r
            raw += r ? 1 : 0
        }
        return raw >= 3 && Double(raw) >= share * Double(nonEmpty.count)
    }

    /// One proposed rename of a saved transaction (Transactions → Select → Clean Names…).
    public struct Proposal: Hashable, Sendable, Identifiable {
        public var id: UUID
        public var from: String
        public var to: String
    }

    /// The renames `clean` proposes for `transactions`, in their order: expenses and income only
    /// (a transfer's text names the accounts, not a merchant), only where the name changes.
    public static func proposals(for transactions: [Transaction]) -> [Proposal] {
        var cache: [String: String] = [:]
        var out: [Proposal] = []
        for t in transactions where t.type != .transfer {
            let from = t.merchant
            let to = cache[from] ?? clean(from)
            cache[from] = to
            if to != MerchantSuggester.collapse(from) { out.append(Proposal(id: t.id, from: from, to: to)) }
        }
        return out
    }

    // MARK: - Is it statement text?

    static func looksLikeStatementText(_ s: String) -> Bool {
        let letters = s.filter(\.isLetter)
        if letters.count >= 2, letters == letters.uppercased(), letters != letters.lowercased() { return true }
        if s.contains("*") || s.contains("#") { return true }
        if s.range(of: #"\d{3,}"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"(?i)(\.com|\.net|\.org|www\.)"#, options: .regularExpression) != nil { return true }
        if s.split(separator: " ").contains(where: { isReference(String($0)) }) { return true }
        if s.range(of: #"(?i)^(pos|checkcard|purchase authorized|debit card purchase|recurring payment)\b"#,
                   options: .regularExpression) != nil { return true }
        return false
    }

    // MARK: - Prefixes and suffixes

    /// Card-network and bank noise in front of the merchant (repeated until none is left).
    static let noisePrefixes: [NSRegularExpression] = [
        #"^(?:(?:NON-VISA |RECURRING |POS )?(?:PURCHASE|PAYMENT|PURCHASE RETURN|RETURN|REFUND|PMT)\s+)?AUTHORI[ZS]ED\s+ON\s+\d{1,2}/\d{1,2}(?:/\d{2,4})?\s+"#,
        #"^(?:VISA\s+)?CHECK\s?CARD(?:\s+PURCHASE)?(?:\s+\d{4})?\s*(?:-\s*)?(?=\S)"#,
        #"^(?:DEBIT|CREDIT)\s+CARD\s+(?:PURCHASE|PURCH|DEBIT|PMT)?\s*(?:-\s*)?"#,
        #"^DBT\s+CRD(?:\s+\d{3,})*(?:\s+\d{1,2}/\d{1,2}(?:/\d{2,4})?)?\s+"#,
        #"^POS\s+(?:DEBIT|PURCHASE|PUR|WITHDRAWAL|TRANSACTION|DB)?\s*(?:-\s*)?(?:\d{4}\s+)?"#,
        #"^(?:VISA|MC|MASTERCARD)\s+(?:DDA\s+)?(?:PUR|PURCHASE|DEBIT)\s+"#,
        #"^DDA\s+(?:PURCHASE|PUR)\s+"#,
        #"^(?:PRE-?AUTH(?:ORIZED)?|RECURRING\s+(?:PAYMENT|PURCHASE|DEBIT)|PURCHASE)\s+(?:(?:\d{1,2}/\d{1,2}(?:/\d{2,4})?|\d{4})\s+)?"#,
        #"^\d{1,2}/\d{1,2}(?:/\d{2,4})?\s+"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static let noiseSuffixes: [NSRegularExpression] = [
        #"\s+CARD\s*#?\s*(?:X+)?\d{4}$"#,
        #"\s+X{2,}\d{4}$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Payment processors whose own name stands before the merchant's.
    static let processorPrefixes: [NSRegularExpression] = [
        #"^(?:SQ|SQU|TST|SP|PP|PAYPAL|DD|GOOGLE|GGL|APL|IC|LS|BT|PY|FS|EB|CKO|SMK|PAR|TOAST|CLV|SPO|ZTL|WPY|PADDLE|FH|IN|AH|TS)\s*\*\s*"#,
        #"^TST\s+"#,
        #"^SP\s+"#,
        #"^PAYPAL\s+"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    static func strip(_ s: String, prefixes: [NSRegularExpression]) -> String {
        var s = s
        var changed = true
        var rounds = 0
        while changed, rounds < 6 {
            changed = false
            rounds += 1
            for re in prefixes {
                let r = NSRange(s.startIndex..., in: s)
                if let m = re.firstMatch(in: s, range: r), m.range.length > 0, let range = Range(m.range, in: s) {
                    let rest = String(s[range.upperBound...])
                    // Never strip everything: the noise IS the text then.
                    guard rest.contains(where: \.isLetter) else { continue }
                    s = rest
                    changed = true
                }
            }
        }
        return s
    }

    static func strip(_ s: String, suffixes: [NSRegularExpression]) -> String {
        var s = s
        for re in suffixes {
            let r = NSRange(s.startIndex..., in: s)
            if let m = re.firstMatch(in: s, range: r), let range = Range(m.range, in: s) {
                let rest = String(s[..<range.lowerBound])
                if rest.contains(where: \.isLetter) { s = rest }
            }
        }
        return s
    }

    // MARK: - Generic cleanup

    static func genericClean(_ input: String) -> String {
        var s = input
        // "MERCHANT*ORDER123" → "MERCHANT" (the part before the first star; after it when nothing is before).
        if let star = s.firstIndex(of: "*") {
            let left = String(s[..<star]).trimmingCharacters(in: .whitespaces)
            let right = String(s[s.index(after: star)...]).trimmingCharacters(in: .whitespaces)
            s = left.contains(where: \.isLetter) ? left : right
        }
        // Store numbers: "#1234 …", "STORE 12345 …" — everything from there on is location.
        s = s.replacingOccurrences(of: #"\s*#\s*\d.*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)\s+(?:STORE|STR|STE|UNIT|LOC|NO)\.?\s*#?\s*\d.*$"#, with: "", options: .regularExpression)
        // Phone numbers and dates anywhere.
        // A phone number stands where the city would ("BLUE APRON 888-278-4349 NY"): a marker keeps
        // the state's city removal from eating a word of the name.
        s = s.replacingOccurrences(of: #"\(?\b\d{3}\)?[-. ]\d{3}[-. ]?\d{4}\b"#, with: " \(phoneMark) ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b8[0-9]{2}-[A-Z]{4,7}\b"#, with: " \(phoneMark) ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b"#, with: " ", options: .regularExpression)

        var tokens = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Web addresses after the name ("HELP.UBER.COM", "AMZN.COM/BILL"); a first token's ".COM" tail.
        if tokens.count > 1 {
            tokens = [tokens[0]] + tokens.dropFirst().filter { !isWebToken($0) }
        }
        if let first = tokens.first {
            let trimmed = first.replacingOccurrences(of: #"(?i)\.(?:com|net|org|co|io|us)(?:/\S*)?$"#, with: "",
                                                     options: .regularExpression)
            if trimmed.contains(where: \.isLetter) { tokens[0] = trimmed }
        }
        // A reference id or a long number in the middle ends the name ("SHELL OIL 57444212500 HOUSTON TX").
        if let cut = tokens.indices.dropFirst().first(where: { isReference(tokens[$0]) || isLongNumber(tokens[$0]) }) {
            tokens = Array(tokens[..<cut])
        }
        // Tails: state (then the city before it), country, numbers, reference ids.
        var removedState = false
        var changed = true
        while changed, tokens.count > 1 {
            changed = false
            let last = tokens[tokens.count - 1]
            let bare = last.trimmingCharacters(in: punctuation)
            if last == phoneMark {
                tokens.removeLast(); removedState = true; changed = true
            } else if !removedState, tokens.count >= 2, bare.count == 2, bare == bare.uppercased(), states.contains(bare.uppercased()) {
                tokens.removeLast(); removedState = true; changed = true
                if tokens.count >= 2, tokens[tokens.count - 1] == phoneMark {
                    tokens.removeLast()
                } else if tokens.count >= 2 {
                    tokens.removeLast()
                    while tokens.count >= 2, cityStarts.contains(tokens[tokens.count - 1].uppercased()) { tokens.removeLast() }
                }
            } else if ["USA", "US"].contains(bare.uppercased()), last == last.uppercased() {
                tokens.removeLast(); changed = true
            } else if isReference(bare) || (bare.allSatisfy(\.isNumber) && !bare.isEmpty) || bare.isEmpty {
                tokens.removeLast(); changed = true
            }
        }
        s = tokens.filter { $0 != phoneMark }.joined(separator: " ")
        return s.trimmingCharacters(in: punctuation.union(.whitespaces))
    }

    static let phoneMark = "\u{1}"

    /// Words that are only card-network noise: a result made of them alone is no name.
    static let noiseWords: Set<String> = ["purchase", "authorized", "authorised", "on", "pos", "debit", "credit", "card",
                                          "checkcard", "check", "recurring", "payment", "visa", "dda", "pur", "return"]

    static let punctuation = CharacterSet(charactersIn: " .,;:!?-*#/\\\"()[]_")

    static func isWebToken(_ t: String) -> Bool {
        let u = t.uppercased()
        if u.hasPrefix("WWW.") || u.hasPrefix("HTTP") { return true }
        if u.contains("/") && u.contains(where: \.isLetter) { return true }
        return u.range(of: #"[A-Z0-9]\.(COM|NET|ORG|CO|IO|US)\b"#, options: .regularExpression) != nil
    }

    /// Reference ids: long runs of letters and digits ("S382285123456789", "2K3AB1CD0", "P1A2B3C4D5").
    static func isReference(_ t: String) -> Bool {
        guard t.count >= 6, t.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let digits = t.filter(\.isNumber).count
        return digits >= 3 && digits < t.count || digits >= 7
    }

    static func isLongNumber(_ t: String) -> Bool {
        let bare = t.trimmingCharacters(in: punctuation)
        return bare.count >= 3 && bare.allSatisfy(\.isNumber)
    }

    static let states: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME",
        "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA",
        "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "DC", "PR",
    ]

    /// First words of two- and three-word US city names ("SAN FRANCISCO", "SALT LAKE CITY").
    static let cityStarts: Set<String> = [
        "NEW", "SAN", "LOS", "LAS", "SANTA", "ST", "ST.", "SAINT", "FORT", "FT", "EL", "PALO", "MOUNTAIN", "SALT", "LAKE",
        "KANSAS", "JERSEY", "LONG", "BATON", "CORPUS", "COLORADO", "GRAND", "VIRGINIA", "WEST", "NORTH", "SOUTH", "EAST",
        "DES", "BEVERLY", "CEDAR", "CHAPEL", "OVERLAND", "SIOUX", "ANN", "BOWLING", "CAPE", "CORAL", "DALY", "DEL",
        "ELK", "GREEN", "HUNTINGTON", "IOWA", "JOHNSON", "LA", "MENLO", "NEWPORT", "OAK", "PALM", "PANAMA", "POMPANO",
        "REDWOOD", "ROUND", "SILVER", "SIMI", "SUGAR", "THOUSAND", "WALNUT", "WEST", "WINSTON", "YUBA", "BOCA", "CHULA",
        "COSTA", "CULVER", "DANA", "FOSTER", "GARDEN", "HALF", "MORENO", "MOUNT", "MT", "OCEAN", "ORANGE", "RANCHO", "SOLANA",
    ]

    // MARK: - Built-in table

    /// Normalised key for the table: uppercase, apostrophes dropped, anything but letters, digits and
    /// `&` → space, collapsed.
    static func tableKey(_ s: String) -> [String] {
        var out = ""
        for ch in s.uppercased() {
            if ch == "'" || ch == "\u{2019}" { continue }
            if ch.isLetter || ch.isNumber || ch == "&" { out.append(ch) } else { out.append(" ") }
        }
        return out.split(separator: " ").map(String.init)
    }

    /// The table's name when the text starts with one of its patterns (whole words; a pattern's last
    /// word ending in `~` matches a word starting with it).
    static func tableName(_ s: String) -> String? {
        let key = tableKey(s)
        guard !key.isEmpty else { return nil }
        for entry in table {
            for p in entry.patterns where matches(key, p) { return entry.name }
        }
        return nil
    }

    static func matches(_ key: [String], _ pattern: [String]) -> Bool {
        guard key.count >= pattern.count else { return false }
        for (i, p) in pattern.enumerated() {
            if p.hasSuffix("~") {
                guard key[i].hasPrefix(String(p.dropLast())) else { return false }
            } else if key[i] != p {
                return false
            }
        }
        return true
    }

    struct Entry {
        let name: String
        let patterns: [[String]]
        init(_ name: String, _ patterns: String...) {
            self.name = name
            self.patterns = patterns.map { $0.split(separator: " ").map(String.init) }
        }
    }

    /// ~90 common US merchants, most specific first.
    static let table: [Entry] = [
        Entry("Amazon Prime", "AMAZON PRIME~", "AMZN PRIME~", "PRIME VIDEO~", "AMAZON PRIME VIDEO"),
        Entry("Amazon Fresh", "AMAZON FRESH~", "AMZN FRESH~", "AMZNFRESH~"),
        Entry("Audible", "AUDIBLE~"),
        Entry("Kindle", "KINDLE~", "AMZN DIGITAL KINDLE~"),
        Entry("Amazon", "AMZN~", "AMAZON COM~", "AMAZON MKTP~", "AMAZON MARKETPLACE", "AMAZON RETAIL", "AMAZON DIGITAL~",
              "AMAZON", "AMAZONCOM~", "AMZ"),
        Entry("Whole Foods", "WHOLEFDS~", "WHOLE FOODS~", "WFM"),
        Entry("In-N-Out Burger", "IN N OUT~", "INNOUT~"),
        Entry("Uber Eats", "UBER EATS~", "UBEREATS~", "UBER TRIP EATS"),
        Entry("Uber", "UBER~"),
        Entry("Lyft", "LYFT~"),
        Entry("YouTube", "YOUTUBE~", "GOOGLE YOUTUBE~"),
        Entry("Apple", "APPLE COM BILL~", "APPLE COM", "APL ITUNES~", "ITUNES COM~", "APPLE ONLINE STORE", "APPLE STORE~",
              "APPLE SERVICES", "APPLE"),
        Entry("Netflix", "NETFLIX~"),
        Entry("Spotify", "SPOTIFY~"),
        Entry("Hulu", "HULU~"),
        Entry("Disney+", "DISNEY PLUS~", "DISNEYPLUS~", "DISNEY+"),
        Entry("Max", "HBO MAX~", "HBOMAX~", "MAX COM"),
        Entry("Paramount+", "PARAMOUNT~"),
        Entry("Peacock", "PEACOCK~"),
        Entry("DoorDash", "DOORDASH~", "DD DOORDASH~"),
        Entry("Grubhub", "GRUBHUB~"),
        Entry("Instacart", "INSTACART~"),
        Entry("Postmates", "POSTMATES~"),
        Entry("Starbucks", "STARBUCKS~", "SBUX~"),
        Entry("Dunkin'", "DUNKIN~"),
        Entry("McDonald's", "MCDONALD~", "MC DONALDS~"),
        Entry("Chipotle", "CHIPOTLE~"),
        Entry("Chick-fil-A", "CHICK FIL A~", "CHICKFILA~"),
        Entry("Subway", "SUBWAY~"),
        Entry("Taco Bell", "TACO BELL~"),
        Entry("Wendy's", "WENDY~", "WENDYS~"),
        Entry("Burger King", "BURGER KING~", "BK"),
        Entry("Panera Bread", "PANERA~"),
        Entry("Domino's", "DOMINO~"),
        Entry("Pizza Hut", "PIZZA HUT~", "PIZZAHUT~"),
        Entry("Shake Shack", "SHAKE SHACK~", "SHAKESHACK~"),
        Entry("Sweetgreen", "SWEETGREEN~"),
        Entry("Walmart", "WALMART~", "WAL MART~", "WM SUPERCENTER~", "WMT~"),
        Entry("Target", "TARGET", "TARGET COM~", "TARGET T~"),
        Entry("Costco", "COSTCO~"),
        Entry("Sam's Club", "SAMS CLUB~", "SAMSCLUB~", "SAMS SCLUB~"),
        Entry("Kroger", "KROGER~"),
        Entry("Safeway", "SAFEWAY~"),
        Entry("Trader Joe's", "TRADER JOE~", "TRADERJOE~"),
        Entry("Publix", "PUBLIX~"),
        Entry("Aldi", "ALDI~"),
        Entry("H-E-B", "H E B", "HEB"),
        Entry("Wegmans", "WEGMANS~"),
        Entry("Albertsons", "ALBERTSONS~"),
        Entry("The Home Depot", "THE HOME DEPOT~", "HOME DEPOT~", "HOMEDEPOT~"),
        Entry("Lowe's", "LOWES~", "LOWE S~"),
        Entry("Best Buy", "BEST BUY~", "BESTBUY~"),
        Entry("IKEA", "IKEA~"),
        Entry("CVS", "CVS~"),
        Entry("Walgreens", "WALGREENS~", "WAG"),
        Entry("Rite Aid", "RITE AID~"),
        Entry("Shell", "SHELL OIL~", "SHELL SERVICE~", "SHELL"),
        Entry("Chevron", "CHEVRON~"),
        Entry("ExxonMobil", "EXXON~", "EXXONMOBIL~"),
        Entry("Mobil", "MOBIL~"),
        Entry("BP", "BP"),
        Entry("7-Eleven", "7 ELEVEN~", "7ELEVEN~", "SEVEN ELEVEN~"),
        Entry("Wawa", "WAWA~"),
        Entry("Sheetz", "SHEETZ~"),
        Entry("Venmo", "VENMO~"),
        Entry("Etsy", "ETSY~"),
        Entry("eBay", "EBAY~"),
        Entry("Chewy", "CHEWY~"),
        Entry("Wayfair", "WAYFAIR~"),
        Entry("Macy's", "MACYS~", "MACY S~"),
        Entry("Nordstrom", "NORDSTROM~"),
        Entry("TJ Maxx", "TJ MAXX~", "TJMAXX~", "T J MAXX~"),
        Entry("Marshalls", "MARSHALLS~"),
        Entry("Old Navy", "OLD NAVY~", "OLDNAVY~"),
        Entry("Sephora", "SEPHORA~"),
        Entry("Ulta Beauty", "ULTA~"),
        Entry("Nike", "NIKE~"),
        Entry("Xfinity", "COMCAST~", "XFINITY~"),
        Entry("Verizon", "VERIZON~", "VZWRLSS~", "VZW~"),
        Entry("AT&T", "AT&T~", "ATT", "ATT BILL~", "ATT PAYMENT~"),
        Entry("T-Mobile", "T MOBILE~", "TMOBILE~"),
        Entry("GEICO", "GEICO~"),
        Entry("State Farm", "STATE FARM~"),
        Entry("Progressive", "PROGRESSIVE INS~", "PROG DIRECT~"),
        Entry("Airbnb", "AIRBNB~"),
        Entry("Delta", "DELTA AIR~", "DELTA"),
        Entry("Southwest", "SOUTHWES~", "SOUTHWEST AIR~"),
        Entry("American Airlines", "AMERICAN AIR~", "AA COM"),
        Entry("United", "UNITED AIR~", "UNITED COM"),
        Entry("Marriott", "MARRIOTT~"),
        Entry("Hilton", "HILTON~"),
        Entry("Expedia", "EXPEDIA~"),
        Entry("USPS", "USPS~"),
        Entry("FedEx", "FEDEX~"),
        Entry("Planet Fitness", "PLANET FITNESS~", "PLANET FIT~"),
        Entry("Adobe", "ADOBE~"),
        Entry("Microsoft", "MICROSOFT~", "MSFT~"),
        Entry("Xbox", "XBOX~"),
        Entry("PlayStation", "PLAYSTATION~", "SONY PLAYSTATION~"),
        Entry("Nintendo", "NINTENDO~"),
        Entry("Steam", "STEAMGAMES~", "STEAM GAMES~", "STEAMPOWERED~"),
        Entry("Dropbox", "DROPBOX~"),
        Entry("Zoom", "ZOOM US~", "ZOOM VIDEO~"),
        Entry("Patreon", "PATREON~"),
        Entry("Peloton", "PELOTON~"),
    ]

    // MARK: - Title Case

    /// Words kept in capitals when ALL CAPS text is Title-Cased.
    static let acronyms: Set<String> = [
        "ATM", "CVS", "KFC", "USA", "AMC", "UPS", "DMV", "IKEA", "BJ'S", "BJS", "H&M", "AT&T", "USPS", "IHOP", "AAA", "BP",
        "TJ", "HBO", "ESPN", "NBA", "NFL", "MLB", "IRS", "GNC", "CBS", "ABC", "NBC", "MTA", "REI", "QT", "BMW", "ADP",
        "IBM", "HP", "LG", "DHL", "TSA", "YMCA", "YWCA", "LLC", "PNC", "TD", "USAA", "ACH", "DSW", "JCPENNEY", "QVC",
        "HSN", "AMEX", "NYC", "LA", "SF", "DC", "UK", "EZ", "CPK", "PF", "BBQ", "TV", "PC", "II", "III", "IV", "VA", "CVS/PHARMACY",
    ]

    static let smallWords: Set<String> = ["OF", "AND", "THE", "AT", "ON", "IN", "FOR", "BY", "TO", "A", "AN", "OR", "N"]

    /// ALL CAPS → Title Case (acronyms kept); other text unchanged.
    public static func titleCaseIfAllCaps(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        guard letters.count >= 2, letters == letters.uppercased(), letters != letters.lowercased() else { return s }
        let words = s.split(separator: " ").map(String.init)
        if words.count == 1, letters.count <= 3 { return s }
        return words.enumerated().map { i, w in titleWord(w, first: i == 0) }.joined(separator: " ")
    }

    static func titleWord(_ w: String, first: Bool) -> String {
        let bare = w.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()"))
        if acronyms.contains(bare.uppercased()) { return w }
        if !first, smallWords.contains(bare) { return w.lowercased() }
        let vowels = Set("AEIOUY")
        let lettersOnly = bare.filter(\.isLetter)
        if !lettersOnly.isEmpty, lettersOnly.count <= 4, !lettersOnly.contains(where: vowels.contains),
           bare.allSatisfy({ $0.isLetter || $0 == "&" }) {
            return w // "TJX", "BP", "DQ"
        }
        var out = ""
        var startOfPart = true
        var previous: Character = " "
        for ch in w {
            if ch.isLetter {
                // After an apostrophe: lower ("JOE'S" → "Joe's"), except an O'/D' name start ("O'REILLY").
                if startOfPart || (previous == "'" && out.count == 2) {
                    out.append(contentsOf: String(ch).uppercased())
                } else {
                    out.append(contentsOf: String(ch).lowercased())
                }
                startOfPart = false
            } else {
                out.append(ch)
                if ch == "-" || ch == "/" || ch == "&" || ch == "(" { startOfPart = true }
            }
            previous = ch
        }
        return out
    }
}
