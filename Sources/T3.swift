import Foundation

/// T3 desktop 0.1.18 runs caffeinate directly under the local server while it has work.
/// Avoid matching unrelated caffeinate commands and idle Electron processes.
enum T3 {
    struct Runtime: Decodable { let pid: Int32 }

    static func executable(_ pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    static func hasInhibitor(_ server: Int32) -> Bool {
        var children = [Int32](repeating: 0, count: 1024)
        let size = Int32(children.count * MemoryLayout<Int32>.size)
        let count = proc_listchildpids(server, &children, size)
        guard count > 0 else { return false }
        return children.prefix(Int(count)).contains { pid in
            guard executable(pid) == "/usr/bin/caffeinate" else { return false }
            var mib = [CTL_KERN, KERN_PROCARGS2, pid]
            var bytes = [UInt8](repeating: 0, count: 4096)
            var size = bytes.count
            guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return false }
            return matches(bytes.prefix(size), server: server)
        }
    }

    static func matches(_ bytes: ArraySlice<UInt8>, server: Int32) -> Bool {
        // argc, executable path, argv[0], then -i -w <server PID>.
        guard bytes.count > 4,
              bytes.withUnsafeBytes({ $0.loadUnaligned(as: Int32.self) }) == 4 else { return false }
        let fields = bytes.dropFirst(4).split(separator: 0, maxSplits: 5)
        return fields.dropFirst(2).prefix(3).map { String(decoding: $0, as: UTF8.self) }
            == ["-i", "-w", String(server)]
    }

    static func isDesktop(_ path: String) -> Bool {
        ["T3 Code", "T3 Code (Beta)", "T3 Code (Nightly)"].contains {
            path.hasSuffix("/\($0).app/Contents/MacOS/\($0)")
        }
    }

    static func active() -> Bool {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: url),
              let server = try? JSONDecoder().decode(Runtime.self, from: data), server.pid > 1,
              let path = executable(server.pid), isDesktop(path)
        else { return false }
        return hasInhibitor(server.pid)
    }
}
