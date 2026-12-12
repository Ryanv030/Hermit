import Sparkle
import SwiftUI

/// Keep Sparkle outside AppState so self-tests and command line tools never start it.
@MainActor
final class Updates: ObservableObject {
    private let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    @Published private(set) var automatic = false

    init() {
        // Development executables that aren't bundled apps have no update feed.
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            return
        }
        let driver = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = driver
        driver.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        driver.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
    }

    func setAutomatic(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func check() {
        controller?.checkForUpdates(nil)
    }

    var available: Bool { controller != nil }
}

struct UpdateSettings: View {
    @EnvironmentObject private var updates: Updates

    var body: some View {
        Form {
            LabeledContent("Installed version") {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
            }
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updates.automatic },
                set: { updates.setAutomatic($0) }
            ))
            .disabled(!updates.available)
            Text("Checks contact GitHub for stable Hermit releases. You choose when to install. Restarting interrupts chats and shared model requests.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Check for Updates…") { updates.check() }
                .disabled(!updates.canCheck)
        }
        .formStyle(.grouped)
    }
}
