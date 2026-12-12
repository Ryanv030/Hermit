import Foundation

struct ModelLocation: Identifiable, Codable, Equatable, Sendable {
    let path: String
    let isFolder: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: isFolder) }

    static let standard = ModelLocation(path: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Models").path, isFolder: true)

    /// Selecting one file does not add other models from the same folder.
    static func from(_ url: URL) -> Self? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let info = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isPackageKey]) else { return nil }
        if info.isDirectory == true {
            guard info.isPackage != true, resolved.path != "/" else { return nil }
            return Self(path: resolved.path, isFolder: true)
        }
        guard info.isRegularFile == true, ModelCatalog.isModel(resolved) else { return nil }
        return Self(path: ModelCatalog.firstPart(resolved).path, isFolder: false)
    }
}

enum ModelCatalog {
    static var searchRoots: [URL] { [ModelLocation.standard.url] }

    struct Result: Sendable {
        var entries: [ModelEntry] = []
        var unavailable: Set<String> = []
        var duplicateNames: Set<String> = []
    }

    static func isModel(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "gguf" && !url.lastPathComponent.lowercased().contains("mmproj")
    }

    private static let splitPattern = #"-\d{5}-of-\d{5}$"#

    static func firstPart(_ url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        guard let split = name.range(of: splitPattern, options: .regularExpression) else { return url }
        let first = String(name[..<split.lowerBound]) + "-00001-of-" + name.suffix(5)
        return url.deletingLastPathComponent().appendingPathComponent(first + "." + url.pathExtension)
    }

    static func scan(roots: [URL] = searchRoots) -> [ModelEntry] {
        discover(roots.compactMap(ModelLocation.from)).entries
    }

    /// Enumerate only the chosen folders. Pair a projector only when the folder has one
    /// unambiguous candidate. A direct file selection never searches unrelated downloads.
    static func discover(_ locations: [ModelLocation]) -> Result {
        let fm = FileManager.default
        var result = Result()
        var models = Set<URL>()
        var projectors: [URL: [URL]] = [:]
        var visited = Set<URL>()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        for location in locations.sorted(by: { $0.path.count < $1.path.count }) {
            if Task.isCancelled { return Result() }
            let root = location.url
            guard fm.isReadableFile(atPath: root.path),
                  (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == location.isFolder else {
                result.unavailable.insert(location.path)
                continue
            }
            if !location.isFolder {
                models.insert(root.standardizedFileURL)
                continue
            }
            let directory = root.resolvingSymlinksInPath()
            guard visited.insert(directory.standardizedFileURL).inserted else { continue }
            guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                result.unavailable.insert(location.path)
                continue
            }
            for case let url as URL in walker {
                if Task.isCancelled { return Result() }
                guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
                if info.isDirectory == true {
                    if !visited.insert(url.standardizedFileURL).inserted { walker.skipDescendants() }
                } else if info.isRegularFile == true, url.pathExtension.lowercased() == "gguf" {
                    if isModel(url) {
                        if firstPart(url).lastPathComponent == url.lastPathComponent { models.insert(url.standardizedFileURL) }
                    } else {
                        projectors[url.standardizedFileURL.deletingLastPathComponent(), default: []].append(url.standardizedFileURL)
                    }
                }
            }
        }

        var names = Set<String>()
        for url in models {
            if Task.isCancelled { return Result() }
            let companions = projectors[url.deletingLastPathComponent()] ?? []
            if let entry = makeEntry(url, projector: companions.count == 1 ? companions.first : nil) {
                if !names.insert(entry.name).inserted { result.duplicateNames.insert(entry.name) }
                result.entries.append(entry)
            } else {
                result.unavailable.insert(url.path)
            }
        }
        result.entries.sort {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return result
    }

    private static func makeEntry(_ url: URL, projector: URL?) -> ModelEntry? {
        let folder = url.deletingLastPathComponent()
        var name = url.deletingPathExtension().lastPathComponent
        var parts = [URL]()
        var count = 1
        if let shard = name.range(of: splitPattern, options: .regularExpression) {
            guard let total = Int(name.suffix(5)), total > 0 else { return nil }
            count = total
            name = String(name[..<shard.lowerBound])
        }
        var size: Int64 = 0
        for i in 1...count {
            if Task.isCancelled { return nil }
            let part = i == 1 ? url : folder.appendingPathComponent(
                name + String(format: "-%05d-of-%05d.", i, count) + url.pathExtension)
            guard let info = try? part.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize, bytes > 0 else { return nil }
            size += Int64(bytes)
            parts.append(part)
        }
        return ModelEntry(path: url, name: name, folder: folder, mmproj: projector, sizeBytes: size, parts: parts)
    }
}
