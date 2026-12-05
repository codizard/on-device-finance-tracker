import Foundation

/// The Dashboard's cards. Raw values are stored (UserDefaults `dashboardLayout`) and pinned (GR-9):
/// never rename or reuse one. The order of the cases is the default layout (DASH-10).
public enum DashboardCard: String, CaseIterable, Sendable {
    case review, scanReceipt, month, comparison, upcoming, topCategories, accounts, investments, performance, cashAhead, subscriptions, whatChanged, household

    /// The review card is the only way to the review queue: always first, never hidden (DASH-5).
    public var isPinned: Bool { self == .review }

    /// Shown in the default layout, and when a stored layout doesn't have it yet. Portfolio P3's
    /// Performance card is optional: off until the user turns it on in Edit Dashboard (calm; most
    /// households have no positions file with a cost basis). FORECAST1's Cash ahead card is optional
    /// too (calm: a projection is something to look at on purpose, not every day), and so is SUBS1's
    /// Subscriptions card, and INSIGHT1's What changed card (Spending vs last month already shows
    /// the category movers by default), and HOUSE1's Household card (it shows only once a partner is
    /// named, and is a look at both people on purpose).
    public var isShownByDefault: Bool {
        self != .performance && self != .cashAhead && self != .subscriptions && self != .whatChanged && self != .household
    }

    public var displayName: String {
        switch self {
        case .review: return "To review"
        case .scanReceipt: return "Add & Scan Receipt"
        case .month: return "This month"
        case .comparison: return "Spending vs last month"
        case .upcoming: return "Upcoming"
        case .topCategories: return "Top spending"
        case .accounts: return "Accounts"
        case .investments: return "Investments"
        case .performance: return "Investment performance"
        case .cashAhead: return "Cash ahead"
        case .subscriptions: return "Subscriptions"
        case .whatChanged: return "What changed"
        case .household: return "Household"
        }
    }

    /// The editor's caption under the card's name: when the card shows by itself (DASH-5/6, PORT-19).
    public var editorCaption: String? {
        switch self {
        case .review: return "Always shown when something needs a check"
        case .comparison: return "Shows once you have transactions"
        case .investments: return "Shows once you have an investment account"
        case .performance: return "Shows once you have holdings from a positions file"
        case .cashAhead: return "Shows once you have a checking, savings or cash account"
        case .subscriptions: return "Shows once a recurring charge is found"
        case .whatChanged: return "Shows after three months of history"
        case .household: return "Shows once your partner's name is set"
        default: return nil
        }
    }
}

/// Which Dashboard cards show, in which order (DASH-11). Stored as JSON `[{"id":…,"shown":…}]`.
///
/// - Unknown ids (a card removed in a later version, or from a newer one) are ignored for display
///   but kept in place when written, so a downgrade then upgrade loses nothing. So are fields of an
///   entry this version doesn't know, and array elements it can't read at all.
/// - A known card missing from storage (added in a later version) appears at its default position
///   (after the nearest card that precedes it in the default order), shown — hidden when the card is
///   off by default (`isShownByDefault`, P3's Performance card).
/// - Duplicate known ids: the first wins (duplicate unknown ids are kept, they aren't ours to judge).
///   `review` is always first and shown.
/// - Undecodable data reads as the default. This type never writes anything: callers store
///   `encoded()` only after the user edits, so reading never rewrites the stored value.
public struct DashboardLayout: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var shown: Bool
        /// Fields this version doesn't know (from a newer version): written back unchanged.
        public var otherFields: [String: JSONValue]
        /// An array element without a string `id`: kept and written back unchanged, in place.
        public var unreadable: JSONValue?

        public init(id: String, shown: Bool, otherFields: [String: JSONValue] = [:]) {
            self.id = id
            self.shown = shown
            self.otherFields = otherFields
            self.unreadable = nil
        }

        init(unreadable: JSONValue) {
            id = ""
            shown = false
            otherFields = [:]
            self.unreadable = unreadable
        }

        /// The card this entry stands for; nil for unknown ids and unreadable elements.
        public var card: DashboardCard? { unreadable == nil ? DashboardCard(rawValue: id) : nil }

        init(json: JSONValue) {
            guard case .object(var fields) = json, case .string(let id)? = fields["id"] else {
                self.init(unreadable: json)
                return
            }
            fields["id"] = nil
            // A missing or non-boolean flag reads as shown (the default). A non-boolean one (a newer
            // build's meaning) stays in `otherFields` and is written back unchanged until the user
            // toggles that card.
            var shown = true
            if case .bool(let flag)? = fields["shown"] {
                shown = flag
                fields["shown"] = nil
            }
            self.init(id: id, shown: shown, otherFields: fields)
        }

        var json: JSONValue {
            if let unreadable { return unreadable }
            var fields = otherFields
            fields["id"] = .string(id)
            if fields["shown"] == nil { fields["shown"] = .bool(shown) }   // else: a raw value kept as read
            return .object(fields)
        }
    }

    /// Every entry as it will be written (known, unknown and unreadable), normalized.
    public private(set) var entries: [Entry]

    public static var `default`: DashboardLayout {
        DashboardLayout(normalizing: DashboardCard.allCases.map { Entry(id: $0.rawValue, shown: $0.isShownByDefault) })
    }

    public init(normalizing raw: [Entry]) {
        var seen = Set<String>()
        var list = raw.filter { $0.card == nil || seen.insert($0.id).inserted }
        // Known cards missing: after the nearest preceding card (default order) that is present.
        let order = DashboardCard.allCases
        for (index, card) in order.enumerated() where !seen.contains(card.rawValue) {
            let predecessor = order[..<index].reversed().first { p in list.contains { $0.card == p } }
            let at = predecessor.flatMap { p in list.firstIndex { $0.card == p } }.map { $0 + 1 } ?? 0
            list.insert(Entry(id: card.rawValue, shown: card.isShownByDefault), at: at)
            seen.insert(card.rawValue)
        }
        // The review card: first and shown (its unknown fields are kept).
        if let reviewIndex = list.firstIndex(where: { $0.card == .review }) {
            var review = list.remove(at: reviewIndex)
            review.shown = true
            list.insert(review, at: 0)
        }
        entries = list
    }

    /// Reads the stored JSON. nil, empty, not a JSON array, or an empty array gives the default layout.
    public static func decode(_ json: String?) -> DashboardLayout {
        guard let data = json?.data(using: .utf8),
              case .array(let elements)? = try? JSONDecoder().decode(JSONValue.self, from: data),
              !elements.isEmpty
        else { return .default }
        return DashboardLayout(normalizing: elements.map(Entry.init(json:)))
    }

    /// The value to store (only after the user edits).
    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(JSONValue.array(entries.map(\.json))))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// Known cards in order with their shown flag (the editor's rows).
    public var cards: [(card: DashboardCard, shown: Bool)] {
        entries.compactMap { e in e.card.map { ($0, e.shown) } }
    }

    /// Cards to draw, in order (each still subject to its own condition, e.g. review count > 0).
    public var visibleCards: [DashboardCard] { cards.filter(\.shown).map(\.card) }

    /// True when every card except the pinned one is hidden (DASH-8).
    public var hidesEveryHideableCard: Bool { !cards.contains { !$0.card.isPinned && $0.shown } }

    public func isShown(_ card: DashboardCard) -> Bool { cards.first { $0.card == card }?.shown ?? true }

    public mutating func setShown(_ card: DashboardCard, _ shown: Bool) {
        guard !card.isPinned, let i = entries.firstIndex(where: { $0.card == card }) else { return }
        entries[i].shown = shown
        entries[i].otherFields["shown"] = nil   // the user chose: a raw value read from storage is replaced
    }

    /// The cards the user can reorder, in order.
    public var movableCards: [DashboardCard] { cards.map(\.card).filter { !$0.isPinned } }

    /// Reorders the movable cards (List `onMove` offsets into `movableCards`). Unknown entries and
    /// the pinned card keep their slots.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = movableCards
        let valid = source.filter { order.indices.contains($0) }
        let moving = valid.sorted().map { order[$0] }
        let insertAt = destination - valid.filter { $0 < destination }.count
        for index in valid.sorted(by: >) { order.remove(at: index) }
        order.insert(contentsOf: moving, at: max(0, min(insertAt, order.count)))
        apply(order)
    }

    /// VoiceOver / Switch Control "Move up" (-1) / "Move down" (+1).
    public mutating func move(_ card: DashboardCard, by offset: Int) {
        var order = movableCards
        guard let from = order.firstIndex(of: card) else { return }
        let to = from + offset
        guard order.indices.contains(to) else { return }
        order.swapAt(from, to)
        apply(order)
    }

    /// Whether "Move up" (-1) / "Move down" (+1) can move this card.
    public func canMove(_ card: DashboardCard, by offset: Int) -> Bool {
        guard let from = movableCards.firstIndex(of: card) else { return false }
        return movableCards.indices.contains(from + offset)
    }

    /// The editor row's accessibility actions (DASH-3, VoiceOver / Switch Control), in order: "Move up"
    /// unless first, "Move down" unless last; none for the pinned card. The view turns each into
    /// `move(card, by: offset)`.
    public func accessibilityMoves(for card: DashboardCard) -> [(name: String, offset: Int)] {
        [("Move up", -1), ("Move down", 1)].filter { canMove(card, by: $0.1) }.map { (name: $0.0, offset: $0.1) }
    }

    /// Reset to Default (DASH-4): default order, every card shown but those off by default. Unknown
    /// and unreadable entries keep their slots (a downgrade then upgrade still loses nothing).
    public mutating func resetToDefault() {
        apply(DashboardCard.allCases.filter { !$0.isPinned })
        for i in entries.indices {
            guard let card = entries[i].card else { continue }
            entries[i].shown = card.isShownByDefault
            entries[i].otherFields["shown"] = nil
        }
    }

    private mutating func apply(_ order: [DashboardCard]) {
        let slots = entries.indices.filter { entries[$0].card.map { !$0.isPinned } ?? false }
        let byCard = Dictionary(entries.compactMap { e in e.card.map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
        for (slot, card) in zip(slots, order) { entries[slot] = byCard[card]! }
    }
}

/// Any JSON value, kept so data this version doesn't understand is written back unchanged.
///
/// Precision limit: whole numbers that fit in `Int64` round-trip exactly; every other number is held
/// as a `Double` (about 15–17 significant digits), so a longer decimal from a newer build would be
/// written back rounded. The layout itself stores no numbers; this only affects unknown fields.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
