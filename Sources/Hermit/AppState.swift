import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    var conversations: [Conversation] = []
    var selectedID: UUID?
    var models: [ModelEntry] = []
    var selectedModelPath: String? {
        didSet { UserDefaults.standard.set(selectedModelPath, forKey: "selectedModelPath") }
    }
    enum Activity: Equatable {
        case reply(UUID)
        case compact(UUID)

        var chatID: UUID {
            switch self {
            case .reply(let id), .compact(let id): return id
            }
        }

        var isCompacting: Bool {
            if case .compact = self { return true }
            return false
        }
    }

    private(set) var activity: Activity?
    private(set) var agents: [ChatAgent] = []
    var errorMessage: String?
    var storeError: String?
    var showPrivacy = false

    enum SettingsPage { case model, tailscale, updates }
    var settingsPage = SettingsPage.model

    enum ShareStatus: Equatable {
        case off
        case waiting
        case on(String)
        case failed(String)
    }
    var shareStatus: ShareStatus = .off
    var shareEnabled = UserDefaults.standard.bool(forKey: "tailscaleShare") {
        didSet { UserDefaults.standard.set(shareEnabled, forKey: "tailscaleShare") }
    }
    private(set) var sharePort = UserDefaults.standard.object(forKey: "tailscaleSharePort") as? Int ?? TailscaleShare.defaultPort
    private let sharing = TailscaleShare.Session()
    private var shareTask: Task<Void, Never>?
    private var remoteKeyLoaded = false
    var hasServer = ServerManager.llamaServerPath() != nil

    let server = ServerManager()
    let monitor = ConnectionMonitor()
    private var store: ChatStore?
    private var generation: Task<Void, Never>?

    init() {
        do {
            store = try ChatStore()
            conversations = store?.loadAll() ?? []
            agents = store?.loadAgents() ?? []
        } catch {
            storeError = error.localizedDescription
        }
        models = ModelCatalog.scan()
        selectedModelPath = Self.pickModel(saved: UserDefaults.standard.string(forKey: "selectedModelPath"), in: models)
        selectedID = conversations.first?.id

        let ownPID = ProcessInfo.processInfo.processIdentifier
        monitor.start { [weak self] in
            guard let self else { return [] }
            var list: [(Int32, String)] = [(ownPID, "Hermit")]
            self.server.refreshChildPIDs()
            for (i, pid) in self.server.processIDs.enumerated() {
                list.append((pid, i == 0 ? "Sandbox watchdog" : "Model server"))
            }
            return list
        }

        sharing.onExit = { [weak self] in
            self?.shareStatus = .failed(TailscaleShare.ShareError.stopped.localizedDescription)
        }
        server.onStatusChange = { [weak self] status in self?.applyShare(status) }

        if shareEnabled { shareStatus = .waiting }
        if storeError == nil, hasServer, selectedModel != nil, UserDefaults.standard.object(forKey: "autoStart") as? Bool ?? true {
            startModel()
        }
    }

    // MARK: Tailscale sharing

    func setShareEnabled(_ on: Bool) {
        shareEnabled = on
        if server.isActive {
            // Reload the accepted keys in both directions, including when turning sharing off.
            startModel()
        } else {
            applyShare(server.status)
        }
    }

    func setSharePort(_ port: Int) {
        guard (1...65535).contains(port), port != sharePort else { return }
        sharePort = port
        UserDefaults.standard.set(port, forKey: "tailscaleSharePort")
        if shareEnabled { applyShare(server.status) }
    }

    func retrySharing() {
        guard shareEnabled else { return }
        if server.status == .ready && remoteKeyLoaded {
            applyShare(.ready)
        } else {
            startModel()
        }
    }

    private func applyShare(_ status: ServerManager.Status) {
        shareTask?.cancel()
        sharing.stop()
        guard shareEnabled else { shareStatus = .off; return }
        shareStatus = .waiting
        guard status == .ready else { return }
        guard remoteKeyLoaded else {
            shareStatus = .failed(TailscaleShare.ShareError.key.localizedDescription)
            return
        }
        let port = sharePort, local = server.port
        shareTask = Task {
            do {
                let address = try await sharing.start(port: port, localPort: local)
                if !Task.isCancelled { shareStatus = .on(address) }
            } catch {
                if !Task.isCancelled { shareStatus = .failed(error.localizedDescription) }
            }
        }
    }

    var selectedModel: ModelEntry? {
        models.first { $0.path.path == selectedModelPath }
    }

    /// The saved model if it is still there. If its file moved, the same file name in its new place.
    /// With no saved choice, start with the smallest download.
    static func pickModel(saved: String?, in models: [ModelEntry]) -> String? {
        if let saved {
            if models.contains(where: { $0.path.path == saved }) { return saved }
            let file = URL(fileURLWithPath: saved).lastPathComponent
            if let moved = models.first(where: { $0.path.lastPathComponent == file }) { return moved.path.path }
        }
        return models.min { $0.sizeBytes < $1.sizeBytes }?.path.path
    }

    /// The short name, with the quantization added when two models would otherwise look the same.
    func displayName(_ model: ModelEntry) -> String {
        let short = model.shortName
        let clash = models.contains { $0.id != model.id && $0.shortName == short }
        guard clash, let quant = model.quantLabel else { return short }
        return "\(short) \(quant)"
    }

    var chatsFolder: URL? { store?.directory }

    // MARK: model

    func refreshModels() {
        hasServer = ServerManager.llamaServerPath() != nil
        models = ModelCatalog.scan()
        selectedModelPath = Self.pickModel(saved: selectedModelPath, in: models)
        if server.isActive, server.model?.path != selectedModel?.path { stopModel() }
        if hasServer, selectedModel != nil, !server.isActive { startModel() }
    }

    func startModel() {
        guard let model = selectedModel else {
            errorMessage = "No model found in ~/Models."
            return
        }
        stopGenerating()
        let extra = shareEnabled ? [TailscaleShare.remoteKey()].compactMap { $0 } : []
        remoteKeyLoaded = !extra.isEmpty
        server.start(model, settings: .load(), extraKeys: extra)
    }

    func stopModel() {
        stopGenerating()
        server.stop()
    }

    /// On quit: stop the model and take Hermit's port off the tailnet before exiting.
    func shutdown() {
        stopModel()
        shareTask?.cancel()
        sharing.stop()
    }

    func selectModel(_ model: ModelEntry) {
        selectedModelPath = model.path.path
        startModel()
    }

    // MARK: chats

    var selectedIndex: Int? {
        conversations.firstIndex { $0.id == selectedID }
    }

    @discardableResult
    func newChat() -> UUID {
        if let i = selectedIndex, conversations[i].messages.isEmpty {
            return conversations[i].id
        }
        var chat = Conversation()
        chat.thinking = ThinkingMode(rawValue: UserDefaults.standard.string(forKey: "defaultThinking") ?? "") ?? .off
        conversations.insert(chat, at: 0)
        selectedID = chat.id
        return chat.id
    }

    func delete(_ id: UUID) {
        if activity?.chatID == id { stopGenerating() }
        conversations.removeAll { $0.id == id }
        do { try store?.delete(id) } catch { errorMessage = error.localizedDescription }
        if selectedID == id { selectedID = conversations.first?.id }
    }

    func rename(_ id: UUID, to title: String) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        conversations[i].title = clean
        persist(i)
    }

    func setThinking(_ mode: ThinkingMode) {
        guard let i = selectedIndex else { return }
        conversations[i].thinking = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "defaultThinking")
        persist(i)
    }

    func setSystemPrompt(_ text: String) {
        guard let i = selectedIndex else { return }
        if conversations[i].systemPrompt != text { conversations[i].agentName = nil }
        conversations[i].systemPrompt = text
        persist(i)
    }

    func useAgent(_ agent: ChatAgent?) {
        guard let i = selectedIndex else { return }
        conversations[i].useAgent(agent)
        persist(i)
    }

    func saveAgent(_ agent: ChatAgent) throws {
        guard let store else { throw CocoaError(.fileWriteNoPermission) }
        try store.saveAgent(agent)
        agents.removeAll { $0.id == agent.id }
        agents.append(agent)
        useAgent(agent)
    }

    func deleteAgent(_ agent: ChatAgent) throws {
        guard let store else { throw CocoaError(.fileWriteNoPermission) }
        try store.deleteAgent(agent.id)
        agents.removeAll { $0.id == agent.id }
    }

    func exportMarkdown(_ id: UUID) {
        guard let chat = conversations.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(chat.title).md"
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ChatStore.markdown(for: chat).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: context

    func compactChat() {
        guard activity == nil, server.status == .ready, let base = server.baseURL,
              let i = selectedIndex, let plan = Compaction(conversations[i]) else { return }
        let id = conversations[i].id
        let key = server.apiKey
        activity = .compact(id)
        generation = Task {
            defer {
                activity = nil
                generation = nil
            }
            do {
                let summary = try await ChatClient.compact(plan, baseURL: base, apiKey: key)
                try Task.checkCancellation()
                guard let j = conversations.firstIndex(where: { $0.id == id }) else { return }
                try saveSummary(summary, at: j)
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }

    func useFullHistory() {
        guard activity == nil, let i = selectedIndex else { return }
        do { try saveSummary(nil, at: i) } catch { errorMessage = error.localizedDescription }
    }

    private func saveSummary(_ summary: ChatSummary?, at index: Int) throws {
        guard let store else { throw CocoaError(.fileWriteNoPermission) }
        var updated = conversations[index]
        updated.summary = summary
        try store.save(updated)
        conversations[index] = updated
    }

    // MARK: sending

    func send(_ text: String, images: [Data]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        guard activity == nil, server.status == .ready else { return }
        if selectedIndex == nil { newChat() }
        guard let i = selectedIndex else { return }

        conversations[i].messages.append(ChatMessage(role: .user, content: trimmed, images: images))
        if conversations[i].title == "New chat" {
            conversations[i].title = Self.title(from: trimmed)
        }
        persist(i)
        generate(chatID: conversations[i].id)
    }

    /// Drops the last reply and asks again.
    func regenerate() {
        guard activity == nil, server.status == .ready, let i = selectedIndex,
              conversations[i].messages.last?.role == .assistant else { return }
        conversations[i].messages.removeLast()
        generate(chatID: conversations[i].id)
    }

    func stopGenerating() {
        generation?.cancel()
    }

    private func generate(chatID: UUID) {
        guard server.status == .ready, let base = server.baseURL else {
            errorMessage = "Choose Load Model in the composer."
            return
        }
        guard let i = conversations.firstIndex(where: { $0.id == chatID }) else { return }
        let request = conversations[i]
        conversations[i].messages.append(ChatMessage(role: .assistant, content: ""))
        activity = .reply(chatID)
        let key = server.apiKey

        generation = Task {
            do {
                for try await delta in ChatClient.stream(baseURL: base, apiKey: key, conversation: request) {
                    guard let j = conversations.firstIndex(where: { $0.id == chatID }),
                          var last = conversations[j].messages.last else { break }
                    last.content += delta.content
                    last.reasoning += delta.reasoning
                    if let stats = delta.stats { last.stats = stats }
                    conversations[j].messages[conversations[j].messages.count - 1] = last
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                errorMessage = error.localizedDescription
            }
            finish(chatID)
        }
    }

    private func finish(_ chatID: UUID) {
        activity = nil
        generation = nil
        guard let j = conversations.firstIndex(where: { $0.id == chatID }) else { return }
        if let last = conversations[j].messages.last, last.role == .assistant,
           last.content.isEmpty, last.reasoning.isEmpty {
            conversations[j].messages.removeLast()
        }
        conversations[j].updatedAt = Date()
        persist(j)
        let chat = conversations.remove(at: j)
        conversations.insert(chat, at: 0)
    }

    private func persist(_ index: Int) {
        guard let store else { return }
        do { try store.save(conversations[index]) } catch { errorMessage = error.localizedDescription }
    }

    private static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Image"
        return line.count > 48 ? String(line.prefix(48)) + "…" : line
    }
}
