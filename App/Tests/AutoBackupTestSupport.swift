import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// A destination folder, a receipts folder, a store and a throwaway defaults suite for automatic
/// backup tests (AUTO_BACKUP.md §10: temp folders as destinations). Fixed clock and time zone: no
/// test depends on today's date. Everything lives under one temp folder of the test host, removed
/// by `cleanUp()` (test code only — the app's one delete is `AutoBackupService.removeOwnTempFolder`).
@MainActor
final class AutoBackupFixture {
    static let timeZone = TimeZone(identifier: "America/Los_Angeles")!
    /// 2026-11-03 09:14 Pacific.
    static let start = Date(timeIntervalSince1970: 1_793_726_040)
    static let gb: Int64 = 1_000_000_000

    let root: URL
    let dest: URL
    let receipts: URL
    let suiteName = "AutoBackupTests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let ids: AutoBackupService.MemoryInstallIds
    var clock = AutoBackupFixture.start
    var unlocked = true
    var capacity: (available: Int64, total: Int64)? = (500 * AutoBackupFixture.gb, 1000 * AutoBackupFixture.gb)
    /// Per-volume capacity (overrides `capacity` when set; return nil = "doesn't report").
    var capacityFor: ((URL) -> (available: Int64, total: Int64)?)?
    var upload: (URL) -> AutoBackupRules.UploadReport = { _ in .init(isUploaded: nil, isUploading: nil) }
    var hooks = AutoBackupService.Hooks()
    var gate = DataOperationGate.shared
    let container: ModelContainer
    let storeURL: URL?

    init(onDisk: Bool = false, ids: [String] = [], container existing: ModelContainer? = nil) throws {
        StoreSaveCounter.shared.start()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AutoBackupTests-\(UUID().uuidString)", isDirectory: true)
        dest = root.appendingPathComponent("My Private Tally Backups", isDirectory: true)
        receipts = root.appendingPathComponent("Receipts", isDirectory: true)
        for url in [dest, receipts] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defaults = UserDefaults(suiteName: suiteName)!
        self.ids = AutoBackupService.MemoryInstallIds(ids)
        if let existing {
            container = existing
            storeURL = nil
        } else if onDisk {
            let store = root.appendingPathComponent("Store", isDirectory: true)
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            let url = store.appendingPathComponent("FinanceTracker.store")
            container = try PersistenceController.openUncheckedForTests(storeURL: url)
            storeURL = url
        } else {
            container = try PersistenceController.makeInMemoryContainer()
            storeURL = nil
        }
    }

    var context: ModelContext { container.mainContext }

    var env: AutoBackupService.Environment {
        var env = AutoBackupService.Environment()
        env.defaults = defaults
        env.installIds = ids
        env.now = { [unowned self] in self.clock }
        env.timeZone = Self.timeZone
        env.receiptsDirectory = { [receipts] in receipts }
        env.protectedDataAvailable = { [unowned self] in self.unlocked }
        env.capacity = { [unowned self] url in
            if let capacityFor = self.capacityFor { return capacityFor(url) }
            return self.capacity
        }
        env.uploadReport = { [unowned self] url in self.upload(url) }
        env.locationFacts = { url in .init(isUbiquitous: nil, isShared: nil, volumeIsRemovable: nil, volumeIsLocal: nil, path: url.path) }
        env.appVersion = "test"
        env.gate = gate
        env.hooks = hooks
        return env
    }

    func cleanUp() {
        if root.lastPathComponent.hasPrefix("AutoBackupTests-") { try? FileManager.default.removeItem(at: root) }
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    // MARK: Setup

    /// The destination is chosen and the feature is on.
    func turnOn(_ folder: URL? = nil) throws {
        try AutoBackupService.choose(folder: folder ?? dest, env: env)
        AutoBackupService.setEnabled(true, env: env)
    }

    @discardableResult
    func run(_ reason: AutoBackupReason = .daily, cancellation: AutoBackupCancellation = AutoBackupCancellation()) -> AutoBackupService.RunResult {
        AutoBackupService.run(container: container, reason: reason, env: env, cancellation: cancellation)
    }

    var status: AutoBackupStatus? {
        if case let .readable(s)? = AutoBackupStatus.read(defaults.data(forKey: AutoBackupService.statusKey)) { return s }
        return nil
    }

    func writeReceipt(_ name: String, _ bytes: Data) throws {
        try bytes.write(to: receipts.appendingPathComponent(name))
    }

    /// One of every record type (incl. a settings row, a receipt photo, a dangling-free set), saved.
    /// Returns the receipt file names.
    @discardableResult
    func populate(receiptCount: Int = 2, settingsRow: Bool = true) throws -> [String] {
        let day = { (n: Int) in Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + n * 86_400)) }
        let checking = Account(name: "Checking", type: .checking, openingBalance: Decimal(string: "1234.56")!, createdAt: day(0))
        let brokerage = Account(name: "Brokerage", type: .investment, sortOrder: 1, createdAt: day(0))
        let food = FinanceCore.Category(name: "Food", symbolName: "fork.knife", colorHex: "#FF9500", sortOrder: 0)
        let groceries = FinanceCore.Category(name: "Groceries", parentId: food.id, symbolName: "cart", colorHex: "#34C759", sortOrder: 1)
        context.insert(AccountRecord(checking))
        context.insert(AccountRecord(brokerage))
        context.insert(CategoryRecord(food))
        context.insert(CategoryRecord(groceries))
        let rule = RecurringRule(name: "Rent", amount: 1500, type: .expense, categoryId: food.id, accountId: checking.id,
                                 frequency: .monthly, startDate: day(0), mode: .remind, isActive: true)
        context.insert(try RecurringRuleRecord(rule))
        var names: [String] = []
        for i in 0..<max(receiptCount, 1) {
            let name = "\(UUID().uuidString).jpg"
            let hasReceipt = i < receiptCount
            if hasReceipt {
                names.append(name)
                try writeReceipt(name, Data((0..<(1000 + i * 37)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) }))
            }
            context.insert(TransactionRecord(FinanceCore.Transaction(
                date: day(1 + i), amount: Decimal(string: "87.4\(i % 10)")!, type: .expense, categoryId: groceries.id,
                merchant: "Store \(i)", accountId: checking.id, notes: "n\(i)",
                receipt: hasReceipt ? ReceiptAttachment(fileName: name, createdAt: day(1 + i), ocrText: "TOTAL") : nil,
                tags: ["t"], recurringRuleId: i == 0 ? rule.id : nil, createdAt: day(1 + i), updatedAt: day(2 + i))))
        }
        context.insert(TransactionRecord(FinanceCore.Transaction(date: day(9), amount: 25, type: .transfer, merchant: "Move",
                                                                 accountId: checking.id, toAccountId: brokerage.id,
                                                                 createdAt: day(9), updatedAt: day(9))))
        context.insert(BudgetRecord(Budget(categoryId: food.id, monthlyLimit: 300)))
        let value = Valuation(accountId: brokerage.id, date: day(5), value: Decimal(string: "10500.25")!, createdAt: day(5), updatedAt: day(5))
        context.insert(ValuationRecord(value))
        context.insert(HoldingRecord(Holding(valuationId: value.id, accountId: brokerage.id, symbol: "VTI", name: "Total",
                                             quantityText: "10.5", priceText: "1000.0238", value: Decimal(string: "10500.25")!,
                                             createdAt: day(5))))
        if settingsRow {
            let settings = AppSettingsRecord(currencyCode: "EUR")
            settings.partnerName = "Sam"
            context.insert(settings)
        }
        try context.save()
        return names
    }

    // MARK: Inspection

    /// Every file under `url` (relative path → bytes); folders as "<path>/".
    static func tree(_ url: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: []) else { return out }
        let base = url.standardizedFileURL.path
        for case let item as URL in walker {
            let path = String(item.standardizedFileURL.path.dropFirst(base.count + 1))
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                out[path + "@"] = Data((try? FileManager.default.destinationOfSymbolicLink(atPath: item.path))?.utf8 ?? "".utf8)
            } else if values?.isDirectory == true {
                out[path + "/"] = Data()
            } else {
                out[path] = (try? Data(contentsOf: item)) ?? Data("<unreadable>".utf8)
            }
        }
        return out
    }

    var destTree: [String: Data] { Self.tree(dest) }

    /// Final backup folder names in the destination, sorted.
    var finalFolders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dest.path)) ?? []).filter(AutoBackupNames.isFinalName).sorted()
    }

    var tempFolders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dest.path)) ?? []).filter { $0.hasPrefix(AutoBackupNames.tempPrefix) }.sorted()
    }

    func info(_ folder: String) -> AutoBackupInfo? {
        guard let data = try? Data(contentsOf: dest.appendingPathComponent(folder).appendingPathComponent(AutoBackupNames.infoFileName)),
              case let .readable(info) = AutoBackupInfo.read(data) else { return nil }
        return info
    }

    /// A document with every array in id order and a fixed time: two stores with the same records
    /// encode to the same bytes.
    static func canonical(_ document: BackupDocument) throws -> Data {
        var d = document
        d.exportedAt = Date(timeIntervalSince1970: 0)
        d.accounts.sort { $0.id.uuidString < $1.id.uuidString }
        d.categories.sort { $0.id.uuidString < $1.id.uuidString }
        d.transactions.sort { $0.id.uuidString < $1.id.uuidString }
        d.recurringRules.sort { $0.id.uuidString < $1.id.uuidString }
        d.budgets.sort { $0.id.uuidString < $1.id.uuidString }
        d.valuations.sort { $0.id.uuidString < $1.id.uuidString }
        d.holdings.sort { $0.id.uuidString < $1.id.uuidString }
        return try BackupCodec.encode(d)
    }
}
