import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Automatic backup AB1, AB-GR-18 / AB-34 / AB-35 (B3): "a backup that can't be restored at real size
/// is no backup". 2,000 receipt photos of 0.7 MB (1.4 GB) back up, verify and restore with the
/// process's resident memory never more than 150 MB above where it started, and every restored photo
/// is byte-identical. Slow (≈ 4 GB written in the test host's temp folder, removed afterwards).
@MainActor
final class AutoBackupScaleTests: XCTestCase {
    static let receiptCount = 2_000
    static let receiptBytes = 700_000
    static let memoryLimit: UInt64 = 150 * 1024 * 1024

    /// Resident memory of this process (`task_info`, MACH_TASK_BASIC_INFO).
    nonisolated static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    /// The highest resident size while `body` runs (sampled every 20 ms on another thread).
    private func peakResident(_ body: () throws -> Void) rethrows -> UInt64 {
        let lock = NSLock()
        var peak = Self.residentBytes()
        var running = true
        let sampler = Thread {
            while true {
                lock.lock()
                let go = running
                lock.unlock()
                guard go else { break }
                let now = Self.residentBytes()
                lock.lock(); peak = max(peak, now); lock.unlock()
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        sampler.start()
        defer { lock.lock(); running = false; lock.unlock() }
        try body()
        lock.lock()
        peak = max(peak, Self.residentBytes())
        let result = peak
        lock.unlock()
        return result
    }

    func testTwoThousandReceiptsBackUpAndRestoreWithinMemory() throws {
        let fx = try AutoBackupFixture()
        defer { fx.cleanUp() }
        let account = Account(name: "Checking", type: .checking)
        fx.context.insert(AccountRecord(account))
        var block = Data((0..<Self.receiptBytes).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        var names: [String] = []
        for i in 0..<Self.receiptCount {
            let name = String(format: "%04d-%@.jpg", i, UUID().uuidString)
            names.append(name)
            block.replaceSubrange(0..<8, with: withUnsafeBytes(of: UInt64(i)) { Data($0) })
            try autoreleasepool { try block.write(to: fx.receipts.appendingPathComponent(name)) }
            fx.context.insert(TransactionRecord(FinanceCore.Transaction(
                date: AutoBackupFixture.start.addingTimeInterval(-Double(i) * 3600), amount: Decimal(i), type: .expense,
                merchant: "M\(i)", accountId: account.id, receipt: ReceiptAttachment(fileName: name, createdAt: AutoBackupFixture.start))))
        }
        try fx.context.save()
        try fx.turnOn()

        // Backup + verify at real size.
        let baseline = Self.residentBytes()
        var outcome: AutoBackupOutcome?
        let backupPeak = peakResident { outcome = fx.run().outcome }
        XCTAssertEqual(outcome, .success)
        print("AB-GR-18 backup+verify: baseline \(baseline >> 20) MB, peak \(backupPeak >> 20) MB (limit +150 MB)")
        XCTAssertLessThanOrEqual(backupPeak, baseline + Self.memoryLimit,
                                 "backup + verify peak \(backupPeak >> 20) MB, baseline \(baseline >> 20) MB")
        XCTAssertEqual(fx.status?.lastGood?.receipts, Self.receiptCount)

        // Restore at real size: the streaming read and file-to-file staging.
        let folder = fx.dest.appendingPathComponent(try XCTUnwrap(fx.status?.lastGood?.folderName))
        let target = try AutoBackupFixture()
        defer { target.cleanUp() }
        let restoreBaseline = Self.residentBytes()
        let restorePeak = try peakResident {
            let package = try BackupService.readBackup(at: folder)
            XCTAssertEqual(package.receiptCount, Self.receiptCount)
            try BackupService.restore(package, context: target.context, receiptsDirectory: target.receipts)
        }
        print("AB-GR-18 restore: baseline \(restoreBaseline >> 20) MB, peak \(restorePeak >> 20) MB (limit +150 MB)")
        XCTAssertLessThanOrEqual(restorePeak, restoreBaseline + Self.memoryLimit,
                                 "restore peak \(restorePeak >> 20) MB, baseline \(restoreBaseline >> 20) MB")
        for name in names {
            try autoreleasepool {
                XCTAssertEqual(try BackupService.sha256(of: target.receipts.appendingPathComponent(name)).0,
                               try BackupService.sha256(of: fx.receipts.appendingPathComponent(name)).0, name)
            }
        }
        XCTAssertEqual(try target.context.fetchCount(FetchDescriptor<TransactionRecord>()), Self.receiptCount)
    }
}
