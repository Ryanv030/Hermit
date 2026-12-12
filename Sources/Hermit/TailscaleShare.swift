import Darwin
import Foundation
import Security

/// One foreground Serve session. Tailscale owns its lifetime. Never issue "off"
/// against a port number, which may since have been assigned to another service.
enum TailscaleShare {
    enum ShareError: LocalizedError {
        case noCLI, status, stopped, key
        case portTaken(Int, suggestion: Int?)

        var errorDescription: String? {
            switch self {
            case .noCLI: return "Install Tailscale and its command line tool to share a model."
            case .status: return "Could not verify Tailscale status. Check that Tailscale is connected and Serve is enabled."
            case .stopped: return "Tailscale Serve stopped. Check that your network allows Tailscale Serve, then retry."
            case .key: return "Could not access the remote key. Allow Keychain access and restart the model."
            case .portTaken(let port, _): return "Tailnet port \(port) is in use. Choose another port under Advanced."
            }
        }
    }

    static let defaultPort = 8484

    enum PortPreference: Equatable, Sendable {
        case automatic
        case fixed(Int)

        var port: Int {
            if case .fixed(let port) = self { return port }
            return defaultPort
        }

        static func load(from defaults: UserDefaults = .standard) -> Self {
            let saved = defaults.integer(forKey: "tailscaleSharePort")
            if (1...65535).contains(saved) { return .fixed(saved) }
            // Earlier builds only saved a port when it was edited. Even a disabled
            // share may have clients configured for the previous default.
            if defaults.object(forKey: "tailscaleShare") != nil && !defaults.bool(forKey: "tailscaleFirstSetup") {
                return .fixed(defaultPort)
            }
            return .automatic
        }

        func save(to defaults: UserDefaults = .standard) {
            switch self {
            case .automatic: defaults.set(true, forKey: "tailscaleFirstSetup")
            case .fixed(let port):
                defaults.set(port, forKey: "tailscaleSharePort")
                defaults.set(false, forKey: "tailscaleFirstSetup")
            }
        }
    }

    struct Endpoint {
        let address: String
        let port: Int
    }

    /// For new addresses avoid collisions with ordinary laptop services too.
    /// Bind only for the check, without listening or connecting to any service.
    static func locallyAvailable(_ port: Int) throws -> Bool {
        guard (1...65535).contains(port) else { return false }
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ShareError.status }
        defer { close(fd) }
        var dualStack: Int32 = 0
        guard setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &dualStack, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw ShareError.status
        }
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = UInt16(port).bigEndian
        let code = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if code == 0 { return true }
        if errno == EADDRINUSE { return false }
        throw ShareError.status
    }

    /// Health checks require no credentials. Only use the host and port from our Serve URL.
    static func testLink(for address: String) -> String? {
        guard let base = URLComponents(string: address), base.scheme == "http",
              let host = base.host, !host.isEmpty, let port = base.port, base.path == "/v1" else { return nil }
        var link = URLComponents()
        link.scheme = "http"
        link.host = host
        link.port = port
        link.path = "/health"
        return link.string
    }

    static func cliPath() -> String? {
        ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    struct Config: Decodable {
        struct Handler: Decodable { let TCPForward: String? }
        let TCP: [String: Handler]?
        let Foreground: [String: Config]?

        func occupied(_ port: Int) -> Bool {
            TCP?[String(port)] != nil || Foreground?.values.contains { $0.occupied(port) } == true
        }

        func nextPort(after port: Int, available: (Int) throws -> Bool) rethrows -> Int? {
            let start = port < 1024 ? defaultPort : port + 1
            for range in [start..<65536, defaultPort..<max(defaultPort, port)] {
                for candidate in range where !occupied(candidate) {
                    if try available(candidate) { return candidate }
                }
            }
            return nil
        }

        func serving(_ port: Int, localPort: Int) -> Bool {
            let target = "127.0.0.1:\(localPort)"
            return Foreground?.values.contains { $0.TCP?[String(port)]?.TCPForward == target } == true
        }
    }

    static func config(cli: String? = cliPath()) throws -> Config {
        let data = try run(cli, ["serve", "status", "--json"])
        guard let config = try? JSONDecoder().decode(Config.self, from: data) else { throw ShareError.status }
        return config
    }

    enum Connection: Equatable {
        case missing, signedOut, needsApproval, offline, unavailable
        case connected(String)

        init(status: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
                  let backend = json["BackendState"] as? String else { self = .unavailable; return }
            switch backend {
            case "NeedsLogin", "NoState": self = .signedOut
            case "NeedsMachineAuth": self = .needsApproval
            case "Stopped", "Starting": self = .offline
            case "Running":
                guard let device = json["Self"] as? [String: Any],
                      let dns = device["DNSName"] as? String else { self = .unavailable; return }
                if device["Online"] as? Bool == false { self = .offline; return }
                let host = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
                self = host.isEmpty ? .unavailable : .connected(host)
            default: self = .unavailable
            }
        }

        var ready: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    static func connection(cli: String? = cliPath()) -> Connection {
        guard let cli else { return .missing }
        guard let data = try? run(cli, ["status", "--json"]) else { return .unavailable }
        return Connection(status: data)
    }

    private static func run(_ cli: String?, _ args: [String]) throws -> Data {
        guard let cli else { throw ShareError.noCLI }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TAILSCALE_BE_CLI": "1"]
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if p.isRunning { p.terminate() }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ShareError.status }
        return data
    }

    @MainActor
    final class Session {
        private var process: Process?
        var onExit: (() -> Void)?
        private let executable: String?
        private let available: @Sendable (Int) throws -> Bool

        init(executable: String? = nil, available: @escaping @Sendable (Int) throws -> Bool = { try locallyAvailable($0) }) {
            self.executable = executable
            self.available = available
        }

        func start(port: Int, localPort: Int) async throws -> String {
            try await start(preference: .fixed(port), localPort: localPort).address
        }

        func start(preference: PortPreference, localPort: Int) async throws -> Endpoint {
            try Task.checkCancellation()
            stop()
            guard let cli = executable ?? cliPath() else { throw ShareError.noCLI }
            let available = self.available
            let (host, port) = try await Task.detached {
                guard case .connected(let host) = connection(cli: cli) else { throw ShareError.status }
                let requested = preference.port
                var current = try config(cli: cli)
                // A closing foreground session may take a moment to disappear.
                for _ in 0..<4 {
                    guard current.occupied(requested) else { break }
                    try await Task.sleep(nanoseconds: 200_000_000)
                    current = try config(cli: cli)
                }
                // A loopback service alone does not invalidate an existing tailnet URL.
                if !current.occupied(requested), try (preference != .automatic || available(requested)) {
                    return (host, requested)
                }
                let next = try current.nextPort(after: requested, available: available)
                guard preference == .automatic, let next else {
                    throw ShareError.portTaken(requested, suggestion: next)
                }
                // Recheck before asking Serve to reserve the new port.
                guard try !config(cli: cli).occupied(next) else { throw ShareError.portTaken(next, suggestion: nil) }
                return (host, next)
            }.value
            try Task.checkCancellation()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", ServerManager.watchdogScript, "hermit-serve",
                           String(ProcessInfo.processInfo.processIdentifier), cli, "serve",
                           "--tcp", String(port), "tcp://127.0.0.1:\(localPort)"]
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TAILSCALE_BE_CLI": "1"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [weak self] child in
                Task { @MainActor in
                    guard let self, self.process === child else { return }
                    self.process = nil
                    self.onExit?()
                }
            }
            try p.run()
            process = p
            do {
                for _ in 0..<20 {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    guard p.isRunning else { throw ShareError.stopped }
                    let ready = try await Task.detached { try config(cli: cli).serving(port, localPort: localPort) }.value
                    try Task.checkCancellation()
                    guard process === p, p.isRunning else { throw ShareError.stopped }
                    if ready { return Endpoint(address: "http://\(host):\(port)/v1", port: port) }
                }
                throw ShareError.status
            } catch {
                if process === p { stop() }
                throw error
            }
        }

        func stop() {
            let child = process
            process = nil
            if let child, child.isRunning { child.terminate() }
        }
    }

    // MARK: remote key

    /// A long-lived key for other devices, kept in the keychain. Hermit itself uses a fresh key each launch.
    static func remoteKey(createIfMissing: Bool = true) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ChatStore.keychainService,
            kSecAttrAccount as String: "remote",
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data, let key = String(data: data, encoding: .utf8) {
            return key
        }
        guard status == errSecItemNotFound, createIfMissing else { return nil }
        return newRemoteKey(replacing: false)
    }

    @discardableResult
    static func newRemoteKey(replacing: Bool = true) -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let key = "hermit-" + bytes.map { String(format: "%02x", $0) }.joined()
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ChatStore.keychainService,
            kSecAttrAccount as String: "remote",
        ]
        if replacing {
            let update = [kSecValueData as String: Data(key.utf8)]
            return SecItemUpdate(base as CFDictionary, update as CFDictionary) == errSecSuccess ? key : nil
        }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrLabel as String] = "Hermit remote key"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? key : nil
    }
}
