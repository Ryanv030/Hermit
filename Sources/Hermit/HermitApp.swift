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
                Button("Rescan Models") { state.refreshModels() }
                Button("Start Model") { state.startModel() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Stop Model") { state.stopModel() }
                Button("Stop Reply") { state.stopGenerating() }
                    .keyboardShortcut(".")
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
