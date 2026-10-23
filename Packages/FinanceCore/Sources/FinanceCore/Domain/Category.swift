import Foundation

/// Two-level category tree: a category with `parentId == nil` is a parent; otherwise a child.
public struct Category: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var parentId: UUID?
    /// SF Symbol name.
    public var symbolName: String
    public var colorHex: String
    public var isArchived: Bool
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        name: String,
        parentId: UUID? = nil,
        symbolName: String = "tag",
        colorHex: String = "#8E8E93",
        isArchived: Bool = false,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.isArchived = isArchived
        self.sortOrder = sortOrder
    }

    public var isParent: Bool { parentId == nil }
}
