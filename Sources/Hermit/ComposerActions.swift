import SwiftUI

struct ComposerActions: View {
    @Environment(AppState.self) private var state
    let chat: Conversation
    let canSend: Bool
    let send: () -> Void
    let attach: () -> Void
    @State private var editor: PromptDraft?
    @State private var showHistory = false

    var body: some View {
        VStack(spacing: 9) {
            if state.activity == .compact(chat.id) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Compacting chat…")
                    Spacer()
                    Button("Cancel") { state.stopGenerating() }
                }
                .font(.callout)
            } else if let work = state.activity, work.chatID != chat.id {
                Button { state.selectedID = work.chatID } label: {
                    Label(work.isCompacting ? "Compacting another chat" : "Replying in another chat",
                          systemImage: "arrow.up.right")
                }
                .buttonStyle(.link)
            } else if chat.summarizedCount > 0 {
                Button { showHistory = true } label: {
                    Label("\(chat.summarizedCount) messages summarized · View summary", systemImage: "text.alignleft")
                }
                .buttonStyle(.link)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            ViewThatFits(in: .horizontal) {
                controls(compact: false)
                controls(compact: true)
                VStack(spacing: 8) {
                    HStack {
                        modelPicker(compact: true)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 12) {
                        options(compact: true)
                        Spacer(minLength: 0)
                        action
                    }
                }
            }
        }
        .sheet(item: $editor) { draft in PromptEditor(draft: draft) }
        .sheet(isPresented: $showHistory) { HistorySheet() }
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 14) {
            modelPicker(compact: compact)
            options(compact: compact)
            Spacer(minLength: 0)
            action
        }
    }

    @ViewBuilder
    private func options(compact: Bool) -> some View {
        Menu {
            Button("New Agent…") { editor = .newAgent() }
            if !chat.systemPrompt.isEmpty {
                Button("Edit Chat Instructions…") { editor = .prompt(chat.systemPrompt) }
                Button("Clear Instructions") { state.useAgent(nil) }
            }
            if !state.agents.isEmpty {
                Divider()
                ForEach(sortedAgents) { agent in
                    Button { state.useAgent(agent) } label: {
                        if chat.agentName == agent.name && chat.systemPrompt == agent.instructions {
                            Label(agent.name, systemImage: "checkmark")
                        } else {
                            Text(agent.name)
                        }
                    }
                }
                Divider()
                Menu("Edit Agents") {
                    ForEach(sortedAgents) { agent in
                        Button(agent.name) { editor = .edit(agent) }
                    }
                }
            }
        } label: {
            optionLabel(agentTitle, icon: chat.systemPrompt.isEmpty ? "person.crop.circle" : "person.crop.circle.fill",
                        compact: compact, active: !chat.systemPrompt.isEmpty)
        }
        .composerMenu("Agents, \(agentTitle)", help: "Choose or create an agent")

        Menu {
            Button { editor = .prompt(chat.systemPrompt) } label: {
                Label("System Prompt…", systemImage: "text.bubble")
            }
            Button { showHistory = true } label: {
                Label("Compact Chat…", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            if state.selectedModel?.mmproj == nil {
                Divider()
                Text("Images require a vision model")
            }
        } label: {
            optionLabel("Tools", icon: "slider.horizontal.3", compact: compact)
        }
        .composerMenu("Tools", help: "System prompt and chat compaction")

        if state.selectedModel?.mmproj != nil {
            Button(action: attach) {
                Image(systemName: "photo.badge.plus").frame(width: 22, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Attach images")
            .help("Attach images")
        }

        Menu {
            Picker("Thinking", selection: Binding(get: { chat.thinking }, set: { state.setThinking($0) })) {
                ForEach(ThinkingMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            optionLabel(chat.thinking.label, icon: "brain", compact: compact, active: chat.thinking != .off)
        }
        .composerMenu(chat.thinking.label, help: "Thinking effort for this chat")
    }

    private var agentTitle: String {
        chat.agentName ?? (chat.systemPrompt.isEmpty ? "Agent" : "Custom")
    }

    private var sortedAgents: [ChatAgent] {
        state.agents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func optionLabel(_ name: String, icon: String, compact: Bool, active: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 14))
            if !compact {
                Text(abbreviated(name, limit: 16)).lineLimit(1)
            }
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .frame(minWidth: 22, minHeight: 30)
        .contentShape(Rectangle())
    }

    private func modelPicker(compact: Bool) -> some View {
        Menu {
            if state.activity != nil {
                Text("Finish the current task to switch models")
            } else if state.server.isActive {
                Button(state.server.status == .starting ? "Cancel Loading" : "Unload Model") { state.stopModel() }
            } else {
                Button("Load Model") { state.startModel() }.disabled(state.selectedModel == nil)
            }
            Divider()
            ForEach(state.models) { model in
                Button {
                    if model != state.selectedModel || !state.server.isActive { state.selectModel(model) }
                } label: {
                    let name = modelLabel(model)
                    if model == state.selectedModel {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            .disabled(state.activity != nil)
            Divider()
            Button("Add Model…") { state.library.choose(folders: false) }
            Button("Add Folder…") { state.library.choose(folders: true) }
            LibrarySettingsButton(state: state)
            Button("Rescan Models") { state.refreshModels() }
                .disabled(state.activity != nil)
        } label: {
            let short = abbreviated(modelName, limit: compact ? 13 : 24)
            Text("\(short) · \(modelStatus)").font(.callout.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.leading, 22)
        .padding(.trailing, 7)
        .frame(height: 30)
        .overlay(alignment: .leading) {
            StatusDot(status: state.server.status).padding(.leading, 9).allowsHitTesting(false)
        }
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .accessibilityLabel("\(modelName), \(modelStatus)")
        .help(modelHelp)
    }

    private func modelLabel(_ model: ModelEntry) -> String {
        let duplicate = state.library.catalog.duplicateNames.contains(model.name)
        let folder = duplicate ? " · " + (model.folder.path as NSString).abbreviatingWithTildeInPath : ""
        return "\(model.name) · \(model.sizeLabel)" + (model.mmproj == nil ? "" : " · Vision") + folder
    }

    private func abbreviated(_ text: String, limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    private var modelName: String { state.selectedModel.map(state.displayName) ?? "Choose model" }

    private var modelStatus: String {
        switch state.server.status {
        case .ready: return "Loaded"
        case .starting: return "Loading…"
        case .stopped: return "Unloaded"
        case .failed: return "Failed"
        }
    }

    private var modelHelp: String {
        if case .failed(let why) = state.server.status { return why }
        return "\(state.selectedModel?.name ?? modelName) · \(modelStatus)\nSwitch, load or unload a model"
    }

    @ViewBuilder
    private var action: some View {
        if state.activity == .reply(chat.id) {
            Button { state.stopGenerating() } label: {
                Label("Stop Reply", systemImage: "stop.fill")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 12).frame(height: 32)
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .background(Capsule().fill(Color.primary))
            }
            .buttonStyle(.plain)
            .help("Stop reply (⌘.) and keep the model loaded")
        } else if !state.server.isActive && state.selectedModel != nil {
            Button("Load Model") { state.startModel() }
                .buttonStyle(.borderedProminent)
                .disabled(state.activity != nil)
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(canSend ? Color.accentColor : Color.secondary.opacity(0.4)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send message")
            .help("Send (Return)")
        }
    }
}

private extension View {
    func composerMenu(_ title: String, help: String) -> some View {
        menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(title)
            .help(help)
    }
}
