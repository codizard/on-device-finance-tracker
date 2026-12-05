import SwiftUI
import SwiftData
import UIKit
import FinanceCore

/// What the screens show of the automatic backup, and the one place runs are started from: the
/// Scene's `onChange(of: scenePhase)` (`.active` after the recurring processor, `.background` inside
/// a background task — D-1, AB-5), Settings' "Back up now", and the first backup after a folder is
/// chosen. Runs go to a utility-priority background thread (AB-17); this object only publishes.
/// UIKit's background-task calls, injectable so a test can drive expiration (S-B1).
protocol AutoBackupBackgroundTasks {
    func begin(_ expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ task: UIBackgroundTaskIdentifier)
    var remaining: TimeInterval { get }
}

struct LiveBackgroundTasks: AutoBackupBackgroundTasks {
    func begin(_ expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: "AutoBackup", expirationHandler: expiration)
    }
    func end(_ task: UIBackgroundTaskIdentifier) { UIApplication.shared.endBackgroundTask(task) }
    var remaining: TimeInterval { UIApplication.shared.backgroundTimeRemaining }
}

@MainActor
final class AutoBackupModel: ObservableObject {
    static let shared = AutoBackupModel()

    @Published private(set) var enabled = false
    @Published private(set) var status: AutoBackupStatus?
    /// `autoBackupStatus` was written by a newer build: nothing runs, nothing is rewritten.
    @Published private(set) var newerSettings = false
    @Published private(set) var hasBookmark = false
    @Published private(set) var running = false
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    /// The last "Back up now" / first backup result line (AB-12).
    @Published var resultLine: String?
    /// The last run's result (tests).
    private(set) var lastResult: AutoBackupService.RunResult?
    /// AB2: the before-restore / before-erase backup is being written.
    @Published private(set) var savingBeforeChange = false
    /// AB2 "Show backups (N)": the chosen folder's backups, newest first (nil = not read yet / no folder).
    @Published private(set) var backups: [AutoBackupListEntry]?
    /// The backups list's alert (a restore's result survives the screens being rebuilt).
    @Published var listAlert: AlertMessage?
    /// A restore's result, shown when the Restore preview has been dismissed.
    var listAlertAfterSheet: AlertMessage?

    var env = AutoBackupService.Environment()
    var backgroundTasks: AutoBackupBackgroundTasks = LiveBackgroundTasks()
    private var cancellation: AutoBackupCancellation?
    /// Run when the current run ends (end a background task; the first backup of a folder chosen
    /// while a cancelled run was finishing).
    private var afterRun: [() -> Void] = []
    #if DEBUG
    /// `-UITestAutoBackupOutcome`: a fixed state for screenshots — no automatic runs.
    private var scenario: String?
    #endif

    /// A model for tests: its own environment, no UI-test scenario.
    init(env: AutoBackupService.Environment, backgroundTasks: AutoBackupBackgroundTasks) {
        self.env = env
        self.backgroundTasks = backgroundTasks
        reload()
    }

    private init() {
        #if DEBUG
        if LaunchOptions.inMemoryStore { env.settings.resetForUITests() }
        scenario = LaunchOptions.autoBackupOutcome
        if let scenario { applyScenario(scenario) }
        #endif
        reload()
    }

    func reload() {
        let settings = env.settings
        enabled = settings.enabled
        hasBookmark = settings.bookmark != nil
        switch settings.status {
        case let .readable(value)?: status = value; newerSettings = false
        case .newerVersion?: status = nil; newerSettings = true
        case .unreadable?, nil: status = nil; newerSettings = false
        }
    }

    var text: AutoBackupText { AutoBackupText(now: env.now(), timeZone: env.timeZone) }

    var location: AutoBackupLocation? { status?.folder?.location.flatMap(AutoBackupLocation.init(rawValue:)) }

    var showsDashboardLine: Bool {
        guard !newerSettings else { return false }
        return AutoBackupRules.showsDashboardLine(enabled: enabled, status: status, now: env.now())
            || AutoBackupRules.notUploaded(status: status, now: env.now(), days: AutoBackupRules.quietDays)
    }

    var dashboardLine: String? {
        guard showsDashboardLine, let status else { return nil }
        if AutoBackupRules.showsDashboardLine(enabled: enabled, status: status, now: env.now()) { return text.dashboardLine(status) }
        return AutoBackupText.dashboardUploadLine
    }

    // MARK: Triggers (D-1)

    private var automaticRunsAllowed: Bool {
        #if DEBUG
        if scenario != nil { return false }
        #endif
        return true
    }

    private func isDue(_ container: ModelContainer?) -> Bool {
        reload()
        ProtectedData.refresh()
        guard container != nil, !newerSettings, automaticRunsAllowed else { return false }
        return AutoBackupRules.isDue(enabled: enabled, storeOpened: true, gateHeld: env.gate.isHeld,
                                     protectedDataAvailable: ProtectedData.isAvailable, running: running,
                                     status: status, now: env.now(), timeZone: env.timeZone)
    }

    /// `.active`, after the recurring processor: catch up when due.
    func sceneBecameActive(container: ModelContainer?) {
        guard let container, isDue(container) else { return }
        start(container: container, reason: .daily, announce: false)
    }

    /// `.background`: a run already going gets a background task so it can finish (its expiration
    /// cancels it — never counted good — and its end ends the task, S-B1). Otherwise, when due, a run
    /// starts inside a background task if the estimate fits the time iOS gave (N2); else it is left
    /// for the next `.active`.
    func sceneEnteredBackground(container: ModelContainer?) {
        if running, let current = cancellation {
            let end = beginBackgroundTask { current.cancel(.expired) }
            afterRun.append(end)
            return
        }
        guard let container, isDue(container) else { return }
        let cancellation = AutoBackupCancellation()
        let end = beginBackgroundTask { cancellation.cancel(.expired) }
        // While still foreground iOS reports no limit; it grants ≈ 30 s once in the background.
        let remaining = min(backgroundTasks.remaining, 30)
        let bytes = status?.lastGood?.sizeBytes ?? 50_000_000
        guard AutoBackupRules.fitsInBackground(bytes: bytes, throughput: status?.throughputBytesPerSecond, remaining: remaining)
        else { end(); return }
        start(container: container, reason: .daily, announce: false, cancellation: cancellation, completion: end)
    }

    /// Begins a background task; the returned closure ends it (once). Expiration runs `onExpire`
    /// first, then ends it too.
    private func beginBackgroundTask(onExpire: @escaping () -> Void) -> () -> Void {
        var task = UIBackgroundTaskIdentifier.invalid
        var ended = false
        let tasks = backgroundTasks
        let end = {
            guard !ended, task != .invalid else { return }
            ended = true
            tasks.end(task)
        }
        task = tasks.begin {
            onExpire()
            end()
        }
        return end
    }

    /// Settings → Back up now: ignores the due rule (AB-12).
    func backUpNow(container: ModelContainer) {
        guard !running, !newerSettings else { return }
        start(container: container, reason: .manual, announce: true)
    }

    private func start(container: ModelContainer, reason: AutoBackupReason, announce: Bool,
                       cancellation: AutoBackupCancellation = AutoBackupCancellation(), completion: (() -> Void)? = nil) {
        guard !running else {
            if let completion { afterRun.append(completion) }
            return
        }
        ProtectedData.refresh()
        running = true
        progress = (0, 0)
        if announce { resultLine = nil }
        self.cancellation = cancellation
        if let completion { afterRun.append(completion) }
        let env = self.env
        Task.detached(priority: .utility) { [weak self] in
            let result = AutoBackupService.run(container: container, reason: reason, env: env, cancellation: cancellation) { done, total in
                Task { @MainActor in self?.progress = (done, total) }
            }
            await MainActor.run {
                guard let model = self else { return }
                model.running = false
                model.cancellation = nil
                model.reload()
                if announce || result.outcome == .success {
                    var line = Self.resultLine(result)
                    if line != nil, result.outcome?.isGood == true, SampleDataService.hasSampleData(context: container.mainContext) {
                        line! += " " + AutoBackupText.sampleDataNotBackedUp
                    }
                    model.resultLine = line
                    if let line, announce { UIAccessibility.post(notification: .announcement, argument: line) }
                }
                model.lastResult = result
                let pending = model.afterRun
                model.afterRun = []
                pending.forEach { $0() }
            }
        }
    }

    nonisolated static func resultLine(_ result: AutoBackupService.RunResult) -> String? {
        switch result.outcome {
        case .success?, .upToDate?: return AutoBackupText.backedUp(transactions: result.transactions, receipts: result.receipts)
        case nil: return result.newerSettings ? AutoBackupText.newerSettings : "A data change is in progress. Try again in a moment."
        default:
            #if DEBUG
            if let detail = result.detail { return "Debug: \(detail)" }
            #endif
            return nil   // the Last backup row says what happened
        }
    }

    // MARK: Before a Restore / an Erase (AB2: B8, N7, AB-24, AB-GR-14)

    enum BeforeChangeOutcome: Equatable {
        /// The pinned backup was written and verified; the change ran under the same gate hold.
        case saved(folderName: String)
        /// It couldn't be written; nothing changed. The text says why (for "Restore anyway?").
        case failed(reason: String)
        /// Automatic backup isn't set up (off, no folder, a newer build's settings): the change ran
        /// at once (the confirmation offered "Back up everything… first" instead).
        case notProtected
    }

    /// Automatic backup is on with a chosen folder: a Restore / an Erase writes a pinned backup first.
    var protectsChanges: Bool { enabled && !newerSettings && hasBookmark && status?.folder != nil }

    /// B8 / N7: holds the data-operation gate (a running backup is cancelled, none starts), writes the
    /// pinned `beforeRestore` / `beforeErase` backup UNDER that hold — always, even when nothing changed
    /// — and only when it is verified runs `change` with the same hold (Restore / Erase keep it held:
    /// nothing can start between the backup and the replace). On failure nothing changes; the caller
    /// asks "Restore anyway?" (Cancel default) and runs the change without a hold if the user insists.
    func protect(_ reason: AutoBackupReason, container: ModelContainer,
                 change: @escaping (DataOperationGate.Hold?) -> Void) async -> BeforeChangeOutcome {
        reload()
        guard protectsChanges else {
            change(nil)
            return .notProtected
        }
        let hold = env.gate.begin()
        defer { hold.end() }
        savingBeforeChange = true
        let outcome = await backUpBeforeChange(reason, container: container, hold: hold)
        savingBeforeChange = false
        reload()
        if case .saved = outcome { change(hold) }
        return outcome
    }

    /// The pinned backup alone, under `hold` (off the main thread).
    func backUpBeforeChange(_ reason: AutoBackupReason, container: ModelContainer,
                            hold: DataOperationGate.Hold) async -> BeforeChangeOutcome {
        #if DEBUG
        if LaunchOptions.autoBackupFailBeforeChange {
            return .failed(reason: AutoBackupText.beforeChangeReason(.folderUnreachable))
        }
        #endif
        let env = self.env
        ProtectedData.refresh()
        let result = await Task.detached(priority: .userInitiated) {
            AutoBackupService.run(container: container, reason: reason, env: env, hold: hold)
        }.value
        lastResult = result
        if result.outcome == .success, let name = result.folderName { return .saved(folderName: name) }
        if result.newerSettings { return .failed(reason: AutoBackupText.newerSettings) }
        return .failed(reason: AutoBackupText.beforeChangeReason(result.outcome))
    }

    // MARK: Show backups (AB2: AB-25, AB-26) — reads only

    /// Reads the chosen folder's list again (off the main thread). Writes nothing.
    func refreshBackups() {
        guard enabled, !newerSettings else { backups = nil; return }
        let env = self.env
        Task.detached(priority: .utility) {
            let list = AutoBackupListing.list(env: env)
            await MainActor.run { [weak self] in self?.backups = list }
        }
    }

    // MARK: Folder (AB-2, AB-4)

    /// After a pick (or the DEBUG hook): bookmark, on, and the first backup at once.
    func choose(folder url: URL, container: ModelContainer) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            try AutoBackupService.choose(folder: url, env: env)
            AutoBackupService.setEnabled(true, env: env)
        } catch {
            resultLine = "Couldn't use that folder: \(error.localizedDescription)"
        }
        reload()
        guard enabled else { return }
        // A run still finishing (e.g. the one just cancelled by turning off): the first backup of the
        // new folder starts when it has ended (G-N1). The status merge keeps the new folder either way.
        if running {
            afterRun.append { [weak self] in self?.start(container: container, reason: .daily, announce: true) }
        } else {
            start(container: container, reason: .daily, announce: true)
        }
    }

    /// On again with the remembered folder (after the confirmation).
    func reuseFolder(container: ModelContainer) {
        AutoBackupService.setEnabled(true, env: env)
        reload()
        if running {
            afterRun.append { [weak self] in self?.start(container: container, reason: .daily, announce: true) }
        } else {
            start(container: container, reason: .daily, announce: true)
        }
    }

    /// Off: nothing is deleted or moved; the folder is remembered (AB-15).
    func turnOff() {
        cancellation?.cancel(.user)
        AutoBackupService.setEnabled(false, env: env)
        reload()
    }

    func refreshUpload() {
        guard automaticRunsAllowed, enabled, !newerSettings, !running else { return }
        let env = self.env
        Task.detached(priority: .utility) {
            AutoBackupService.refreshUpload(env: env)
            await MainActor.run { [weak self] in self?.reload() }
        }
    }

    /// The newer backup's folder for the Restore preview, with the chosen folder's access held until
    /// `stop` (the preview stages photos from it later).
    func newerBackupFolder() -> (url: URL, stop: () -> Void)? {
        guard let status, let newer = status.newerBackup,
              let folder = AutoBackupService.resolveFolder(env: env, status: status) else { return nil }
        return (folder.url.appendingPathComponent(newer.folderName, isDirectory: true), folder.stop)
    }

    /// B4: each unreadable receipt by its transaction's date and payee.
    func unreadableReceipts(context: ModelContext) -> [(date: Date, payee: String)] {
        guard let names = status?.lastGood?.unreadable, !names.isEmpty else { return [] }
        let wanted = Set(names)
        let rows = ((try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []).filter { $0.receiptFileName.map(wanted.contains) ?? false }
        let found = rows.sorted { $0.date < $1.date }.map { (date: $0.date, payee: $0.merchant) }
        let missing = names.count - Set(rows.compactMap(\.receiptFileName)).count
        return found + Array(repeating: (date: status?.lastGood?.at ?? env.now(), payee: "a transaction since deleted"), count: max(0, missing))
    }

    #if DEBUG
    /// `-UITestAutoBackupOutcome <name>` (UI tests, in-memory runs only): a state for screenshots,
    /// written into the throwaway defaults suite with the `-UITestAutoBackupFolder` folder chosen.
    private func applyScenario(_ name: String) {
        guard LaunchOptions.inMemoryStore, let folderURL = LaunchOptions.autoBackupFolder else { return }
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let settings = env.settings
        let now = env.now()
        if name == "newerSettings" {
            settings.writeRawStatusForUITests(Data(#"{"version":2}"#.utf8))
            return
        }
        guard var status = try? AutoBackupService.choose(folder: folderURL, env: env) else { return }
        AutoBackupService.setEnabled(true, env: env)
        let folderId = status.folder?.choiceId ?? ""
        // Anchored inside the day, so "today" / "yesterday" never depend on the time of day (S-N6):
        // today = max(start of today + 1 min, now − 10 min); n days ago = noon that day.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = env.timeZone
        func day(_ n: Int) -> Date {
            let today = calendar.startOfDay(for: now)
            if n == 0 { return max(today.addingTimeInterval(60), now.addingTimeInterval(-600)) }
            return calendar.date(byAdding: .day, value: -n, to: today)!.addingTimeInterval(12 * 3600)
        }
        func good(daysAgo: Int, unreadable: [String] = []) -> AutoBackupStatus.Good {
            .init(at: day(daysAgo), folderName: "FinanceTrackerBackup-2026-01-01-0914-a1b2",
                  folderId: folderId, sequence: 3, runId: "R", contentHash: "h", sizeBytes: 1_000_000, transactions: 1204,
                  receipts: 37, unreadable: unreadable)
        }
        status.enabledAt = now.addingTimeInterval(-30 * 86_400)
        switch name {
        case "success", "uploaded", "waitingToUpload", "notUploaded":
            let days = name == "notUploaded" ? 3 : 0
            status.lastGood = good(daysAgo: days)
            status.lastAttempt = .init(at: day(days), outcome: .success)
            let state: AutoBackupUploadState = name == "uploaded" ? .uploaded : name == "success" ? .unknown : .waiting
            status.upload = .init(state: state, checkedAt: now, folderName: status.lastGood!.folderName)
        case "upToDate":
            status.lastGood = good(daysAgo: 4)
            status.lastAttempt = .init(at: now, outcome: .upToDate)
        case "folderUnreachable", "verifyFailed", "interrupted":
            status.lastGood = good(daysAgo: 1)
            status.lastAttempt = .init(at: now, outcome: AutoBackupOutcome(rawValue: name)!)
        case "noSpace":
            status.lastGood = good(daysAgo: 1)
            status.lastAttempt = .init(at: now, outcome: .noSpace, neededBytes: 340_000_000, floorBytes: 1_000_000_000)
        case "stale":
            status.lastGood = good(daysAgo: 4)
            status.lastAttempt = .init(at: now, outcome: .interrupted)
        case "newerBackup":
            status.lastGood = good(daysAgo: 2)
            status.lastAttempt = .init(at: now, outcome: .success)
            status.newerBackup = .init(folderName: "FinanceTrackerBackup-2026-01-02-0700-ffff", createdAt: day(1))
        case "unreadable":
            status.lastGood = good(daysAgo: 0, unreadable: [LaunchOptions.autoBackupUnreadableReceipt])
            status.lastAttempt = .init(at: now, outcome: .success)
        case "running":
            status.lastGood = good(daysAgo: 1)
            status.lastAttempt = .init(at: day(1), outcome: .success)
            running = true
            progress = (120, 412)
        default:
            break
        }
        settings.update { $0 = status }
    }
    #endif
}

/// The Dashboard line's destination (pushes Settings in the Dashboard's stack).
enum AutoBackupRoute: Hashable {
    case settings
}

/// Settings' "Show backups (N)" (AB2), registered by SettingsView itself (it is pushed from More and
/// from the Dashboard; one registration per stack).
enum AutoBackupListRoute: Hashable {
    case backups
}
