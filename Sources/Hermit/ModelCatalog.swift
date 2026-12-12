import Foundation

/// Finds GGUF models on disk, anywhere under ~/Models.
enum ModelCatalog {
    static var searchRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Models")]
    }

    static func scan(roots: [URL] = searchRoots) -> [ModelEntry] {
        var entries: [ModelEntry] = []
        let fm = FileManager.default
        var contents: [URL: [URL]] = [:]
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let walker = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in walker {
                let file = url.lastPathComponent
                guard file.lowercased().hasSuffix(".gguf") else { continue }
                if file.lowercased().contains("mmproj") { continue }
                // Split models: only the first shard is loadable.
                if let shard = file.range(of: #"-(\d{5})-of-(\d{5})\.gguf$"#, options: .regularExpression) {
                    if !file[shard].hasPrefix("-00001-") { continue }
                }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let folder = url.deletingLastPathComponent()
                if contents[folder] == nil {
                    contents[folder] = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey],
                                                                   options: [.skipsHiddenFiles])) ?? []
                }
                if let entry = makeEntry(url, siblings: contents[folder] ?? []) { entries.append(entry) }
            }
        }
        return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func makeEntry(_ url: URL, siblings: [URL]) -> ModelEntry? {
        let folder = url.deletingLastPathComponent()
        let file = url.lastPathComponent
        var name = (file as NSString).deletingPathExtension
        var size: Int64 = 0

        if let shard = name.range(of: #"-00001-of-\d{5}$"#, options: .regularExpression) {
            let stem = String(name[..<shard.lowerBound])
            name = stem
            guard let count = Int(file.dropLast(5).suffix(5)), count > 0, count <= siblings.count else { return nil }
            let names = Set(siblings.map(\.lastPathComponent))
            for index in 1...count {
                let part = stem + String(format: "-%05d-of-%05d.gguf", index, count)
                guard names.contains(part) else { return nil }
                size += fileSize(folder.appendingPathComponent(part))
            }
        } else {
            size = fileSize(url)
        }

        let mmproj = siblings
            .filter { $0.lastPathComponent.lowercased().contains("mmproj") && $0.pathExtension == "gguf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first

        return ModelEntry(path: url, name: name, folder: folder, mmproj: mmproj, sizeBytes: size)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
