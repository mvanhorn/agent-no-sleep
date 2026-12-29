import Foundation

enum ActivityTests {
    static func main() {
        func event(_ source: String, _ json: String) -> AgentEvent {
            AgentEvent(source, json: Data(json.utf8))!
        }
        let start = event("codex", #"{"hook_event_name":"UserPromptSubmit","session_id":"private-id","turn_id":"a","prompt":"secret"}"#)
        let stop = event("codex", #"{"hook_event_name":"Stop","session_id":"private-id","turn_id":"a"}"#)
        let interrupt = event("codex", #"{"hook_event_name":"Interrupt","session_id":"private-id","turn_id":"b"}"#)
        let end = event("codex", #"{"hook_event_name":"SessionEnd","session_id":"private-id"}"#)
        let claude = event("claude", #"{"hook_event_name":"UserPromptSubmit","session_id":"private-id"}"#)
        let failure = event("claude", #"{"hook_event_name":"StopFailure","session_id":"private-id"}"#)
        let busy = event("claude", #"{"hook_event_name":"Stop","session_id":"private-id","background_tasks":[{"type":"shell","status":"running"}]}"#)
        let done = event("claude", #"{"hook_event_name":"Stop","session_id":"private-id","background_tasks":[]}"#)
        let agy = event("antigravity", #"{"hookEventName":"PreInvocation","conversationId":"private-id"}"#)
        let idle = event("antigravity", #"{"hookEventName":"Stop","conversationId":"private-id","fullyIdle":true}"#)
        let more = #"{"hookEventName":"Stop","conversationId":"private-id","fullyIdle":false}"#
        precondition(AgentEvent("antigravity", json: Data(more.utf8)) == nil)
        precondition(AgentEvent("codex", json: Data("{}".utf8)) == nil)
        precondition(AgentEvent("claude", json: Data("bad input".utf8)) == nil)
        precondition(AgentEvent("other", json: Data(more.utf8)) == nil)

        let now = Date(timeIntervalSince1970: 1000)
        var state = Activity()
        func check(_ elapsed: Double, _ expected: Activity.Decision, manual: Bool = false,
                   t3: Bool = false, ac: Bool = true, hot: Bool = false) {
            let decision = state.decide(manual: manual, t3: t3, now: now.addingTimeInterval(elapsed),
                                        onAC: ac, hot: hot)
            precondition(decision == expected, "Got \(decision) instead of \(expected)")
        }
        state.record(start)
        check(0, .allow)
        check(0, .hold, manual: true)
        state.record(stop)
        check(1, .hold, manual: true)
        state.reset()
        state.automatic = true
        state.record(start)
        state.record(claude)
        state.record(end)
        precondition(state.jobs == [claude.id: "Claude Code"])
        state.record(failure)
        state.record(start)
        state.record(start)
        let another = event("codex", #"{"hook_event_name":"UserPromptSubmit","session_id":"private-id","turn_id":"b"}"#)
        state.record(another)
        precondition(state.jobs.count == 2)
        state.record(interrupt)
        precondition(state.jobs == [start.id: "Codex"])
        let saved = String(decoding: try! JSONEncoder().encode(state), as: UTF8.self)
        precondition(!saved.contains("secret") && !saved.contains("private-id"))
        check(0, .hold)
        state.record(stop)
        check(1, .hold)
        check(60, .hold)
        check(61, .allow)
        check(62, .hold, t3: true)
        check(63, .hold)
        state.record(claude)
        check(85, .hold)
        check(130, .hold)
        state.record(failure)
        check(131, .hold)
        check(191, .allow)

        // A whole job can fit between ticks during the last second of grace.
        state.record(start)
        check(200, .hold)
        state.record(stop)
        check(201, .hold)
        check(260, .hold)
        state.record(agy)
        state.record(idle)
        check(261, .hold) // Old deadline. Start a fresh grace period here.
        precondition(state.began == now.addingTimeInterval(200))
        check(320, .hold)
        state.record(idle) // A duplicate stop must not extend the new deadline.
        check(321, .allow)

        // The first turn may fit entirely between checks, without an existing hold.
        state.record(start, now: now)
        state.record(stop, now: now)
        check(1, .hold)
        state.record(stop, now: now.addingTimeInterval(30))
        check(60, .allow)
        state.record(claude)
        state.record(busy)
        check(100, .hold)
        check(200, .hold)
        state.record(done)
        check(201, .hold)
        check(261, .allow)
        state.record(busy)
        check(262, .hold)
        state.record(failure)
        check(263, .hold)
        check(323, .allow)

        // Every legal ordering of three overlapping or sequential start/finish pairs.
        let pairs = [(start, stop), (claude, failure), (agy, idle)]
        var orders = 0
        func exercise(_ source: Activity, _ waiting: Set<Int>, _ running: Set<Int>) {
            if waiting.isEmpty && running.isEmpty { orders += 1 }
            for i in waiting.union(running) {
                var copy = source
                let adding = waiting.contains(i)
                copy.record(adding ? pairs[i].0 : pairs[i].1)
                let active = running.symmetricDifference([i])
                let result = copy.decide(manual: false, t3: false, now: now, onAC: true, hot: false)
                precondition(copy.jobs.count == active.count)
                precondition(result == (active.isEmpty ? .allow : .hold))
                exercise(copy, waiting.subtracting([i]), active)
            }
        }
        state.grace = 0
        state.record(start)
        state.record(stop)
        check(0, .allow)
        exercise(state, [0, 1, 2], [])
        precondition(orders == 90)

        state.maximum = 1800
        state.record(start)
        check(0, .hold)
        state.record(claude)
        check(1799, .hold)
        state = try! JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(state))
        check(1800, .cutoff("Time limit reached"))
        precondition(state.jobs.isEmpty && !state.automatic)
        check(1801, .allow, t3: true)
        // Switch to manual mid-job and repeat "on". Neither moves the original deadline.
        state.automatic = true
        state.record(claude)
        check(0, .hold)
        state.reset(continuingHold: true)
        precondition(!state.automatic && state.jobs.isEmpty)
        check(1200, .hold, manual: true)
        state.reset(continuingHold: true)
        check(1799, .hold, manual: true)
        check(1800, .cutoff("Time limit reached"), manual: true)
        check(1801, .hold, manual: true)
        state.reset()
        precondition(state.began == nil)
        state.pluggedInOnly = true
        state.automatic = true
        check(0, .hold, t3: true)
        check(1, .cutoff("External power required"), t3: true, ac: false)
        check(2, .allow, t3: true)
        state.thermalProtection = true
        check(0, .hold, manual: true)
        check(1, .cutoff("High thermal pressure"), manual: true, hot: true)
        check(2, .allow)
        let args: [UInt8] = [4, 0, 0, 0] + Array("/usr/bin/caffeinate\0\0caffeinate\0-i\0-w\01234\0".utf8)
        for name in ["T3 Code", "T3 Code (Beta)", "T3 Code (Nightly)"] {
            precondition(T3.isDesktop("/Applications/\(name).app/Contents/MacOS/\(name)"))
        }
        precondition(!T3.isDesktop("/Applications/Other.app/Contents/MacOS/T3 Code"))
        precondition(!T3.isDesktop("/Applications/T3 Code.app/Contents/MacOS/T3 Code Helper"))
        precondition(T3.matches(args[...], server: 1234))
        precondition(!T3.matches(args[...], server: 12))
        precondition(!T3.matches(args.prefix(3), server: 1234))
        print("Agent hooks, 90 job orderings, grace, manual mode, safety limits and T3 arguments passed")
    }
}
