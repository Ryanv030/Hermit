import CryptoKit
import Foundation
import Testing
@testable import Hermit

func scratch() throws -> URL {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("hermit-tests-\(UUID())")
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    return path
}

@Test func encryptedRoundTrip() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ChatStore(directory: dir, key: SymmetricKey(size: .bits256))
    let chat = Conversation(messages: [ChatMessage(role: .user, content: "this is a test message")])
    try store.save(chat)
    let file = dir.appendingPathComponent("\(chat.id).hermit")
    let bytes = try Data(contentsOf: file)
    #expect(bytes.range(of: Data(chat.messages[0].content.utf8)) == nil)
    #expect(store.loadAll().first?.messages.first?.content == chat.messages[0].content)
    var modified = bytes
    modified[0] ^= 1
    try modified.write(to: file)
    #expect(store.loadAll().isEmpty)
    try store.delete(chat.id)
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test(arguments: ["", "Operation timed out", "Network is unreachable", "Operation not permitted", "No route to host"])
func connectionFailureIsNotProof(_ message: String) {
    #expect(Sandbox.ProbeResult.classify(status: 1, output: message) == .inconclusive)
}

@Test func classifyProbe() {
    let denied = "nc: connectx to 192.0.2.1 port 443 (tcp) failed: Operation not permitted"
    #expect(Sandbox.ProbeResult.classify(status: 1, output: denied) == .denied)
    #expect(Sandbox.ProbeResult.classify(status: 0, output: "") == .connected)
    #expect(Sandbox.ProbeResult.classify(status: 1, output: denied.replacingOccurrences(
        of: "Operation not permitted", with: "Operation timed out")) == .inconclusive)
}

@Test func realSandboxDeniesOutboundTCP() async {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("models \"demo\"")
    let result = await Sandbox.leakTest(modelFiles: [dir.appendingPathComponent("demo.gguf")])
    #expect(result == .denied)
}

@Test @MainActor func modelDiscovery() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["tiny.gguf", "large-00001-of-00002.gguf", "large-00002-of-00002.gguf",
                 "partial-00001-of-00003.gguf", ".hidden.gguf", "vision-mmproj-f16.gguf", "ignore.txt"] {
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent(name))
    }
    let models = ModelCatalog.scan(roots: [dir])
    #expect(models.map(\.name) == ["large", "tiny"])
    #expect(models.first?.sizeBytes == 6)
    #expect(models.first?.mmproj?.lastPathComponent == "vision-mmproj-f16.gguf")
    #expect(AppState.pickModel(saved: nil, in: models) == models.last?.path.path)
    #expect(AppState.pickModel(saved: "/moved/large-00001-of-00002.gguf", in: models) == models.first?.path.path)
}

@Test func localEndpoints() {
    #expect(ConnectionMonitor.isLocal("127.0.0.1:8000->[::1]:1234"))
    #expect(!ConnectionMonitor.isLocal("127.0.0.1:8000->192.0.2.1:443"))
    #expect(!ConnectionMonitor.isLocal("*:8000"))
}

@Test func distinguishTailnetSessions() throws {
    let json = """
    {"TCP":{"443":{"HTTPS":true},"8484":{"TCPForward":"127.0.0.1:5555"}},
     "Foreground":{"sample":{"TCP":{"8888":{"TCPForward":"127.0.0.1:7777"}}}}}
    """
    let config = try JSONDecoder().decode(TailscaleShare.Config.self, from: Data(json.utf8))
    #expect(config.occupied(443))
    #expect(config.occupied(8484))
    #expect(config.occupied(8888))
    #expect(!config.occupied(9797))
    #expect(!config.serving(8484, localPort: 5555))
    #expect(!config.serving(8888, localPort: 9999))
    #expect(config.serving(8888, localPort: 7777))
}

// Only the fake executable sees these commands. No login, Serve configuration or Keychain.
func fakeCLI(_ dir: URL, status: String, expected: Int = 8484) throws -> String {
    let script = dir.appendingPathComponent("fake-tailscale")
    let body = """
    #!/bin/sh
    set -eu
    cd "$(dirname "$0")"
    echo "$*" >> calls
    case "$*" in
        "status --json") echo '{"BackendState":"Running","Self":{"DNSName":"demo.example.","Online":true}}' ;;
        "serve status --json")
            if test -f active; then
                echo '{"Foreground":{"sample":{"TCP":{"\(expected)":{"TCPForward":"127.0.0.1:5001"}}}}}'
            else
                echo '\(status)'
            fi ;;
        "serve --tcp \(expected) tcp://127.0.0.1:5001")
            trap 'echo closed > ended; exit 0' TERM
            touch active
            while true; do sleep 0.1; done ;;
        *) exit 2 ;;
    esac
    """
    try body.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return script.path
}

@Test @MainActor func sharingStopsItsOwnProcess() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = TailscaleShare.Session(executable: try fakeCLI(dir, status: "{}"))
    defer { session.stop() }
    let address = try await session.start(port: 8484, localPort: 5001)
    #expect(address == "http://demo.example:8484/v1")
    session.stop()
    let ended = dir.appendingPathComponent("ended")
    for _ in 0..<30 {
        if FileManager.default.fileExists(atPath: ended.path) { break }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    #expect(FileManager.default.fileExists(atPath: ended.path))
    let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
    #expect(!calls.contains(" off"))
    #expect(!calls.contains("--bg"))
}

@Test @MainActor func sharingRefusesConflictsAndUnreadableStatus() async throws {
    for initial in ["invalid", #"{"TCP":{"8484":{"TCPForward":"127.0.0.1:2000"}}}"#] {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = TailscaleShare.Session(executable: try fakeCLI(dir, status: initial))
        defer { session.stop() }
        do {
            _ = try await session.start(port: 8484, localPort: 5001)
            Issue.record("Port should have been refused")
        } catch TailscaleShare.ShareError.status {
            #expect(initial == "invalid")
        } catch TailscaleShare.ShareError.portTaken(let port, _) {
            #expect(initial != "invalid" && port == 8484)
        }
        let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
        #expect(!calls.contains("--tcp"))
    }
}

@Test @MainActor func cancelledShareCannotOpenPort() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = TailscaleShare.Session(executable: try fakeCLI(dir, status: "{}"))
    defer { session.stop() }
    let starting = Task { try await session.start(port: 8484, localPort: 5001) }
    starting.cancel()
    do {
        _ = try await starting.value
        Issue.record("A cancelled share was started")
    } catch is CancellationError {}
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("active").path))
}

@Test func setupChecksTailscaleBeforeSharing() {
    typealias Connection = TailscaleShare.Connection
    func status(_ json: String) -> Connection { Connection(status: Data(json.utf8)) }
    #expect(TailscaleShare.connection(cli: nil) == .missing)
    #expect(status("garbage") == .unavailable)
    #expect(status(#"{"BackendState":"NeedsLogin"}"#) == .signedOut)
    #expect(status(#"{"BackendState":"NeedsMachineAuth"}"#) == .needsApproval)
    #expect(status(#"{"BackendState":"Stopped","Self":{"DNSName":"example."}}"#) == .offline)
    #expect(status(#"{"BackendState":"Running","Self":{"DNSName":"example.","Online":false}}"#) == .offline)
    #expect(status(#"{"BackendState":"Running","Self":{"DNSName":""}}"#) == .unavailable)
    #expect(status(#"{"BackendState":"Running","Self":{"DNSName":"mac.example."}}"#) == .connected("mac.example"))
}

@Test func testLinkUsesOnlyTheSharingHostAndPort() {
    #expect(TailscaleShare.testLink(for: "http://mac.example:8484/v1") == "http://mac.example:8484/health")
    #expect(TailscaleShare.testLink(for: "http://mac.example:9090/v1?extra=value#part") == "http://mac.example:9090/health")
    #expect(TailscaleShare.testLink(for: "no address") == nil)
}
