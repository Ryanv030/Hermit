import AppKit
import CryptoKit
import Foundation

/// `Hermit --selftest` runs the real code paths without the window and prints PASS or FAIL for each.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS  \(what)" : "FAIL  \(what)")
        if !ok { failures += 1 }
    }

    static func run() async -> Int32 {
        // 1. Models
        let args = CommandLine.arguments
        let roots: [URL]
        if let i = args.firstIndex(of: "--model-dir") {
            guard args.indices.contains(i + 1) else { print("Missing --model-dir path"); return 1 }
            roots = [URL(fileURLWithPath: args[i + 1], isDirectory: true)]
        } else {
            roots = ModelCatalog.searchRoots
        }
        let models = ModelCatalog.scan(roots: roots)
        check(!models.isEmpty, "found \(models.count) models")
        guard let model = models.min(by: { $0.sizeBytes < $1.sizeBytes }) else {
            return 1
        }
        print("      using \(model.name) (\(model.sizeLabel)), vision: \(model.mmproj != nil)")

        // 2. Encrypted storage round trip
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hermit-test-\(UUID())")
            let store = try ChatStore(directory: directory, key: SymmetricKey(size: .bits256))
            defer { try? FileManager.default.removeItem(at: directory) }
            var chat = Conversation()
            chat.title = "selftest"
            let secret = "hermit-selftest-plaintext-\(UUID().uuidString)"
            chat.messages = [ChatMessage(role: .user, content: secret)]
            try store.save(chat)
            let file = store.directory.appendingPathComponent("\(chat.id.uuidString).hermit")
            let raw = try Data(contentsOf: file)
            check(raw.range(of: Data(secret.utf8)) == nil, "chat file on disk is not readable as text")
            let loaded = store.loadAll().first { $0.id == chat.id }
            check(loaded?.messages.first?.content == secret, "chat decrypts back to the same text")
            try store.delete(chat.id)
            check(!FileManager.default.fileExists(atPath: file.path), "deleting a chat removes its file")
        } catch {
            check(false, "chat storage: \(error.localizedDescription)")
        }

        // 3. Server in the sandbox
        let server = ServerManager()
        defer { server.stop() }
        server.start(model, settings: ServerSettings(contextSize: 8192, kvCache8Bit: true, cacheRAMMiB: ServerSettings.defaultCacheMiB))
        let started = Date()
        while server.status == .starting { try? await Task.sleep(nanoseconds: 500_000_000) }
        check(server.status == .ready, "model server ready in \(Int(Date().timeIntervalSince(started))) s (\(server.status))")
        guard server.status == .ready, let base = server.baseURL else { return 1 }

        server.refreshChildPIDs()
        check(server.processIDs.count >= 2, "watchdog and llama-server both running: \(server.processIDs)")
        let names = server.processIDs.map { pid -> (Int32, String) in (pid, "pid \(pid)") }
        let conns = ConnectionMonitor.scan(names + [(ProcessInfo.processInfo.processIdentifier, "Hermit")])
        check(!conns.isEmpty && conns.allSatisfy(\.isLocal), "all \(conns.count) connections are on this Mac: \(conns.map(\.endpoint))")

        var noKey = URLRequest(url: base.appendingPathComponent("v1/models"))
        noKey.httpMethod = "GET"
        let status = (try? await ServerManager.localSession.data(for: noKey)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        check(status == 401, "request without the key is refused (\(status.map(String.init) ?? "no answer"))")
        var authorized = noKey
        authorized.setValue("Bearer \(server.apiKey)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await ServerManager.localSession.data(for: authorized)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let entries = json?["data"] as? [[String: Any]]
            let matches = entries?.contains { ($0["id"] as? String) == server.model?.name } == true
            check((response as? HTTPURLResponse)?.statusCode == 200 && matches,
                  "the Model ID shown in Tailscale settings matches /v1/models")
        } catch {
            check(false, "could not read the model list with the API key")
        }
        let webUI = (try? await ServerManager.localSession.data(from: base)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        check(webUI == 404 || webUI == 401 || webUI == 403, "built-in web page is off (\(webUI.map(String.init) ?? "no answer"))")

        // 4. Streaming chat, each thinking mode
        let extended = args.contains("--extended")
        for mode in extended ? ThinkingMode.allCases : [.off] {
            var chat = Conversation()
            chat.thinking = mode
            chat.messages = [ChatMessage(role: .user, content: "What is 17 + 25? Answer with just the number.")]
            var content = "", reasoning = "", stats: String?
            do {
                for try await d in ChatClient.stream(baseURL: base, apiKey: server.apiKey, conversation: chat, samplingSeed: 42) {
                    content += d.content
                    reasoning += d.reasoning
                    if let s = d.stats { stats = s }
                }
                let thoughtOK = mode == .off ? reasoning.isEmpty : !reasoning.isEmpty
                check(extended ? content.contains("42") && thoughtOK : !content.isEmpty,
                      "\(mode.label): answer \(content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20)) · thinking \(reasoning.count) chars · \(stats ?? "no stats")")
            } catch {
                check(false, "\(mode.label): \(error.localizedDescription)")
            }
        }

        if extended {
            var chat = Conversation(messages: [
                ChatMessage(role: .user, content: "For my train trip the destination is Lisbon and my seat is 12."),
                ChatMessage(role: .assistant, content: "I have noted your train to Lisbon and seat 12."),
                ChatMessage(role: .user, content: "Is a backpack useful?"),
                ChatMessage(role: .assistant, content: "Yes, for carrying essentials."),
                ChatMessage(role: .user, content: "Should I pack a book?"),
                ChatMessage(role: .assistant, content: "Yes.")
            ])
            let original = chat.messages
            do {
                guard let plan = Compaction(chat) else { throw Compaction.Failure.incomplete }
                chat.summary = try await ChatClient.compact(plan, baseURL: base, apiKey: server.apiKey)
                check(chat.summarizedCount == 2 && original == chat.messages,
                      "local summary preserves transcript and the last two turns")
                chat.messages.append(ChatMessage(role: .user, content: "What city am I traveling to? One word."))
                var answer = ""
                for try await delta in ChatClient.stream(baseURL: base, apiKey: server.apiKey, conversation: chat, samplingSeed: 42) {
                    answer += delta.content
                }
                check(answer.localizedCaseInsensitiveContains("Lisbon"), "a reply uses information from the summary")
            } catch {
                check(false, "chat compaction: \(error.localizedDescription)")
            }
        }

        // 5. Image
        if extended, model.mmproj != nil {
            let png = solidPNG(red: 1, green: 0, blue: 0)
            var chat = Conversation()
            chat.messages = [ChatMessage(role: .user, content: "What color is this image? One word.", images: [png])]
            var content = ""
            do {
                for try await d in ChatClient.stream(baseURL: base, apiKey: server.apiKey, conversation: chat, samplingSeed: 42) {
                    content += d.content
                }
                check(content.lowercased().contains("red"), "image understood: \(content.prefix(30))")
            } catch {
                check(false, "image: \(error.localizedDescription)")
            }
        }

        // 6. Optional: Tailscale sharing (`--selftest --tailscale`)
        if CommandLine.arguments.contains("--tailscale") {
            await tailscaleCheck(model: model, server: server)
        }

        // 7. Leak test
        let leak = await Sandbox.leakTest(modelFiles: model.readableFiles)
        check(leak == .denied, leak.detail)

        // 8. Stop
        let pids = server.processIDs
        server.stop()
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let alive = pids.filter { kill($0, 0) == 0 }
        check(alive.isEmpty, "model server fully stopped")

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }

    private static func tailscaleCheck(model: ModelEntry, server: ServerManager) async {
        let session = TailscaleShare.Session()
        defer { session.stop() }
        guard let remoteKey = try? ServerManager.randomKey() else {
            check(false, "tailscale: could not create an ephemeral key")
            return
        }
        server.start(model, settings: ServerSettings(contextSize: 8192, kvCache8Bit: true, cacheRAMMiB: 2048), extraKeys: [remoteKey])
        while server.status == .starting { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard server.status == .ready else { check(false, "tailscale: restart failed"); return }

        let testPort = 48_484
        let url: URL
        do {
            let address = try await session.start(port: testPort, localPort: server.port)
            guard let base = URL(string: address) else { throw TailscaleShare.ShareError.status }
            url = base.appendingPathComponent("models")
        } catch {
            check(false, "tailscale enable: \(error.localizedDescription)")
            return
        }
        let noKey = (try? await ServerManager.localSession.data(from: url)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        check(noKey == 401, "via tailnet without key: refused (\(noKey.map(String.init) ?? "no answer"))")
        var req = URLRequest(url: url)
        req.setValue("Bearer \(remoteKey)", forHTTPHeaderField: "Authorization")
        let withKey = (try? await ServerManager.localSession.data(for: req)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        check(withKey == 200, "via tailnet with the remote key: answered (\(withKey.map(String.init) ?? "no answer"))")

        session.stop()
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let config = try? TailscaleShare.config(), !config.serving(testPort, localPort: server.port) {
                check(true, "test session ended")
                return
            }
        }
        check(false, "could not confirm the test session ended")
    }

    private static func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: red, green: green, blue: blue, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--selftest") {
            Task { @MainActor in
                let code = await SelfTest.run()
                exit(code)
            }
            dispatchMain()
        } else {
            HermitApp.main()
        }
    }
}
