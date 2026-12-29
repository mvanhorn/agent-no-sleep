import AppKit

// Only run on a spare CI desktop. Exercise the real menu with fixed preferences.
// No setup, login registration, sleep commands or admin prompts.
struct Capture {
    @MainActor static func main() {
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
            let height = menu.size.height
            // Menu tracking nests the main run loop. Capture on a separate queue.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
                let bounds = windows.compactMap { window -> CGRect? in
                    guard window[kCGWindowOwnerPID as String] as? Int32 == getpid(),
                          let rect = window[kCGWindowBounds as String] as? NSDictionary
                    else { return nil }
                    return CGRect(dictionaryRepresentation: rect)
                }
                let panel = bounds.first { $0.height > 100 && $0.width > 180 }
                let left = panel?.minX ?? min(frame.minX, screen.width - width - 6)
                let right = panel?.maxX ?? left + width
                let x = max(0, min(frame.minX, left) - 8)
                let w = min(screen.width, max(frame.maxX, right) + 8) - x
                let h = panel.map { $0.maxY + 10 } ?? height + 55
                let rect = "\(Int(x)),0,\(Int(w)),\(Int(h))"
                print("Menu bounds", frame, bounds, rect)
                let result = run("/usr/sbin/screencapture", ["-x", "-R", rect, "build/menu.png"])
                print(result.output)
                exit(result.status)
            }
            button.performClick(nil)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(1) }
        withExtendedLifetime(delegate) { app.run() }
    }
}
