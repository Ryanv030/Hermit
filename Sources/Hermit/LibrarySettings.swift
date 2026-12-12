import SwiftUI

struct LibrarySettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    let state: AppState

    var body: some View {
        Button("Model Library…") {
            state.settingsPage = .library
            openSettings()
        }
    }
}

struct LibrarySettings: View {
    @Environment(AppState.self) private var state
    private var library: ModelLibrary { state.library }
    @State private var removing: ModelLocation?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Model library").font(.title2.weight(.semibold))
                Spacer()
                Button("Add Folder…") { library.choose(folders: true) }
                Button("Add Model…") { library.choose(folders: false) }
                    .buttonStyle(.borderedProminent)
            }
            Text("Drop GGUF files or folders here. Files stay where they are. Folders include subfolders and can live on external drives.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(library.locations) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.isFolder ? "folder" : "doc")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(item == library.locations.first ? "Default · ~/Models" : (item.path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .help(item.path)
                    Spacer()
                    if library.catalog.unavailable.contains(item.path) {
                        if item == library.locations.first {
                            Button("Create Folder") { createDefaultFolder() }
                        } else {
                            Text(item.isFolder ? "Unavailable" : "Missing or incomplete")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    } else {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .help("Show in Finder").accessibilityLabel("Show in Finder")
                    }
                    if item != library.locations.first {
                        Button { removing = item } label: { Image(systemName: "minus.circle") }
                            .help("Remove from library").accessibilityLabel("Remove from library")
                    }
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 5)
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                if library.scanning {
                    ProgressView().controlSize(.small)
                    Text("Scanning…")
                } else {
                    let count = state.models.count
                    Text(count == 1 ? "1 model" : "\(count) models")
                    if library.watching {
                        Label("Automatic refresh", systemImage: "arrow.triangle.2.circlepath")
                    } else {
                        Text("Automatic refresh unavailable")
                    }
                }
                Spacer()
                Button("Rescan") { state.refreshModels() }.disabled(library.scanning)
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .padding(20)
        .modelDropZone()
        .confirmationDialog("Remove “\(removing?.url.lastPathComponent ?? "")” from the library?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { item in
            Button("Remove from Library") { library.forget(item) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Files stay on disk. A loaded model stays in memory until you unload it. Other watched folders may still include this model.")
        }
    }

    private func createDefaultFolder() {
        do {
            try FileManager.default.createDirectory(at: ModelLocation.standard.url, withIntermediateDirectories: true)
            library.start()
        } catch { library.notice = error.localizedDescription }
    }
}

private struct ModelDropZone: ViewModifier {
    @Environment(AppState.self) private var state
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                state.library.add(urls)
                return true
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted {
                    Label("Add GGUF files or folders", systemImage: "folder.badge.plus")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6])))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if let message = state.library.notice {
                    HStack {
                        Text(message).fixedSize(horizontal: false, vertical: true)
                        Button { state.library.notice = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss")
                    }
                    .padding(12)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.12), radius: 6)
                    .padding(12)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled, state.library.notice == message { state.library.notice = nil }
                    }
                }
            }
    }
}

extension View {
    func modelDropZone() -> some View { modifier(ModelDropZone()) }
}
