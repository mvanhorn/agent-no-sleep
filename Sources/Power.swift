import Foundation

enum Power {
    // Use a numeric uid so account names never enter a shell or sudoers expression.
    static let rulePath = "/private/etc/sudoers.d/agent-no-sleep-\(getuid())"
    static let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    static let installed = { FileManager.default.fileExists(atPath: rulePath) }
    static let legacyHelper = "/Library/PrivilegedHelperTools/sleepbar-ctl"
    static let legacyInstalled = {
        FileManager.default.fileExists(atPath: "/etc/sudoers.d/sleepbar") &&
        FileManager.default.fileExists(atPath: legacyHelper)
    }

    // An upgrade can be declined while the old helper is still keeping the Mac awake.
    static func allowSleepArguments(installed: Bool, legacy: Bool) -> [String]? {
        if installed { return ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"] }
        if legacy { return ["-n", legacyHelper, "off"] }
        return nil
    }

    // Keep privileged code inside the signed executable. Never execute a script
    // from a user-writable app bundle after requesting administrator privileges.
    static let install = """
    set -eu
    tmp=$(/usr/bin/mktemp /private/etc/sudoers.d/.agent-no-sleep.XXXXXXXX)
    trap '/bin/rm -f "$tmp"' EXIT
    /usr/bin/printf '%s\\n' '\(rule)' > "$tmp"
    /usr/sbin/chown root:wheel "$tmp"
    /bin/chmod 0440 "$tmp"
    /usr/sbin/visudo -cf "$tmp" >/dev/null
    /bin/mv -f "$tmp" \(rulePath)
    """

    static let removeLegacy = "/bin/rm -f /etc/sudoers.d/sleepbar /Library/PrivilegedHelperTools/sleepbar-ctl"
    static let uninstall = """
    set -eu
    /usr/bin/pmset -a disablesleep 0
    /bin/rm -f \(rulePath)
    """

    static func isDisabled(_ output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.first == "SleepDisabled", parts.count == 2 else { continue }
            switch parts[1] {
            case "1": return true
            case "0": return false
            default: return nil
            }
        }
        // Some versions omit SleepDisabled until the setting is first written.
        return output.contains("Currently in use:") ? false : nil
    }
}
