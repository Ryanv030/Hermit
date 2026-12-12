import AppKit
import SwiftUI

struct PrivacyPanel: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    @State private var leakResult: Sandbox.ProbeResult?
    @State private var testing = false

    var body: some View {
        List {
            Section("Network") {
                if state.monitor.outsideSeen.isEmpty {
                    Label("No outside connections observed in samples.", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Outside connection seen", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    ForEach(state.monitor.outsideSeen, id: \.self) {
                        Text($0).font(.caption.monospaced()).foregroundStyle(.red)
                    }
                    Button("Clear alert") { state.monitor.clearAlerts() }
                }
                ForEach(state.monitor.connections) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c.process) · \(c.proto)").font(.caption.weight(.semibold))
                        Text(c.endpoint)
                            .font(.caption.monospaced())
                            .foregroundStyle(c.isLocal ? Color.secondary : Color.red)
                    }
                }
                if state.monitor.connections.isEmpty {
                    Text("No open connections").font(.caption).foregroundStyle(.secondary)
                }
                if let t = state.monitor.lastChecked {
                    Text("Checked \(t.formatted(date: .omitted, time: .standard)), every 2 seconds")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }

            Section("Tailscale sharing") {
                switch state.shareStatus {
                case .off:
                    Label("Hermit sharing is off.", systemImage: "lock.fill").font(.callout)
                case .waiting:
                    Label(state.server.status == .ready ? "Starting Tailscale Serve…" : "Waiting for the model", systemImage: "hourglass").font(.callout)
                case .on(let url):
                    Label("Shared with your tailnet at \(url)", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.callout).foregroundStyle(.orange)
                    Text("Requests from other devices show up above as local connections, because Tailscale relays them through this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                case .conflict:
                    Label("Port \(String(state.sharePort)) is busy. Review the alternative in Tailscale Settings.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                case .failed(let why):
                    Label(why, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                }
                Button("Tailscale Settings…") {
                    state.settingsPage = .tailscale
                    openSettings()
                }
            }

            Section("Model sandbox") {
                ForEach(Sandbox.plainRules, id: \.self) { rule in
                    Label(rule, systemImage: "lock.fill").font(.callout)
                }
                HStack {
                    Button(testing ? "Testing…" : "Run leak test") { runLeakTest() }
                        .disabled(testing || state.selectedModel == nil)
                    Spacer()
                }
                if let r = leakResult {
                    Label(r.detail, systemImage: r == .denied ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r == .denied ? Color.green : (r == .connected ? Color.red : Color.orange))
                        .font(.callout)
                }
            }

            Section("Chats") {
                Label("Saved chats use AES-256 encryption on disk", systemImage: "lock.doc.fill").font(.callout)
                Label("The key is in your login keychain as “\(ChatStore.keychainService)”", systemImage: "key.fill").font(.callout)
                Label("Chat requests use 127.0.0.1. Markdown exports are plain text.", systemImage: "network.slash").font(.callout)
                if let folder = state.chatsFolder {
                    Button("Show chat files in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                }
            }

            Section("Model server log") {
                DisclosureGroup("Last lines") {
                    Text(state.server.logLines.suffix(80).joined(separator: "\n"))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func runLeakTest() {
        guard let model = state.selectedModel else { return }
        leakResult = nil
        testing = true
        Task {
            leakResult = await Sandbox.leakTest(modelFiles: model.readableFiles)
            testing = false
        }
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        TabView(selection: $state.settingsPage) {
            ModelSettings()
                .tabItem { Label("Model", systemImage: "slider.horizontal.3") }
                .tag(AppState.SettingsPage.model)
            LibrarySettings()
                .tabItem { Label("Library", systemImage: "folder") }
                .tag(AppState.SettingsPage.library)
            TailscaleSettings()
                .tabItem { Label("Tailscale", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(AppState.SettingsPage.tailscale)
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(AppState.SettingsPage.updates)
        }
        .frame(width: 550, height: state.settingsPage == .tailscale ? 620 : (state.settingsPage == .library ? 420 : 300))
    }
}

private struct ModelSettings: View {
    @AppStorage("contextSize") private var contextSize = ServerSettings.defaultContext
    @AppStorage("kvCache8Bit") private var kvCache8Bit = true
    @AppStorage("cacheRAMMiB") private var cacheRAMMiB = ServerSettings.defaultCacheMiB
    @AppStorage("autoStart") private var autoStart = true
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Picker("Context size", selection: $contextSize) {
                ForEach(ServerSettings.contextChoices, id: \.self) { n in
                    Text("\(n / 1024)K tokens").tag(n)
                }
            }
            Toggle("8-bit context cache (half the memory)", isOn: $kvCache8Bit)
            Stepper("Conversation cache: \(cacheRAMMiB / 1024) GB", value: $cacheRAMMiB, in: 0...65_536, step: 1024)
            Toggle("Start the model when Hermit opens", isOn: $autoStart)
            HStack {
                Text("Changes apply the next time the model starts.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Restart model now") { state.startModel() }
            }
        }
        .formStyle(.grouped)
    }
}
