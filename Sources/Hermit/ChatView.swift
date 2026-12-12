import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(AppState.self) private var state
    @State private var draft = ""
    @State private var attachments: [Data] = []
    @State private var showSystemPrompt = false
    @FocusState private var composerFocused: Bool

    private let column: CGFloat = 760

    var body: some View {
        if let i = state.selectedIndex {
            let chat = state.conversations[i]
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if chat.messages.isEmpty {
                            EmptyChat()
                        }
                        ForEach(chat.messages) { message in
                            MessageRow(
                                message: message,
                                isStreaming: state.generatingID == chat.id && message.id == chat.messages.last?.id,
                                isLast: message.id == chat.messages.last?.id,
                                canAskAgain: state.generatingID == nil && state.server.status == .ready
                            )
                            .id(message.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                    .frame(maxWidth: column)
                    .frame(maxWidth: .infinity)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    composer(chat)
                }
                .onChange(of: chat.messages.last?.content.count) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onChange(of: chat.messages.last?.reasoning.count) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onChange(of: chat.id) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                    composerFocused = true
                }
                .onAppear { composerFocused = true }
            }
            .navigationTitle(chat.title)
            .sheet(isPresented: $showSystemPrompt) {
                SystemPromptSheet(text: chat.systemPrompt) { state.setSystemPrompt($0) }
            }
        }
    }

    @ViewBuilder
    private func composer(_ chat: Conversation) -> some View {
        let generating = state.generatingID == chat.id
        let canSend = state.server.status == .ready && state.generatingID == nil && !(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty)
        VStack(alignment: .leading, spacing: 10) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(attachments.enumerated()), id: \.offset) { index, data in
                            ZStack(alignment: .topTrailing) {
                                if let image = NSImage(data: data) {
                                    Image(nsImage: image).resizable().scaledToFill()
                                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Button { attachments.remove(at: index) } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.6))
                                }
                                .buttonStyle(.plain)
                                .padding(3)
                            }
                        }
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(state.server.status == .ready ? "Message \(state.selectedModel.map(state.displayName) ?? "the model")" : "Message")
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 22, maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($composerFocused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        submit()
                        return .handled
                    }
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "brain").foregroundStyle(.secondary)
                    Picker("Thinking", selection: Binding(get: { chat.thinking }, set: { state.setThinking($0) })) {
                        ForEach(ThinkingMode.allCases) { Text($0.shortLabel).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
                .help("Thinking: slower but more careful answers. Use High for code and hard problems.")

                ComposerIcon(systemName: "photo.badge.plus", help: state.selectedModel?.mmproj == nil ? "This model cannot see images" : "Attach images") {
                    pickImages()
                }
                .disabled(state.selectedModel?.mmproj == nil)

                ComposerIcon(systemName: chat.systemPrompt.isEmpty ? "text.bubble" : "text.bubble.fill",
                             help: chat.systemPrompt.isEmpty ? "Add a system prompt for this chat" : "Edit this chat's system prompt") {
                    showSystemPrompt = true
                }

                Spacer(minLength: 8)

                ModelStatusPill()

                if generating {
                    RoundButton(systemName: "stop.fill", enabled: true, help: "Stop the reply (⌘.)") {
                        state.stopGenerating()
                    }
                } else {
                    RoundButton(systemName: "arrow.up", enabled: canSend, help: "Send (Return)") {
                        submit()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(composerFocused ? 0.16 : 0.08))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .padding(.top, 4)
        .frame(maxWidth: column)
        .frame(maxWidth: .infinity)
        .onTapGesture { composerFocused = true }
    }

    private func submit() {
        guard state.generatingID == nil, state.server.status == .ready else { return }
        let text = draft
        let images = attachments
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return }
        draft = ""
        attachments = []
        state.send(text, images: images)
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let data = Self.normalizedImage(url) { attachments.append(data) }
        }
    }

    /// Converts any image (HEIC included) to JPEG, at most 2048 px on the long side.
    static func normalizedImage(_ url: URL) -> Data? {
        guard let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let maxSide = 2048.0
        let w = Double(rep.pixelsWide), h = Double(rep.pixelsHigh)
        let scale = min(1, maxSide / max(w, h))
        if scale < 1 {
            let size = NSSize(width: w * scale, height: h * scale)
            let resized = NSImage(size: size)
            resized.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: size))
            resized.unlockFocus()
            guard let t = resized.tiffRepresentation, let r = NSBitmapImageRep(data: t) else { return nil }
            return r.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
        }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }
}

/// One message. Yours sit on the right in a bubble; the model's replies read full width on the left.
struct MessageRow: View {
    @Environment(AppState.self) private var state
    var message: ChatMessage
    var isStreaming: Bool
    var isLast: Bool
    var canAskAgain: Bool
    @State private var showThinking = false
    @State private var hovering = false

    var body: some View {
        Group {
            if message.role == .user { userMessage } else { modelMessage }
        }
        .onHover { hovering = $0 }
    }

    private var userMessage: some View {
        HStack(alignment: .top) {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 6) {
                images
                if !message.content.isEmpty {
                    Text(MarkdownText.attributed(message.content))
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                        )
                }
                actions.opacity(hovering ? 1 : 0)
            }
        }
    }

    private var modelMessage: some View {
        HStack(alignment: .top, spacing: 12) {
            ShellBadge(size: 26).padding(.top, 1)
            VStack(alignment: .leading, spacing: 8) {
                if !message.reasoning.isEmpty { thoughts }
                if message.content.isEmpty && message.reasoning.isEmpty && isStreaming {
                    TypingDots().padding(.top, 6)
                }
                MarkdownText(text: message.content)
                HStack(spacing: 10) {
                    actions
                    if let stats = message.stats, !isStreaming {
                        Text(stats).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .opacity(isStreaming ? 0 : (hovering || isLast ? 1 : 0))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var images: some View {
        if !message.images.isEmpty {
            HStack {
                ForEach(Array(message.images.enumerated()), id: \.offset) { _, data in
                    if let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    private var thoughts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showThinking.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "brain").font(.caption)
                    Text(isStreaming && message.content.isEmpty ? "Thinking…" : "Thoughts")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(showThinking ? 90 : 0))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if showThinking {
                Text(message.reasoning)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 2)
                    }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if !message.content.isEmpty {
                ActionIcon(systemName: "doc.on.doc", help: "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.content, forType: .string)
                }
            }
            if message.role == .assistant && isLast && canAskAgain {
                ActionIcon(systemName: "arrow.clockwise", help: "Ask again") { state.regenerate() }
            }
        }
    }
}

/// The model's status, name and start/stop button, beside Send.
private struct ModelStatusPill: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 7) {
            if state.server.status == .starting {
                ProgressView().controlSize(.mini)
            } else {
                StatusDot(status: state.server.status)
            }
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button {
                state.server.isActive ? state.stopModel() : state.startModel()
            } label: {
                Image(systemName: state.server.isActive ? "stop.circle" : "play.circle")
                    .font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help(state.server.isActive ? "Stop the model and free its memory" : "Start the model")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
        .help(helpText)
    }

    private var text: String {
        switch state.server.status {
        case .ready: return "Ready"
        case .starting: return "Loading"
        case .stopped: return "Stopped"
        case .failed: return "Failed"
        }
    }

    private var helpText: String {
        if case .failed(let why) = state.server.status { return why }
        return state.selectedModel?.name ?? ""
    }
}

private struct RoundButton: View {
    var systemName: String
    var enabled: Bool
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(enabled ? Color.accentColor : Color.secondary.opacity(0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

private struct ComposerIcon: View {
    var systemName: String
    var help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 14))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

private struct ActionIcon: View {
    var systemName: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(Color.secondary.opacity(i == step ? 0.8 : 0.3)).frame(width: 6, height: 6)
                }
            }
        }
    }
}

/// A new, empty chat.
private struct EmptyChat: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 12) {
            ShellBadge(size: 64)
            Text("What's on your mind?").font(.title2.weight(.semibold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    private var subtitle: String {
        let name = state.selectedModel.map(state.displayName) ?? "The model"
        switch state.server.status {
        case .ready: return "\(name) is ready on this Mac."
        case .starting: return "\(name) is loading. You can start typing."
        case .stopped: return "\(name) is stopped. Start it beside the Send button."
        case .failed: return "\(name) did not start. Hover over its status for why."
        }
    }
}

/// Renders inline Markdown and fenced code blocks.
struct MarkdownText: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let s):
                    Text(Self.attributed(s))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let lang, let s):
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(lang.isEmpty ? "code" : lang).font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(s, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless)
                        }
                        ScrollView(.horizontal) {
                            Text(s).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                }
            }
        }
    }

    enum Block { case prose(String), code(String, String) }

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var lang = ""
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    out.append(.code(lang, code.joined(separator: "\n")))
                    code = []
                } else {
                    if !prose.isEmpty { out.append(.prose(prose.joined(separator: "\n"))) }
                    prose = []
                    lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                }
                inCode.toggle()
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inCode { out.append(.code(lang, code.joined(separator: "\n"))) }
        if !prose.isEmpty { out.append(.prose(prose.joined(separator: "\n"))) }
        return out
    }

    static func attributed(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }
}

struct SystemPromptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    var onSave: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("System prompt").font(.headline)
            Text("Instructions the model follows for this whole chat, like a role or a style.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body)
                .frame(minWidth: 460, minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    onSave(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
    }
}
