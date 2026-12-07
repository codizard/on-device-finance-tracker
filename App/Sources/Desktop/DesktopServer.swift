import Foundation
import Network
import Security
import FinanceCore

/// What `DesktopModel` needs from a server (the real one below; model tests use a fake).
protocol DesktopServing: AnyObject {
    /// Starts listening. Callbacks come on the main queue: `ready(port)` once, `failed(why)` at most
    /// once (also when it stops by itself, e.g. the Wi-Fi went away). `handle` answers each request on
    /// the main queue.
    /// `bodyLimit` (DESKTOP2) decides each request's body limit from its path and headers before the
    /// body is read; `nil` → the fixed `HTTPLimits.desktop` (32 KB) everywhere.
    func start(ready: @escaping (UInt16) -> Void, failed: @escaping (String) -> Void,
               handle: @escaping (HTTPRequest) -> HTTPResponse, bodyLimit: HTTPRequestParser.BodyLimitResolver?)
    func stop()
}

/// DESKTOP1: the app's own HTTPS server, on Network.framework. Shape (approved; don't widen):
/// - `NWListener`, TLS only (1.2 minimum, 1.3 preferred; ALPN http/1.1), the install's own identity;
/// - `requiredInterfaceType = .wifi` AND bound to the Wi-Fi IPv4 address and a random high port
///   (`requiredLocalEndpoint`): nothing on cellular, VPN or other interfaces; no peer-to-peer;
/// - no Bonjour (no `service`), no outgoing connections, no background execution;
/// - at most `maxConnections` (4) connections, each with a 10 s deadline per request, a 20 s idle
///   keep-alive and 200 requests; request size limited by `HTTPRequestParser` (`HTTPLimits.desktop`);
/// - one request at a time per connection; requests are answered on the main queue by the model's
///   router (which checks Host, session and CSRF before any data).
final class DesktopServer: DesktopServing {
    static let maxConnections = 4
    static let requestDeadline: TimeInterval = 10
    static let keepAliveIdle: TimeInterval = 20
    static let maxRequestsPerConnection = 200
    static let portRange: ClosedRange<UInt16> = 49152...65535

    private let identity: SecIdentity
    private let ipv4: String
    private let interface: DesktopInterface
    private let queue = DispatchQueue(label: "com.codizard.financetracker.desktop.server")
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var connections: [Int: Connection] = [:]
    private var nextId = 0
    private var stopped = false
    private var attempts = 0
    private var readyCallback: ((UInt16) -> Void)?
    private var failedCallback: ((String) -> Void)?
    private var handler: ((HTTPRequest) -> HTTPResponse)?
    private var bodyLimit: HTTPRequestParser.BodyLimitResolver?

    init(identity: SecIdentity, ipv4: String, interface: DesktopInterface) {
        self.identity = identity
        self.ipv4 = ipv4
        self.interface = interface
    }

    func start(ready: @escaping (UInt16) -> Void, failed: @escaping (String) -> Void,
               handle: @escaping (HTTPRequest) -> HTTPResponse, bodyLimit: HTTPRequestParser.BodyLimitResolver?) {
        readyCallback = ready
        failedCallback = failed
        handler = handle
        self.bodyLimit = bodyLimit
        queue.async { self.listen() }
    }

    func stop() {
        queue.async { self.shutDown() }
    }

    // MARK: Listener (server queue)

    private func parameters(port: UInt16) -> NWParameters? {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        guard let secIdentity = sec_identity_create(identity) else { return nil }
        sec_protocol_options_set_local_identity(options, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: tls, tcp: tcp)
        params.requiredInterfaceType = interface.interfaceType
        params.prohibitedInterfaceTypes = [.cellular]
        params.includePeerToPeer = false
        params.allowLocalEndpointReuse = false
        guard let address = IPv4Address(ipv4), let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: nwPort)
        return params
    }

    private func listen() {
        guard !stopped else { return }
        attempts += 1
        let port = Self.randomPort()
        guard let params = parameters(port: port), let listener = try? NWListener(using: params) else {
            fail("the secure connection couldn't be set up.")
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let actual = listener.port?.rawValue ?? port
                self.watchPath()
                let ready = self.readyCallback
                DispatchQueue.main.async { ready?(actual) }
            case .failed(let error):
                listener.cancel()
                self.listener = nil
                if case .posix(let code) = error, code == .EADDRINUSE, self.attempts < 5 {
                    self.listen()
                } else {
                    self.fail("the iPhone couldn't listen on Wi-Fi (\(error.localizedDescription)).")
                }
            case .waiting(let error):
                // E.g. Local Network access denied: never wait silently.
                self.fail(Self.waitingMessage(error))
            default:
                break
            }
        }
        listener.start(queue: queue)
    }

    static func waitingMessage(_ error: NWError) -> String {
        if case .posix(let code) = error, code == .EPERM || code == .EACCES {
            return "allow Local Network for My Private Tally in Settings → Privacy & Security → Local Network."
        }
        return "the Wi-Fi network isn't available (\(error.localizedDescription))."
    }

    /// Stops when the Wi-Fi goes away or the address changes (the browser's address would be wrong).
    private func watchPath() {
        guard pathMonitor == nil else { return }
        #if DEBUG
        if interface == .desktopLoopbackForTestsOnly { return }
        #endif
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, !self.stopped else { return }
            let name = path.status == .satisfied ? path.availableInterfaces.first(where: { $0.type == .wifi })?.name : nil
            if name.flatMap(DesktopNetwork.ipv4(ofInterfaceNamed:)) != self.ipv4 {
                self.fail("this iPhone left the Wi-Fi network.")
            }
        }
        pathMonitor = monitor
        monitor.start(queue: queue)
    }

    private func fail(_ why: String) {
        guard !stopped else { return }
        let failed = failedCallback
        shutDown()
        DispatchQueue.main.async { failed?(why) }
    }

    private func shutDown() {
        stopped = true
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        for c in connections.values { c.close() }
        connections = [:]
        readyCallback = nil
        failedCallback = nil
        handler = nil
    }

    static func randomPort() -> UInt16 {
        let b = DesktopRandom.bytes(2)
        let span = UInt32(portRange.upperBound - portRange.lowerBound) + 1
        return portRange.lowerBound + UInt16((UInt32(b[0]) << 8 | UInt32(b[1])) % span)
    }

    // MARK: Connections (server queue)

    private func accept(_ nw: NWConnection) {
        guard !stopped else { nw.cancel(); return }
        if connections.count >= Self.maxConnections {
            // Make room by closing a connection that is only waiting (keep-alive); else refuse.
            if let idle = connections.values.first(where: { $0.isIdle }) {
                idle.close()
                connections[idle.id] = nil
            } else {
                nw.cancel()
                return
            }
        }
        nextId += 1
        let connection = Connection(id: nextId, connection: nw, queue: queue, server: self, bodyLimit: bodyLimit)
        connections[connection.id] = connection
        connection.start()
    }

    fileprivate func closed(_ id: Int) {
        connections[id] = nil
    }

    /// Answers on the main queue (the router and the data live there), then back to the server queue.
    fileprivate func respond(to request: HTTPRequest, completion: @escaping (HTTPResponse) -> Void) {
        guard !stopped, let handler else { return }
        DispatchQueue.main.async { [queue] in
            let response = handler(request)
            queue.async { completion(response) }
        }
    }

    fileprivate var isStopped: Bool { stopped }
}

/// One TLS connection: read → parse → answer → (keep-alive) read again. Lives on the server queue.
private final class Connection {
    let id: Int
    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var server: DesktopServer?
    private var parser: HTTPRequestParser
    private var busy = false
    private var served = 0
    private var timer: DispatchWorkItem?
    private var isClosed = false

    init(id: Int, connection: NWConnection, queue: DispatchQueue, server: DesktopServer,
         bodyLimit: HTTPRequestParser.BodyLimitResolver?) {
        self.id = id
        self.connection = connection
        self.queue = queue
        self.server = server
        self.parser = HTTPRequestParser(limits: .desktop, bodyLimit: bodyLimit)
    }

    /// Waiting for a new request with nothing buffered.
    var isIdle: Bool { !busy && parser.bufferedByteCount == 0 }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        arm(Server.keepAliveIdle)
        receive()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        timer?.cancel()
        connection.cancel()
    }

    private typealias Server = DesktopServer

    private func finish() {
        close()
        server?.closed(id)
    }

    private func arm(_ seconds: TimeInterval) {
        timer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        timer = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func receive() {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                if self.parser.bufferedByteCount == 0 { self.arm(Server.requestDeadline) }
                self.parser.append([UInt8](data))
                self.process()
            } else if isComplete || error != nil {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func process() {
        guard !isClosed, !busy else { return }
        switch parser.next() {
        case .incomplete:
            receive()
        case .failure(let error):
            send(DesktopRouter.parseFailure(error), close: true)
        case .request(let request):
            busy = true
            served += 1
            let close = request.wantsClose || served >= Server.maxRequestsPerConnection
            guard let server, !server.isStopped else { return finish() }
            server.respond(to: request) { [weak self] response in
                self?.send(response, close: close)
            }
        }
    }

    private func send(_ response: HTTPResponse, close: Bool) {
        guard !isClosed else { return }
        let bytes = Data(response.serialized(close: close))
        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
            guard let self, !self.isClosed else { return }
            if close || error != nil {
                // Let the bytes go out, then close.
                self.queue.asyncAfter(deadline: .now() + 0.2) { self.finish() }
                return
            }
            self.busy = false
            self.arm(self.parser.bufferedByteCount > 0 ? Server.requestDeadline : Server.keepAliveIdle)
            self.process()
        })
    }
}
