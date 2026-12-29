import AppKit
import ServiceManagement
import IOKit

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

#if POWER_TESTS
try PowerTests.main()
#else
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    @MainActor lazy var updates = Updates()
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
    var pendingSleep: DispatchWorkItem?
    var pendingWakeRestore: DispatchWorkItem?
    let sleepRunner = Power.SleepRunner()
    var sleepCycle = Power.SleepCycle()
    var activity = Activity.read()
    var activeNames: [String] = []
    var limitMessage: String?

    var sleepDisabled: Bool? { Power.sleepDisabled }

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(settingsChanged), name: Power.settingsChanged, object: nil
        )

        // Keep checking cutoffs even while the menu is tracking the mouse.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.monitor()
            self.checkLid()
        }
        RunLoop.main.add(timer, forMode: .common)

        if Power.installed() {
            updateSleep(.launch)
        } else {
            firstRunSetup()
        }
        refreshIcon()
        updates.start()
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
        guard updateSleep(.enable) else { return }
        if SMAppService.mainApp.status == .notRegistered { toggleLogin() }
        refreshIcon()
    }

    // MARK: Actions

    // Notifications are hints only. Never execute a command from a notification.
    @objc func settingsChanged() {
        defaults.synchronize()
        let awake = sleepDisabled == true
        if awake { cancelPendingSleep() }
        activity = Activity.read()
        managingSleep = Power.installed() && awake && (neverSleep || activity.automatic)
        if !activity.automatic { activeNames = [] }
        if awake { limitMessage = nil }
        if awake == neverSleep { needsRepair = false }
        item.button?.image = MenuIcon.make(awake: awake)
        checkLid()
    }

    func monitor() {
        // Don't reassert a hold while Sleep Now is settling, sleeping or restoring.
        guard pendingSleep == nil, sleepCycle.sentAt == nil, pendingWakeRestore == nil else { return }
        // CLI notifications can be dropped. Check configured limits even if the
        // menu has not yet observed the CLI acquiring the hold.
        if (activity.automatic || activity.hasLimits) && Power.installed() {
            updateSleep(.tick)
        }
    }

    enum SleepAction { case enable, toggle, automatic, options, tick, launch, applyPreference, prepareSleep, allowSleep }

    @discardableResult
    func updateSleep(_ action: SleepAction, edit: (inout Activity) -> Void = { _ in }) -> Bool {
        // A hook can only register work. Power changes originate here on the main thread.
        let t3 = (activity.automatic || action == .automatic) && T3.active()
        var changed = false
        var errorMessage: String?
        do {
            try Power.withSettingsLock {
                defaults.synchronize()
                var next = Activity.read()
                let previous = next
                var manual = neverSleep
                switch action {
                case .enable, .toggle:
                    let awake = sleepDisabled ?? managingSleep
                    manual = action == .enable || next.automatic || !awake
                    next.reset(continuingHold: manual && awake)
                    limitMessage = nil
                case .automatic:
                    let enable = !next.automatic
                    next.reset(continuingHold: enable && t3 && managingSleep)
                    next.automatic = enable
                    manual = false
                    limitMessage = nil
                case .options:
                    edit(&next)
                case .launch:
                    // Hook producers may have exited while we were absent. Never replay stale work.
                    next.jobs.removeAll()
                    next.releaseAt = nil
                    if next.automatic && !t3 { next.began = nil }
                case .allowSleep:
                    // The CLI may have acquired its hold just before Quit.
                    guard managingSleep || needsRepair || next.automatic || next.began != nil else { return }
                    next.reset()
                case .tick:
                    if !next.automatic && !managingSleep && !needsRepair {
                        // Adopt an existing CLI hold, never turn one on from a stale preference.
                        guard manual, next.began != nil, sleepDisabled == true else { return }
                        managingSleep = true
                        changed = true
                    }
                case .prepareSleep, .applyPreference: break
                }

                let on: Bool
                var cutoff = false
                if action == .allowSleep || action == .prepareSleep {
                    on = false
                } else {
                    let decision = next.decide(manual: manual, t3: t3, now: Date(),
                                               onAC: !next.pluggedInOnly || Activity.onAC,
                                               hot: next.thermalProtection && Activity.hot)
                    on = decision == .hold
                    if case let .cutoff(reason) = decision {
                        cutoff = true
                        manual = false
                        limitMessage = reason
                    }
                }
                activeNames = Array(Set(next.jobs.values)).sorted()
                if t3 && next.automatic { activeNames.append("T3 Code") }

                // Avoid spawning pmset every second. The CLI uses the same lock and
                // changes the preference together with the actual power setting.
                if action != .tick || on != managingSleep || needsRepair {
                    let result: Power.Change = sleepDisabled == on ? .verified : Power.setSleepDisabled(on)
                    needsRepair = result != .verified
                    if result != .failed { managingSleep = on }
                    if needsRepair {
                        errorMessage = "Could not confirm the sleep change. Check the power setting and repair access using Set Up."
                        // Persist a cutoff even if release failed. The next tick must
                        // retry releasing, never re-enable a hold after cooling down.
                        if !cutoff { return }
                    }
                    changed = true
                }
                let changedManual = manual != neverSleep
                if changedManual { neverSleep = manual }
                activity = next
                if (previous != next && !next.save()) || (changedManual && !defaults.synchronize()) {
                    needsRepair = true
                    errorMessage = "Could not save sleep settings. Check the power setting."
                }
            }
        } catch {
            if action != .tick { showError("Could not lock Agent No Sleep settings. Try again in a moment.") }
            return false
        }
        if changed || errorMessage != nil { refreshIcon() }
        if let errorMessage, action != .tick { showError(errorMessage) }
        return !needsRepair
    }

    func applyMode() {
        guard Power.installed(), !needsRepair else { return }
        updateSleep(.applyPreference)
    }

    @discardableResult
    func cancelPendingSleep() -> UInt64 {
        sleepCycle = Power.SleepCycle()
        pendingSleep?.cancel()
        pendingSleep = nil
        return sleepRunner.cancel()
    }

    func cancelPendingWakeRestore() {
        pendingWakeRestore?.cancel()
        pendingWakeRestore = nil
    }

    static func hidIdleSeconds() -> TimeInterval {
        // Quartz's all-events timer can reset even when no device moved.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            let idle = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)
            if let ns = idle?.takeRetainedValue() as? NSNumber { return ns.doubleValue / 1e9 }
        }
        guard let anyEvent = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyEvent)
    }

    static func deliberateInput(within seconds: TimeInterval) -> Bool {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].contains {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < seconds
        }
    }

    @objc func sleepNow() {
        cancelPendingWakeRestore()
        cancelPendingSleep()
        // Keep job registrations until the request actually runs. Input can cancel it.
        if sleepDisabled != false && !updateSleep(.prepareSleep) { return }
        managingSleep = false
        restoreBrightness()

        let token = cancelPendingSleep()
        let started = ProcessInfo.processInfo.systemUptime
        scheduleSleep(token: token, started: started)
    }

    private func scheduleSleep(token: UInt64, started: TimeInterval) {
        guard sleepRunner.isCurrent(token) else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        if Self.deliberateInput(within: elapsed) {
            cancelPendingSleep()
            applyMode()
            return
        }
        switch Power.sleepSettle(
            elapsed: elapsed,
            idleSeconds: Self.hidIdleSeconds(),
            buttonsPressed: NSEvent.pressedMouseButtons != 0
        ) {
        case .wait(let delay):
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.sleepRunner.isCurrent(token) else { return }
                self.pendingSleep = nil
                self.scheduleSleep(token: token, started: started)
            }
            pendingSleep = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        case .sleep:
            performSleep(token: token)
        case .timedOut:
            cancelPendingSleep()
            applyMode()
            showError("Sleep Now canceled because input stayed active. Try again and lift your hand off the trackpad.")
        }
    }

    private func performSleep(token: UInt64) {
        sleepCycle.sent(at: Date())
        sleepRunner.start(token: token, sleep: { [sleepRunner] in
            // Recheck after locking in case a CLI command took over during the wait.
            (try? Power.withSettingsLock {
                guard sleepRunner.isCurrent(token), Power.sleepDisabled == false else { return false }
                return Power.sleepNow(wasDisabled: false) { _ in
                    guard sleepRunner.isCurrent(token) else { return .rejected }
                    return Power.requestSleep(wasDisabled: false, settle: {}, notify: {})
                } == .requested
            }) ?? false
        }) { [weak self] ok in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sleepRunner.isCurrent(token) else { return }
                if !ok {
                    self.cancelPendingSleep()
                    self.applyMode()
                    self.showError("macOS could not put this Mac to sleep.")
                    return
                }
                self.settingsChanged()
                // A successful pmset exit only means macOS accepted the request.
                // A canceled transition can turn the display back on without didWake.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, self.sleepRunner.isCurrent(token),
                          CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
                    self.screenWoke()
                }
            }
        }
    }

    @objc func willSleep() {
        if sleepCycle.sentAt == nil { cancelPendingSleep() }
        cancelPendingWakeRestore()
    }

    @objc func screenWoke() {
        if sleepCycle.sentAt != nil { didWake() }
    }

    @objc func didWake() {
        let now = Date()
        let input = sleepCycle.sentAt.map { Self.deliberateInput(within: now.timeIntervalSince($0)) } ?? false
        switch sleepCycle.wake(at: now, intentionalInput: input) {
        case .retry:
            cancelPendingWakeRestore()
            let token = sleepRunner.cancel()
            scheduleSleep(token: token, started: ProcessInfo.processInfo.systemUptime)
            return
        case .interrupted:
            cancelPendingSleep()
            applyMode()
            showError("Your Mac woke immediately twice. Sleep Now stopped retrying.")
            return
        case .unrelated:
            if sleepCycle.retrying { return } // Duplicate system wake while waiting for quiet.
        case .restore:
            break
        }
        cancelPendingSleep()
        cancelPendingWakeRestore()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWakeRestore = nil
            self.applyMode()
            self.refreshIcon()
        }
        pendingWakeRestore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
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
        cancelPendingWakeRestore()
        cancelPendingSleep()
        updateSleep(.toggle)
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

    @objc func setUp() {
        cancelPendingWakeRestore()
        cancelPendingSleep()
        firstRunSetup()
    }

    @objc func uninstall() {
        cancelPendingWakeRestore()
        cancelPendingSleep()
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
        cancelPendingWakeRestore()
        cancelPendingSleep()
        restoreBrightness()
        if (Power.installed() || managingSleep || activity.automatic) && !updateSleep(.allowSleep) { return .terminateCancel }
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

    @MainActor func configure(_ menu: NSMenu, installed: Bool, awake: Bool?, dim: Bool, loginEnabled: Bool) {
        menu.removeAllItems()

        let automaticTitle = activity.releaseAt == nil ? "Awake while agents work" : "Awake during grace period"
        let title = awake.map { value in
            if activity.automatic { return value ? automaticTitle : "Waiting for agent activity" }
            return value ? "Never sleeping, even with the lid closed" : "Your Mac sleeps normally"
        }
        let status = NSMenuItem(title: title ?? "Sleep status unavailable",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(withTitle: "Sleep Now", action: #selector(sleepNow), keyEquivalent: "")

        if installed && !needsRepair {
            let never = menu.addItem(withTitle: "Never Sleep", action: #selector(toggleNeverSleep), keyEquivalent: "")
            never.state = awake == nil ? .mixed : (awake == true && !activity.automatic ? .on : .off)
            addOptions(menu)
            let dimItem = menu.addItem(withTitle: "Dim Screen When Lid Closes", action: #selector(toggleDim), keyEquivalent: "")
            dimItem.state = dim ? .on : .off
        } else {
            menu.addItem(withTitle: "Set Up…", action: #selector(setUp), keyEquivalent: "")
        }

        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = loginEnabled ? .on : .off

        menu.addItem(.separator())
        updates.addItems(to: menu)
        menu.addItem(.separator())
        if installed || Power.legacyInstalled() {
            menu.addItem(withTitle: "Uninstall…", action: #selector(uninstall), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Quit Agent No Sleep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in menu.items where item.target == nil && item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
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

#if MENU_CAPTURE
MainActor.assumeIsolated { Capture.main() }
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
#endif
