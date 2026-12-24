import Foundation
import Observation

#if canImport(Sparkle) && !DEBUG
import Combine
import Sparkle
#endif

/// Manages Sparkle 2 updates for direct-download release builds.
/// Compiled as a no-op stub in `DEBUG` builds, when built for the Mac App Store
/// (`REVIEW_NINJA_APPSTORE=1`), or when launched outside a configured `.app` bundle
/// (such as `swift run`).
@MainActor
@Observable
final class UpdaterModel {
    private(set) var isAvailable = false
    private(set) var canCheckForUpdates = false

    #if canImport(Sparkle) && !DEBUG
    private var controller: SPUStandardUpdaterController?
    private var canCheckCancellable: AnyCancellable?
    #endif

    var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle) && !DEBUG
            controller?.updater.automaticallyChecksForUpdates ?? false
            #else
            false
            #endif
        }
        set {
            #if canImport(Sparkle) && !DEBUG
            controller?.updater.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    init() {
        #if canImport(Sparkle) && !DEBUG
        let info = Bundle.main.infoDictionary
        let feedURL = (info?["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let publicKey = (info?["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Only start Sparkle when running inside a direct-download bundle configured with a feed and public key.
        guard !feedURL.isEmpty, !publicKey.isEmpty else { return }

        let standardController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = standardController
        self.isAvailable = true
        self.canCheckForUpdates = standardController.updater.canCheckForUpdates
        self.canCheckCancellable = standardController.updater
            .publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] canCheck in
                self?.canCheckForUpdates = canCheck
            }
        #endif
    }

    func checkForUpdates() {
        #if canImport(Sparkle) && !DEBUG
        controller?.checkForUpdates(nil)
        #endif
    }
}
