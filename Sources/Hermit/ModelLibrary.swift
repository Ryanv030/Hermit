import AppKit
import CoreServices
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ModelLibrary {
    private let defaults: UserDefaults
    private static let key = "extraModelLocations"
    private(set) var locations: [ModelLocation]
    private(set) var catalog = ModelCatalog.Result()
    private(set) var scanning = false
    private(set) var watching = false
    var notice: String?
    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored private var pendingAdd: [ModelLocation] = []
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var watcher: LibraryWatcher?
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, standard: ModelLocation = .standard) {
        self.defaults = defaults
        let extra = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ModelLocation].self, from: $0) }
        locations = [standard] + (extra ?? [])
    }

    func start() {
        let paths = Set(locations.map { $0.isFolder ? $0.path : $0.url.deletingLastPathComponent().path })
        watcher = LibraryWatcher(paths: Array(paths)) { [weak self] in
            guard let self, self.watching else { return }
            self.scheduleScan()
        }
        watching = watcher != nil
        rescan()
    }

    func stop() {
        watcher = nil
        watching = false
        scan?.cancel()
        debounce?.cancel()
        scanning = false
    }

    func choose(folders: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = true
        panel.prompt = folders ? "Add Folder" : "Add Model"
        panel.message = folders ? "Watch folders for GGUF models, including subfolders." : "Use GGUF files in place without copying them."
        if !folders, let gguf = UTType(filenameExtension: "gguf") { panel.allowedContentTypes = [gguf] }
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        let additions = urls.compactMap(ModelLocation.from)
        let before = locations.count
        for item in additions where !locations.contains(item) {
            locations.append(item)
        }
        pendingAdd = []
        if additions.count != urls.count {
            notice = "Choose a local GGUF model or a folder. To include a vision file, add its model folder."
        } else if locations.count == before {
            notice = "Already in the library."
        } else {
            notice = nil
            pendingAdd = additions
        }
        saveAndWatch()
    }

    func forget(_ location: ModelLocation) {
        guard location != locations.first else { return }
        locations.removeAll { $0 == location }
        notice = nil
        saveAndWatch()
    }

    private func saveAndWatch() {
        defaults.set(try? JSONEncoder().encode(Array(locations.dropFirst())), forKey: Self.key)
        start()
    }

    private func scheduleScan() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.rescan() }
        }
    }

    /// A newly added location or unmounted disk supersedes any scan in flight.
    func rescan() {
        scan?.cancel()
        scanning = true
        let sources = locations
        let work = Task.detached(priority: .utility) { ModelCatalog.discover(sources) }
        scan = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.catalog = result
            self.scanning = false
            if !self.pendingAdd.isEmpty {
                let incomplete = self.pendingAdd.contains { result.unavailable.contains($0.path) }
                self.notice = incomplete ? "Missing files. Check that the drive is connected and all numbered parts are present."
                    : (result.entries.isEmpty ? "Folder added. Waiting for a complete GGUF model." : "Library updated. Choose a model in the composer.")
                self.pendingAdd = []
            }
            self.onUpdate?()
        }
    }
}

/// FSEvents covers nested directories without polling drives or opening each file.
/// The stream retains its callback until the last event has been delivered.
private final class LibraryWatcher {
    private final class Callback {
        let changed: @MainActor () -> Void
        init(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
    }

    private let stream: FSEventStreamRef
    private var started = false

    init?(paths: [String], changed: @escaping @MainActor () -> Void) {
        let callback = Callback(changed)
        defer { withExtendedLifetime(callback) {} }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            let files = Unmanaged<NSArray>.fromOpaque(paths).takeUnretainedValue()
            let changes = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagItemIsDir)
            for i in 0..<count {
                if flags[i] & changes != 0 || (files[i] as? String)?.lowercased().hasSuffix(".gguf") == true {
                    Task { @MainActor in callback.changed() }
                    break
                }
            }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4, FSEventStreamCreateFlags(flags)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        started = FSEventStreamStart(stream)
        guard started else { return nil }
    }

    deinit {
        if started { FSEventStreamStop(stream) }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
