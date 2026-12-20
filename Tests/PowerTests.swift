import Foundation

enum PowerTests {
    static func main() throws {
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
