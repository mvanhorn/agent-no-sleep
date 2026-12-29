import Foundation
import CryptoKit
import IOKit.ps

/// Only the identifier goes into the digest. Never persist the hook's JSON, paths or text.
struct AgentEvent {
    let name: String
    let id: String
    let starting: Bool
    let endSession: Bool

    init?(_ source: String, json: Data) {
        guard let data = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        func digest(_ value: String) -> String {
            Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
        }
        let event = data["hook_event_name"] as? String
        endSession = source != "antigravity" && event == "SessionEnd"
        var token: String
        if source == "antigravity" {
            guard let conversation = data["conversationId"] as? String, !conversation.isEmpty else { return nil }
            name = "Antigravity"
            token = digest(name + "/" + conversation)
            switch data["hookEventName"] as? String {
            case "PreInvocation": starting = true
            case "Stop":
                guard data["fullyIdle"] as? Bool != false else { return nil }
                starting = false
            default: return nil
            }
        } else {
            guard let session = data["session_id"] as? String, !session.isEmpty else { return nil }
            token = digest(source + "/" + session)
            switch source {
            case "codex":
                name = "Codex"
                if !endSession {
                    guard let turn = data["turn_id"] as? String, !turn.isEmpty else { return nil }
                    token += ":" + digest(turn)
                }
            case "claude":
                name = "Claude Code"
                // Stop can mean the foreground response ended with local work still running.
                if event == "Stop", let tasks = data["background_tasks"] as? [Any], !tasks.isEmpty {
                    starting = true
                    id = token
                    return
                }
            default: return nil
            }
            switch event {
            case "UserPromptSubmit": starting = true
            case "Stop", "Interrupt", "StopFailure", "SessionEnd": starting = false
            default: return nil
            }
        }
        id = token
    }
}

/// Shared with the CLI under Power.withSettingsLock. Manual Never Sleep stays independent.
struct Activity: Codable, Equatable {
    var automatic = false
    var jobs: [String: String] = [:]
    var grace = 60
    var maximum = 0
    var pluggedInOnly = false
    var thermalProtection = false
    var began: Date?
    var releaseAt: Date?

    var hasLimits: Bool { maximum > 0 || pluggedInOnly || thermalProtection }

    mutating func record(_ event: AgentEvent, now: Date = Date()) {
        guard automatic else { return }
        let wasBusy = !jobs.isEmpty
        if event.endSession {
            jobs = jobs.filter { $0.key != event.id && !$0.key.hasPrefix(event.id + ":") }
        } else {
            // A short job may finish before the menu's next timer tick.
            if event.starting { releaseAt = nil }
            jobs[event.id] = event.starting ? event.name : nil
        }
        // Even the first job can start and end before the app observes a hold.
        if wasBusy && jobs.isEmpty && began == nil && grace > 0 {
            releaseAt = now.addingTimeInterval(TimeInterval(grace))
        }
    }

    // Changing modes or repeating CLI "on" must not extend an uninterrupted hold.
    mutating func reset(continuingHold: Bool = false) {
        automatic = false
        jobs.removeAll()
        if !continuingHold { began = nil }
        releaseAt = nil
    }

    enum Decision: Equatable {
        case allow, hold, cutoff(String)
    }

    /// A cutoff ends the session. Cooling down, waking or plugging in cannot resume it.
    mutating func decide(manual: Bool, t3: Bool, now: Date, onAC: Bool, hot: Bool) -> Decision {
        let working = automatic && (t3 || !jobs.isEmpty)
        if working || manual { releaseAt = nil }
        else if automatic && began != nil && releaseAt == nil {
            releaseAt = now.addingTimeInterval(TimeInterval(grace))
        }
        guard manual || working || (automatic && (releaseAt ?? now) > now) else {
            began = nil
            releaseAt = nil
            return .allow
        }
        if began == nil { began = now }
        let reason: String
        if pluggedInOnly && !onAC { reason = "External power required" }
        else if thermalProtection && hot { reason = "High thermal pressure" }
        else if maximum > 0, let start = began,
                now < start || now.timeIntervalSince(start) >= Double(maximum) {
            reason = "Time limit reached"
        } else { return .hold }
        reset()
        return .cutoff(reason)
    }

    static var onAC: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return type as String == kIOPSACPowerValue
    }

    static var hot: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    static let key = "agentActivity" as CFString

    static func read() -> Activity {
        let domain = Power.domain as CFString
        CFPreferencesAppSynchronize(domain)
        guard let data = CFPreferencesCopyAppValue(key, domain) as? Data,
              let value = try? JSONDecoder().decode(Activity.self, from: data) else { return Activity() }
        return value
    }

    func save(manual: Bool? = nil) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let domain = Power.domain as CFString
        CFPreferencesSetAppValue(Self.key, data as CFData, domain)
        if let manual {
            CFPreferencesSetAppValue("neverSleep" as CFString, manual as CFBoolean, domain)
        }
        return CFPreferencesAppSynchronize(domain)
    }
}
