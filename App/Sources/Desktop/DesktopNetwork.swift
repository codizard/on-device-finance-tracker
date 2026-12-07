import Foundation
import Network
import Darwin

/// DESKTOP1: which interface the server may listen on. Release builds have ONE choice, `.wifi`
/// (`requiredInterfaceType = .wifi`: never cellular, never a VPN, never wired). The loopback case
/// exists only in DEBUG builds, for the app unit test that connects to the server inside the
/// simulator (verify.sh checks it stays inside `#if DEBUG` and that the Release binary lacks it).
enum DesktopInterface: Equatable {
    case wifi
    #if DEBUG
    case desktopLoopbackForTestsOnly
    #endif

    var interfaceType: NWInterface.InterfaceType {
        switch self {
        case .wifi: return .wifi
        #if DEBUG
        case .desktopLoopbackForTestsOnly: return .loopback
        #endif
        }
    }
}

/// Finds this iPhone's Wi-Fi IPv4 address (the one the server binds to and the browser types).
enum DesktopNetwork {
    /// Calls back on the main queue with the Wi-Fi interface's IPv4 address, or nil when the iPhone
    /// isn't on Wi-Fi. Reads the path once (no monitoring is left running).
    static func wifiIPv4(interface: DesktopInterface, completion: @escaping (String?) -> Void) {
        #if DEBUG
        if interface == .desktopLoopbackForTestsOnly {
            DispatchQueue.main.async { completion("127.0.0.1") }
            return
        }
        #endif
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        let queue = DispatchQueue(label: "com.codizard.financetracker.desktop.path")
        var done = false
        monitor.pathUpdateHandler = { path in
            guard !done else { return }
            done = true
            monitor.cancel()
            let name = path.status == .satisfied ? path.availableInterfaces.first(where: { $0.type == .wifi })?.name : nil
            let address = name.flatMap(ipv4(ofInterfaceNamed:))
            DispatchQueue.main.async { completion(address) }
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) {
            guard !done else { return }
            done = true
            monitor.cancel()
            DispatchQueue.main.async { completion(nil) }
        }
    }

    /// The first IPv4 address of a named interface ("en0"), skipping link-local 169.254.x.x.
    static func ipv4(ofInterfaceNamed name: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.pointee.ifa_name) == name else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if text.hasPrefix("169.254.") { continue }
            return text
        }
        return nil
    }
}
