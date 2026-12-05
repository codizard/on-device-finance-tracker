import Foundation
import SwiftData

/// ONE gate for every operation that replaces or rewrites many records at once (AB-16, AB-GR-8):
/// Restore, Erase, every import apply, Undo import, Clear sample data. While one holds the gate an
/// automatic backup never starts, and beginning one cancels a running backup (it ends `interrupted`
/// and is never counted good — no backup mixes data from before and after a restore).
///
/// Thread-safe: data operations begin on the main thread; backups run on a background thread.
final class DataOperationGate: @unchecked Sendable {
    static let shared = DataOperationGate()

    private let lock = NSLock()
    private var holds: Set<UUID> = []
    private var running: [UUID: AutoBackupCancellation] = [:]

    /// A held gate; `end()` releases it (once). Also the operation's token: the before-restore /
    /// before-erase backup runs under the operation's own hold (AB2, N7, AB-GR-14).
    final class Hold {
        let id = UUID()
        private weak var gate: DataOperationGate?
        private var ended = false
        fileprivate init(gate: DataOperationGate) { self.gate = gate }
        func end() {
            guard !ended else { return }
            ended = true
            gate?.release(id)
        }
        deinit { end() }
    }

    /// Begins a data operation: every running backup is cancelled first.
    func begin() -> Hold {
        let hold = Hold(gate: self)
        lock.lock()
        holds.insert(hold.id)
        let toCancel = Array(running.values)
        lock.unlock()
        for cancellation in toCancel { cancellation.cancel(.dataOperation) }
        return hold
    }

    private func release(_ id: UUID) {
        lock.lock()
        holds.remove(id)
        lock.unlock()
    }

    var isHeld: Bool { isHeld(except: nil) }

    /// Held by any operation other than `token`'s.
    func isHeld(except token: Hold?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !holds.subtracting(token.map { [$0.id] } ?? []).isEmpty
    }

    /// Registers a starting backup; false (and nothing registered) while the gate is held — by any
    /// operation other than `token`'s (the before-change backup runs under its operation's hold).
    func register(_ cancellation: AutoBackupCancellation, under token: Hold? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard holds.subtracting(token.map { [$0.id] } ?? []).isEmpty else { return false }
        running[cancellation.id] = cancellation
        return true
    }

    func unregister(_ cancellation: AutoBackupCancellation) {
        lock.lock()
        running[cancellation.id] = nil
        lock.unlock()
    }
}

/// Why a running backup must stop. Set from any thread; the run checks it before every file.
final class AutoBackupCancellation: @unchecked Sendable {
    enum Reason: Equatable { case dataOperation, expired, user }

    let id = UUID()
    private let lock = NSLock()
    private var reason: Reason?

    func cancel(_ reason: Reason) {
        lock.lock()
        if self.reason == nil { self.reason = reason }
        lock.unlock()
    }

    var cancelled: Reason? {
        lock.lock()
        defer { lock.unlock() }
        return reason
    }
}

/// Counts every `ModelContext.didSave` in this process (B2, AB-GR-16): the automatic backup reads it
/// before its snapshot and after the receipts are copied — any save between means the snapshot may
/// not be one consistent state, so the run is discarded and retried.
final class StoreSaveCounter: @unchecked Sendable {
    static let shared = StoreSaveCounter()

    private let lock = NSLock()
    private var count = 0
    private var observer: NSObjectProtocol?

    /// Starts counting (idempotent). The app calls it at launch; tests too.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { [weak self] _ in
            self?.increment()
        }
    }

    private func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
