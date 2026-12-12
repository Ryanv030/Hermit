import Foundation

/// The boundary is a message ID so a missing or invalid checkpoint falls back to the transcript.
struct ChatSummary: Codable, Equatable {
    var through: UUID
    var text: String
}

extension Conversation {
    var summarizedCount: Int {
        guard let summary, !summary.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let end = messages.firstIndex(where: { $0.id == summary.through }),
              messages[end].role == .assistant, end + 1 < messages.count,
              messages[end + 1].role == .user else { return 0 }
        return end + 1
    }

    /// Keep the system prompt separate. A user/assistant pair also works with templates
    /// that require alternating roles and allow only one system message.
    var promptMessages: [ChatMessage] {
        let count = summarizedCount
        guard count > 0, let summary else { return messages }
        return [
            ChatMessage(role: .user, content: "Recap our earlier conversation for background."),
            ChatMessage(role: .assistant, content: summary.text)
        ] + messages.dropFirst(count)
    }

    /// Always keep the two latest answered turns and any unanswered messages.
    var compactionRange: Range<Int>? {
        var replies = 0
        for i in messages.indices.reversed() where messages[i].role == .assistant && !messages[i].content.isEmpty {
            replies += 1
            if replies == 3 {
                let start = summarizedCount
                guard i >= start, messages[i + 1].role == .user else { return nil }
                return start..<(i + 1)
            }
        }
        return nil
    }
}

struct Compaction {
    let through: UUID
    let previous: String?
    let transcript: String

    init?(_ chat: Conversation) {
        guard let range = chat.compactionRange else { return nil }
        through = chat.messages[range.upperBound - 1].id
        previous = range.lowerBound > 0 ? chat.summary?.text : nil
        transcript = chat.messages[range].map { message in
            let images = message.images.isEmpty ? "" : " [image omitted]"
            return "\(message.role.rawValue)\(images): \(message.content)"
        }.joined(separator: "\n\n")
    }

    enum Failure: LocalizedError {
        case incomplete, tooLong
        var errorDescription: String? {
            switch self {
            case .incomplete: return "The model didn’t finish a summary. Chat history is unchanged."
            case .tooLong: return "The summary won’t fit. Increase context size in Settings and reload the model."
            }
        }
    }

    /// A chat may already exceed the server's context. On overflow, split just that
    /// section and carry the running summary forward. Only the final result is saved.
    func run(summarize: (String, String?) async throws -> String) async throws -> ChatSummary {
        var pending = [transcript[...]]
        var summary = previous
        while let part = pending.popLast() {
            try Task.checkCancellation()
            do {
                let result = try await summarize(String(part), summary)
                let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { throw Failure.incomplete }
                summary = clean
            } catch Failure.tooLong {
                guard part.count > 256 else { throw Failure.tooLong }
                let middle = part.index(part.startIndex, offsetBy: part.count / 2)
                let cut = part[middle...].prefix(256).firstIndex(of: "\n") ?? middle
                pending.append(part[cut...])
                pending.append(part[..<cut])
            }
        }
        try Task.checkCancellation()
        guard let summary else { throw Failure.incomplete }
        return ChatSummary(through: through, text: summary)
    }
}
