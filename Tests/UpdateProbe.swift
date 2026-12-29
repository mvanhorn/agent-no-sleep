import AppKit
import Sparkle

// Built in a disposable bundle. No power or login code is linked.
@main
struct UpdateProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let updates = Updates()
        let menu = NSMenu()
        updates.addItems(to: menu)
        let controller = menu.item(withTitle: "Check for Updates…")!.target as! SPUStandardUpdaterController
        let updater = controller.updater
        precondition(updater.automaticallyChecksForUpdates && !updater.automaticallyDownloadsUpdates)
        let options = menu.item(withTitle: "Automatic Updates")!.submenu!
        for title in ["Download and Install", "Check Only", "Off"] {
            options.performActionForItem(at: options.indexOfItem(withTitle: title))
            precondition(updater.automaticallyChecksForUpdates == (title != "Off"))
            precondition(updater.automaticallyDownloadsUpdates == (title == "Download and Install"))
        }
        updates.start()
        let observer = NotificationCenter.default.addObserver(
            forName: .SUUpdaterDidFindValidUpdate, object: updater, queue: .main
        ) { note in
            let item = note.userInfo![SUUpdaterAppcastItemNotificationKey] as! SUAppcastItem
            precondition(item.versionString == CommandLine.arguments[1])
            print("Sparkle found build \(item.versionString) with a signed feed")
            exit(0)
        }
        updater.checkForUpdateInformation()
        withExtendedLifetime((updates, observer)) { app.run() }
    }
}
