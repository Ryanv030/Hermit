import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var search = ""
    @State private var renaming: Conversation?
    @State private var renameText = ""
    @State private var deleting: Conversation?

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(selection: $state.selectedID) {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.chats) { chat in
                            ChatRow(chat: chat, generating: state.activity?.chatID == chat.id)
                                .tag(chat.id)
                                .contextMenu {
                                    Button("Rename…") {
                                        renameText = chat.title
                                        renaming = chat
                                    }
                                    Button("Export as Markdown…") { state.exportMarkdown(chat.id) }
                                    Divider()
                                    Button("Delete…", role: .destructive) { deleting = chat }
                                }
                        }
                    }
                }
            }
            .overlay {
                if state.conversations.isEmpty {
                    Text("No chats yet").font(.callout).foregroundStyle(.tertiary)
                } else if sections.isEmpty {
                    Text("No chats match").font(.callout).foregroundStyle(.tertiary)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarSettings()
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search chats")
            .navigationSplitViewColumnWidth(min: 210, ideal: 250)
            .toolbar {
                ToolbarItem {
                    Button { state.newChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                        .help("New chat (⌘N)")
                        .disabled(!state.hasServer || state.models.isEmpty)
                }
            }
        } detail: {
            if state.conversations.isEmpty && state.initialScan && state.library.scanning {
                ProgressView("Looking for models…")
            } else if state.conversations.isEmpty && (!state.hasServer || state.models.isEmpty) && !state.server.isActive {
                SetupView()
            } else if state.selectedIndex != nil {
                ChatView()
            } else {
                WelcomeView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { state.showPrivacy.toggle() } label: {
                    Label("Privacy", systemImage: state.monitor.outsideSeen.isEmpty ? "lock.shield" : "exclamationmark.shield.fill")
                }
                .help("Sandbox rules and live network connections (⌥⌘I)")
            }
        }
        .modelDropZone()
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            state.library.start()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            state.library.start()
        }
        .inspector(isPresented: $state.showPrivacy) {
            PrivacyPanel()
                .inspectorColumnWidth(min: 300, ideal: 340, max: 480)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } }
        )) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .alert("Rename chat", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let chat = renaming { state.rename(chat.id, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(
            "Delete “\(deleting?.title ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let chat = deleting { state.delete(chat.id) }
                deleting = nil
            }
        } message: {
            Text("The encrypted chat file is removed from this Mac. This cannot be undone.")
        }
        .overlay {
            if let problem = state.storeError {
                ContentUnavailableView(
                    "Chats are locked",
                    systemImage: "lock.trianglebadge.exclamationmark",
                    description: Text(problem + "\nNo new key was made, so your saved chats are safe. Quit, then reopen Hermit and allow keychain access.")
                )
                .background(.background)
            }
        }
    }

    private var filtered: [Conversation] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return state.conversations }
        return state.conversations.filter { chat in
            chat.title.localizedCaseInsensitiveContains(q)
                || chat.messages.contains { $0.content.localizedCaseInsensitiveContains(q) }
        }
    }

    /// Chats grouped by when they were last used, newest first.
    private var sections: [(title: String, chats: [Conversation])] {
        let cal = Calendar.current
        let now = Date()
        var order: [String] = []
        var groups: [String: [Conversation]] = [:]
        for chat in filtered.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: chat.updatedAt), to: cal.startOfDay(for: now)).day ?? 0
            let title: String
            switch days {
            case ..<1: title = "Today"
            case 1: title = "Yesterday"
            case 2..<7: title = "Previous 7 days"
            case 7..<30: title = "Previous 30 days"
            default: title = chat.updatedAt.formatted(.dateTime.month(.wide).year())
            }
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(chat)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}

private struct SidebarSettings: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button {
                    state.settingsPage = .tailscale
                    openSettings()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                        Text("Tailscale")
                        Spacer()
                        switch state.shareStatus {
                        case .off: Text("Off").foregroundStyle(.secondary)
                        case .waiting: Text("Waiting").foregroundStyle(.secondary)
                        case .on: Text("Sharing").foregroundStyle(.teal)
                        case .failed, .conflict: Label("Check", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .help("Open Tailscale sharing settings")
                Button {
                    state.settingsPage = .model
                    openSettings()
                } label: {
                    Label("Model settings", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .help("Model settings (⌘,)")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}

private struct ChatRow: View {
    var chat: Conversation
    var generating: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title).lineLimit(1)
                if let preview {
                    Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if generating { ProgressView().controlSize(.mini) }
        }
        .padding(.vertical, 2)
    }

    private var preview: String? {
        guard let last = chat.messages.last(where: { !$0.content.isEmpty }) else { return nil }
        return last.content.split(whereSeparator: \.isNewline).first.map(String.init)
    }
}

/// Shown when no chat is selected.
private struct WelcomeView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 16) {
            ShellBadge(size: 88)
            Text("Hermit").font(.largeTitle.weight(.semibold))
            Text("Chat with a model running on your Mac.")
                .foregroundStyle(.secondary)
            Button { state.newChat() } label: {
                Label("New Chat", systemImage: "square.and.pencil").padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SetupView: View {
    @Environment(AppState.self) private var state
    @State private var checked = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ShellBadge(size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Set up local chat").font(.largeTitle.bold())
                    Text("Hermit runs a model on your Mac. No account required.")
                        .foregroundStyle(.secondary)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 16) {
                        step("Install llama.cpp", ready: state.hasServer) {
                            Text("Run this command in Terminal using [Homebrew](https://brew.sh).")
                            Text("brew install llama.cpp").font(.body.monospaced()).textSelection(.enabled)
                        }
                        Divider()
                        step("Add a GGUF model", ready: !state.models.isEmpty) {
                            Text("Drop a GGUF file or folder here. Hermit uses files in place and also watches ~/Models.")
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("Add Model…") { state.library.choose(folders: false) }
                                    .buttonStyle(.borderedProminent)
                                Button("Add Folder…") { state.library.choose(folders: true) }
                                Button("Open ~/Models") { openFolder() }
                            }
                            Link("Get Qwen3 0.6B (640 MB) ↗", destination: URL(string: "https://huggingface.co/Qwen/Qwen3-0.6B-GGUF/blob/main/Qwen3-0.6B-Q8_0.gguf")!)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(state.library.scanning ? "Checking…" : "Check Setup") { state.refreshModels(); checked = true }
                        .disabled(state.library.scanning)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    if checked && !state.library.scanning {
                        Text(state.hasServer ? "No complete model found. Check the folder and all numbered parts." : "llama-server is still missing.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
            }
            .frame(maxWidth: 460)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(_ title: String, ready: Bool, @ViewBuilder details: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ready ? Color.green : Color.secondary).font(.title3)
                .accessibilityLabel(ready ? "Ready" : "Required")
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if !ready { details() }
            }
        }
    }

    private func openFolder() {
        guard let folder = ModelCatalog.searchRoots.first else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            state.errorMessage = error.localizedDescription
        }
    }
}

/// The 🐚 in a soft teal circle, matching the app icon.
struct ShellBadge: View {
    var size: CGFloat

    var body: some View {
        Text("🐚")
            .font(.system(size: size * 0.52))
            .frame(width: size, height: size)
            .background(
                Circle().fill(LinearGradient(
                    colors: [Color(red: 0.36, green: 0.78, blue: 0.76), Color(red: 0.12, green: 0.45, blue: 0.55)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
            )
            .shadow(color: .black.opacity(0.12), radius: size * 0.08, y: size * 0.03)
    }
}

struct StatusDot: View {
    var status: ServerManager.Status

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .overlay {
                if status == .starting {
                    Circle().stroke(color.opacity(0.5), lineWidth: 2).scaleEffect(1.8)
                }
            }
    }

    private var color: Color {
        switch status {
        case .stopped: return .gray
        case .starting: return .orange
        case .ready: return .green
        case .failed: return .red
        }
    }
}

extension ServerManager {
    /// True while the model is loading or ready.
    var isActive: Bool { status == .ready || status == .starting }
}
