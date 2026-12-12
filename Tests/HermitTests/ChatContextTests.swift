import CryptoKit
import Foundation
import Testing
@testable import Hermit

private func sample(_ turns: Int) -> Conversation {
    var chat = Conversation(systemPrompt: "Write short replies.", thinking: .high)
    for i in 0..<turns {
        chat.messages.append(ChatMessage(role: .user, content: "Question \(i)"))
        chat.messages.append(ChatMessage(role: .assistant, content: "Answer \(i)", reasoning: "private thought"))
    }
    return chat
}

@Test func compactionPreservesHistory() async throws {
    var chat = sample(4)
    chat.messages[0].images = [Data([1, 2, 3])]
    chat.messages[4].images = [Data([4, 5, 6])]
    let full = chat.messages
    let markdown = ChatStore.markdown(for: chat)
    let plan = try #require(Compaction(chat))
    chat.summary = try await plan.run { input, previous in
        #expect(previous == nil)
        #expect(input.contains("Question 0"))
        #expect(input.contains("[image omitted]"))
        #expect(input.contains("Answer 1"))
        #expect(!input.contains("Question 2"))
        #expect(!input.contains("private thought"))
        #expect(!input.contains("Write short replies."))
        return "  Summary of the first two turns.  "
    }
    #expect(chat.messages == full)
    #expect(ChatStore.markdown(for: chat) == markdown)
    #expect(chat.summarizedCount == 4)
    #expect(chat.promptMessages.suffix(4) == full.suffix(4))
    #expect(chat.compactionRange == nil)

    let payload = ChatClient.body(for: chat)
    let sent = try #require(payload["messages"] as? [[String: Any]])
    #expect(sent.compactMap { $0["role"] as? String } == ["system", "user", "assistant", "user", "assistant", "user", "assistant"])
    #expect(sent[0]["content"] as? String == chat.systemPrompt)
    #expect(sent[2]["content"] as? String == "Summary of the first two turns.")
    let parts = try #require(sent[3]["content"] as? [[String: Any]])
    #expect(parts.last?["type"] as? String == "image_url")
    let wire = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    #expect(!wire.contains("Answer 1"))
    #expect(!wire.contains("private thought"))
    #expect(wire.contains("Question 3"))
    #expect(wire.contains("high"))
    chat.summary = nil
    #expect(chat.promptMessages == full)
}

@Test func repeatedCompactionAndRegeneration() async throws {
    var chat = sample(3)
    let plan = try #require(Compaction(chat))
    chat.summary = try await plan.run { _, _ in "prior notes" }
    chat.messages.append(ChatMessage(role: .user, content: "Unanswered"))
    #expect(chat.compactionRange == nil)
    chat.messages.append(ChatMessage(role: .assistant, content: "Newest"))
    let next = try #require(Compaction(chat))
    chat.summary = try await next.run { part, notes in
        #expect(notes == "prior notes")
        #expect(part == "user: Question 1\n\nassistant: Answer 1")
        return "new notes"
    }
    #expect(chat.summarizedCount == 4)
    chat.messages.removeLast()
    #expect(chat.promptMessages.last?.content == "Unanswered")
    #expect(chat.promptMessages[1].content == "new notes")
    #expect(chat.compactionRange == nil)
}

@Test func smallAndLegacyChatsUseFullHistory() throws {
    #expect(Compaction(sample(0)) == nil)
    #expect(Compaction(sample(2)) == nil)
    let old = sample(3)
    let encoded = try JSONEncoder().encode(old)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("summary"))
    var chat = try JSONDecoder().decode(Conversation.self, from: encoded)
    #expect(chat == old)
    chat.summary = ChatSummary(through: UUID(), text: "stale")
    #expect(chat.promptMessages == old.messages)
    chat.summary = ChatSummary(through: old.messages[0].id, text: "bad boundary")
    #expect(chat.promptMessages == old.messages)
    chat.summary = ChatSummary(through: old.messages[1].id, text: " ")
    #expect(chat.promptMessages == old.messages)
}

@Test func splitsTooLongInputWithoutDroppingText() async throws {
    var chat = sample(3)
    chat.messages[0].content = String(repeating: "海岸 🚲\n", count: 650)
    let plan = try #require(Compaction(chat))
    var seen = ""
    var passes = 0
    let result = try await plan.run { text, notes in
        if text.count > 740 { throw Compaction.Failure.tooLong }
        if passes > 0 { #expect(notes == "part \(passes)") }
        seen += text
        passes += 1
        return "part \(passes)"
    }
    #expect(passes > 1)
    #expect(result.text == "part \(passes)")
    #expect(seen == plan.transcript)
}

@Test func abortedSummariesAreDiscarded() async throws {
    let plan = try #require(Compaction(sample(3)))
    await #expect(throws: Compaction.Failure.self) {
        try await plan.run { _, _ in "  \n" }
    }
    await #expect(throws: Compaction.Failure.self) {
        try await plan.run { _, _ in throw Compaction.Failure.tooLong }
    }
    let task = Task {
        try await plan.run { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return "too late"
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    for reason in ["length", "error", "content_filter"] {
        let truncated = Data("""
        {"choices":[{"finish_reason":"\(reason)","message":{"content":"partial"}}]}
        """.utf8)
        #expect(throws: Compaction.Failure.self) { try ChatClient.summaryText(from: truncated) }
    }
}

@Test func agentsAndSummariesUseEncryptedStorage() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hermit-agents-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ChatStore(directory: dir, key: SymmetricKey(size: .bits256))
    var agent = ChatAgent(name: "Editor", instructions: "Format my draft as a letter.")
    try store.saveAgent(agent)
    var chat = sample(3)
    chat.useAgent(agent)
    chat.summary = ChatSummary(through: chat.messages[1].id, text: "The user is drafting a letter.")
    try store.save(chat)
    #expect(store.loadAgents() == [agent])
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    #expect(files.count == 2)
    for file in files {
        let data = try Data(contentsOf: file)
        #expect(data.range(of: Data(agent.instructions.utf8)) == nil)
        #expect(data.range(of: Data("drafting a letter".utf8)) == nil)
    }
    agent.instructions = "Format my draft as a poem."
    try store.saveAgent(agent)
    #expect(store.loadAgents() == [agent])
    try store.deleteAgent(agent.id)
    #expect(store.loadAgents().isEmpty)
    var reopened = try #require(store.loadAll().first)
    #expect(reopened.systemPrompt == "Format my draft as a letter.")
    #expect(reopened.agentName == "Editor")
    #expect(reopened.summary == chat.summary)
    #expect(reopened.summarizedCount == 2)
    reopened.useAgent(nil)
    #expect(reopened.systemPrompt.isEmpty)
    #expect(reopened.agentName == nil)
}
