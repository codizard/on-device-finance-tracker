import Foundation

/// Monthly spending limit for one category. A parent category's budget includes its children's spend.
public struct Budget: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var categoryId: UUID
    public var monthlyLimit: Decimal

    public init(id: UUID = UUID(), categoryId: UUID, monthlyLimit: Decimal) {
        self.id = id
        self.categoryId = categoryId
        self.monthlyLimit = monthlyLimit
    }
}
