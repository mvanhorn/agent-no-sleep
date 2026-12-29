import AppKit

extension AppDelegate {
    func addOptions(_ menu: NSMenu) {
        let automatic = menu.addItem(withTitle: "Until Agents Finish", action: #selector(toggleAutomatic), keyEquivalent: "")
        automatic.state = activity.automatic ? .on : .off
        if !activeNames.isEmpty && activity.automatic {
            let names = menu.addItem(withTitle: activeNames.joined(separator: ", "), action: nil, keyEquivalent: "")
            names.indentationLevel = 1
        }
        if let message = limitMessage {
            menu.addItem(withTitle: message, action: nil, keyEquivalent: "")
        }
        let options = NSMenu()
        menu.addItem(withTitle: "Sleep Options", action: nil, keyEquivalent: "").submenu = options
        func option(_ title: String, _ action: Selector, _ checked: Bool) {
            let item = options.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        func durations(_ title: String, _ values: [(Int, String)], _ current: Int, _ action: Selector) {
            let choices = NSMenu()
            options.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = choices
            for (seconds, label) in values {
                let item = choices.addItem(withTitle: label, action: action, keyEquivalent: "")
                item.tag = seconds
                item.state = seconds == current ? .on : .off
                item.target = self
            }
        }
        durations("Grace Period", [(0, "None"), (30, "30 Seconds"), (60, "1 Minute"),
                                   (300, "5 Minutes")], activity.grace, #selector(setGrace))
        durations("Maximum Duration", [(0, "No Limit"), (1800, "30 Minutes"), (3600, "1 Hour"),
                                       (7200, "2 Hours"), (14400, "4 Hours"), (28800, "8 Hours")],
                  activity.maximum, #selector(setMaximum))
        options.addItem(.separator())
        option("Only While Plugged In", #selector(toggleAC), activity.pluggedInOnly)
        option("Thermal Protection", #selector(toggleThermal), activity.thermalProtection)
    }

    @objc func toggleAutomatic() {
        cancelPendingWakeRestore()
        cancelPendingSleep()
        updateSleep(.automatic)
        checkLid()
    }

    @objc func setGrace(_ item: NSMenuItem) {
        updateSleep(.options) {
            $0.grace = item.tag
            $0.releaseAt = nil
        }
    }

    @objc func setMaximum(_ item: NSMenuItem) {
        updateSleep(.options) { $0.maximum = item.tag }
    }

    @objc func toggleAC() {
        updateSleep(.options) { $0.pluggedInOnly.toggle() }
    }

    @objc func toggleThermal() {
        updateSleep(.options) { $0.thermalProtection.toggle() }
    }
}
