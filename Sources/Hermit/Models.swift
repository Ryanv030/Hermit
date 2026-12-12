import Foundation

enum Role: String, Codable {
    case system, user, assistant
}

struct ChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: Role
    var content: String
    var reasoning: String = ""
    var images: [Data] = []
    var createdAt = Date()
    var stats: String?
}

enum ThinkingMode: String, Codable, CaseIterable, Identifiable {
    case off, on, high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Thinking off"
        case .on: return "Thinking on"
        case .high: return "Thinking high"
        }
    }

    /// llama.cpp chat template switches. Off needs both keys, or the Qwen4 template rejects the request.
    var templateKwargs: [String: Any] {
        switch self {
        case .off: return ["enable_thinking": false, "reasoning_effort": "off"]
        case .on: return ["enable_thinking": true]
        case .high: return ["enable_thinking": true, "reasoning_effort": "high"]
        }
    }
}

struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = "New chat"
    var createdAt = Date()
    var updatedAt = Date()
    var messages: [ChatMessage] = []
    var systemPrompt = ""
    var thinking: ThinkingMode = .off
    // Snapshots keep existing chats independent of later edits to saved agents.
    var agentName: String?
    var summary: ChatSummary?

    mutating func useAgent(_ agent: ChatAgent?) {
        agentName = agent?.name
        systemPrompt = agent?.instructions ?? ""
    }
}

struct ChatAgent: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var instructions: String
}

struct ModelEntry: Identifiable, Hashable {
    var path: URL
    var name: String
    var folder: URL
    var mmproj: URL?
    var sizeBytes: Int64
    var parts: [URL] = []

    var readableFiles: [URL] { (parts.isEmpty ? [path] : parts) + [mmproj].compactMap { $0 } }

    var id: String { path.path }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    /// A short name for buttons: the first part of the file name plus the parameter count,
    /// so "Qwen3-0.6B-Q8_0" becomes "Qwen3 0.6B".
    var shortName: String {
        let parts = name.split(separator: "-").map(String.init)
        guard let first = parts.first else { return name }
        let size = parts.dropFirst().first { $0.range(of: #"^\d+(\.\d+)?[BbMm]$"#, options: .regularExpression) != nil }
        return size.map { "\(first) \($0.uppercased())" } ?? first
    }

    /// The quantization at the end of the name, like "Q8_K_XL", used to tell same-named models apart.
    var quantLabel: String? {
        name.split(separator: "-").last.map(String.init).flatMap {
            $0.range(of: #"^(I?Q\d|F16|BF16|F32)"#, options: [.regularExpression, .caseInsensitive]) != nil ? $0 : nil
        }
    }
}

extension ThinkingMode {
    var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .on: return "On"
        case .high: return "High"
        }
    }
}
