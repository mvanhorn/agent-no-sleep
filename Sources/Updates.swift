import AppKit
import Sparkle

@MainActor
final class Updates: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self
    )
    private var availableVersion: String?

    func start() {
        controller.startUpdater()
    }

    func addItems(to menu: NSMenu) {
        let title = availableVersion.map { "Update to \($0)…" } ?? "Check for Updates…"
        let check = menu.addItem(withTitle: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        check.target = controller // Sparkle validates this item during an update.

        let options = NSMenu(title: "Automatic Updates")
        let parent = menu.addItem(withTitle: options.title, action: nil, keyEquivalent: "")
        parent.submenu = options
        let updater = controller.updater
        let selected: Mode = !updater.automaticallyChecksForUpdates ? .off :
            (updater.automaticallyDownloadsUpdates ? .install : .check)
        for mode in Mode.allCases {
            let item = options.addItem(withTitle: mode.rawValue, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            item.state = mode == selected ? .on : .off
        }
    }

    private enum Mode: String, CaseIterable {
        case off = "Off"
        case check = "Check Only"
        case install = "Download and Install"
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? Mode else { return }
        controller.updater.automaticallyChecksForUpdates = mode != .off
        controller.updater.automaticallyDownloadsUpdates = mode == .install
    }

    // A menu bar app has no Dock badge. Surface pending updates in its menu.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        availableVersion = update.displayVersionString
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
