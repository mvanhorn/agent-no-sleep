import Foundation
import AppKit

let usage = """
Usage: agent-no-sleep <command> [--json]

  status             Show the Mac's sleep setting and setup status (default)
  on                 Keep the Mac awake, including with the lid closed
  off                Allow normal sleep
  hook <source>      Read a codex, claude or antigravity event from stdin
  sleep              Request sleep now. The menu app restores Never Sleep on wake.
  dim on|off         Set lid dimming for the menu app
  setup              Authorize the two power commands for this account (admin)
  remove-permission  Restore normal sleep and remove this account's rule (admin)
  --version          Print the version
  --help             Show this help

Without the menu app, run on again after waking. Never Sleep affects the whole
Mac, even on battery. Use off before putting a laptop in a bag.
"""

var args = Array(CommandLine.arguments.dropFirst())
let json = args.contains("--json")
if args.first == "--json" { args.removeFirst() }
else if args.last == "--json" { args.removeLast() }

func output(_ object: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    return String(decoding: data, as: UTF8.self)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    let text = json ? output(["error": message]) : "agent-no-sleep: " + message
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

func notifyApp() {
    DistributedNotificationCenter.default().postNotificationName(
        Power.settingsChanged, object: nil, userInfo: nil, deliverImmediately: true
    )
}

func save(_ key: String, _ value: Bool) {
    CFPreferencesSetAppValue(key as CFString, value as CFBoolean, Power.domain as CFString)
    guard CFPreferencesAppSynchronize(Power.domain as CFString) else {
        notifyApp()
        fail("Could not save \(key). Check the current setting with agent-no-sleep status.")
    }
    notifyApp()
}

func status() {
    guard let awake = Power.sleepDisabled else { fail("Cannot read the sleep setting from pmset.") }
    let dim = CFPreferencesCopyAppValue("dimWhenClosed" as CFString, Power.domain as CFString) as? Bool ?? true
    let configured = Power.installed()
    if json {
        print(output(["sleepDisabled": awake, "configured": configured, "dimWhenClosed": dim]))
    } else {
        print("Never Sleep: \(awake ? "on" : "off")")
        print("Dim when closed: \(dim ? "on" : "off") (menu app)")
        print("Permission: \(configured ? "installed" : "not installed")")
    }
}

func requireSetup() {
    guard Power.installed() else {
        fail("Run agent-no-sleep setup or choose Set Up in the menu app first.", code: 77)
    }
}

func runAdmin(_ arguments: [String]) {
    let result = run("/usr/bin/sudo", arguments)
    guard result.status == 0 else {
        fail("Administrator command failed. \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))", code: 77)
    }
}

func withSettingsLock(_ action: () -> Void) {
    do { try Power.withSettingsLock(action) }
    catch { fail("Could not lock Agent No Sleep settings. \(error.localizedDescription)") }
}

switch args {
case [], ["status"]:
    status()
case ["hook", "codex"], ["hook", "claude"], ["hook", "antigravity"]:
    // No prompt output, sleep commands or notifications from hooks. The running menu
    // app evaluates the combined activity on its own timer.
    let input = FileHandle.standardInput.readDataToEndOfFile()
    if let event = AgentEvent(args[1], json: input) {
        withSettingsLock {
            var activity = Activity.read()
            let original = activity
            activity.record(event)
            if original != activity && !activity.save() { fail("Could not record agent activity.") }
        }
    }
    print("{}")
case ["on"], ["off"]:
    withSettingsLock {
        requireSetup()
        let on = args[0] == "on"
        let current = Power.sleepDisabled
        if on && current == nil { fail("Cannot verify the current sleep setting.") }
        var activity = Activity.read()
        activity.reset(continuingHold: on && current == true)
        if on {
            if activity.hasLimits && NSRunningApplication.runningApplications(withBundleIdentifier: Power.domain).isEmpty {
                fail("Open Agent No Sleep to monitor the enabled safety limits.")
            }
            if case let .cutoff(reason) = activity.decide(manual: true, t3: false, now: Date(),
                                                         onAC: !activity.pluggedInOnly || Activity.onAC,
                                                         hot: activity.thermalProtection && Activity.hot) {
                fail(reason)
            }
        }
        let result = Power.setManual(on, wasDisabled: current ?? true) {
            activity.save(manual: on)
        }
        if result == .reverted {
            activity.reset()
            if !activity.save(manual: false) {
                notifyApp()
                fail("Normal sleep restored, but the preference could not be saved.")
            }
        }
        notifyApp()
        switch result {
        case .applied: status()
        case .denied: fail("Power command denied or failed. Check agent-no-sleep setup.", code: 77)
        case .reverted: fail("Could not confirm Never Sleep. Normal sleep restored.")
        case .checkRequired: fail("Could not confirm the change. Check agent-no-sleep status and use off to allow sleep.")
        }
    }
case ["dim", "on"], ["dim", "off"]:
    withSettingsLock {
        save("dimWhenClosed", args[1] == "on")
        status()
    }
case ["sleep"]:
    withSettingsLock {
        guard let awake = Power.sleepDisabled else { fail("Cannot read the sleep setting from pmset.") }
        if awake { requireSetup() }
        let result = Power.sleepNow(wasDisabled: awake) { disabled in
            Power.requestSleep(wasDisabled: disabled, notify: notifyApp)
        }
        notifyApp()
        switch result {
        case .requested: print(json ? output(["sleepRequested": true]) : "Sleep requested.")
        case .denied: fail("Could not allow sleep. Check agent-no-sleep setup.", code: 77)
        case .rejected: fail("Could not put the Mac to sleep.")
        case .restoreFailed: fail("Sleep failed and Never Sleep could not be restored.")
        }
    }
case ["setup"], ["remove-permission"]:
    guard getuid() != 0 else { fail("Run as your own account without sudo.", code: 77) }
    let install = args[0] == "setup"
    if !install { requireSetup() }
    // A password prompt must never block Sleep Now or Quit. If credentials
    // expire while waiting for the lock, fail without prompting again.
    if !json { runAdmin(["-v"]) }
    withSettingsLock {
        if install {
            let script = Power.install + (Power.legacyInstalled() ? "\n" + Power.removeLegacy : "")
            runAdmin(["-n", "/bin/sh", "-c", script])
            requireSetup()
        } else {
            requireSetup()
            runAdmin(["-n", "/bin/sh", "-c", Power.uninstall])
        }
        notifyApp()
        status()
    }
case ["--version"], ["version"]:
    print(json ? output(["version": "2.3.1"]) : "agent-no-sleep 2.3.1")
case ["help"], ["-h"], ["--help"]:
    print(json ? output(["help": usage]) : usage)
default:
    fail("Invalid arguments. Run agent-no-sleep --help.", code: 64)
}
