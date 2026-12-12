import Foundation

struct StreamDelta {
    var content = ""
    var reasoning = ""
    var stats: String?
}

enum ChatClientError: LocalizedError {
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body): return "The model server answered \(code): \(body)"
        }
    }
}

/// Talks to llama-server's OpenAI-style chat endpoint on 127.0.0.1 and streams the reply.
enum ChatClient {
    static func stream(
        baseURL: URL,
        apiKey: String,
        conversation: Conversation,
        samplingSeed: Int? = nil
    ) -> AsyncThrowingStream<StreamDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    var payload = body(for: conversation)
                    if let samplingSeed {
                        // A bounded, reproducible smoke test. Leave interactive sampling to the server.
                        payload["seed"] = samplingSeed
                        payload["temperature"] = 0.6
                        payload["top_p"] = 0.95
                        payload["top_k"] = 20
                        payload["max_tokens"] = 2048
                    }
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, response) = try await ServerManager.localSession.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        throw ChatClientError.http(http.statusCode, String(text.prefix(400)))
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                        else { continue }
                        var delta = StreamDelta()
                        if let choice = (json["choices"] as? [[String: Any]])?.first,
                           let d = choice["delta"] as? [String: Any] {
                            delta.content = d["content"] as? String ?? ""
                            delta.reasoning = d["reasoning_content"] as? String ?? ""
                        }
                        if let timings = json["timings"] as? [String: Any] {
                            delta.stats = statsLine(timings)
                        }
                        continuation.yield(delta)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func body(for chat: Conversation) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !chat.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(["role": "system", "content": chat.systemPrompt])
        }
        for m in chat.messages where !(m.role == .assistant && m.content.isEmpty) {
            if m.images.isEmpty {
                messages.append(["role": m.role.rawValue, "content": m.content])
            } else {
                var parts: [[String: Any]] = [["type": "text", "text": m.content]]
                for image in m.images {
                    let url = "data:\(mimeType(image));base64,\(image.base64EncodedString())"
                    parts.append(["type": "image_url", "image_url": ["url": url]])
                }
                messages.append(["role": m.role.rawValue, "content": parts])
            }
        }
        return [
            "messages": messages,
            "stream": true,
            "cache_prompt": true,
            "chat_template_kwargs": chat.thinking.templateKwargs,
        ]
    }

    private static func mimeType(_ data: Data) -> String {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }

    private static func statsLine(_ t: [String: Any]) -> String? {
        guard let speed = t["predicted_per_second"] as? Double,
              let made = t["predicted_n"] as? Int else { return nil }
        var parts = ["\(Int(speed.rounded())) tokens/s", "\(made) tokens"]
        if let read = t["prompt_n"] as? Int, read > 0, let readSpeed = t["prompt_per_second"] as? Double {
            parts.append("read \(read.formatted()) new tokens at \(Int(readSpeed.rounded()))/s")
        }
        if let cached = t["cache_n"] as? Int, cached > 0 {
            parts.append("\(cached.formatted()) from cache")
        }
        return parts.joined(separator: " · ")
    }
}
