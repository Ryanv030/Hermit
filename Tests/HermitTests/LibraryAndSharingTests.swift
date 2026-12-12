import Darwin
import Foundation
import Testing
@testable import Hermit

@Test func explicitFilesStayInPlace() throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = dir.appendingPathComponent("More Models", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let first = folder.appendingPathComponent("split-00001-of-00002.GGUF")
    let second = folder.appendingPathComponent("split-00002-of-00002.GGUF")
    let projector = folder.appendingPathComponent("mmproj.gguf")
    for file in [first, projector, folder.appendingPathComponent("other.gguf"), dir.appendingPathComponent("other.gguf")] {
        try Data("GGUF".utf8).write(to: file)
    }
    #expect(ModelCatalog.scan(roots: [first]).isEmpty)
    #expect(ModelLocation.from(projector) == nil)
    #expect(ModelLocation.from(URL(string: "https://example.org/model.gguf")!) == nil)
    try Data("GGUF".utf8).write(to: second)
    let single = ModelCatalog.scan(roots: [second, first])
    #expect(single.count == 1)
    #expect(single.first?.parts.map(\.lastPathComponent) == [first.lastPathComponent, second.lastPathComponent])
    #expect(single.first?.sizeBytes == 8)
    #expect(single.first?.mmproj == nil)
    let mixed = ModelCatalog.scan(roots: [dir, first, dir, folder])
    #expect(mixed.map(\.name) == ["other", "other", "split"])
    #expect(Set(mixed.map(\.id)).count == 3)
    #expect(mixed.last?.mmproj?.lastPathComponent == projector.lastPathComponent)
    try Data("GGUF".utf8).write(to: folder.appendingPathComponent("second-mmproj.gguf"))
    #expect(ModelCatalog.scan(roots: [folder]).allSatisfy { $0.mmproj == nil })
}

@Test func sandboxKeepsAdjacentFilesPrivate() throws {
    // Create disposable files inside the home directory where the profile restricts reads.
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermit-test-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = dir.appendingPathComponent("a \"file\".gguf")
    let other = dir.appendingPathComponent("other.txt")
    for url in [model, other] { try Data("fixture".utf8).write(to: url) }
    func canRead(_ file: URL) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Sandbox.sandboxExec)
        p.arguments = ["-p", Sandbox.profile(modelFiles: [model]), "/bin/cat", file.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    #expect(try canRead(model))
    #expect(try !canRead(other))
}

@MainActor private func waitForScan(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    try #require(condition())
}

@Test @MainActor func watchedFoldersAndOfflineDrives() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let home = dir.appendingPathComponent("Default", isDirectory: true)
    let drive = dir.appendingPathComponent("External", isDirectory: true)
    let nested = drive.appendingPathComponent("Nested", isDirectory: true)
    for url in [home, nested] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    let standard = try #require(ModelLocation.from(home))
    let external = try #require(ModelLocation.from(drive))
    let domain = "test.hermit.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let library = ModelLibrary(defaults: defaults, standard: standard)
    defer { library.stop() }
    library.add([drive, home, drive])
    try await waitForScan { !library.scanning }
    #expect(library.locations == [standard, external])
    #expect(library.watching)
    let model = nested.appendingPathComponent("new.gguf")
    try Data("GGUF".utf8).write(to: model)
    try await waitForScan { library.catalog.entries.count == 1 }
    #expect(library.catalog.entries.first?.name == "new")
    let offline = dir.appendingPathComponent("Disconnected", isDirectory: true)
    try FileManager.default.moveItem(at: drive, to: offline)
    try await waitForScan { library.catalog.unavailable.contains(external.path) }
    #expect(library.catalog.entries.isEmpty)
    library.stop()
    let restored = ModelLibrary(defaults: defaults, standard: standard)
    defer { restored.stop() }
    #expect(restored.locations == [standard, external])
    try FileManager.default.moveItem(at: offline, to: drive)
    restored.start()
    try await waitForScan { restored.catalog.entries.count == 1 }
    restored.forget(external)
    restored.forget(standard)
    try await waitForScan { !restored.scanning }
    #expect(restored.locations == [standard])
    #expect(restored.catalog.entries.isEmpty)
    #expect(FileManager.default.fileExists(atPath: model.path))
    #expect(ModelLibrary(defaults: defaults, standard: standard).locations == [standard])
}

@Test func preservesExistingPortChoices() throws {
    typealias Preference = TailscaleShare.PortPreference
    let domain = "test.hermit.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName: domain))
    defer { prefs.removePersistentDomain(forName: domain) }
    #expect(Preference.load(from: prefs) == .automatic)
    for on in [true, false] {
        prefs.set(on, forKey: "tailscaleShare")
        #expect(Preference.load(from: prefs) == .fixed(8484))
    }
    Preference.automatic.save(to: prefs)
    #expect(Preference.load(from: prefs) == .automatic)
    Preference.fixed(8486).save(to: prefs)
    #expect(Preference.load(from: prefs) == .fixed(8486))
    prefs.set(9123, forKey: "tailscaleSharePort")
    #expect(Preference.load(from: prefs) == .fixed(9123))
}

@Test func detectsAnOccupiedLaptopPort() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    try #require(fd >= 0)
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    local.sin_family = sa_family_t(AF_INET)
    local.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &local) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
    }
    try #require(bound)
    #expect(try !TailscaleShare.locallyAvailable(Int(UInt16(bigEndian: local.sin_port))))
}

@Test @MainActor func localConflictsOnlyAffectAutomaticSetup() async throws {
    for mode in [TailscaleShare.PortPreference.automatic, .fixed(8484)] {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let expected = mode == .automatic ? 8485 : 8484
        let cli = try fakeCLI(dir, status: "{}", expected: expected)
        let session = TailscaleShare.Session(executable: cli, available: { $0 != 8484 })
        defer { session.stop() }
        let endpoint = try await session.start(preference: mode, localPort: 5001)
        #expect(endpoint.port == expected)
    }
}

@Test @MainActor func firstShareSkipsBusyPorts() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let config = #"{"TCP":{"8484":{}},"Foreground":{"other":{"TCP":{"8485":{}}}}}"#
    let cli = try fakeCLI(dir, status: config, expected: 8487)
    let session = TailscaleShare.Session(executable: cli, available: { $0 != 8486 })
    defer { session.stop() }
    let selected = try await session.start(preference: .automatic, localPort: 5001)
    #expect(selected.port == 8487)
    #expect(selected.address == "http://demo.example:8487/v1")
    let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
    #expect(calls.split(separator: "\n").filter { $0.contains("--tcp") } == ["serve --tcp 8487 tcp://127.0.0.1:5001"])
}

@Test @MainActor func existingShareWaitsForConsent() async throws {
    let dir = try scratch()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cli = try fakeCLI(dir, status: #"{"TCP":{"8484":{}}}"#, expected: 8485)
    let session = TailscaleShare.Session(executable: cli, available: { _ in true })
    defer { session.stop() }
    do {
        _ = try await session.start(preference: .fixed(8484), localPort: 5001)
        Issue.record("Should request approval")
    } catch TailscaleShare.ShareError.portTaken(let port, let suggestion) {
        #expect(port == 8484 && suggestion == 8485)
        let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
        #expect(!calls.contains("--tcp"))
        let endpoint = try await session.start(preference: .fixed(8485), localPort: 5001)
        #expect(endpoint.port == 8485)
    }
}

@Test func portSearchIsBounded() throws {
    let config = try JSONDecoder().decode(TailscaleShare.Config.self, from: Data("{}".utf8))
    #expect(config.nextPort(after: 8484, available: { $0 > 8600 }) == 8601)
    #expect(config.nextPort(after: 65535, available: { _ in true }) == 8484)
    #expect(config.nextPort(after: 8484, available: { _ in false }) == nil)
}
