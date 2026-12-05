import Foundation
import SwiftData
import UIKit
import FinanceCore

/// DESKTOP1 "Open on Desktop": the phone side. Off by default; the server runs only between Start and
/// the first of: Stop, leaving the screen, the app leaving the foreground (inactive or background),
/// the device locking, App Lock engaging, 10 minutes without a request, 5 wrong pairing codes, or the
/// Wi-Fi going away. Nothing is remembered between runs except the TLS key and certificate.
/// Main-actor state; the server and clock are injectable for the model-level tests.
@MainActor
final class DesktopModel: ObservableObject {
    static let shared = DesktopModel()

    enum Phase: Equatable { case off, starting, running }

    struct Running: Equatable {
        /// "https://192.168.1.20:52814"
        var address: String
        var fingerprintShort: String
        var fingerprintFull: String
        var code: DesktopAuth.Code?
        /// "Safari on Mac" while a browser is paired.
        var client: String?
        var wrongAttempts: Int
    }

    struct Environment {
        var now: () -> Date = Date.init
        var random: (Int) -> [UInt8] = DesktopRandom.bytes
        var interface: DesktopInterface = .wifi
        var resolveAddress: (DesktopInterface, @escaping (String?) -> Void) -> Void = DesktopNetwork.wifiIPv4
        /// The server for an address and its certificate's SHA-256 (the real one loads the identity).
        var makeServer: (String, DesktopInterface) throws -> (DesktopServing, [UInt8]) = { ip, interface in
            let identity = try DesktopIdentity.load(ipv4: ip)
            return (DesktopServer(identity: identity.identity, ipv4: ip, interface: interface), identity.sha256)
        }
        var assets: () -> [String: DesktopRouter.Asset] = DesktopAssets.load
        var gate: DataOperationGate = .shared
        /// How often the idle limit and lock are checked.
        var tickInterval: TimeInterval = 5
    }

    @Published private(set) var phase: Phase = .off
    @Published private(set) var running: Running?
    @Published private(set) var lastStop: DesktopLifecycle.StopReason?

    private let env: Environment
    private var server: DesktopServing?
    private var router: DesktopRouter?
    private var auth: DesktopAuth?
    private var data: DesktopDataProvider?
    private var lifecycle: DesktopLifecycle?
    private var timer: Timer?
    private var runId = 0
    private(set) var appIsLocked = false
    private var observers: [NSObjectProtocol] = []
    /// DESKTOP2: the app (RootView) sets this to drive the phone's import preview from an upload. It
    /// is called on the main queue. The Desktop folder only forwards it — building the file and
    /// driving the preview (and the import write on confirm) live in the app's import flow, outside
    /// `App/Sources/Desktop/`.
    var importSink: ((DesktopUpload.Request) -> DesktopImportOutcome)?
    /// DESKTOP2: the current session's tokens, read off the main queue by the body-limit resolver so
    /// the 5 MB upload limit is granted only to an authorised upload, without touching main-only auth.
    private let sessionSnapshot = DesktopSessionSnapshot()

    init(environment: Environment = Environment()) {
        env = environment
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceWillLock() }
        })
    }

    // MARK: Start / stop

    func start(container: ModelContainer) {
        guard phase == .off, !appIsLocked else { return }
        runId += 1
        let run = runId
        phase = .starting
        lastStop = nil
        env.resolveAddress(env.interface) { [weak self] ip in
            MainActor.assumeIsolated {
                guard let self, self.runId == run, self.phase == .starting else { return }
                guard let ip else {
                    return self.stop(.failed("connect this iPhone to Wi-Fi, then tap Start again."))
                }
                self.launch(ip: ip, container: container, run: run)
            }
        }
    }

    private func launch(ip: String, container: ModelContainer, run: Int) {
        let made: (DesktopServing, [UInt8])
        do {
            made = try env.makeServer(ip, env.interface)
        } catch {
            return stop(.failed("the secure connection couldn't be set up (\(error))."))
        }
        let (server, sha256) = made
        self.server = server
        server.start(ready: { [weak self] port in
            MainActor.assumeIsolated {
                guard let self, self.runId == run, self.phase == .starting else { return }
                self.didStart(ip: ip, port: port, sha256: sha256, container: container)
            }
        }, failed: { [weak self] why in
            MainActor.assumeIsolated {
                guard let self, self.runId == run, self.phase != .off else { return }
                self.stop(why.contains("left the Wi-Fi") ? .wifiLost : .failed(why))
            }
        }, handle: { [weak self] request in
            MainActor.assumeIsolated {
                guard let self, self.runId == run else { return DesktopRouter.parseFailure(.malformedRequestLine) }
                return self.handle(request)
            }
        }, bodyLimit: { [sessionSnapshot] path, headers in
            // DESKTOP2: runs on the server's parse queue (off main). It reads only the thread-safe
            // snapshot, never the main-only auth; 5 MB for an authorised upload, 32 KB otherwise.
            DesktopUpload.bodyLimit(path: path, headers: headers, defaultLimit: HTTPLimits.desktop.maxBodyBytes) {
                sessionSnapshot.authorizes(cookie: $0, csrf: $1)
            }
        })
    }

    private func didStart(ip: String, port: UInt16, sha256: [UInt8], container: ModelContainer) {
        let host = "\(ip):\(port)"
        let origin = "https://\(host)"
        let auth = DesktopAuth(random: env.random, now: env.now)
        sessionSnapshot.clear()
        let data = DesktopDataProvider(container: container, isLocked: { [weak self] in self?.appIsLocked ?? true },
                                       gate: env.gate, now: env.now,
                                       importSink: { [weak self] request in
                                           MainActor.assumeIsolated {
                                               self?.importSink?(request) ?? .refused(message: "Can't open the file on this iPhone right now.")
                                           }
                                       })
        self.auth = auth
        self.data = data
        router = DesktopRouter(config: .init(host: host, origin: origin, assets: env.assets()), auth: auth, data: data, now: env.now)
        lifecycle = DesktopLifecycle(startedAt: env.now())
        running = Running(address: origin, fingerprintShort: DesktopFingerprint.short(sha256),
                          fingerprintFull: DesktopFingerprint.full(sha256), code: auth.newCode(), client: nil, wrongAttempts: 0)
        phase = .running
        timer?.invalidate()
        let t = Timer(timeInterval: env.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Stops the server at once: the listener and every connection close, the session and code are
    /// forgotten. Safe to call in any phase.
    func stop(_ reason: DesktopLifecycle.StopReason) {
        runId += 1
        timer?.invalidate()
        timer = nil
        server?.stop()
        server = nil
        auth?.disconnect()
        auth = nil
        router = nil
        data = nil
        lifecycle = nil
        running = nil
        sessionSnapshot.clear()
        let wasOn = phase != .off
        phase = .off
        if wasOn { lastStop = reason }
    }

    /// DESKTOP2: mirror the current session's tokens into the thread-safe snapshot the body-limit
    /// resolver reads (empty when no browser is paired).
    private func syncSessionSnapshot() {
        if let session = auth?.session { sessionSnapshot.set(token: session.token, csrf: session.csrf) }
        else { sessionSnapshot.clear() }
    }

    // MARK: Requests (main queue)

    func handle(_ request: HTTPRequest) -> HTTPResponse {
        guard phase == .running, let router else { return DesktopRouter.parseFailure(.malformedRequestLine) }
        let result = router.handle(request)
        // DESKTOP2: keep the off-main snapshot in step with the session (set at pairing, cleared on
        // sign-out / lockout) so the body-limit resolver sees the current tokens.
        syncSessionSnapshot()
        // Only requests answered with the valid session keep the server from its idle stop.
        lifecycle?.note(result, at: env.now())
        switch result.event {
        case .paired(let client)?:
            running?.client = client
            running?.code = nil
        case .wrongCode?:
            running?.wrongAttempts = auth?.wrongAttempts ?? 0
        case .tooManyAttempts?:
            // After this response is written (the browser shows why), stop.
            let run = runId
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.runId == run else { return }
                    self.stop(.tooManyAttempts)
                }
            }
        case .signedOut?:
            running?.client = nil
        case .added?, nil:
            break
        }
        return result.response
    }

    // MARK: Phone actions

    /// A new pairing code (the old one stops working). Only while no browser is connected.
    func newCode() {
        guard phase == .running, let auth, running?.client == nil else { return }
        running?.code = auth.newCode()
    }

    /// Ends the browser's session (its cookie stops working) and shows a new code.
    func disconnect() {
        guard phase == .running, let auth else { return }
        auth.disconnect()
        sessionSnapshot.clear()
        running?.client = nil
        running?.code = auth.newCode()
    }

    // MARK: Automatic stops

    func scenePhaseChanged(_ phase: DesktopLifecycle.ScenePhase) {
        guard self.phase != .off, let reason = DesktopLifecycle.stopReason(for: phase) else { return }
        stop(reason)
    }

    func screenClosed() {
        guard phase != .off else { return }
        stop(.left)
    }

    func deviceWillLock() {
        guard phase != .off else { return }
        stop(.deviceLocked)
    }

    /// FinanceTrackerApp reports every App Lock change; engaging it stops the server at once.
    func appLockChanged(isLocked: Bool) {
        appIsLocked = isLocked
        if isLocked, phase != .off { stop(.appLocked) }
    }

    /// The idle limit, the code's expiry and the lock, checked every few seconds.
    func tick() {
        guard phase == .running else { return }
        if appIsLocked { return stop(.appLocked) }
        if let reason = lifecycle?.idleStop(at: env.now()) { return stop(reason) }
        if let code = running?.code, env.now() >= code.expiresAt { running?.code = nil }
    }
}

/// The page's files, bundled as app resources (no external URLs, no CDNs). The CSS starts with the
/// app's own palette (`DesktopTheme`, the user's accent).
enum DesktopAssets {
    static func load() -> [String: DesktopRouter.Asset] {
        func file(_ name: String, _ ext: String) -> [UInt8] {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext), let data = try? Data(contentsOf: url) else { return [] }
            return [UInt8](data)
        }
        let accent = AccentChoice.stored(UserDefaults.standard.string(forKey: Theme.accentKey))
        return [
            "/": .init(contentType: "text/html; charset=utf-8", body: file("desktop", "html")),
            "/desktop.css": .init(contentType: "text/css; charset=utf-8",
                                  body: Array(DesktopTheme.cssVariables(accent: accent).utf8) + file("desktop", "css")),
            "/desktop.js": .init(contentType: "text/javascript; charset=utf-8", body: file("desktop", "js")),
            // DESKTOP1.1: the report views' script (no data in it, like the other page files).
            "/reports.js": .init(contentType: "text/javascript; charset=utf-8", body: file("reports", "js")),
        ]
    }
}
