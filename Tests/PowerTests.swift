import Foundation

enum PowerTests {
    static func main() throws {
        // CI runs this branch as the standard account so getuid() is its real UID.
        if CommandLine.arguments.count == 2 {
            switch CommandLine.arguments[1] {
            case "install": print(Power.install)
            case "uninstall": print(Power.uninstall)
            case "rule": print(Power.rule)
            case "authorize":
                // Before setup this account cannot validate sudo credentials.
                // Even with the lock held, setup must reach that check first.
                try Power.withSettingsLock {
                    let result = run("./agent-no-sleep", ["setup"])
                    precondition(result.status == 77 && result.output.contains("Administrator command failed"))
                }
            case "contend":
                // Hold the menu app's lock until another process times out.
                try Power.withSettingsLock {
                    let result = run("./agent-no-sleep", ["on", "--json"])
                    precondition(result.status == 1 && result.output.contains("Could not lock"))
                }
            default: fatalError("Unknown fixture")
            }
            return
        }
        ActivityTests.main()
        let off = ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"]
        precondition(Power.allowSleepArguments(installed: true, legacy: false) == off)
        precondition(Power.allowSleepArguments(installed: true, legacy: true) == off)
        precondition(Power.allowSleepArguments(installed: false, legacy: true) ==
            ["-n", "/Library/PrivilegedHelperTools/sleepbar-ctl", "off"])
        precondition(Power.allowSleepArguments(installed: false, legacy: false) == nil)
        var events: [String] = []
        let temporary = Power.requestSleep(wasDisabled: true, change: { disabled in
            events.append(disabled ? "restore" : "clear")
            return .verified
        }, settle: {
            events.append("settle")
        }, sleep: {
            events.append("sleep")
            return true
        }, notify: { events.append("notify") })
        precondition(temporary == .requested && events == ["clear", "notify", "settle", "sleep"])
        var changes: [Bool] = []
        let rejected = Power.requestSleep(wasDisabled: true, change: {
            changes.append($0)
            return .verified
        }, settle: {}, sleep: { false }, notify: {})
        precondition(rejected == .rejected && changes == [false, true])
        let denied = Power.requestSleep(wasDisabled: true, change: { _ in .failed },
                                        settle: { fatalError("Should not settle when denied") },
                                        sleep: { fatalError("Permission denied") }, notify: {})
        precondition(denied == .denied)
        let uncertain = Power.requestSleep(wasDisabled: true, change: { $0 ? .failed : .unconfirmed },
                                           settle: { fatalError("Should not settle when unconfirmed") },
                                           sleep: { fatalError("Change unconfirmed") }, notify: {})
        precondition(uncertain == .restoreFailed)
        var allowedEvents: [String] = []
        let requested = Power.requestSleep(wasDisabled: false, change: { _ in fatalError("Already allowed") },
                                           settle: { allowedEvents.append("settle") },
                                           sleep: { allowedEvents.append("sleep"); return true }, notify: {})
        precondition(requested == .requested && allowedEvents == ["settle", "sleep"])
        // Sleep Now waits for menu dismissal and trailing trackpad/mouse input to settle.
        func expectWait(_ actual: Power.SleepSettle, _ expected: TimeInterval) {
            guard case .wait(let delay) = actual, abs(delay - expected) < 1e-9 else {
                preconditionFailure("Expected .wait(\(expected)), got \(actual)")
            }
        }
        expectWait(Power.sleepSettle(elapsed: 0.0, idleSeconds: 10.0, buttonsPressed: false), 0.6)
        expectWait(Power.sleepSettle(elapsed: 0.2, idleSeconds: 10.0, buttonsPressed: false), 0.4)
        expectWait(Power.sleepSettle(elapsed: 0.6, idleSeconds: 0.5, buttonsPressed: false), 1.0)
        expectWait(Power.sleepSettle(elapsed: 0.6, idleSeconds: 0.2, buttonsPressed: false), 1.3)
        expectWait(Power.sleepSettle(elapsed: 0.6, idleSeconds: 0.5, buttonsPressed: true), 0.1)
        // The old two-second deadline fired with the trackpad still active.
        expectWait(Power.sleepSettle(elapsed: 2.0, idleSeconds: 0.0, buttonsPressed: false), 1.5)
        expectWait(Power.sleepSettle(elapsed: 2.0, idleSeconds: 0.0, buttonsPressed: true), 0.1)
        precondition(Power.sleepSettle(elapsed: 3.5, idleSeconds: 1.5, buttonsPressed: false) == .sleep)
        expectWait(Power.sleepSettle(elapsed: 6.95, idleSeconds: 0.0, buttonsPressed: false), 0.05)
        precondition(Power.sleepSettle(elapsed: 7, idleSeconds: 0, buttonsPressed: true) == .timedOut)
        expectWait(Power.sleepSettle(elapsed: .nan, idleSeconds: .nan, buttonsPressed: false), 0.6)
        precondition(Power.sleepSettle(elapsed: 0.6, idleSeconds: .infinity, buttonsPressed: false) == .sleep)
        // Replay the 03:09:53.154 request and 03:09:54.068 screen wake.
        let start = Date()
        var cycle = Power.SleepCycle()
        cycle.sent(at: start)
        precondition(cycle.wake(at: start + 0.914, intentionalInput: false) == .retry)
        precondition(cycle.wake(at: start + 1, intentionalInput: false) == .unrelated)
        cycle.sent(at: start + 3)
        precondition(cycle.wake(at: start + 3.9, intentionalInput: false) == .interrupted)
        cycle = Power.SleepCycle()
        cycle.sent(at: start)
        precondition(cycle.wake(at: start + 1, intentionalInput: true) == .restore)
        cycle.sent(at: start)
        precondition(cycle.wake(at: start + 60, intentionalInput: false) == .restore)
        // A queued background sleep worker must not run pmset sleepnow if canceled first.
        let workerQueue = DispatchQueue(label: "dev.sleepbar.app.test.sleep")
        let runner = Power.SleepRunner(queue: workerQueue)
        workerQueue.suspend()
        let queuedToken = runner.cancel()
        var canceledRan = false
        var canceledCompleted = false
        runner.start(token: queuedToken, sleep: {
            canceledRan = true
            return true
        }, completion: { _ in
            canceledCompleted = true
        })
        let nextToken = runner.cancel()
        precondition(nextToken != queuedToken && !runner.isCurrent(queuedToken) && runner.isCurrent(nextToken))
        workerQueue.resume()
        workerQueue.sync {}
        precondition(!canceledRan && !canceledCompleted)
        // A stale token passed to start() must never run.
        runner.start(token: queuedToken, sleep: {
            canceledRan = true
            return true
        }, completion: { _ in
            canceledCompleted = true
        })
        workerQueue.sync {}
        precondition(!canceledRan && !canceledCompleted)
        // An active request runs sleep and delivers its result.
        var activeRan = false
        var activeResult: Bool?
        runner.start(token: nextToken, sleep: {
            activeRan = true
            return false
        }, completion: { ok in
            activeResult = ok
        })
        workerQueue.sync {}
        precondition(activeRan && activeResult == false)
        // Canceling while sleep is already in flight suppresses stale completion delivery.
        let inFlightToken = runner.cancel()
        let startedSleep = DispatchSemaphore(value: 0)
        let releaseSleep = DispatchSemaphore(value: 0)
        var inFlightRan = false
        var inFlightCompleted = false
        runner.start(token: inFlightToken, sleep: {
            inFlightRan = true
            startedSleep.signal()
            releaseSleep.wait()
            return false
        }, completion: { _ in
            inFlightCompleted = true
        })
        startedSleep.wait()
        runner.cancel()
        releaseSleep.signal()
        workerQueue.sync {}
        precondition(inFlightRan && !inFlightCompleted)

        // Use the locked snapshot rather than the previous menu tick's active jobs.
        var stored = Activity()
        stored.automatic = true
        stored.jobs["still-running"] = "Codex"
        let latest = stored
        for result in [Power.SleepRequest.rejected, .denied, .restoreFailed, .requested] {
            let attempt = Power.sleepNow(wasDisabled: true, read: { stored }, save: {
                stored = $0
                return true
            }, request: { _ in
                precondition(!stored.automatic && stored.jobs.isEmpty)
                return result
            })
            precondition(attempt == result)
            precondition(stored == (result == .requested ? Activity() : latest))
        }
        // Failed verification and failed preference writes both roll back a new hold.
        for outcome in [Power.Change.unconfirmed, .verified] {
            changes = []
            let result = Power.setManual(true, wasDisabled: false, change: {
                changes.append($0)
                return $0 ? outcome : .verified
            }, save: { false })
            precondition(result == .reverted && changes == [true, false])
        }
        let existing = Power.setManual(true, wasDisabled: true, change: { _ in
            fatalError("An existing hold must not be released")
        }, save: { false })
        precondition(existing == .checkRequired)
        let rollbackFailed = Power.setManual(true, wasDisabled: false, change: {
            $0 ? .unconfirmed : .failed
        }, save: { false })
        precondition(rollbackFailed == .checkRequired)
        precondition(Power.isDisabled(" SleepDisabled\t\t1\n") == true)
        precondition(Power.isDisabled(" SleepDisabled   0") == false)
        precondition(Power.isDisabled("Currently in use:\n sleep 10") == false)
        precondition(Power.isDisabled(" SleepDisabled 11") == nil)
        precondition(Power.isDisabled("error") == nil)
        precondition(Power.rule == "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0")
        for (name, script) in [("install", Power.install), ("uninstall", Power.uninstall)] {
            var error: NSDictionary?
            let prompt = NSAppleScript(source: adminSource(script: script, prompt: "Test"))
            precondition(prompt?.compileAndReturnError(&error) == true, "\(String(describing: error))")
            // Round-trip the literal without executing the privileged operation.
            let literal = NSAppleScript(source: "return " + appleScriptString(script))
            let decoded = literal?.executeAndReturnError(&error).stringValue
            precondition(decoded == script, "AppleScript changed the shell script")
            try script.write(toFile: "build/\(name).sh", atomically: true, encoding: .utf8)
        }
        try (Power.rule + "\n").write(toFile: "build/rule", atomically: true, encoding: .utf8)
        print("Power state, sudoers rule and authorization scripts passed")
    }
}
