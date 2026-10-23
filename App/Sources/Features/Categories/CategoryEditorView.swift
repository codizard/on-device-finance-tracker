import SwiftUI
import SwiftData
import FinanceCore

/// Add / edit a category: name, optional parent (two levels max), SF Symbol and color from a
/// curated set. Presented as a sheet, so it owns its NavigationStack.
struct CategoryEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]

    /// nil = create a new category.
    let category: CategoryRecord?

    @State private var name: String
    @State private var parentId: UUID?
    @State private var symbolName: String
    @State private var colorHex: String

    init(category: CategoryRecord?, initialParentId: UUID?) {
        self.category = category
        _name = State(initialValue: category?.name ?? "")
        _parentId = State(initialValue: initialParentId)
        _symbolName = State(initialValue: category?.symbolName ?? "tag.fill")
        _colorHex = State(initialValue: category?.colorHex ?? "#007AFF")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A category that already has children must stay top-level (exactly two levels).
    private var hasChildren: Bool {
        guard let category else { return false }
        return categories.contains { $0.parentId == category.id }
    }

    /// Valid parents: active top-level categories other than this one, plus the current parent even
    /// if archived (otherwise the Picker's selection has no matching tag and shows blank).
    private var parentOptions: [CategoryRecord] {
        let ids = Set(categories.map(\.id))
        return categories.filter { candidate in
            guard candidate.id != category?.id else { return false }
            guard !candidate.isArchived || candidate.id == category?.parentId else { return false }
            guard let candidateParent = candidate.parentId else { return true }
            return !ids.contains(candidateParent) // dangling parent id => effectively top-level
        }
    }

    private let gridColumns = [GridItem(.adaptive(minimum: 44), spacing: 12)]

    var body: some View {
        if let category, category.isGone {
            // Wiped by restore / erase while the sheet was open: leave instead of reading it.
            Color.clear.onAppear { dismiss() }
        } else {
            form
        }
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        CategoryIcon(symbolName: symbolName, colorHex: colorHex, size: 44)
                        TextField("Name", text: $name)
                            .textInputAutocapitalization(.words)
                            .font(.title3)
                    }
                }

                Section {
                    Picker("Parent", selection: $parentId) {
                        Text("None (top level)").tag(UUID?.none)
                        ForEach(parentOptions) { parent in
                            Text(parent.name).tag(Optional(parent.id))
                        }
                    }
                    .disabled(hasChildren)
                } footer: {
                    if hasChildren {
                        Text("This category has subcategories, so it stays top level.")
                    }
                }

                Section("Icon") {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(CuratedStyles.symbols, id: \.self) { symbol in
                            Button {
                                symbolName = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    // On the stored colour: white or black, whichever is readable.
                                    .foregroundStyle(symbol == symbolName
                                                     ? Color(financeHex: CategoryColorContrast.glyphHex(onFill: colorHex))
                                                     : Color.primary)
                                    .background(
                                        Circle().fill(symbol == symbolName
                                                      ? Color(financeHex: colorHex)
                                                      : Color(uiColor: .secondarySystemFill))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(CuratedStyles.spokenName(forSymbol: symbol))
                            .accessibilityAddTraits(symbol == symbolName ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Color") {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(CuratedStyles.colors, id: \.self) { hex in
                            Button {
                                colorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(financeHex: hex))
                                    .frame(width: 36, height: 36)
                                    .overlay {
                                        if hex == colorHex {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                                .foregroundStyle(Color(financeHex: CategoryColorContrast.glyphHex(onFill: hex)))
                                        }
                                    }
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(CuratedStyles.spokenName(forColor: hex))
                            .accessibilityAddTraits(hex == colorHex ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(category == nil ? "New Category" : "Edit Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func save() {
        if let category, category.isGone {
            dismiss()
            return
        }
        // Enforce two levels even if state got out of sync (e.g. children added meanwhile).
        let resolvedParent: UUID? = hasChildren ? nil : parentId
        if let category {
            if category.parentId != resolvedParent {
                category.sortOrder = nextSortOrder(forParent: resolvedParent)
            }
            category.name = trimmedName
            category.parentId = resolvedParent
            category.symbolName = symbolName
            category.colorHex = colorHex
        } else {
            modelContext.insert(CategoryRecord(
                name: trimmedName,
                parentId: resolvedParent,
                symbolName: symbolName,
                colorHex: colorHex,
                sortOrder: nextSortOrder(forParent: resolvedParent)
            ))
        }
        try? modelContext.save()
        dismiss()
    }

    /// New / moved categories go to the end of their sibling group.
    private func nextSortOrder(forParent parent: UUID?) -> Int {
        let siblings = categories.filter { $0.parentId == parent && $0.id != category?.id }
        return (siblings.map(\.sortOrder).max() ?? -1) + 1
    }
}

#Preview {
    CategoryEditorView(category: nil, initialParentId: nil)
        .modelContainer(PersistenceController.preview)
}
