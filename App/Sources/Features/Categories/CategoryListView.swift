import SwiftUI
import SwiftData

/// Two-level category list (parent → children). Pushed from MoreView (no own NavigationStack).
/// Categories are archived, never deleted, because transactions and budgets reference them by id.
struct CategoryListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]

    @State private var editor: EditorTarget?
    @State private var showArchived = false

    enum EditorTarget: Identifiable {
        case new(parentId: UUID?)
        case edit(CategoryRecord)

        var id: String {
            switch self {
            case .new(let parentId): return "new-" + (parentId?.uuidString ?? "top")
            case .edit(let category): return category.id.uuidString
            }
        }
    }

    // MARK: Derived lists

    private var categoryIds: Set<UUID> { Set(categories.map(\.id)) }

    /// Top-level = no parent, or a parent id that no longer resolves (treated as top-level).
    private func isTopLevel(_ category: CategoryRecord) -> Bool {
        guard let parentId = category.parentId else { return true }
        return !categoryIds.contains(parentId)
    }

    private var activeParents: [CategoryRecord] {
        categories.filter { !$0.isArchived && isTopLevel($0) }
    }

    private func activeChildren(of parent: CategoryRecord) -> [CategoryRecord] {
        categories.filter { !$0.isArchived && $0.parentId == parent.id }
    }

    private var archived: [CategoryRecord] {
        categories.filter(\.isArchived)
    }

    private func name(of id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first(where: { $0.id == id })?.name
    }

    // MARK: Body

    var body: some View {
        List {
            ForEach(activeParents) { parent in
                Section {
                    row(for: parent, isChild: false)
                    ForEach(activeChildren(of: parent)) { child in
                        row(for: child, isChild: true)
                    }
                }
            }

            if !archived.isEmpty {
                Section {
                    DisclosureGroup("Archived (\(archived.count))", isExpanded: $showArchived) {
                        ForEach(archived) { category in
                            HStack(spacing: 12) {
                                CategoryIcon(category: category, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.name)
                                    if let parentName = name(of: category.parentId) {
                                        Text(parentName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .foregroundStyle(.secondary)
                            .swipeActions(edge: .trailing) {
                                Button {
                                    restore(category)
                                } label: {
                                    Label("Restore", systemImage: "arrow.uturn.backward")
                                }
                                .tint(Theme.infoFill)
                            }
                        }
                    }
                } footer: {
                    Text("Archived categories keep their history but are hidden from pickers.")
                }
            }
        }
        .overlay {
            if categories.isEmpty {
                ContentUnavailableView(
                    "No Categories",
                    systemImage: "square.grid.2x2",
                    description: Text("Add a category to organize your spending.")
                )
            }
        }
        .navigationTitle("Categories")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editor = .new(parentId: nil)
                } label: {
                    Label("Add Category", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editor) { target in
            switch target {
            case .new(let parentId):
                CategoryEditorView(category: nil, initialParentId: parentId)
            case .edit(let category):
                CategoryEditorView(category: category, initialParentId: category.parentId)
            }
        }
    }

    @ViewBuilder
    private func row(for category: CategoryRecord, isChild: Bool) -> some View {
        Button {
            editor = .edit(category)
        } label: {
            HStack(spacing: 12) {
                CategoryIcon(category: category, size: isChild ? 28 : 34)
                Text(category.name)
                    .font(isChild ? .body : .headline)
                Spacer()
            }
            .padding(.leading, isChild ? 24 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button {
                archive(category)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Theme.warningFill)
        }
        .contextMenu {
            if !isChild {
                Button {
                    editor = .new(parentId: category.id)
                } label: {
                    Label("Add Subcategory", systemImage: "plus")
                }
            }
            Button {
                editor = .edit(category)
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button {
                archive(category)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
        }
        .accessibilityHint(isChild ? "Subcategory" : "Category")
    }

    // MARK: Actions

    /// Archiving a parent also archives its children (a child cannot be visible without its parent).
    private func archive(_ category: CategoryRecord) {
        category.isArchived = true
        if isTopLevel(category) {
            for child in categories where child.parentId == category.id {
                child.isArchived = true
            }
        }
        try? modelContext.save()
    }

    /// Restoring a child also restores its parent; restoring a parent does not restore children.
    private func restore(_ category: CategoryRecord) {
        category.isArchived = false
        if let parentId = category.parentId,
           let parent = categories.first(where: { $0.id == parentId }) {
            parent.isArchived = false
        }
        try? modelContext.save()
    }
}

#Preview {
    NavigationStack { CategoryListView() }
        .modelContainer(PersistenceController.preview)
}
