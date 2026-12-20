import AppKit
import ServiceManagement
import IOKit

let ctlPath = "/Library/PrivilegedHelperTools/sleepbar-ctl"
let rulePath = "/etc/sudoers.d/sleepbar"

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Reads the lid (clamshell) state from IOPMrootDomain. No special permissions needed.
func lidIsClosed() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    let prop = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
    return (prop?.takeRetainedValue() as? Bool) ?? false
}

/// Built-in display brightness via the DisplayServices framework (private, but what
/// brightness keys and many utilities use). Dimming keeps the session unlocked and
/// screen capture working, unlike display sleep.
enum Brightness {
    typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Setter = @convention(c) (CGDirectDisplayID, Float) -> Int32
    static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    static let getter = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Getter.self) }
    static let setter = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Setter.self) }

    static var builtIn: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static func get() -> Float? {
        guard let id = builtIn, let g = getter else { return nil }
        var v: Float = 0
        return g(id, &v) == 0 ? v : nil
    }
    static func set(_ v: Float) {
        guard let id = builtIn, let s = setter else { return }
        _ = s(id, v)
    }
}

func appleScriptString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// Runs a bundled script as root through the standard macOS admin password prompt.
func runAsAdmin(script: String, args: [String], prompt: String) -> Bool {
    var cmd = "\"/bin/bash \" & quoted form of " + appleScriptString(script)
    for a in args { cmd += " & \" \" & quoted form of " + appleScriptString(a) }
    let source = "do shell script \(cmd) with prompt \(appleScriptString(prompt)) with administrator privileges"
    var err: NSDictionary?
    NSAppleScript(source: source)?.executeAndReturnError(&err)
    return err == nil
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let defaults = UserDefaults.standard

    var neverSleep: Bool {
        get { defaults.object(forKey: "neverSleep") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "neverSleep") }
    }

    var dimWhenClosed: Bool {
        get { defaults.object(forKey: "dimWhenClosed") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "dimWhenClosed") }
    }
    /// Brightness to restore on lid open; persisted so a crash while closed can recover.
    var savedBrightness: Float? {
        get { defaults.object(forKey: "savedBrightness") as? Float }
        set { defaults.set(newValue, forKey: "savedBrightness") }
    }
    var lidWasClosed = lidIsClosed()

    var helperInstalled: Bool {
        FileManager.default.fileExists(atPath: ctlPath) && FileManager.default.fileExists(atPath: rulePath)
    }

    var sleepDisabled: Bool {
        run("/usr/bin/pmset", ["-g"]).output
            .split(separator: "\n")
            .contains { $0.contains("SleepDisabled") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("1") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkLid() }

        if helperInstalled {
            applyMode()
        } else {
            firstRunSetup()
        }
        refreshIcon()
    }

    // MARK: Setup

    func firstRunSetup() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keep your Mac awake, even with the lid closed"
        alert.informativeText = """
        Agent No Sleep stops your Mac from sleeping, including when you close the lid. \
        It only sleeps when you choose Sleep Now from the menu bar.

        macOS needs your password once to allow this. You can undo it any time with Uninstall in the menu.
        """
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let res = Bundle.main.resourcePath else { return }
        let ok = runAsAdmin(script: res + "/install.sh",
                            args: [res + "/sleepbar-ctl", NSUserName()],
                            prompt: "Agent No Sleep needs your password once to keep your Mac awake with the lid closed.")
        if ok {
            neverSleep = true
            try? SMAppService.mainApp.register()
        } else {
            showError("Setup didn't finish, so your Mac will still sleep normally. Choose Set Up from the menu to try again.")
        }
        refreshIcon()
    }

    // MARK: Actions

    @discardableResult
    func setSleepDisabled(_ on: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", ctlPath, on ? "on" : "off"]).status == 0
    }

    func applyMode() {
        guard helperInstalled else { return }
        if sleepDisabled != neverSleep { setSleepDisabled(neverSleep) }
    }

    @objc func sleepNow() {
        if helperInstalled && !setSleepDisabled(false) {
            showError("Couldn't allow sleep. Try Set Up again from the menu.")
            return
        }
        run("/usr/bin/pmset", ["sleepnow"])
    }

    @objc func didWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            self.applyMode()
            self.refreshIcon()
        }
    }

    func checkLid() {
        let closed = lidIsClosed()
        defer { lidWasClosed = closed }
        if closed && !lidWasClosed && dimWhenClosed, let current = Brightness.get(), current > 0 {
            savedBrightness = current
            Brightness.set(0)
        } else if !closed, let saved = savedBrightness {
            Brightness.set(saved)
            savedBrightness = nil
        }
    }

    @objc func toggleDim() { dimWhenClosed.toggle() }

    @objc func toggleNeverSleep() {
        neverSleep.toggle()
        applyMode()
        refreshIcon()
    }

    @objc func toggleLogin() {
        let svc = SMAppService.mainApp
        if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
    }

    @objc func setUp() { firstRunSetup() }

    @objc func uninstall() {
        guard let res = Bundle.main.resourcePath else { return }
        if runAsAdmin(script: res + "/uninstall.sh", args: [],
                      prompt: "Agent No Sleep needs your password to restore normal sleep.") {
            try? SMAppService.mainApp.unregister()
            NSApp.terminate(nil)
        }
    }

    // MARK: UI

    func refreshIcon() {
        let awake = helperInstalled && sleepDisabled
        item.button?.image = MenuIcon.make(awake: awake)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let installed = helperInstalled
        configure(menu, installed: installed, awake: installed && sleepDisabled,
                  dim: dimWhenClosed, loginEnabled: SMAppService.mainApp.status == .enabled)
    }

    func configure(_ menu: NSMenu, installed: Bool, awake: Bool, dim: Bool, loginEnabled: Bool) {
        menu.removeAllItems()

        let status = NSMenuItem(title: awake ? "Never sleeping, even with the lid closed" : "Your Mac sleeps normally",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(withTitle: "Sleep Now", action: #selector(sleepNow), keyEquivalent: "")

        if installed {
            let never = menu.addItem(withTitle: "Never Sleep", action: #selector(toggleNeverSleep), keyEquivalent: "")
            never.state = awake ? .on : .off
            let dimItem = menu.addItem(withTitle: "Dim Screen When Lid Closes", action: #selector(toggleDim), keyEquivalent: "")
            dimItem.state = dim ? .on : .off
        } else {
            menu.addItem(withTitle: "Set Up…", action: #selector(setUp), keyEquivalent: "")
        }

        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = loginEnabled ? .on : .off

        menu.addItem(.separator())
        if installed {
            menu.addItem(withTitle: "Uninstall…", action: #selector(uninstall), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Quit Agent No Sleep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for i in menu.items where i.action != nil && i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.button?.image = MenuIcon.make(awake: awake)
    }

    func showError(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Agent No Sleep"
        a.informativeText = text
        a.runModal()
    }
}

#if MENU_CAPTURE
Capture.main()
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
