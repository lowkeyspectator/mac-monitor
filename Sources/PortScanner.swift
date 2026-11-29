import Foundation

/// Finds the TCP ports that processes are listening on, using `lsof`.
enum PortScanner {
    /// Parses `lsof -F pcn` field output. Pure; no I/O.
    /// Each field line starts with a type character: p (process id), c (command name),
    /// f (file descriptor, ignored) or n (address such as "*:5000" or "[::1]:3000").
    static func parse(_ lsofOutput: String) -> [PortEntry] {
        var entries: [PortEntry] = []
        var seen = Set<String>()
        var pid: Int32?            // nil while the current process has no readable p line
        var name = ""
        for line in lsofOutput.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let type = line.first else { continue }
            let value = line.dropFirst()
            switch type {
            case "p":
                pid = Int32(value)
                name = ""
            case "c":
                name = String(value)
            case "n":
                guard let current = pid, let colon = value.lastIndex(of: ":") else { continue }
                let portText = value[value.index(after: colon)...]
                guard !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let port = Int(portText) else { continue }     // e.g. "*:*"
                guard seen.insert("\(current):\(port)").inserted else { continue }
                entries.append(PortEntry(pid: current, name: name, port: port,
                                         address: String(value[..<colon])))
            default:
                continue
            }
        }
        return entries.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// TCP ports that processes are listening on right now.
    static func listening() -> [PortEntry] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.runHelper() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        // lsof exits with status 1 when nothing matches, leaving the output empty; parse() gives [].
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return parse(text).map { entry in
            var named = entry
            named.name = processName(entry.pid) ?? entry.name
            return named
        }
    }
}

extension SelfTest {
    static func ports() {
        let fixture = "p412\ncControlCe\nf10\nn*:5000\nf11\nn*:5000\nf12\nn*:7000\np9001\ncnode\nf20\nn127.0.0.1:3000\nf21\nn[::1]:3000\np77\ncbad\nf3\nn*:*\n"
        let found = PortScanner.parse(fixture)
        expect(found.map { "\($0.pid) \($0.port) \($0.address) \($0.name)" }
                == ["9001 3000 127.0.0.1 node", "412 5000 * ControlCe", "412 7000 * ControlCe"],
               "parse keeps one entry per (pid, port), sorted by port, skipping non-numeric ports")

        let v6 = PortScanner.parse("p1\ncnode\nf5\nn[fe80::1%lo0]:8080\n")
        expect(v6.map { "\($0.port) \($0.address)" } == ["8080 [fe80::1%lo0]"],
               "parse handles a bracketed IPv6 address with a zone id")

        expect(PortScanner.parse("").isEmpty, "parse of empty input gives []")
        expect(PortScanner.parse("hello\nxyz\n\n?\npabc\nn*:80\n").isEmpty,
               "parse of garbage input gives []")

        _ = PortScanner.listening()
        expect(true, "listening() does not crash")
    }
}
