import Combine
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

/// Checks the GitHub releases for a newer version and asks before installing it.
/// Only a release build carries the update key. Local, QA and test builds stay offline.
@MainActor
final class ApplicationUpdates: NSObject, ObservableObject {
    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false

    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }

    override init() {
        super.init()
        guard !UserDefaults.standard.bool(forKey: "ImagePreviewTestMode"),
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        controller.startUpdater()
    }

    func check() { controller?.checkForUpdates(nil) }

    func setAutomaticChecks(_ enabled: Bool) { controller?.updater.automaticallyChecksForUpdates = enabled }
    #else
    var isAvailable: Bool { false }

    func check() {}

    func setAutomaticChecks(_ enabled: Bool) {}
    #endif
}

struct UpdateCommands: Commands {
    @ObservedObject var updates: ApplicationUpdates

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updates.isAvailable {
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck)
                Toggle("Automatically Check for Updates", isOn: Binding(
                    get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) }
                ))
            }
        }
    }
}
