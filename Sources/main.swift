import AppKit
import ServiceManagement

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
    var sleepIfHot: Bool {
        get { defaults.object(forKey: "sleepIfHot") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sleepIfHot") }
    }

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
        NotificationCenter.default.addObserver(self, selector: #selector(thermalChanged),
                                               name: ProcessInfo.thermalStateDidChangeNotification, object: nil)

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
        Sleep Bar stops your Mac from sleeping, including when you close the lid. \
        It only sleeps when you choose Sleep Now from the menu bar.

        macOS needs your password once to allow this. You can undo it any time with Uninstall in the menu.
        """
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard let res = Bundle.main.resourcePath else { return }
        let ok = runAsAdmin(script: res + "/install.sh",
                            args: [res + "/sleepbar-ctl", NSUserName()],
                            prompt: "Sleep Bar needs your password once to keep your Mac awake with the lid closed.")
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

    @objc func thermalChanged() {
        guard sleepIfHot, neverSleep, ProcessInfo.processInfo.thermalState == .critical else { return }
        DispatchQueue.main.async { self.sleepNow() }
    }

    @objc func toggleNeverSleep() {
        neverSleep.toggle()
        applyMode()
        refreshIcon()
    }

    @objc func toggleSleepIfHot() { sleepIfHot.toggle() }

    @objc func toggleLogin() {
        let svc = SMAppService.mainApp
        if svc.status == .enabled { try? svc.unregister() } else { try? svc.register() }
    }

    @objc func setUp() { firstRunSetup() }

    @objc func uninstall() {
        guard let res = Bundle.main.resourcePath else { return }
        if runAsAdmin(script: res + "/uninstall.sh", args: [],
                      prompt: "Sleep Bar needs your password to restore normal sleep.") {
            try? SMAppService.mainApp.unregister()
            NSApp.terminate(nil)
        }
    }

    // MARK: UI

    func refreshIcon() {
        let awake = helperInstalled && sleepDisabled
        let symbol = awake ? "sun.max.fill" : "moon.zzz"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Sleep Bar")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let awake = helperInstalled && sleepDisabled

        let status = NSMenuItem(title: awake ? "Never sleeping, even with the lid closed" : "Your Mac sleeps normally",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(withTitle: "Sleep Now", action: #selector(sleepNow), keyEquivalent: "s")

        if helperInstalled {
            let never = menu.addItem(withTitle: "Never Sleep", action: #selector(toggleNeverSleep), keyEquivalent: "")
            never.state = neverSleep ? .on : .off
            let hot = menu.addItem(withTitle: "Sleep If Overheating", action: #selector(toggleSleepIfHot), keyEquivalent: "")
            hot.state = sleepIfHot ? .on : .off
        } else {
            menu.addItem(withTitle: "Set Up…", action: #selector(setUp), keyEquivalent: "")
        }

        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off

        menu.addItem(.separator())
        if helperInstalled {
            menu.addItem(withTitle: "Uninstall…", action: #selector(uninstall), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Quit Sleep Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for i in menu.items where i.action != nil && i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        refreshIcon()
    }

    func showError(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Sleep Bar"
        a.informativeText = text
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
