import Foundation
import SwiftData
import FinanceCore

/// Glue between the Recurring screen and `FinanceCore.RecurringDetector` (all detection logic lives
/// there). Dismissed suggestion ids are kept in UserDefaults as a JSON-encoded `[String]` — no
/// schema change. Not actor-isolated, like the services.
enum RecurringSuggestions {
    /// `@AppStorage` key holding the JSON-encoded dismissed ids.
    static let dismissedKey = "dismissedRecurringSuggestionIds"

    static func decodeDismissed(_ json: String) -> Set<String> {
        guard let data = json.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }

    static func encodeDismissed(_ ids: Set<String>) -> String {
        guard let data = try? JSONEncoder().encode(ids.sorted()),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    /// Current suggestions minus the dismissed ones, best first.
    static func find(context: ModelContext, dismissed: Set<String>, now: Date = .now) -> [RecurringSuggestion] {
        let transactions = ((try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []).toDomain()
        let rules = ((try? context.fetch(FetchDescriptor<RecurringRuleRecord>())) ?? []).compactMap { $0.toDomain() }
        return RecurringDetector.detect(
            transactions: transactions,
            existingRules: rules,
            asOf: now,
            calendar: RecurringProcessor.calendar
        )
        .filter { !dismissed.contains($0.id) }
    }

    /// Inserts a rule built by FinanceCore (`makeRule` starts at the next expected date, so nothing
    /// in the past is back-filled). A suggestion found on a sample account becomes a sample rule so
    /// "Clear sample data" removes it too.
    static func accept(_ suggestion: RecurringSuggestion, mode: RecurrenceMode, context: ModelContext) throws {
        let rule = suggestion.makeRule(mode: mode, calendar: RecurringProcessor.calendar)
        let record = try RecurringRuleRecord(rule)
        let accounts = (try? context.fetch(FetchDescriptor<AccountRecord>())) ?? []
        if accounts.first(where: { $0.id == suggestion.accountId })?.isSample == true {
            record.isSample = true
        }
        context.insert(record)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Short, honest hint for the row ("Very likely", "Likely", "Possible").
    static func confidenceLabel(_ confidence: Double) -> String {
        if confidence >= 0.85 { return "Very likely" }
        if confidence >= 0.65 { return "Likely" }
        return "Possible"
    }
}
