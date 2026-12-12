import Foundation

/// Restrictions applied to the llama-server process and its watchdog.
enum Sandbox {
    static let sandboxExec = "/usr/bin/sandbox-exec"

    static func profile(modelFiles: [URL]) -> String {
        let home = quote(FileManager.default.homeDirectoryForCurrentUser.path)
        let models = modelFiles.map { file in
            "(allow file-read-data (literal \(quote(file.resolvingSymlinksInPath().path))))"
        }.joined(separator: "\n")
        return """
        (version 1)
        (allow default)

        ; Allow local listening without granting outgoing IP access.
        (deny network*)
        (allow network-bind (local ip "localhost:*"))
        (allow network-inbound (local ip "localhost:*"))
        (allow network-outbound (remote unix-socket))

        ; Restrict system DNS services.
        (deny network-outbound (literal "/private/var/run/mDNSResponder"))
        (deny mach-lookup
            (global-name "com.apple.nsurlsessiond")
            (global-name "com.apple.dnssd.service")
            (global-name "com.apple.mDNSResponder"))

        ; Do not grant the server an entire Downloads folder or external drive.
        (deny file-read-data (subpath \(home)) (subpath "/Volumes"))
        \(models)
        (deny file-write* (subpath \(home)) (subpath "/Volumes"))
        """
    }

    private static func quote(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static let plainRules = [
        "Listen on loopback for local clients",
        "Deny outbound IP connections and restrict DNS",
        "Limit reads in your home folder and /Volumes to model files",
        "Deny writes in your home folder",
        "Require an API key for chat requests",
        "Disable the built-in web interface",
    ]

    enum ProbeResult: Equatable {
        case denied, connected, inconclusive

        var detail: String {
            switch self {
            case .denied: return "macOS denied the sandboxed TCP connection."
            case .connected: return "The sandboxed connection succeeded. Stop the model and check your network settings."
            case .inconclusive: return "Inconclusive. No explicit connection denial was observed."
            }
        }

        static func classify(status: Int32, output: String) -> Self {
            if status == 0 { return .connected }
            // A timeout, missing route, failed exec or invalid profile proves nothing.
            guard status == 1, output.contains("connect"), output.contains("192.0.2.1"),
                  output.contains("Operation not permitted") else { return .inconclusive }
            return .denied
        }
    }

    /// Probe TEST-NET-1 by number. No DNS, HTTP, model data or user input.
    static func leakTest(modelFiles: [URL]) async -> ProbeResult {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: sandboxExec)
            p.arguments = ["-p", profile(modelFiles: modelFiles), "/usr/bin/nc",
                           "-nzv", "-G", "3", "192.0.2.1", "443"]
            p.environment = ["LC_ALL": "C"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { return ProbeResult.inconclusive }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationReason == .exit else { return .inconclusive }
            return .classify(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }.value
    }
}
