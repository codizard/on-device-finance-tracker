import SwiftUI

/// Sheet explaining the transaction search grammar (ARCHITECTURE.md "Search grammar", parsed by
/// FinanceCore `SearchQuery.parse`). Tapping an example runs it. Presented as a sheet, so it owns
/// its NavigationStack.
struct SearchSyntaxHelpView: View {
    /// Called with an example query when the user taps it.
    var onPick: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss

    struct Rule: Identifiable {
        let syntax: String
        let meaning: String
        let example: String
        var id: String { syntax }
    }

    struct RuleGroup: Identifiable {
        let title: String
        let rules: [Rule]
        var id: String { title }
    }

    static let groups: [RuleGroup] = [
        RuleGroup(title: "Text", rules: [
            Rule(syntax: "word", meaning: "Merchant, notes, category, account or tag contains it",
                 example: "coffee"),
            Rule(syntax: "\"two words\"", meaning: "Exact phrase", example: "\"whole foods\""),
        ]),
        RuleGroup(title: "Amount", rules: [
            Rule(syntax: ">100  <50", meaning: "More / less than", example: ">100"),
            Rule(syntax: ">=  <=", meaning: "At least / at most", example: "<=20"),
            Rule(syntax: "=24.82", meaning: "Exactly", example: "=24.82"),
            Rule(syntax: "20..80", meaning: "Between (inclusive)", example: "20..80"),
        ]),
        RuleGroup(title: "Filters", rules: [
            Rule(syntax: "#tag", meaning: "Has this tag", example: "#vacation"),
            Rule(syntax: "account:name", meaning: "Account name contains", example: "account:chase"),
            Rule(syntax: "category:name", meaning: "Category (or its parent) contains", example: "category:food"),
            Rule(syntax: "type:income", meaning: "expense, income or transfer", example: "type:income"),
        ]),
        RuleGroup(title: "Dates", rules: [
            Rule(syntax: "2026-10", meaning: "In that month", example: "2026-10"),
            Rule(syntax: "2026-10-04", meaning: "On that day", example: "2026-10-04"),
            Rule(syntax: "after:2026-09-01", meaning: "On or after", example: "after:2026-09-01"),
            Rule(syntax: "before:2026-10-01", meaning: "Before", example: "before:2026-10-01"),
        ]),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Combine terms with spaces — every term must match. Anything not recognised is searched as text.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    exampleButton("coffee >5 account:chase")
                    exampleButton("category:groceries 2026-10")
                }
                ForEach(Self.groups) { group in
                    Section(group.title) {
                        ForEach(group.rules) { rule in
                            Button {
                                pick(rule.example)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(rule.syntax)
                                        .font(.body.monospaced())
                                        .foregroundStyle(.primary)
                                        .frame(minWidth: 110, alignment: .leading)
                                    Text(rule.meaning)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityHint("Searches for \(rule.example)")
                        }
                    }
                }
            }
            .navigationTitle("Search Tips")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func exampleButton(_ query: String) -> some View {
        Button {
            pick(query)
        } label: {
            Label(query, systemImage: "magnifyingglass")
                .font(.body.monospaced())
        }
    }

    private func pick(_ query: String) {
        onPick(query)
        dismiss()
    }
}

#Preview {
    SearchSyntaxHelpView()
}
