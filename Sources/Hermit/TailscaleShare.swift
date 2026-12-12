import Foundation
import Security

/// One foreground Serve session. Tailscale owns its lifetime. Never issue "off"
/// against a port number, which may since have been assigned to another service.
enum TailscaleShare {
    enum ShareError: LocalizedError {
        case noCLI, status, stopped, key
        case portTaken(Int)

        var errorDescription: String? {
            switch self {
            case .noCLI: return "Install Tailscale and its command line tool to share a model."
            case .status: return "Could not verify Tailscale status. Check that Tailscale is connected and Serve is enabled."
            case .stopped: return "Tailscale Serve stopped. Check that your network allows Tailscale Serve, then retry."
            case .key: return "Could not access the remote key. Allow Keychain access and restart the model."
            case .portTaken(let port): return "Tailnet port \(port) is in use. Choose another port under Advanced."
            }
        }
    }

    static let defaultPort = 8484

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

        init(executable: String? = nil) {
            self.executable = executable
        }

        func start(port: Int, localPort: Int) async throws -> String {
            try Task.checkCancellation()
            stop()
            guard let cli = executable ?? cliPath() else { throw ShareError.noCLI }
            let host = try await Task.detached {
                // A recently closed foreground session may take a moment to disappear.
                for _ in 0..<5 {
                    if try !config(cli: cli).occupied(port) {
                        guard case .connected(let host) = connection(cli: cli) else { throw ShareError.status }
                        return host
                    }
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
                throw ShareError.portTaken(port)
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
                    if ready { return "http://\(host):\(port)/v1" }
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
