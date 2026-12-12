import Foundation
import Observation

struct NetConnection: Identifiable, Hashable {
    var process: String
    var pid: Int32
    var proto: String
    var endpoint: String
    var isLocal: Bool

    var id: String { "\(pid)|\(proto)|\(endpoint)" }
}

/// Samples visible IP connections for Hermit and the model server every two seconds.
/// Anything not on this Mac is flagged, and the flag stays until you clear it.
@MainActor
@Observable
final class ConnectionMonitor {
    private(set) var connections: [NetConnection] = []
    private(set) var outsideSeen: [String] = []
    private(set) var lastChecked: Date?

    private var timer: Timer?
    private var pidsProvider: (() -> [(Int32, String)])?
    private var running = false

    func start(pids: @escaping () -> [(Int32, String)]) {
        pidsProvider = pids
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    func clearAlerts() { outsideSeen = [] }

    private func poll() {
        guard !running, let provider = pidsProvider else { return }
        let targets = provider()
        running = true
        Task.detached {
            let found = Self.scan(targets)
            await MainActor.run {
                self.running = false
                self.connections = found
                self.lastChecked = Date()
                let stamp = Date().formatted(date: .omitted, time: .standard)
                for c in found where !c.isLocal {
                    let line = "\(stamp)  \(c.process) → \(c.endpoint)"
                    if !self.outsideSeen.contains(where: { $0.hasSuffix("\(c.process) → \(c.endpoint)") }) {
                        self.outsideSeen.append(line)
                    }
                }
            }
        }
    }

    nonisolated static func scan(_ targets: [(Int32, String)]) -> [NetConnection] {
        guard !targets.isEmpty else { return [] }
        let names = Dictionary(targets.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-a", "-nP", "-i", "-F", "pPn", "-p", targets.map { String($0.0) }.joined(separator: ",")]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""

        var result: [NetConnection] = []
        var pid: Int32 = 0
        var proto = ""
        for line in text.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "P": proto = value
            case "n":
                result.append(NetConnection(
                    process: names[pid] ?? "pid \(pid)",
                    pid: pid,
                    proto: proto,
                    endpoint: value,
                    isLocal: isLocal(value)
                ))
            default: break
            }
        }
        return result
    }

    /// "127.0.0.1:5000->127.0.0.1:61234", "[::1]:80" are local. Wildcard listeners are flagged.
    nonisolated static func isLocal(_ endpoint: String) -> Bool {
        let parts = endpoint.components(separatedBy: "->")
        return parts.allSatisfy { part in
            part.hasPrefix("127.") || part.hasPrefix("[::1]") || part.hasPrefix("localhost")
        }
    }
}
