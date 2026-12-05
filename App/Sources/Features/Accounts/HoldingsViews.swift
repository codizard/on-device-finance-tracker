import SwiftUI
import SwiftData
import FinanceCore

/// Display text for holdings (PORTFOLIO.md §14.7.3). Display only: the stored text is never rounded
/// or written back (P2-GR-8). Shares show up to 8 decimal places and prices up to 4
/// (`DecimalText.displayShares/displayPrice`), with the locale's separators.
enum HoldingText {
    /// "1,234.56789012" in the user's locale (grouping + decimal separator).
    static func shares(_ text: String, locale: Locale = .current) -> String {
        localized(DecimalText.displayShares(text, groupingSeparator: ","), locale: locale)
    }

    /// "$245.20" / "$1.2345": at least cents, at most 4 decimal places. Text that isn't a number is
    /// shown as stored.
    static func price(_ text: String, currencyCode: String, locale: Locale = .current) -> String {
        let rounded = DecimalText.displayPrice(text)
        guard let value = DecimalText.decimal(rounded) else { return text }
        return value.formatted(.currency(code: currencyCode).precision(.fractionLength(2...4)).locale(locale))
    }

    /// Swaps the canonical "," grouping and "." decimal point for the locale's.
    private static func localized(_ canonical: String, locale: Locale) -> String {
        let group = locale.groupingSeparator ?? ","
        let decimal = locale.decimalSeparator ?? "."
        return String(canonical.map { ch -> String in
            switch ch {
            case ",": return group
            case ".": return decimal
            default: return String(ch)
            }
        }.joined())
    }

    /// The row's title: "Cash" / "Pending activity" for those kinds, else the symbol, else the name.
    static func title(_ h: Holding) -> String {
        switch h.kind {
        case .cash: return "Cash"
        case .pending: return "Pending activity"
        case .security: return h.symbol.isEmpty ? h.name : h.symbol
        }
    }

    /// The secondary line: the name (for cash with its symbol, "Government Money Market (SPAXX)");
    /// nil when the title already is the name.
    static func subtitle(_ h: Holding) -> String? {
        switch h.kind {
        case .cash:
            if h.name.isEmpty { return h.symbol.isEmpty ? nil : h.symbol }
            return h.symbol.isEmpty ? h.name : "\(h.name) (\(h.symbol))"
        case .pending:
            return nil
        case .security:
            return h.symbol.isEmpty || h.name.isEmpty ? nil : h.name
        }
    }

    /// "212.5 sh × $245.20" when both exist (cash and pending rows have none).
    static func sharesLine(_ h: Holding, currencyCode: String) -> String? {
        guard !h.quantityText.isEmpty, !h.priceText.isEmpty, h.kind == .security else { return nil }
        return "\(shares(h.quantityText)) sh × \(price(h.priceText, currencyCode: currencyCode))"
    }

    /// One VoiceOver phrase (PORT-P2-27): "VTI, Vanguard Total Stock Market ETF, 212.5 shares at
    /// $245.20, value $52,104.10".
    static func spoken(_ h: Holding, currencyCode: String) -> String {
        var parts = [title(h)]
        if let subtitle = subtitle(h) { parts.append(subtitle) }
        if h.kind == .security, !h.quantityText.isEmpty, !h.priceText.isEmpty {
            parts.append("\(shares(h.quantityText)) shares at \(price(h.priceText, currencyCode: currencyCode))")
        }
        parts.append("value \(AmountSpeech.signed(h.value, currencyCode: currencyCode))")
        return parts.joined(separator: ", ")
    }

    /// Footer: "From a Fidelity positions file. Values are from the file, not live prices." The broker
    /// is the account's last mapping (`positionsImportKey` prefix); Generic or none → "a positions file".
    static func footer(positionsImportKey: String) -> String {
        let prefix = positionsImportKey.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        let source: String
        if prefix == PositionsPreset.ofx.rawValue {
            source = "an OFX download"
        } else if let preset = PositionsPreset(rawValue: prefix), preset != .generic {
            source = "a \(preset.displayName) positions file"
        } else {
            source = "a positions file"
        }
        return "From \(source). Values are from the file, not live prices."
    }
}

/// One holding: symbol (or name), name (2 lines), "<shares> sh × <price>", value right-aligned; one
/// VoiceOver element. At accessibility sizes the value goes under the text (like the value history).
struct HoldingRow: View {
    let holding: Holding
    let currencyCode: String
    /// P3: "Cost $X · Gain +$Y (+Z%)" / "Gain —" under a security (cash and pending lines: none).
    var showsGain = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let value = Text(Money.format(holding.value, currencyCode: currencyCode))
            .monospacedDigit()
            .foregroundStyle(holding.value < 0 ? Theme.negative : Color.primary)
        let text = VStack(alignment: .leading, spacing: 2) {
            Text(HoldingText.title(holding))
                .font(.headline)
            if let subtitle = HoldingText.subtitle(holding) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            if let line = HoldingText.sharesLine(holding, currencyCode: currencyCode) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if showsGain, let line = PerformanceText.holdingLine(gain, currencyCode: currencyCode) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .accessibilityIdentifier("accountDetail.holdingGain")
            }
        }
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    text
                    value
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    text
                    Spacer(minLength: 8)
                    value
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityIdentifier("accountDetail.holding")
    }

    private var gain: HoldingGain { Performance.gain(of: holding) }

    private var spoken: String {
        let base = HoldingText.spoken(holding, currencyCode: currencyCode)
        guard showsGain, let line = PerformanceText.spokenHoldingLine(gain, currencyCode: currencyCode) else { return base }
        return "\(base), \(line)"
    }
}

/// "HOLDINGS AS OF OCT 12 … $98,412.37"; stacked at accessibility sizes (side by side the total
/// split mid-number).
struct HoldingsHeader: View {
    let date: Date
    let total: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Holdings as of \(ValueDates.short(date))")
                    Text(total).monospacedDigit()
                }
            } else {
                HStack {
                    Text("Holdings as of \(ValueDates.short(date))")
                    Spacer()
                    Text(total).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("accountDetail.holdingsHeader")
    }
}

/// Every holding of the account's latest imported value ("Show all N"), pushed by value
/// (`AccountRoute.holdings`). Read-only: holdings change only by re-importing that day or deleting
/// that value.
struct HoldingsListView: View {
    let accountId: UUID
    @Query private var accounts: [AccountRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var holdings: [HoldingRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    var body: some View {
        let currencyCode = settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
        let account = accounts.first { $0.id == accountId && !$0.isGone }
        let asOf = ValueHistory.holdingsAsOf(accountId: accountId, valuations: valuations.filter { !$0.isGone }.toDomain(),
                                             holdings: holdings.filter { !$0.isGone }.toDomain(),
                                             calendar: DashboardSnapshot.calendar)
        List {
            if let asOf {
                Section {
                    ForEach(asOf.holdings) { holding in
                        HoldingRow(holding: holding, currencyCode: currencyCode, showsGain: true)
                    }
                } header: {
                    HoldingsHeader(date: asOf.valuation.date, total: Money.format(asOf.total, currencyCode: currencyCode))
                } footer: {
                    Text(HoldingText.footer(positionsImportKey: account?.positionsImportKey ?? ""))
                }
            } else {
                Text("No holdings.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(account.map { "\($0.name) holdings" } ?? "Holdings")
        .navigationBarTitleDisplayMode(.inline)
    }
}
