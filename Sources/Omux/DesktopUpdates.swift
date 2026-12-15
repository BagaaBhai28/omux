import AppKit
import Observation
import Sparkle
import UserNotifications

@MainActor
@Observable
final class DesktopUpdates: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    private static let pendingUpdateKey = "DesktopUpdatePendingForBuild"
    private static let releasesURL = URL(string: "https://github.com/Omnix-hq/omux/releases")!

    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    private let defaults = UserDefaults.standard
    private(set) var updateAvailable = false
    private(set) var canCheck = true
    private(set) var version = ""
    private(set) var automatic = false
    private(set) var configured = false
    private(set) var ready = false
    @ObservationIgnored private var install: (() -> Void)?
    var label: String { ready ? "Install and Relaunch" : "Download " + version }

    func setAutomatic(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyDownloadsUpdates = enabled
        automatic = updater.automaticallyDownloadsUpdates
        if automatic && updateAvailable && updater.canCheckForUpdates {
            updater.checkForUpdatesInBackground()
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard canOfferDownload(item) else { return }
        version = item.displayVersionString
        defaults.set(version, forKey: "OmuxPendingVersion")
        setAvailable(true)
        let key = "OmuxAnnouncedBuild"
        guard defaults.string(forKey: key) != item.versionString else { return }
        defaults.set(item.versionString, forKey: key)
        let title = "Omux " + version + " is available"
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = "Open Omux to review this update."
            try? await center.add(UNNotificationRequest(identifier: "omux.release", content: content, trigger: nil))
        }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock handler: @escaping () -> Void) -> Bool {
        install = handler
        ready = true
        setAvailable(true)
        return true
    }

    @ObservationIgnored private lazy var controller: SPUStandardUpdaterController? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }()
    @ObservationIgnored private var checkObservation: NSKeyValueObservation?

    func start() {
        guard checkObservation == nil, let controller else { return }
        configured = true
        version = defaults.string(forKey: "OmuxPendingVersion") ?? ""
        automatic = controller.updater.automaticallyDownloadsUpdates
        updateAvailable = build.map { defaults.string(forKey: Self.pendingUpdateKey) == $0 } ?? false
        if !updateAvailable { defaults.removeObject(forKey: Self.pendingUpdateKey) }
        checkObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.canCheck = updater.canCheckForUpdates
            }
        }
    }

    func check() {
        if let install {
            let alert = NSAlert()
            alert.messageText = "Install Omux " + version + " and relaunch?"
            alert.informativeText = "Save your work first. Relaunching will close your terminals."
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Install and Relaunch")
            if alert.runModal() == .alertSecondButtonReturn { install() }
            return
        }
        if let controller {
            if controller.updater.canCheckForUpdates { controller.checkForUpdates(nil) }
        } else {
            let alert = NSAlert()
            alert.messageText = "Updates are unavailable for this build."
            alert.informativeText = "Install an update-enabled release to receive future updates in Omux."
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "View Releases")
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.open(Self.releasesURL)
            }
        }
    }

    let supportsGentleScheduledUpdateReminders = true

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus: Bool) -> Bool {
        // Let Sparkle present informational updates and handle feed signing recovery.
        !canOfferDownload(update)
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        setAvailable(canOfferDownload(update))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        setAvailable(false)
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { setAvailable(false) }
    }

    private func canOfferDownload(_ update: SUAppcastItem) -> Bool {
        !update.isInformationOnlyUpdate && update.signingValidationStatus != .failed
    }

    private func setAvailable(_ available: Bool) {
        updateAvailable = available
        if available, let build {
            defaults.set(build, forKey: Self.pendingUpdateKey)
        } else {
            defaults.removeObject(forKey: Self.pendingUpdateKey)
        }
    }
}
