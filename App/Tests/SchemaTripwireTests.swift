import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Guardrail GR-2 (docs/GUARDRAILS.md): any change to the stored SwiftData schema fails here until
/// it is reviewed for data safety. The approved schema is `App/MigrationFixtures/schema.txt`.
///
/// When this fails because you changed a model on purpose:
/// 1. Make the change migration-safe: new properties need a default (or be optional); never rename
///    or remove a stored property, never change its type (add a new one and copy, instead).
/// 2. Keep `MigrationGuardrailTests` green: every released store must still open with every record.
/// 3. Bump `PersistenceController.storeGeneration` by one AND the `# storeGeneration:` header of
///    `schema.txt` to the same number (Guardrail GR-13: builds older than the new generation then
///    refuse the store instead of silently dropping the new tables/columns).
/// 4. Replace the property lines of `schema.txt` with the "Current schema" printed in the failure
///    (keep the `#` header lines), and say in the commit message which properties changed. Changes
///    to `App/MigrationFixtures/` need the Guardrails PM.
final class SchemaTripwireTests: XCTestCase {
    private static let fixturesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../MigrationFixtures").standardizedFileURL

    /// "Entity.property: Type [optional] [unique] | options=… default=…" per line, sorted. Covers
    /// every stored property, its options (external storage, transformable, originalName, …) and its
    /// schema default. The part before " | " is the identity checked against released schemas.
    static func describeCurrentSchema() -> String {
        let schema = Schema(PersistenceController.modelTypes)
        var lines: [String] = []
        for entity in schema.entities {
            for attribute in entity.attributes {
                let optional = attribute.isOptional ? " optional" : ""
                let unique = attribute.isUnique ? " unique" : ""
                let options = attribute.options.map { "\($0)" }.sorted().joined(separator: ",")
                // Date()/UUID() defaults differ on every run: recorded as "dynamic"; literal defaults
                // (false, "me", 0) exactly — changing one changes what old rows mean.
                let defaultValue: String
                switch attribute.defaultValue {
                case nil: defaultValue = "none"
                case is Date, is UUID: defaultValue = "dynamic"
                case let value?: defaultValue = "\(value)"
                }
                lines.append("\(entity.name).\(attribute.name): \(attribute.valueType)\(optional)\(unique)"
                             + " | options=[\(options)] default=\(defaultValue)")
            }
            for relationship in entity.relationships {
                lines.append("\(entity.name).\(relationship.name): relationship → \(relationship.destination)")
            }
        }
        // ACC-GR-9 (N6, from A2): the raw values of every stored enum and of the valuation sources are
        // part of the approved schema. The columns are `String`s, so a new raw value never moved a
        // property line — a new case (or a renamed / removed one) now fails here too, until it is
        // reviewed and the store generation is bumped.
        for (name, raws) in storedRawValues {
            lines.append("Enum \(name): \(raws.joined(separator: ","))")
        }
        return lines.sorted().joined(separator: "\n") + "\n"
    }

    /// Every stored enum's raw values, in declaration order, and every valuation source this build
    /// writes (`Valuation.knownSources`; the `balance` prefix = the balance family, A2).
    static var storedRawValues: [(String, [String])] {
        [("AccountOwner", AccountOwner.allCases.map(\.rawValue)),
         ("AccountType", AccountType.allCases.map(\.rawValue)),
         ("FrequencyUnit", FrequencyUnit.allCases.map(\.rawValue)),
         ("HoldingKind", HoldingKind.allCases.map(\.rawValue)),
         ("InvestmentKind", InvestmentKind.allCases.map(\.rawValue)),
         ("LoanKind", LoanKind.allCases.map(\.rawValue)),
         ("PropertyKind", PropertyKind.allCases.map(\.rawValue)),
         ("RecurrenceMode", RecurrenceMode.allCases.map(\.rawValue)),
         ("TransactionType", TransactionType.allCases.map(\.rawValue)),
         ("ValuationSource", Valuation.knownSources)]
    }

    func testStoredSchemaIsTheApprovedOne() throws {
        let approvedURL = Self.fixturesRoot.appendingPathComponent("schema.txt")
        let approved = (try? String(contentsOf: approvedURL, encoding: .utf8)) ?? ""
        let current = Self.describeCurrentSchema()
        let approvedLines = approved.split(separator: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n") + "\n"
        if approvedLines != current {
            let a = Set(approvedLines.split(separator: "\n")), c = Set(current.split(separator: "\n"))
            XCTFail("""
                STORED SCHEMA CHANGED (Guardrail GR-2). Review it for data safety before shipping — see
                the comment on SchemaTripwireTests and docs/GUARDRAILS.md.
                BUMP THE STORE GENERATION (GR-13): PersistenceController.storeGeneration is \(PersistenceController.storeGeneration);
                set it to \(PersistenceController.storeGeneration + 1) AND the "# storeGeneration:" header of schema.txt to the same
                number, so older builds refuse this store instead of dropping its new data.
                Added:   \(c.subtracting(a).sorted())
                Removed: \(a.subtracting(c).sorted())
                Current schema (to put in App/MigrationFixtures/schema.txt once reviewed):
                \(current)
                """)
        }
    }

    /// The generation number in `schema.txt`'s header line, nil when the line is missing or not a number.
    static func storeGenerationHeader(in text: String) -> Int? {
        let prefix = "# storeGeneration:"
        let lines = text.split(separator: "\n").filter { $0.hasPrefix(prefix) }
        guard lines.count == 1 else { return nil }
        return Int(lines[0].dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
    }

    /// GR-13: the approved schema names the store generation this build writes, so a schema change
    /// (which must rewrite schema.txt, above) can't ship without deciding the generation, and the
    /// constant can't change without the approved schema saying so.
    func testStoreGenerationMatchesTheApprovedSchema() throws {
        let approved = try String(contentsOf: Self.fixturesRoot.appendingPathComponent("schema.txt"), encoding: .utf8)
        let header = Self.storeGenerationHeader(in: approved)
        XCTAssertNotNil(header, "App/MigrationFixtures/schema.txt needs exactly one line \"# storeGeneration: <n>\" (GR-13)")
        XCTAssertEqual(header, PersistenceController.storeGeneration, """
            STORE GENERATION MISMATCH (Guardrail GR-13): schema.txt says \(header.map(String.init) ?? "nothing"), \
            PersistenceController.storeGeneration is \(PersistenceController.storeGeneration). Bump both together with \
            every stored-schema change (never lower either).
            """)
    }

    /// Every released fixture listed in the migration test exists on disk (and vice versa).
    func testEveryFixtureFolderIsTested() throws {
        var isDirectory: ObjCBool = false
        let folders = try FileManager.default.contentsOfDirectory(atPath: Self.fixturesRoot.path).filter {
            FileManager.default.fileExists(atPath: Self.fixturesRoot.appendingPathComponent($0).path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }.sorted()
        XCTAssertEqual(folders, MigrationGuardrailTests.versions.sorted(),
                       "MigrationGuardrailTests.versions must list every App/MigrationFixtures/v* folder")
    }

    /// No stored property may be removed or retyped since any released fixture: everything each
    /// release stored (v0.2, v0.3 owners and partner name, …) is still in the schema with the same type.
    func testNothingReleasedWasRemoved() throws {
        // Identity part only (released fixtures record "Entity.property: Type [optional]").
        let current = Set(Self.describeCurrentSchema().split(separator: "\n").map { $0.components(separatedBy: " | ")[0] })
        for version in MigrationGuardrailTests.versions {
            let released = try String(contentsOf: Self.fixturesRoot.appendingPathComponent("\(version)/schema.txt"), encoding: .utf8)
            let lines = released.split(separator: "\n").filter { !$0.hasPrefix("#") }
            XCTAssertGreaterThan(lines.count, 40, "\(version)/schema.txt lists the stored properties")
            for line in lines {
                if line.hasPrefix("Enum ") {
                    // A released raw value is never removed or renamed (appending a case is allowed;
                    // the approved schema's own tripwire still asks for the generation bump).
                    let parts = line.dropFirst("Enum ".count).components(separatedBy: ": ")
                    let now = Self.storedRawValues.first { $0.0 == parts[0] }?.1 ?? []
                    for raw in parts.count > 1 ? parts[1].components(separatedBy: ",") : [] {
                        XCTAssertTrue(now.contains(raw), "\(version): released raw value \(parts[0]).\(raw) removed or renamed")
                    }
                    continue
                }
                XCTAssertTrue(current.contains(String(line)), "\(version): released stored property removed or changed: \(line)")
            }
        }
    }
}
