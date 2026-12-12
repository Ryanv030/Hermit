import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onQuit: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        onQuit?()
    }
}

struct HermitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var updates = Updates()
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup("Hermit") {
            ContentView()
                .environment(state)
                .frame(minWidth: 820, minHeight: 560)
                .onAppear { delegate.onQuit = { [state] in MainActor.assumeIsolated { state.shutdown() } } }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { state.newChat() }
                    .keyboardShortcut("n")
                    .disabled(!state.hasServer || state.models.isEmpty)
            }
            CommandMenu("Model") {
                Button("Add Model…") { state.library.choose(folders: false) }
                Button("Add Folder…") { state.library.choose(folders: true) }
                LibrarySettingsButton(state: state)
                Divider()
                Button("Rescan Models") { state.refreshModels() }
                    .disabled(state.activity != nil)
                Button("Load Model") { state.startModel() }
                    .disabled(state.server.isActive || state.selectedModel == nil || state.activity != nil)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Unload Model") { state.stopModel() }
                    .disabled(!state.server.isActive || state.activity != nil)
                if let activity = state.activity {
                    Button(activity.isCompacting ? "Cancel Compaction" : "Stop Reply") { state.stopGenerating() }
                        .keyboardShortcut(".")
                }
                Divider()
                Button("Privacy Panel") { state.showPrivacy.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(updates)
                .environment(state)
        }
    }
}
