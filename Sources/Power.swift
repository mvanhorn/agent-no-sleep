import Foundation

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

enum Power {
    static let domain = "dev.sleepbar.app"
    static let settingsChanged = Notification.Name("\(domain).settingsChanged.\(getuid())")

    // The CLI and menu app share one preference domain per account. Keep the
    // lock file in place so every invocation locks the same inode, even over SSH.
    static func withSettingsLock<T>(_ body: () -> T) throws -> T {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                                                   in: .userDomainMask, appropriateFor: nil, create: true)
        let file = directory.appendingPathComponent("\(domain).lock")
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        // Bound contention so a stalled process can't hang the menu or an agent.
        let deadline = DispatchTime.now() + .seconds(2)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard (code == EWOULDBLOCK || code == EINTR), DispatchTime.now() < deadline else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            usleep(20_000)
        }
        return body()
    }

    static var sleepDisabled: Bool? {
        let result = run("/usr/bin/pmset", ["-g"])
        return result.status == 0 ? isDisabled(result.output) : nil
    }

    enum Change { case verified, unconfirmed, failed }

    static func setSleepDisabled(_ on: Bool) -> Change {
        let args: [String]
        if on {
            guard installed() else { return .failed }
            args = ["-n", "/usr/bin/pmset", "-a", "disablesleep", "1"]
        } else if let off = allowSleepArguments(installed: installed(), legacy: legacyInstalled()) {
            args = off
        } else {
            return sleepDisabled == false ? .verified : .failed
        }
        guard run("/usr/bin/sudo", args).status == 0 else { return .failed }
        return sleepDisabled == on ? .verified : .unconfirmed
    }

    enum SleepSettle: Equatable {
        case wait(TimeInterval)
        case sleep
        case timedOut
    }

    // Never turn a timeout into a sleep request while the trackpad is active.
    static func sleepSettle(
        elapsed: TimeInterval,
        idleSeconds: TimeInterval,
        buttonsPressed: Bool,
        minDelay: TimeInterval = 0.6,
        quietWindow: TimeInterval = 1.5,
        maxWait: TimeInterval = 7.0,
        pollInterval: TimeInterval = 0.1
    ) -> SleepSettle {
        let safeElapsed = elapsed.isNaN ? 0 : max(0, elapsed)
        let boundedMaxWait = max(0, maxWait)
        if safeElapsed >= boundedMaxWait { return .timedOut }
        let boundedMinDelay = min(max(0, minDelay), boundedMaxWait)
        if safeElapsed < boundedMinDelay {
            return .wait(boundedMinDelay - safeElapsed)
        }
        let safeIdle = idleSeconds.isNaN ? 0 : max(0, idleSeconds)
        let boundedQuiet = max(0, quietWindow)
        if !buttonsPressed && safeIdle >= boundedQuiet { return .sleep }
        let remaining = boundedMaxWait - safeElapsed
        let step = max(0.01, pollInterval)
        let needed = buttonsPressed ? step : max(step, boundedQuiet - safeIdle)
        return .wait(min(remaining, needed))
    }

    struct SleepCycle {
        private(set) var sentAt: Date?
        private(set) var retrying = false

        mutating func sent(at date: Date) { sentAt = date }

        enum Wake { case unrelated, retry, interrupted, restore }

        // Screen and system wake can arrive in either order. Consume a request
        // only once. Wall time includes time asleep, unlike systemUptime.
        mutating func wake(at date: Date, intentionalInput: Bool) -> Wake {
            guard let sentAt else { return .unrelated }
            self.sentAt = nil
            let elapsed = date.timeIntervalSince(sentAt)
            guard (0...2.5).contains(elapsed), !intentionalInput else { return .restore }
            guard !retrying else { return .interrupted }
            retrying = true
            return .retry
        }
    }

    // Coordinates cancellation of a queued background sleep command so a request
    // canceled before the worker starts never invokes pmset sleepnow.
    final class SleepRunner {
        private let lock = NSLock()
        private let queue: DispatchQueue
        private var currentToken: UInt64 = 0
        private var queuedWork: DispatchWorkItem?

        init(queue: DispatchQueue = DispatchQueue(label: "\(Power.domain).sleep", qos: .userInitiated)) {
            self.queue = queue
        }

        func isCurrent(_ token: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return currentToken == token
        }

        @discardableResult
        func cancel() -> UInt64 {
            lock.lock()
            currentToken &+= 1
            let token = currentToken
            let work = queuedWork
            queuedWork = nil
            lock.unlock()
            work?.cancel()
            return token
        }

        func start(
            token: UInt64,
            sleep: @escaping () -> Bool = { run("/usr/bin/pmset", ["sleepnow"]).status == 0 },
            completion: @escaping (Bool) -> Void
        ) {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillActive = self.currentToken == token
                if stillActive { self.queuedWork = nil }
                self.lock.unlock()
                guard stillActive else { return }

                let ok = sleep()
                guard self.isCurrent(token) else { return }
                completion(ok)
            }

            lock.lock()
            guard currentToken == token else {
                lock.unlock()
                return
            }
            queuedWork?.cancel()
            queuedWork = work
            lock.unlock()
            queue.async(execute: work)
        }
    }

    enum ManualResult { case applied, denied, reverted, checkRequired }

    // The CLI must never exit leaving a newly acquired hold unmonitored.
    static func setManual(_ on: Bool, wasDisabled: Bool,
                          change: (Bool) -> Change = setSleepDisabled,
                          save: () -> Bool) -> ManualResult {
        let result = wasDisabled == on ? Change.verified : change(on)
        if result == .failed { return .denied }
        if result == .verified && save() { return .applied }
        if on && !wasDisabled && change(false) == .verified { return .reverted }
        return .checkRequired
    }

    enum SleepRequest { case requested, denied, rejected, restoreFailed }

    // Only the menu app lives long enough to reapply the preference on wake.
    // A rejected request must leave the original power setting intact.
    static func requestSleep(
        wasDisabled: Bool,
        change: (Bool) -> Change = setSleepDisabled,
        settle: () -> Void = { usleep(300_000) },
        sleep: () -> Bool = { run("/usr/bin/pmset", ["sleepnow"]).status == 0 },
        notify: () -> Void
    ) -> SleepRequest {
        if !wasDisabled {
            settle()
            return sleep() ? .requested : .rejected
        }
        let cleared = change(false)
        if cleared == .failed { return .denied }
        if cleared == .verified {
            notify()
            settle()
            if sleep() { return .requested }
        }
        let restored = change(true)
        notify()
        return restored == .verified ? .rejected : .restoreFailed
    }

    // Both callers hold withSettingsLock across the snapshot, request and rollback.
    // Hook events can be newer than the running menu's cached copy.
    static func sleepNow(
        wasDisabled: Bool,
        read: () -> Activity = Activity.read,
        save: (Activity) -> Bool = { $0.save() },
        request: (Bool) -> SleepRequest
    ) -> SleepRequest {
        let before = read()
        var ended = before
        ended.reset()
        if ended != before && !save(ended) { return .denied }
        let result = request(wasDisabled)
        if result != .requested && ended != before && !save(before) { return .restoreFailed }
        return result
    }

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
