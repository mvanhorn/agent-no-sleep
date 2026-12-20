import AppKit
import ServiceManagement
import IOKit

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

/// Dimming leaves display sleep and lock policies alone.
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
    static func set(_ v: Float) -> Bool {
        guard let id = builtIn, let s = setter else { return false }
        return s(id, v) == 0
    }
}

func appleScriptString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func adminSource(script: String, prompt: String) -> String {
    "do shell script \(appleScriptString(script)) with prompt \(appleScriptString(prompt)) with administrator privileges"
}

func runAsAdmin(script: String, prompt: String) -> Bool {
    let source = adminSource(script: script, prompt: prompt)
    var err: NSDictionary?
    return NSAppleScript(source: source)?.executeAndReturnError(&err) != nil && err == nil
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
    var needsRepair = false
    var managingSleep = false

    var sleepDisabled: Bool? {
        let result = run("/usr/bin/pmset", ["-g"])
        return result.status == 0 ? Power.isDisabled(result.output) : nil
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkLid() }

        if Power.installed() {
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
        This changes sleep for the whole Mac, even on battery. Keep it ventilated and use Sleep Now before putting it in a bag. Dimming the screen does not lock it.

        An administrator must allow your account to turn sleep on and off without further prompts. The app will open at login. Choose Uninstall to remove this permission.
        """
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let script = Power.install + (Power.legacyInstalled() ? "\n" + Power.removeLegacy : "")
        guard runAsAdmin(script: script, prompt: "Allow Agent No Sleep to manage sleep on this Mac.") else {
            showError("Setup did not finish. Choose Set Up to try again.")
            return
        }
        guard setSleepDisabled(true) else { return }
        neverSleep = true
        if SMAppService.mainApp.status == .notRegistered { toggleLogin() }
        refreshIcon()
    }

    // MARK: Actions

    @discardableResult
    func setSleepDisabled(_ on: Bool) -> Bool {
        let args: [String]
        if on {
            args = ["-n", "/usr/bin/pmset", "-a", "disablesleep", "1"]
        } else if let off = Power.allowSleepArguments(installed: Power.installed(), legacy: Power.legacyInstalled()) {
            args = off
        } else {
            return sleepDisabled == false
        }
        let result = run("/usr/bin/sudo", args)
        needsRepair = result.status != 0 || sleepDisabled != on
        if result.status == 0 { managingSleep = on }
        refreshIcon()
        if needsRepair {
            showError("Could not confirm the sleep change. Choose Set Up to repair access, or Uninstall to restore normal sleep.")
        }
        return !needsRepair
    }

    func applyMode() {
        guard Power.installed(), !needsRepair else { return }
        if sleepDisabled != neverSleep {
            setSleepDisabled(neverSleep)
        } else {
            managingSleep = neverSleep
        }
    }

    @objc func sleepNow() {
        if (Power.installed() || Power.legacyInstalled()) && !setSleepDisabled(false) { return }
        restoreBrightness()
        if run("/usr/bin/pmset", ["sleepnow"]).status != 0 {
            applyMode()
            showError("macOS could not put this Mac to sleep.")
        }
    }

    @objc func didWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            self.applyMode()
            self.refreshIcon()
        }
    }

    func restoreBrightness() {
        if let saved = savedBrightness, Brightness.set(saved) { savedBrightness = nil }
    }

    func checkLid() {
        guard managingSleep, dimWhenClosed, lidIsClosed() else {
            restoreBrightness()
            return
        }
        if savedBrightness == nil, let current = Brightness.get(), current > 0 {
            savedBrightness = current
            if !Brightness.set(0) { savedBrightness = nil }
        }
    }

    @objc func toggleDim() {
        dimWhenClosed.toggle()
        checkLid()
    }

    @objc func toggleNeverSleep() {
        let desired = !(sleepDisabled ?? neverSleep)
        if setSleepDisabled(desired) { neverSleep = desired }
        checkLid()
    }

    @objc func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() }
            else if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else { try svc.register() }
        } catch {
            showError("Could not update Open at Login. Check Login Items in System Settings.")
        }
    }

    @objc func setUp() { firstRunSetup() }

    @objc func uninstall() {
        let script = Power.uninstall + (Power.legacyInstalled() ? "\n" + Power.removeLegacy : "")
        guard runAsAdmin(script: script, prompt: "Restore normal sleep and remove Agent No Sleep permissions.") else {
            showError("Uninstall did not finish. Check the sleep setting before closing the lid.")
            return
        }
        managingSleep = false
        if SMAppService.mainApp.status != .notRegistered {
            do { try SMAppService.mainApp.unregister() }
            catch { showError("Remove Agent No Sleep from Login Items in System Settings.") }
        }
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        restoreBrightness()
        if managingSleep && !setSleepDisabled(false) { return .terminateCancel }
        return .terminateNow
    }

    // MARK: UI

    func refreshIcon() {
        let awake = sleepDisabled == true
        item.button?.image = MenuIcon.make(awake: awake)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let installed = Power.installed()
        configure(menu, installed: installed, awake: sleepDisabled,
                  dim: dimWhenClosed, loginEnabled: SMAppService.mainApp.status == .enabled)
    }

    func configure(_ menu: NSMenu, installed: Bool, awake: Bool?, dim: Bool, loginEnabled: Bool) {
        menu.removeAllItems()

        let title = awake.map { $0 ? "Never sleeping, even with the lid closed" : "Your Mac sleeps normally" }
        let status = NSMenuItem(title: title ?? "Sleep status unavailable",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(withTitle: "Sleep Now", action: #selector(sleepNow), keyEquivalent: "")

        if installed && !needsRepair {
            let never = menu.addItem(withTitle: "Never Sleep", action: #selector(toggleNeverSleep), keyEquivalent: "")
            never.state = awake == nil ? .mixed : (awake == true ? .on : .off)
            let dimItem = menu.addItem(withTitle: "Dim Screen When Lid Closes", action: #selector(toggleDim), keyEquivalent: "")
            dimItem.state = dim ? .on : .off
        } else {
            menu.addItem(withTitle: "Set Up…", action: #selector(setUp), keyEquivalent: "")
        }

        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = loginEnabled ? .on : .off

        menu.addItem(.separator())
        if installed || Power.legacyInstalled() {
            menu.addItem(withTitle: "Uninstall…", action: #selector(uninstall), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Quit Agent No Sleep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for i in menu.items where i.action != nil && i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.button?.image = MenuIcon.make(awake: awake == true)
    }

    func showError(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Agent No Sleep"
        a.informativeText = text
        a.runModal()
    }
}

#if POWER_TESTS
try PowerTests.main()
#elseif MENU_CAPTURE
Capture.main()
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
