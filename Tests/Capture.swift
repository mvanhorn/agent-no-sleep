import AppKit

// Only run on a spare CI desktop. Exercise the real menu with fixed preferences.
// No setup, login registration, sleep commands or admin prompts.
struct Capture {
    static func main() {
        precondition(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        let menu = NSMenu()
        delegate.configure(menu, installed: true, awake: true, dim: true, loginEnabled: true)
        delegate.item.menu = menu
        let button = delegate.item.button!
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let frame = button.window!.frame
            let width = ceil(menu.size.width)
            let screen = NSScreen.main!.frame
            let x = max(0, min(frame.midX - width + 46, screen.width - width - 24))
            let rect = "\(Int(x)),0,\(Int(width + 24)),\(Int(menu.size.height + 62))"
            print("Menu bounds", frame, menu.size, rect)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let result = run("/usr/sbin/screencapture", ["-x", "-R", rect, "build/menu.png"])
                print(result.output)
                menu.cancelTracking()
                exit(result.status)
            }
            button.performClick(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(1) }
        withExtendedLifetime(delegate) { app.run() }
    }
}
