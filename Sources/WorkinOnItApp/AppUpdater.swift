import AppKit
import Sparkle

@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private nonisolated static let betaChannelDefaultsKey = "WorkinOnItBetaUpdateChannel"
    private nonisolated static let stableFeedURL = "https://github.com/njugray/workinonit/releases/latest/download/appcast.xml"
    private nonisolated static let betaFeedURL = "https://github.com/njugray/workinonit/releases/download/beta-latest/appcast-beta.xml"

    private nonisolated static var defaultBetaChannel: Bool {
        ((Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String) ?? "")
            .contains("appcast-beta.xml")
    }

    private nonisolated static func resolvedBetaChannelEnabled() -> Bool {
        if let stored = UserDefaults.standard.object(forKey: betaChannelDefaultsKey) as? Bool {
            return stored
        }
        return defaultBetaChannel
    }

    private var controller: SPUStandardUpdaterController?
    private let isScreensaverActive: () -> Bool
    private let onUpdateStateChange: () -> Void

    private(set) var availableVersion: String?

    var isConfigured: Bool { controller != nil }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            controller?.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    var betaChannelEnabled: Bool {
        get { Self.resolvedBetaChannelEnabled() }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.betaChannelDefaultsKey)
            controller?.updater.updateCheckInterval = newValue ? 3600 : 86400
        }
    }

    init(
        isScreensaverActive: @escaping () -> Bool,
        onUpdateStateChange: @escaping () -> Void
    ) {
        self.isScreensaverActive = isScreensaverActive
        self.onUpdateStateChange = onUpdateStateChange
        super.init()

        if Self.hasSparkleConfiguration() {
            let stdController = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: self,
                userDriverDelegate: self
            )
            stdController.updater.updateCheckInterval = Self.resolvedBetaChannelEnabled() ? 3600 : 86400
            if stdController.updater.automaticallyChecksForUpdates {
                stdController.updater.automaticallyDownloadsUpdates = true
            }
            self.controller = stdController
        }
    }

    func checkForUpdates() {
        guard let controller else { return }
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    private static func hasSparkleConfiguration(in bundle: Bundle = .main) -> Bool {
        guard let feed = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let key = (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return false }
        return !feed.isEmpty && !key.isEmpty
    }

    // MARK: - SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        let userInitiated = state.userInitiated
        MainActor.assumeIsolated {
            guard !userInitiated else { return }
            availableVersion = version
            onUpdateStateChange()
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            availableVersion = nil
            onUpdateStateChange()
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            availableVersion = nil
            onUpdateStateChange()
        }
    }

    // MARK: - SPUUpdaterDelegate

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        Self.resolvedBetaChannelEnabled() ? Self.betaFeedURL : Self.stableFeedURL
    }

    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try MainActor.assumeIsolated {
            if updateCheck != .updates, isScreensaverActive() {
                throw NSError(
                    domain: "io.github.njugray.workinonit.updater",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Deferred background update check while screensaver is active."]
                )
            }
        }
    }
}
