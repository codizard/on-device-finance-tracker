import SwiftUI
import SwiftData
import FinanceCore

/// Two-level category chooser pushed from the entry form (inside the entry sheet's NavigationStack).
/// Shows non-archived categories only: parents as headline rows with their children indented.
/// Tapping a row sets the selection and pops back.
///
/// Groups that fit the transaction type come first (`FinanceCore.CategoryScope`: Income shows the
/// Income group, Expense hides it); the rest sit behind "Other categories", folded unless the
/// current selection is among them.
struct EntryCategoryPicker: View {
    @Binding var selection: UUID?
    let categories: [CategoryRecord]
    var type: TransactionType = .expense
    var history: [FinanceCore.Transaction] = []

    @State private var showsOther = false

    @Environment(\.dismiss) private var dismiss

    private var categoryIds: Set<UUID> { Set(categories.map(\.id)) }

    /// Same rule as CategoryListView: no parent, or a parent id that no longer resolves.
    private func isTopLevel(_ category: CategoryRecord) -> Bool {
        guard let parentId = category.parentId else { return true }
        return !categoryIds.contains(parentId)
    }

    private var parents: [CategoryRecord] {
        categories.filter { !$0.isArchived && isTopLevel($0) }
    }

    private func children(of parent: CategoryRecord) -> [CategoryRecord] {
        categories.filter { !$0.isArchived && $0.parentId == parent.id }
    }

    private var split: CategoryScope.Split {
        CategoryScope.split(categories: categories.filter { !$0.isArchived }.toDomain(), type: type, history: history)
    }

    private func groups(_ ids: [UUID]) -> [CategoryRecord] {
        ids.compactMap { id in parents.first { $0.id == id } }
    }


    var body: some View {
        let split = self.split
        List {
            Section {
                Button {
                    choose(nil)
                } label: {
                    HStack(spacing: 12) {
                        CategoryBadge(category: nil, size: 28)
                        Text("Uncategorized")
                        Spacer()
                        if selection == nil { checkmark }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            ForEach(groups(split.fitting)) { parent in
                groupSection(parent)
            }

            if !split.other.isEmpty {
                if showsOther {
                    ForEach(groups(split.other)) { parent in
                        groupSection(parent)
                    }
                } else {
                    Section {
                        Button {
                            showsOther = true
                        } label: {
                            Label(type == .income ? "Other categories (expense)" : "Other categories",
                                  systemImage: "ellipsis.circle")
                        }
                        .accessibilityIdentifier("categoryPicker.showOther")
                    }
                }
            }
        }
        .onAppear {
            // The selection is in a folded group: show it unfolded so the checkmark is visible.
            if CategoryScope.unfoldsOther(selection: selection, split: split,
                                          categories: categories.filter { !$0.isArchived }.toDomain()) {
                showsOther = true
            }
        }
        .navigationTitle("Category")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func groupSection(_ parent: CategoryRecord) -> some View {
        Section {
            row(parent, isChild: false)
            ForEach(children(of: parent)) { child in
                row(child, isChild: true)
            }
        }
    }

    private var checkmark: some View {
        Image(systemName: "checkmark")
            .foregroundStyle(.tint)
            .accessibilityLabel("Selected")
    }

    @ViewBuilder
    private func row(_ category: CategoryRecord, isChild: Bool) -> some View {
        Button {
            choose(category.id)
        } label: {
            HStack(spacing: 12) {
                CategoryIcon(category: category, size: isChild ? 28 : 34)
                Text(category.name)
                    .font(isChild ? .body : .headline)
                Spacer()
                if selection == category.id { checkmark }
            }
            .padding(.leading, isChild ? 24 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == category.id ? .isSelected : [])
    }

    private func choose(_ id: UUID?) {
        selection = id
        dismiss()
    }
}
