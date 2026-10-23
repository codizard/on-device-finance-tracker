import Foundation

/// The household view: everyone, or one person's accounts. A transaction belongs to the person of its
/// account (`Account.owner`); a transfer shows for a person if either side is theirs. Joint accounts
/// appear only under "everyone": they are nobody's alone.
public enum PersonFilter: String, Codable, Hashable, Sendable, CaseIterable {
    case everyone
    case me
    case partner

    /// The accounts in view, or nil for "everyone" (no filtering at all).
    public func accountIds(_ accounts: [Account]) -> Set<UUID>? {
        switch self {
        case .everyone: return nil
        case .me: return Set(accounts.filter { $0.owner == .me }.map(\.id))
        case .partner: return Set(accounts.filter { $0.owner == .partner }.map(\.id))
        }
    }

    /// True if `transaction` is in view for these account ids (`nil` = everyone).
    public static func includes(_ transaction: Transaction, accountIds: Set<UUID>?) -> Bool {
        includes(accountId: transaction.accountId, toAccountId: transaction.toAccountId, accountIds: accountIds)
    }

    /// The same rule for anything with an account and an optional destination (records, recurring
    /// rules): in view if either side is.
    public static func includes(accountId: UUID, toAccountId: UUID?, accountIds: Set<UUID>?) -> Bool {
        guard let accountIds else { return true }
        if accountIds.contains(accountId) { return true }
        if let toAccountId, accountIds.contains(toAccountId) { return true }
        return false
    }

    /// The household has more than one person in it (someone's account is the partner's or joint),
    /// i.e. the filter is worth showing at all.
    public static func isHousehold(_ accounts: [Account]) -> Bool {
        accounts.contains { !$0.isArchived && $0.owner != .me }
    }
}
