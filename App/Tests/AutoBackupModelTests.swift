import XCTest
import SwiftData
import UIKit
import FinanceCore
@testable import FinanceTracker

/// The automatic backup's triggers (`AutoBackupModel`): S-B1 (leaving the app during a run), G-N1
/// (a folder chosen while a cancelled run finishes), S-N7 (sample data line). A fake stands in for
/// UIKit's background tasks; runs go to their real background thread.
@MainActor
final class AutoBackupModelTests: XCTestCase {
    final class FakeTasks: AutoBackupBackgroundTasks {
        var begun = 0
        var ended: [Int] = []
        var expirations: [() -> Void] = []
        var remaining: TimeInterval = 30
        func begin(_ expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
            begun += 1
            expirations.append(expiration)
            return UIBackgroundTaskIdentifier(rawValue: begun)
        }
        func end(_ task: UIBackgroundTaskIdentifier) { ended.append(task.rawValue) }
    }

    private var fx: AutoBackupFixture!
    override func setUpWithError() throws { fx = try AutoBackupFixture() }
    override func tearDownWithError() throws { fx?.cleanUp() }

    /// Holds the run before its first receipt until `release()`.
    private final class Gate: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        let reached = DispatchSemaphore(value: 0)
        var once = false
        func hold(_ path: String) {
            guard path.hasPrefix("receipts/"), !once else { return }
            once = true
            reached.signal()
            _ = semaphore.wait(timeout: .now() + 20)
        }
        func release() { semaphore.signal() }
    }

    private func waitUntilIdle(_ model: AutoBackupModel, timeout: TimeInterval = 30) {
        let idle = expectation(for: NSPredicate { _, _ in !model.running }, evaluatedWith: nil)
        wait(for: [idle], timeout: timeout)
    }

    func testLeavingTheAppDuringARunKeepsItInABackgroundTaskAndExpirationCancelsIt() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        let gate = Gate()
        fx.hooks.beforeFile = { gate.hold($0) }
        let tasks = FakeTasks()
        let model = AutoBackupModel(env: fx.env, backgroundTasks: tasks)
        model.backUpNow(container: fx.container)
        XCTAssertEqual(gate.reached.wait(timeout: .now() + 20), .success)
        XCTAssertTrue(model.running)
        model.sceneEnteredBackground(container: fx.container)
        XCTAssertEqual(tasks.begun, 1, "a run going when the app leaves gets a background task")
        guard let expire = tasks.expirations.first else {
            gate.release()
            waitUntilIdle(model)
            return XCTFail("no background task to expire")
        }
        expire()                            // iOS: time is up
        XCTAssertEqual(tasks.ended, [1], "expiration ends the task")
        gate.release()
        waitUntilIdle(model)
        XCTAssertEqual(model.lastResult?.outcome, .interrupted)
        XCTAssertEqual(model.lastResult?.detail, "cancelled: expired", "the expiration cancelled the run")
        XCTAssertEqual(tasks.ended, [1], "ended once")
        XCTAssertTrue(fx.finalFolders.isEmpty, "never counted good")

        // Without expiration: the run's end ends the task.
        let gate2 = Gate()
        fx.hooks.beforeFile = { gate2.hold($0) }
        model.env = fx.env
        model.backUpNow(container: fx.container)
        XCTAssertEqual(gate2.reached.wait(timeout: .now() + 20), .success)
        model.sceneEnteredBackground(container: fx.container)
        XCTAssertEqual(tasks.begun, 2)
        gate2.release()
        waitUntilIdle(model)
        XCTAssertEqual(model.lastResult?.outcome, .success)
        XCTAssertEqual(tasks.ended, [1, 2], "the run's completion ended the second task")
    }

    /// G-N1: turned off (the run is cancelled) and on again with another folder while that run is still
    /// finishing: the new folder is kept and its first backup starts once the old run has ended.
    func testFolderChosenWhileACancelledRunFinishes() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        let gate = Gate()
        fx.hooks.beforeFile = { gate.hold($0) }
        let model = AutoBackupModel(env: fx.env, backgroundTasks: FakeTasks())
        model.backUpNow(container: fx.container)
        XCTAssertEqual(gate.reached.wait(timeout: .now() + 20), .success)
        model.turnOff()
        let other = fx.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        model.choose(folder: other, container: fx.container)
        gate.release()
        let backedUp = expectation(for: NSPredicate { _, _ in
            !model.running && AutoBackupFixture.tree(other).keys.contains { $0.hasSuffix("backup-info.json") }
        }, evaluatedWith: nil)
        wait(for: [backedUp], timeout: 40)
        XCTAssertEqual(fx.status?.folder?.path, AutoBackupService.comparablePath(other))
        XCTAssertTrue(fx.finalFolders.isEmpty, "the cancelled run wrote nothing counted in the old folder")
        XCTAssertEqual(model.lastResult?.outcome, .success)
    }

    /// S-N7: a backup of a store with sample data says the sample data isn't in it.
    func testResultLineSaysSampleDataIsNotBackedUp() throws {
        try fx.populate(receiptCount: 0)
        try SampleDataService.load(context: fx.context, now: AutoBackupFixture.start)
        try fx.turnOn()
        let model = AutoBackupModel(env: fx.env, backgroundTasks: FakeTasks())
        model.backUpNow(container: fx.container)
        waitUntilIdle(model)
        XCTAssertEqual(model.lastResult?.outcome, .success)
        XCTAssertTrue(model.resultLine?.hasSuffix("Sample data isn't backed up.") ?? false, model.resultLine ?? "")
    }
}
