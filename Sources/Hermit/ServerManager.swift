import Darwin
import Foundation
import Observation

struct ServerSettings {
    var contextSize: Int
    var kvCache8Bit: Bool
    var cacheRAMMiB: Int

    static let defaultContext = 8192
    static let defaultCacheMiB = 1024
    static let contextChoices = [4096, 8192, 16_384, 32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576]

    static func load() -> ServerSettings {
        let d = UserDefaults.standard
        return ServerSettings(
            contextSize: d.object(forKey: "contextSize") as? Int ?? defaultContext,
            kvCache8Bit: d.object(forKey: "kvCache8Bit") as? Bool ?? true,
            cacheRAMMiB: d.object(forKey: "cacheRAMMiB") as? Int ?? defaultCacheMiB
        )
    }
}

/// Starts llama-server inside the macOS sandbox, on a random local port, with a fresh secret key.
@MainActor
@Observable
final class ServerManager {
    enum Status: Equatable {
        case stopped
        case starting
        case ready
        case failed(String)
    }

    private(set) var status: Status = .stopped {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    @ObservationIgnored var onStatusChange: ((Status) -> Void)?
    private(set) var logLines: [String] = []
    private(set) var model: ModelEntry?
    private(set) var port = 0
    private(set) var apiKey = ""
    /// The watchdog shell and the llama-server it started.
    private(set) var processIDs: [Int32] = []

    private var process: Process?
    private var workDir: URL?
    private var startTask: Task<Void, Never>?

    var baseURL: URL? {
        port == 0 ? nil : URL(string: "http://127.0.0.1:\(port)")
    }

    static func llamaServerPath() -> String? {
        ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `extraKeys` are accepted besides this launch's own key, e.g. the Tailscale remote key.
    func start(_ model: ModelEntry, settings: ServerSettings, extraKeys: [String] = []) {
        stop()
        guard let llama = Self.llamaServerPath() else {
            status = .failed("llama-server not found. Install it with: brew install llama.cpp")
            return
        }
        self.model = model
        status = .starting
        logLines = []

        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hermit-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            workDir = dir

            let key = try Self.randomKey()
            let keyFile = dir.appendingPathComponent("key")
            try ([key] + extraKeys).joined(separator: "\n").write(to: keyFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)

            let profileFile = dir.appendingPathComponent("profile.sb")
            try Sandbox.profile(modelFiles: model.readableFiles).write(to: profileFile, atomically: true, encoding: .utf8)

            let watchdog = dir.appendingPathComponent("watchdog.sh")
            try Self.watchdogScript.write(to: watchdog, atomically: true, encoding: .utf8)

            let freePort = try Self.findFreePort()
            var args = [
                "-m", model.path.path,
                "-ngl", "99",
                "-c", String(settings.contextSize),
                "-fa", "on",
                "--cache-ram", String(settings.cacheRAMMiB),
                "--jinja",
                "--host", "127.0.0.1",
                "--port", String(freePort),
                "--no-webui",
                "--no-slots",
                "--alias", model.name,
                "--offline",
                "--api-key-file", keyFile.path,
            ]
            if settings.kvCache8Bit { args += ["-ctk", "q8_0", "-ctv", "q8_0"] }
            if let mmproj = model.mmproj { args += ["--mmproj", mmproj.path] }

            let p = Process()
            p.executableURL = URL(fileURLWithPath: Sandbox.sandboxExec)
            p.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory()]
            p.arguments = ["-f", profileFile.path, "/bin/sh", watchdog.path,
                           String(ProcessInfo.processInfo.processIdentifier), llama] + args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in self?.appendLog(text) }
            }
            p.terminationHandler = { [weak self] proc in
                let code = proc.terminationStatus
                Task { @MainActor in self?.handleExit(proc, code: code) }
            }
            try p.run()
            process = p
            port = freePort
            apiKey = key
            processIDs = [p.processIdentifier]
            startTask = Task { await self.waitUntilHealthy(p) }
        } catch {
            status = .failed("Could not start the model: \(error.localizedDescription)")
            cleanup()
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        if let p = process, p.isRunning {
            p.terminate()
        }
        process = nil
        port = 0
        apiKey = ""
        processIDs = []
        if status != .stopped { status = .stopped }
        cleanup()
    }

    private func waitUntilHealthy(_ p: Process) async {
        let deadline = Date().addingTimeInterval(15 * 60)
        while !Task.isCancelled, p.isRunning, Date() < deadline {
            refreshChildPIDs(shellPID: p.processIdentifier)
            if let url = baseURL?.appendingPathComponent("health"),
               let (data, response) = try? await Self.localSession.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200,
               String(data: data, encoding: .utf8)?.contains("ok") == true {
                guard !Task.isCancelled, process === p, p.isRunning else { return }
                status = .ready
                // The key file is no longer needed once the server has read it.
                if let dir = workDir { try? FileManager.default.removeItem(at: dir.appendingPathComponent("key")) }
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if !Task.isCancelled, p.isRunning, status == .starting {
            stop()
            status = .failed("The model did not finish loading within 15 minutes.")
        }
    }

    func refreshChildPIDs(shellPID: Int32? = nil) {
        guard let shell = shellPID ?? process?.processIdentifier else { return }
        processIDs = [shell] + Self.childPIDs(of: shell)
    }

    private func handleExit(_ proc: Process, code: Int32) {
        guard proc === process else { return }
        process = nil
        port = 0
        apiKey = ""
        processIDs = []
        if status != .stopped {
            let tail = logLines.suffix(3).joined(separator: " ")
            status = .failed("The model server stopped (exit \(code)). \(tail)")
        }
        cleanup()
    }

    private func appendLog(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            logLines.append(String(line))
        }
        if logLines.count > 1500 { logLines.removeFirst(logLines.count - 1500) }
    }

    private func cleanup() {
        if let dir = workDir { try? FileManager.default.removeItem(at: dir) }
        workDir = nil
    }

    // MARK: helpers

    /// Session for 127.0.0.1 only: no cache, no cookies, no proxy.
    nonisolated static let localSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 1800
        c.timeoutIntervalForResource = 24 * 3600
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: RejectRedirects(), delegateQueue: nil)
    }()

    /// Stops llama-server if Hermit quits or crashes, so it never runs on unattended.
    static let watchdogScript = """
    #!/bin/sh
    parent="$1"; shift
    "$@" &
    child=$!
    trap 'kill "$child" 2>/dev/null; wait "$child"; exit 0' TERM INT HUP
    while kill -0 "$parent" 2>/dev/null && kill -0 "$child" 2>/dev/null; do
      sleep 1
    done
    kill "$child" 2>/dev/null
    wait "$child"
    """

    static func randomKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw POSIXError(.EIO) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func findFreePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard named == 0 else { throw POSIXError(.EIO) }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    static func childPIDs(of parent: Int32) -> [Int32] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        // Only llama-server, not the watchdog's `sleep`.
        p.arguments = ["-P", String(parent), "llama-server"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(whereSeparator: \.isNewline).compactMap { Int32($0) }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
