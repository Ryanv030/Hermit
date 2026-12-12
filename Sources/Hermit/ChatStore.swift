import CryptoKit
import Foundation
import Security

enum StoreError: LocalizedError {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
            return "Could not open the chat key in your keychain (\(status): \(text))."
        }
    }
}

/// Saves each chat as one AES-256-GCM encrypted file. The key lives in the login keychain.
final class ChatStore {
    static let keychainService = "Hermit chat key"
    static let keychainAccount = "chats"

    let directory: URL
    private let key: SymmetricKey

    /// The caller supplies both storage and key. Tests never consult the login Keychain.
    init(directory: URL, key: SymmetricKey) throws {
        self.directory = directory
        self.key = key
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    init() throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = support.appendingPathComponent("Hermit/Chats", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        key = try Self.loadOrCreateKey()
    }

    func loadAll() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var chats: [Conversation] = []
        for file in files where file.pathExtension == "hermit" {
            do {
                let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
                let plain = try AES.GCM.open(sealed, using: key)
                chats.append(try decoder.decode(Conversation.self, from: plain))
            } catch {
                NSLog("Hermit: skipped unreadable chat file %@: %@", file.lastPathComponent, "\(error)")
            }
        }
        return chats.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ chat: Conversation) throws {
        let plain = try encoder.encode(chat)
        let sealed = try AES.GCM.seal(plain, using: key)
        guard let combined = sealed.combined else { return }
        let url = fileURL(for: chat.id)
        try combined.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func delete(_ id: UUID) throws {
        let url = fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func markdown(for chat: Conversation) -> String {
        var out = "# \(chat.title)\n\n"
        if !chat.systemPrompt.isEmpty {
            out += "**System:** \(chat.systemPrompt)\n\n"
        }
        for m in chat.messages {
            out += "## \(m.role == .user ? "You" : "Model")\n\n\(m.content)\n\n"
        }
        return out
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).hermit")
    }

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Creates a key only when none exists. Any other keychain error stops the app
    /// instead of making a new key, which would orphan the existing chats.
    private static func loadOrCreateKey() throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw StoreError.keychain(status) }

        let newKey = SymmetricKey(size: .bits256)
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrLabel as String: keychainService,
            kSecValueData as String: newKey.withUnsafeBytes { Data($0) },
        ]
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw StoreError.keychain(addStatus) }
        return newKey
    }
}
