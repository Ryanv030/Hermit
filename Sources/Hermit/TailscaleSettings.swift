import AppKit
import SwiftUI

struct TailscaleSettings: View {
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var phase
    @State private var connection: TailscaleShare.Connection?
    @State private var refresh = 0
    @State private var showAdvanced = false

    var body: some View {
        Form {
            Section {
                Toggle("Share this model over Tailscale", isOn: Binding(
                    get: { state.shareEnabled },
                    set: { state.setShareEnabled($0) }
                ))
                .toggleStyle(.switch)
                .disabled(!state.shareEnabled && (connection?.ready != true || !modelAvailable))
                Text("Switching this on or off restarts the model. Anyone with network access and the API key can use the model while Hermit is running.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("This Mac") {
                HStack {
                    connectionStatus
                    Spacer()
                    Button("Check Again") { refresh += 1 }
                        .disabled(connection == nil)
                }
                modelStatus
                if state.shareEnabled && connection?.ready == true && state.server.status == .ready {
                    switch state.shareStatus {
                    case .conflict(let alternative):
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Port \(String(state.sharePort)) is in use", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text("Switch to \(String(alternative))? You’ll need to copy the new Base URL to your other devices.")
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("Use \(String(alternative))") { state.setSharePort(alternative) }
                                Button("Retry \(String(state.sharePort))") { state.retrySharing() }
                            }
                        }
                    case .failed(let reason):
                        HStack {
                            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Retry") { state.retrySharing() }
                        }
                    case .waiting: Label("Starting Tailscale Serve…", systemImage: "hourglass")
                    case .off, .on: EmptyView()
                    }
                }
            }
            Section("Other device") {
                if case .on(let address) = state.shareStatus, let model = state.server.model, connection?.ready == true {
                    ClientDetails(address: address, modelID: model.name)
                } else if state.shareEnabled {
                    Text("Connection details will appear here when your Mac is sharing the model.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Install [Tailscale](https://tailscale.com/download) on both devices and connect them to the same private network. Turn on sharing here to see the connection details for your chat app.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    SharingOptions()
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: phase) { _, value in
            if value == .active { refresh += 1 }
        }
        .task(id: refresh) {
            let status = await Task.detached { TailscaleShare.connection() }.value
            if !Task.isCancelled { connection = status }
        }
    }

    private var modelAvailable: Bool {
        state.hasServer && state.selectedModel != nil && state.storeError == nil
    }

    @ViewBuilder
    private var connectionStatus: some View {
        switch connection {
        case nil: Label("Checking Tailscale…", systemImage: "hourglass")
        case .missing:
            Link("Install Tailscale ↗", destination: URL(string: "https://tailscale.com/download/mac")!)
        case .signedOut: Label("Open Tailscale and sign in.", systemImage: "person.crop.circle")
        case .needsApproval: Label("Ask your network admin to approve this Mac.", systemImage: "person.badge.clock")
        case .offline: Label("Connect this Mac in Tailscale.", systemImage: "network.slash")
        case .unavailable: Label("Open Tailscale and check your connection.", systemImage: "network.slash")
        case .connected:
            Label("Tailscale connected", systemImage: "checkmark.circle.fill").foregroundStyle(.primary, .teal)
        }
    }

    @ViewBuilder
    private var modelStatus: some View {
        if !modelAvailable {
            Label("Finish setting up local chat in Hermit first.", systemImage: "desktopcomputer")
        } else {
            switch state.server.status {
            case .ready:
                if case .on = state.shareStatus, connection?.ready == true {
                    Label("Sharing your model", systemImage: "checkmark.circle.fill").foregroundStyle(.primary, .teal)
                } else {
                    Label("Model running", systemImage: "checkmark.circle.fill")
                }
            case .starting: Label("Loading model…", systemImage: "hourglass")
            case .failed, .stopped:
                HStack {
                    Label(state.server.status == .stopped ? "Model unloaded" : "Model failed to load. Check the Privacy panel.",
                          systemImage: "pause.circle")
                    Spacer()
                    Button("Load Model") { state.startModel() }
                }
            }
        }
    }
}

private struct ClientDetails: View {
    let address: String
    let modelID: String
    @State private var visibleKey: String?
    @State private var keyError = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Text("On the same Tailscale network, choose OpenAI-compatible in your chat app. Enter these values and send a message.")
            .fixedSize(horizontal: false, vertical: true)
        field("Base URL", value: address)
        field("API key", value: visibleKey ?? "••••••••••••", secret: true)
        field("Model ID", value: modelID)
        if let link = TailscaleShare.testLink(for: address) {
            HStack {
                Text("Open the test link on the other device and look for “ok”.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                CopyField(label: "test link", title: "Copy Test Link") { link }
            }
        }
        if keyError {
            Text("Allow Hermit to read the API key in Keychain, then try again.").foregroundStyle(.orange)
        }
    }

    private func field(_ label: String, value: String, secret: Bool = false) -> some View {
        HStack {
            Text(label).frame(width: 68, alignment: .leading)
            Text(verbatim: value)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if secret {
                Button(visibleKey == nil ? "Show" : "Hide") {
                    visibleKey = visibleKey == nil ? readKey() : nil
                }
                .onDisappear { visibleKey = nil }
                .onChange(of: phase) { _, value in
                    if value != .active { visibleKey = nil }
                }
            }
            CopyField(label: label) { secret ? readKey() : value }
        }
    }

    private func readKey() -> String? {
        let key = TailscaleShare.remoteKey(createIfMissing: false)
        keyError = key == nil
        return key
    }
}

private struct CopyField: View {
    let label: String
    var title = "Copy"
    let read: () -> String?
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : title) {
            guard let value = read() else { return }
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
        }
        .accessibilityLabel(copied ? "\(label) copied" : "Copy \(label)")
        .help("Copy \(label)")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

private struct SharingOptions: View {
    @Environment(AppState.self) private var state
    @State private var portText = ""
    @State private var confirmChange = false
    @State private var confirmPort = false
    @State private var keyError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tailscale port")
                Spacer()
                TextField("8484", text: $portText).frame(width: 80)
                    .onSubmit { applyPort() }
                Button("Apply") { applyPort() }
                    .disabled(validPort == nil || validPort == state.sharePort)
            }
            if validPort == nil {
                Text("Enter a port from 1 to 65535.").foregroundStyle(.orange)
            } else {
                Text(state.portPreference == .automatic
                     ? "Hermit starts at 8484 and remembers the first available port. Apply a different port to choose it yourself."
                     : "This port is saved. Changing it requires a new Base URL on your other devices.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if case .on = state.shareStatus {
                Button("Replace API Key…") { confirmChange = true }
                    .confirmationDialog("Replace the API key?", isPresented: $confirmChange) {
                        Button("Replace API Key", role: .destructive) {
                            keyError = TailscaleShare.newRemoteKey() == nil
                            if !keyError { state.startModel() }
                        }
                    } message: {
                        Text("This restarts the model. Every connected app will need the new key.")
                    }
                if keyError { Text("Keychain could not replace the key. The current key still works.").foregroundStyle(.orange) }
            }
        }
        .onChange(of: state.sharePort, initial: true) { _, port in portText = String(port) }
        .confirmationDialog("Change the sharing port?", isPresented: $confirmPort) {
            Button("Use \(portText)") {
                if let validPort { state.setSharePort(validPort) }
            }
            Button("Cancel", role: .cancel) { portText = String(state.sharePort) }
        } message: {
            Text("This changes the Base URL. Update it on each connected device.")
        }
    }

    private var validPort: Int? {
        guard let value = Int(portText), (1...65535).contains(value) else { return nil }
        return value
    }

    private func applyPort() {
        guard let validPort, validPort != state.sharePort else { return }
        if state.portPreference == .automatic {
            state.setSharePort(validPort)
        } else {
            confirmPort = true
        }
    }
}
