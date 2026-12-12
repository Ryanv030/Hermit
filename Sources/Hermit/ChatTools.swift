import SwiftUI

struct PromptDraft: Identifiable {
    let id = UUID()
    var agentID: UUID?
    var saveAsAgent: Bool
    var name = ""
    var instructions = ""

    static func newAgent() -> Self { Self(saveAsAgent: true) }
    static func prompt(_ text: String) -> Self { Self(saveAsAgent: false, instructions: text) }
    static func edit(_ agent: ChatAgent) -> Self {
        Self(agentID: agent.id, saveAsAgent: true, name: agent.name, instructions: agent.instructions)
    }
}

struct PromptEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var draft: PromptDraft
    @State private var error: String?
    @State private var confirmDelete = false

    private var title: String {
        if draft.agentID != nil { return "Edit agent" }
        return draft.saveAsAgent ? "New agent" : "System prompt"
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var duplicate: Bool {
        state.agents.contains { $0.id != draft.agentID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    private var invalid: Bool {
        draft.saveAsAgent && (name.isEmpty || duplicate || draft.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.weight(.semibold))
                Text(draft.saveAsAgent
                     ? "Reuse these instructions in any chat on this Mac. Other chats keep their own copy."
                     : "Guide the model’s replies in this chat. Leave the prompt blank to clear it.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if draft.saveAsAgent {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name").font(.headline)
                    TextField("e.g. Writing coach", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                    if duplicate { Text("An agent already has this name.").font(.callout).foregroundStyle(.red) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Instructions").font(.headline)
                    Spacer()
                    Menu("Add example") {
                        Button("Writing coach") {
                            add("Help me edit my writing. Keep my voice, flag unclear sentences and suggest the smallest useful changes. Explain each edit briefly.")
                        }
                        Button("Tutor") {
                            add("Teach one concept at a time. Ask what I know first. Give me a short exercise and wait for my answer before showing the solution.")
                        }
                        Button("Code reviewer") {
                            add("Review the code I provide for correctness and missing tests. Lead with the most important issue, explain how to reproduce it and suggest a minimal fix.")
                        }
                    }
                    .fixedSize()
                }
                TextEditor(text: $draft.instructions)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                    .frame(height: 162)
                    .accessibilityLabel("Instructions")
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if let id = draft.agentID, let agent = state.agents.first(where: { $0.id == id }) {
                    Button("Delete Agent…", role: .destructive) { confirmDelete = true }
                        .confirmationDialog("Delete “\(agent.name)”?", isPresented: $confirmDelete) {
                            Button("Delete Agent", role: .destructive) {
                                do {
                                    try state.deleteAgent(agent)
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        } message: {
                            Text("Existing chats keep their instructions.")
                        }
                } else {
                    Toggle("Save as reusable agent", isOn: $draft.saveAsAgent)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.saveAsAgent ? "Save & Use" : "Apply to Chat") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(invalid)
            }
        }
        .padding(22)
        .frame(width: 510)
    }

    private func add(_ example: String) {
        if !draft.instructions.isEmpty { draft.instructions += "\n\n" }
        draft.instructions += example
    }

    private func save() {
        if draft.saveAsAgent {
            let agent = ChatAgent(id: draft.agentID ?? UUID(), name: name, instructions: draft.instructions)
            do { try state.saveAgent(agent) }
            catch { self.error = error.localizedDescription; return }
        } else {
            state.setSystemPrompt(draft.instructions)
        }
        dismiss()
    }
}

struct HistorySheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let index = state.selectedIndex {
            let chat = state.conversations[index]
            let range = chat.compactionRange
            VStack(alignment: .leading, spacing: 14) {
                Text("Compact chat").font(.title2.weight(.semibold))
                Text("Your local model summarizes older messages for future replies. The last two exchanges stay in full. You can still read, search and export the entire chat.")
                    .fixedSize(horizontal: false, vertical: true)
                if chat.summarizedCount > 0, let summary = chat.summary {
                    Text("Current summary · \(chat.summarizedCount) messages").font(.headline)
                    ScrollView {
                        Text(summary.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 144)
                    .padding(10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                Group {
                    if range == nil {
                        Text(chat.summarizedCount > 0 ? "Continue chatting to compact again." : "Available after three replies.")
                    } else if state.server.status != .ready {
                        Text("Load a model to compact this chat.")
                    } else if state.activity != nil {
                        Text("Wait for the current task to finish.")
                    } else if let range {
                        Text("Summarize \(range.count) older messages. Summaries can miss details. Images and thinking traces are omitted.")
                    }
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if chat.summarizedCount > 0 {
                        Button("Use Full History") { state.useFullHistory(); dismiss() }
                            .disabled(state.activity != nil)
                    }
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Compact Chat") { state.compactChat(); dismiss() }
                        .disabled(range == nil || state.server.status != .ready || state.activity != nil)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(22)
            .frame(width: 480)
        }
    }
}
