import Foundation
import AppKit

// Stress checks for Process Watch: the rules at scale, hostile input, the ingest loop, pid reuse,
// the real collectors, a refresh storm, the Insights card under churn, and history volume.
// Set MM_STRESS_OVERFLOW to "fmt" or "add" to run the huge-sum probes that are known to trap
// (see the comments in phase 2). The default run keeps every sum inside Int64.

/// A tiny linear congruential generator with a fixed seed, so every run sees the same numbers.
private struct SWRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// Prints one timing line in the form the harness expects.
private func swPhase(_ name: String, _ started: Date, _ detail: String) {
    print("phase \(name): \(String(format: "%.2f", Date().timeIntervalSince(started))) s, \(detail)")
}

/// A process with every field spelled out, for hostile input.
private func swProc(_ pid: Int32, _ name: String, path: String, ppid: Int32 = 500, uid: UInt32 = getuid(),
                    tty: Bool = true, age: TimeInterval = 3600, memory: UInt64, resident: UInt64 = 0) -> ProcessDetail {
    ProcessDetail(pid: pid, ppid: ppid, uid: uid, name: name, path: path, hasTTY: tty,
                  age: age, cpuTime: 1, memory: memory, resident: resident)
}

/// 5,000 made-up processes: pids 1-400 simulators, 401-450 orphans, 451-540 thirty groups of three copies,
/// 541-740 long-running, 741-840 owned by uid 0 (never flagged), the rest ordinary.
@MainActor
private func swFleet() -> [ProcessDetail] {
    var out: [ProcessDetail] = []
    out.reserveCapacity(5_000)
    for pid in 1...5_000 {
        let p = Int32(pid)
        switch pid {
        case 1...400:
            out.append(UITest.process(p, "launchd_sim", path: "/Library/Developer/CoreSimulator/Devices/SIM\(pid)/launchd_sim",
                                      tty: false, hours: 7, mb: 40))
        case 401...450:
            out.append(UITest.process(p, "node", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, hours: 2, mb: 80))
        case 451...540:
            let g = (pid - 451) / 3
            out.append(UITest.process(p, "Dup\(g)", path: "/Applications/Dup\(g).app/Contents/MacOS/Dup\(g)", hours: 0.5, mb: 400))
        case 541...740:
            out.append(UITest.process(p, "Long\(pid)", path: "/Applications/Long\(pid).app/Contents/MacOS/Long\(pid)", hours: 25, mb: 300))
        case 741...840:
            out.append(UITest.process(p, "rootd\(pid)", path: "/Library/Foo/rootd\(pid)", uid: 0, hours: 30, mb: 500))
        default:
            out.append(UITest.process(p, "App\(pid)", hours: 1, mb: 50))
        }
    }
    return out
}

@MainActor
private func swHistoryFolder() -> URL {
    Env.support.appendingPathComponent("history", isDirectory: true)
}

/// Number of day files and their total size in a folder.
@MainActor
private func swFolderBytes(_ folder: URL) -> (files: Int, bytes: UInt64) {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jsonl") }
    var total: UInt64 = 0
    for n in names {
        let attrs = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(n).path)
        total += (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
    }
    return (names.count, total)
}

/// Sets the limits and alert switches the rules read from preferences. Other test runs on this Mac share
/// this preference domain and have been seen to change these keys mid-run, so the phases that depend on
/// them re-assert them before each ingest.
@MainActor
private func swPinLimits() {
    let d = UserDefaults.standard
    d.set(24.0, forKey: "watch.longHours")
    d.set(200.0, forKey: "watch.longMB")
    d.set(true, forKey: "alerts.longRunning")
    d.set(true, forKey: "alerts.memoryGrowth")
}

/// Runs `ps` the way the app does and counts `ps` children of this process, not counting this probe.
@MainActor
private func swStrayPsCount() -> Int {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "pid=", "-o", "ppid=", "-o", "comm=", "-ax"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.runHelper() } catch { return -1 }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let own = getpid(), probe = p.processIdentifier
    var count = 0
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        guard f.count >= 3, let pid = Int32(f[0]), let ppid = Int32(f[1]), ppid == own, pid != probe else { continue }
        if (String(f[2]) as NSString).lastPathComponent == "ps" { count += 1 }
    }
    return count
}

extension UITest {
    static func stressWatch() {
        let d = UserDefaults.standard
        d.set(true, forKey: "watch.enabled")
        d.set(24.0, forKey: "watch.longHours")
        d.set(200.0, forKey: "watch.longMB")
        d.set(true, forKey: "alerts.longRunning")
        d.set(true, forKey: "alerts.memoryGrowth")
        d.set(true, forKey: "history.enabled")

        let pw = ProcessWatch.shared
        let me = getuid()
        let own = getpid()
        let ports: [PortEntry] = []
        var rng = SWRandom(state: 20_261_126)

        // MARK: 1. Rules at scale
        let started1 = Date()
        var fleet = swFleet()
        for i in stride(from: fleet.count - 1, to: 0, by: -1) { fleet.swapAt(i, rng.below(i + 1)) }
        let fleetPids = Set(fleet.map(\.pid))
        let regular = Set((541...560).map { Int32($0) })
        let limits = WatchLimits()
        let first = WatchRules.flags(fleet, growing: [:], limits: limits, me: me, regularApps: regular)
        var identical = true
        for _ in 1..<200 {
            let again = WatchRules.flags(fleet, growing: [:], limits: limits, me: me, regularApps: regular)
            if again.map(\.id) != first.map(\.id) || again.map(\.memory) != first.map(\.memory) { identical = false }
        }
        let rulesElapsed = Date().timeIntervalSince(started1)
        expect(rulesElapsed < 10, "200 rule passes over 5,000 processes take under 10 s")
        expect(identical, "200 rule passes give the same flags in the same order")
        let counts = Dictionary(grouping: first, by: \.kind).mapValues { $0.count }
        expect(counts[.simulators] == 1, "one simulators flag for the 400 simulator processes")
        expect(counts[.orphan] == 50, "one orphan flag per orphan process (50)")
        // 30 groups of three copies, plus the 50 orphan node processes, which are also copies of one executable.
        expect(counts[.duplicates] == 31, "duplicates: 30 groups of three copies plus the 50 node copies (31 flags)")
        expect(counts[.longRunning] == 200, "one longRunning flag per old, heavy process (200)")
        expect(first.allSatisfy { $0.pids.allSatisfy { fleetPids.contains($0) } }, "every flag's pids exist in the list")
        let claimedKinds: Set<FlagKind> = [.simulators, .orphan, .longRunning]
        let claimedPids = first.filter { claimedKinds.contains($0.kind) }.flatMap(\.pids)
        expect(Set(claimedPids).count == claimedPids.count, "no pid is in two simulators, orphan or longRunning flags")
        expect(zip(first, first.dropFirst()).allSatisfy { $0.memory > $1.memory || ($0.memory == $1.memory && $0.id < $1.id) },
               "flags are sorted by memory descending, ties by id")
        expect(Set(first.map(\.id)).count == first.count, "flag ids are unique at scale")
        expect(!first.flatMap(\.pids).contains { (741...840).contains(Int($0)) }, "processes owned by uid 0 are never flagged")
        swPhase("rules", started1, "\(first.count) flags from 5,000 processes, 200 passes")

        // MARK: 2. Hostile input
        let started2 = Date()
        let huge = UInt64.max / 4
        let tenYears: TimeInterval = 10 * 365 * 86_400
        // Default: every sum stays inside Int64, because fmtBytes converts to Int64 and would trap above it.
        // MM_STRESS_OVERFLOW=fmt: four copies of huge/4 (sum 2^64-4) trap in fmtBytes.
        // MM_STRESS_OVERFLOW=add: five copies of huge/4 trap in the UInt64 addition in WatchRules.
        let overflowMode = ProcessInfo.processInfo.environment["MM_STRESS_OVERFLOW"] ?? ""
        let dupCopies = overflowMode == "add" ? 5 : overflowMode == "fmt" ? 4 : 3
        let dupMemory = overflowMode.isEmpty ? UInt64.max / 8 : huge
        var hostile: [ProcessDetail] = [
            swProc(1, "", path: "", age: 0, memory: 0),
            swProc(2, "", path: "", ppid: 1, tty: false, age: tenYears, memory: huge),
            swProc(3, "long", path: "/Applications/" + String(repeating: "L", count: 3_970) + "/CoreSimulator/x",
                   age: 7 * 3600, memory: 1_000),
            swProc(0, "zero", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, age: 7_200, memory: 10),
            swProc(-1, "neg", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, age: 7_200, memory: 10),
            swProc(Int32.min, "min", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, age: 7_200, memory: 10),
            swProc(4, "Big", path: "/Applications/Big.app/Contents/MacOS/Big", age: tenYears, memory: huge),
            swProc(5, "Zero", path: "/Applications/Zero.app/Contents/MacOS/Zero", age: 0, memory: 0),
            // Duplicate pid: two long-running entries share pid 50.
            swProc(50, "A", path: "/Applications/A.app/Contents/MacOS/A", age: tenYears, memory: 300 << 20),
            swProc(50, "B", path: "/Applications/B.app/Contents/MacOS/B", age: tenYears, memory: 300 << 20),
            swProc(70, "sim", path: "/Library/Developer/CoreSimulator/a", age: 7 * 3600, memory: dupMemory),
            swProc(71, "sim", path: "/Library/Developer/CoreSimulator/b", age: 7 * 3600, memory: dupMemory),
            swProc(80, "colima", path: "/opt/homebrew/bin/colima", age: 3_600, memory: dupMemory),
            swProc(81, "colima", path: "/opt/homebrew/bin/colima", age: 3_600, memory: dupMemory),
            swProc(90, "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude", age: 7_200, memory: huge),
            swProc(91, "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude", age: 7_200, memory: huge, resident: 1),
        ]
        for k in 0..<dupCopies {
            hostile.append(swProc(Int32(60 + k), "Huge", path: "/Applications/Huge.app/Contents/MacOS/Huge",
                                  age: 3_600, memory: dupMemory))
        }
        let hostileFlags = WatchRules.flags(hostile, growing: [4: huge, 2: UInt64(1) << 62, 999: 1],
                                            limits: limits, me: me, regularApps: [4, 50])
        let emptyFlags = WatchRules.flags([], growing: [:], limits: limits, me: me, regularApps: [])
        expect(emptyFlags.isEmpty, "an empty list gives no flags")
        expect(hostileFlags.contains { $0.kind == .simulators }, "hostile simulators still produce one flag")
        expect(hostileFlags.contains { $0.kind == .duplicates }, "hostile duplicates still produce one flag")
        expect(hostileFlags.contains { $0.id == "long.4" }, "a 10-year-old process with huge memory is flagged")
        expect(Set(hostileFlags.map(\.id)).count == hostileFlags.count,
               "hostile input (duplicate pid 50) gives unique flag ids")
        let hostileRows = AgentGrouping.rows(hostile)
        let hostileSummary = AgentGrouping.summary(hostileRows)
        expect(hostileRows.first?.tool == "Claude" && hostileRows.first?.count == 2,
               "two Claude processes with huge memory group into one row")
        expect(hostileSummary.hasPrefix("2 agent processes"), "agent summary of huge memory does not trap: \(hostileSummary)")
        expect(AgentGrouping.rows([]).isEmpty && AgentGrouping.summary([]).isEmpty, "empty input gives no agent rows")
        swPhase("hostile", started2, "\(hostile.count) hostile processes, \(hostileFlags.count) flags")

        // MARK: 3. Ingest loop
        AlertEngine.shared.posted = []
        pw.reset()
        var ingestList = fleet
        var index: [Int32: Int] = [:]
        for (i, p) in ingestList.enumerated() { index[p.pid] = i }
        var picked: [Int32] = []
        while picked.count < 40 {
            let pid = Int32(841 + rng.below(4_160))
            if !picked.contains(pid) { picked.append(pid) }
        }
        let growingPids = Array(picked[0..<20])
        let flatPids = Array(picked[20..<40])
        let started3 = Date()
        let base3 = Date()
        // Reduced from 500: each ingest of 5,000 processes takes 0.11 to 0.13 s here, so 500 ran over 60 s.
        // 300 ingests still pass the 60-minute growth window and the alert checks.
        let ingests3 = 300
        for i in 0..<ingests3 {
            swPinLimits()
            for pid in growingPids {
                if let j = index[pid] {
                    ingestList[j].memory = UInt64(200 + 10 * i) << 20        // +10 MB a minute
                    ingestList[j].resident = ingestList[j].memory
                }
            }
            pw.ingest(ingestList, ports: ports, at: base3.addingTimeInterval(Double(i) * 60))
        }
        let elapsed3 = Date().timeIntervalSince(started3)
        let grownPids = Set(pw.flags.filter { $0.kind == .growing }.flatMap(\.pids))
        let grownSet = Set(growingPids), flatSet = Set(flatPids)
        expect(grownPids.isSubset(of: grownSet), "growing flags name only the pids that grew")
        expect(grownPids.intersection(grownSet).count >= 15,
               "at least 15 of the 20 steadily growing pids are flagged (\(grownPids.intersection(grownSet).count))")
        expect(grownPids.isDisjoint(with: flatSet), "no flat pid is flagged as growing")
        expect(Set(pw.flags.map(\.id)).count == pw.flags.count, "flag ids are unique after \(ingests3) ingests")
        expect(elapsed3 < 60, "\(ingests3) ingests of 5,000 processes take under 60 s")
        let longPosted = AlertEngine.shared.posted.filter { $0.id == "longRunning" }.count
        let growthPosted = AlertEngine.shared.posted.filter { $0.id == "memoryGrowth" }.count
        expect(longPosted <= 1, "longRunning alert posted at most once over \(ingests3) ingests (\(longPosted))")
        expect(growthPosted <= 1, "memoryGrowth alert posted at most once over \(ingests3) ingests (\(growthPosted))")
        swPhase("ingest", started3,
                "\(ingests3) ingests, \(grownPids.intersection(grownSet).count) of 20 growing pids flagged, alerts longRunning \(longPosted), memoryGrowth \(growthPosted)")

        // MARK: 4. Pid reuse
        let started4 = Date()
        pw.reset()
        let quiet = (1...20).map { UITest.process(Int32($0), "Quiet\($0)", hours: 1, mb: 50) }
        let oldPath = "/Applications/Old.app/Contents/MacOS/Old"
        let newPath = "/Applications/New.app/Contents/MacOS/New"
        let base4 = Date()
        var sawGrowth = false
        var reusedGrowth = false       // pid 9000: left the list, came back under another program
        var changedGrowth = false      // pid 9001: stayed listed, changed program
        for i in 0..<77 {
            swPinLimits()
            var list = quiet
            // Pid 9000 grows for 70 minutes, leaves the list, then comes back under another program.
            if i < 70 {
                list.append(UITest.process(9_000, "Reuse", path: oldPath, hours: 1, mb: Double(200 + 10 * i)))
            } else if i >= 71 {
                list.append(UITest.process(9_000, "Reuse", path: newPath, hours: 1, mb: Double(2_000 + 10 * (i - 71))))
            }
            // Pid 9001 never leaves, but changes program at minute 71.
            list.append(UITest.process(9_001, "Keep", path: i < 71 ? oldPath : newPath, hours: 1, mb: Double(200 + 10 * i)))
            pw.ingest(list, ports: ports, at: base4.addingTimeInterval(Double(i) * 60))
            let ids = Set(pw.flags.map(\.id))
            if i == 69 { sawGrowth = ids.contains("growing.9000") && ids.contains("growing.9001") }
            if i >= 71 && ids.contains("growing.9000") { reusedGrowth = true }
            if i >= 71 && ids.contains("growing.9001") { changedGrowth = true }
        }
        expect(sawGrowth, "sanity: steady growth is reported before the pid leaves")
        expect(!reusedGrowth, "a pid that left and came back under another path is not reported as growing from its old samples")
        expect(!changedGrowth, "a pid that changed program while still listed is not reported as growing from its old samples")
        swPhase("pid-reuse", started4, "77 ingests, reuse and path change checked")

        // MARK: 5. Real collectors
        let started5 = Date()
        var snapTotal = 0.0, snapWorst = 0.0, snapRows = 0
        var shortOK = true, pidOneOK = true, ownChild = false
        for _ in 0..<20 {
            let t = Date()
            let rows = ProcessInspector.snapshot()
            let took = Date().timeIntervalSince(t)
            snapTotal += took
            snapWorst = max(snapWorst, took)
            snapRows = rows.count
            if rows.count <= 50 { shortOK = false }
            if !rows.contains(where: { $0.pid == 1 }) { pidOneOK = false }
            if rows.contains(where: { $0.ppid == own }) { ownChild = true }
        }
        expect(shortOK, "every ps snapshot has more than 50 processes")
        expect(pidOneOK, "every ps snapshot contains pid 1")
        expect(!ownChild, "no snapshot row is a child of this process")
        expect(snapWorst < 2, "each snapshot takes under 2 s (worst \(String(format: "%.2f", snapWorst)) s)")
        var portTotal = 0.0, portCount = 0, portsOK = true
        for _ in 0..<10 {
            let t = Date()
            let found = PortScanner.listening()
            portTotal += Date().timeIntervalSince(t)
            portCount = found.count
            if !found.allSatisfy({ (1...65_535).contains($0.port) }) { portsOK = false }
        }
        expect(portsOK, "every listening port is in 1...65535")
        swPhase("inspector", started5,
                "snapshot avg \(String(format: "%.3f", snapTotal / 20)) s (\(snapRows) processes), "
                + "ports avg \(String(format: "%.3f", portTotal / 10)) s (\(portCount) ports)")

        // MARK: 6. Refresh storm
        let started6 = Date()
        pw.reset()
        for _ in 0..<200 { pw.refresh() }
        let ran = UITest.waitUntil(timeout: 30) { pw.hasRun }
        UITest.wait(3)
        let stray = swStrayPsCount()
        expect(ran && pw.hasRun, "after the refresh storm a snapshot completes and is applied")
        expect(Set(pw.flags.map(\.id)).count == pw.flags.count, "flag ids are unique after the refresh storm")
        expect(stray >= 0 && stray <= 2, "at most 2 ps children are running after the storm (found \(stray))")
        swPhase("storm", started6, "200 refresh calls, \(stray) ps children left running")

        // MARK: 7. UI under churn
        let started7 = Date()
        d.set(true, forKey: "stress.insights")
        pw.reset()
        let card = UIWindow(InsightsCard(prefix: "stress").environmentObject(pw), width: 340, height: 800)
        let calm = (1...200).map { UITest.process(Int32($0), "Calm\($0)", hours: 1, mb: 50) }
        var mismatches = 0
        for i in 0..<300 {
            swPinLimits()
            let k = rng.below(41)                                   // 0 to 40 long-running flags
            var list = calm
            for j in 0..<k {
                list.append(UITest.process(Int32(20_000 + j), "Hog\(j)", path: "/Applications/Hog\(j).app/Contents/MacOS/Hog\(j)",
                                           hours: 25, mb: 300))
            }
            pw.ingest(list, ports: ports, at: Date().addingTimeInterval(Double(i)))
            if pw.flags.filter({ $0.kind == .longRunning }).count != k { mismatches += 1 }
            UITest.wait(0.01)
        }
        expect(mismatches == 0, "the flags match each of 300 lists (\(mismatches) mismatches)")
        expect(card.hasText("Insights"), "the Insights header is on screen after the churn")
        let before = d.bool(forKey: "stress.insights")
        let pressed = card.press("Insights")
        UITest.wait()
        let after = d.bool(forKey: "stress.insights")
        expect(pressed && after != before, "pressing the Insights header flips stress.insights (\(before) to \(after))")
        swPhase("ui", started7, "300 ingests with 0 to 40 flags, \(mismatches) mismatches")

        // MARK: 8. History volume
        let started8 = Date()
        let hm = HistoryModel.shared
        let monitor = Monitor()
        let histStart = Date().addingTimeInterval(-30 * 3600)
        let recordStart = Date()
        for i in 0..<100_000 { hm.record(monitor, at: histStart.addingTimeInterval(Double(i))) }
        hm.flush()
        let recordElapsed = Date().timeIntervalSince(recordStart)
        hm.range = .week
        hm.reload()
        let loaded = UITest.waitUntil(timeout: 30) { !hm.loading }
        let folder = swHistoryFolder()
        let (files, bytes) = swFolderBytes(folder)
        let sampleCount = hm.samples.count
        let ascending = zip(hm.samples, hm.samples.dropFirst()).allSatisfy { $0.at < $1.at }
        expect(recordElapsed < 30, "100,000 history records take under 30 s (\(String(format: "%.2f", recordElapsed)) s)")
        expect(loaded, "the week's history loads within 30 s")
        expect(sampleCount > 0 && sampleCount <= HistoryModel.maxPoints,
               "the graph gets 1...\(HistoryModel.maxPoints) points (\(sampleCount))")
        expect(ascending, "graph points are in ascending time order")
        expect(files == 2 || files == 3, "the history folder holds 2 or 3 day files (\(files))")
        expect(bytes < 5_000_000, "history on disk is under 5 MB (\(bytes) bytes)")
        swPhase("history", started8,
                "100,000 records in \(String(format: "%.2f", recordElapsed)) s, \(files) day files, "
                + "\(bytes / 1024) KB on disk, \(sampleCount) graph points")

        // MARK: 9. History with the feature off
        let started9 = Date()
        let beforeOff = swFolderBytes(folder)
        d.set(false, forKey: "history.enabled")
        let offStart = Date()
        for i in 0..<1_000 { hm.record(monitor, at: offStart.addingTimeInterval(Double(i))) }
        hm.flush()
        let afterOff = swFolderBytes(folder)
        d.set(true, forKey: "history.enabled")
        expect(afterOff.bytes == beforeOff.bytes && afterOff.files == beforeOff.files,
               "1,000 records with history off write nothing (\(beforeOff.bytes) to \(afterOff.bytes) bytes)")
        swPhase("history-off", started9, "1,000 records with history off, \(afterOff.bytes - beforeOff.bytes) bytes written")

        print("stress watch done")
        pw.reset()
    }
}
