import Foundation

/// Reads every process on the Mac with `ps`, adding the age, parent, owner and terminal
/// that Process Watch needs. Uses the same helper plumbing as ProcessReader.
enum ProcessInspector {
    /// Every process on the Mac, with age, parent, owner and terminal.
    static func snapshot() -> [ProcessDetail] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Axo", "pid=,ppid=,uid=,tty=,etime=,time=,rss=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.runHelper() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { parse(line: $0, resolve: true) }
    }

    /// Parses one line of ps output; nil if malformed. `resolve` false skips the per-pid lookups (used by tests).
    static func parse(line: Substring, resolve: Bool) -> ProcessDetail? {
        // The command (last field) is a full path that may contain spaces, so it is the remainder.
        let f = line.split(separator: " ", maxSplits: 7, omittingEmptySubsequences: true)
        guard f.count == 8,
              let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = UInt32(f[2]),
              let age = parseElapsed(f[4]),
              let cpuTime = ProcessReader.parseCPUTime(f[5]),
              let rssKB = UInt64(f[6]) else { return nil }
        let path = String(f[7])
        let fallbackName = (path as NSString).lastPathComponent
        var memory = rssKB * 1024
        var name = fallbackName
        if resolve {
            if isOwnHelper(pid) || ppid == getpid() { return nil }
            memory = ProcessReader.footprint(pid) ?? memory
            name = processName(pid) ?? fallbackName
        }
        return ProcessDetail(pid: pid, ppid: ppid, uid: uid, name: name, path: path,
                             hasTTY: f[3] != "??", age: age, cpuTime: cpuTime, memory: memory,
                             resident: rssKB * 1024)
    }

    /// ps "etime": "MM:SS", "HH:MM:SS" or "DD-HH:MM:SS" -> seconds.
    static func parseElapsed(_ s: Substring) -> TimeInterval? {
        var rest = s
        var days = 0
        let hasDays = s.contains("-")
        if let dash = s.firstIndex(of: "-") {
            guard let d = Int(s[..<dash]), d >= 0 else { return nil }
            days = d
            rest = s[s.index(after: dash)...]
        }
        var nums: [Int] = []
        for part in rest.split(separator: ":", omittingEmptySubsequences: false) {
            guard let n = Int(part), n >= 0 else { return nil }
            nums.append(n)
        }
        switch nums.count {
        case 2 where !hasDays:
            return TimeInterval(nums[0] * 60 + nums[1])
        case 3:
            return TimeInterval(days * 86400 + nums[0] * 3600 + nums[1] * 60 + nums[2])
        default:
            return nil
        }
    }
}

extension SelfTest {
    static func inspector() {
        expect(ProcessInspector.parseElapsed("05:07") == 307, "parseElapsed MM:SS")
        expect(ProcessInspector.parseElapsed("01:02:03") == 3723, "parseElapsed HH:MM:SS")
        expect(ProcessInspector.parseElapsed("02-15:28:43") == 228523, "parseElapsed DD-HH:MM:SS")
        expect(ProcessInspector.parseElapsed("abc") == nil, "parseElapsed rejects garbage")

        let chrome: Substring = "  501     1   501 ??       01-20:36:06   0:12.34  80528 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let row = ProcessInspector.parse(line: chrome, resolve: false)
        expect(row != nil, "parse accepts a line whose command contains spaces")
        expect(row?.pid == 501, "parse pid")
        expect(row?.ppid == 1, "parse ppid")
        expect(row?.uid == 501, "parse uid")
        expect(row?.hasTTY == false, "parse ?? tty means no terminal")
        expect(row?.age == 160566, "parse etime DD-HH:MM:SS")
        expect(row?.memory == 80528 * 1024, "parse memory is rss in bytes when not resolved")
        expect(row?.name == "Google Chrome", "parse name is last path component when not resolved")
        expect(row?.path == "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "parse keeps full path")

        let tty: Substring = "  612   600   501 ttys003    00:05   0:00.10   2048 /bin/zsh"
        expect(ProcessInspector.parse(line: tty, resolve: false)?.hasTTY == true, "parse ttysNNN means a terminal")

        let short: Substring = "501 1 501 ?? 01:00 0:01.00 100"
        expect(ProcessInspector.parse(line: short, resolve: false) == nil, "parse rejects too few fields")

        let all = ProcessInspector.snapshot()
        expect(!all.isEmpty, "snapshot is non-empty")
        expect(all.contains { $0.pid == 1 }, "snapshot contains pid 1")
    }
}
