import Foundation

/// The rules behind the Process Watch Insights card. Pure logic: no I/O, no AppKit.
enum WatchRules {
    private static let mbBytes = 1_048_576.0
    private static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"]
    private static let containerNames: Set<String> = [
        "com.docker.virtualization", "com.docker.backend", "qemu-system-aarch64",
        "limactl", "OrbStack Helper", "colima",
    ]
    private static let orphanNames: Set<String> = [
        "node", "python", "python3", "ruby", "bun", "deno", "esbuild", "java",
        "uvicorn", "gunicorn", "vite", "next-server", "tsserver",
    ]

    /// Pure function, no I/O: turns a process list into the things worth showing the user.
    /// `growing` maps pid -> bytes gained recently. `me` is the current user's uid.
    /// `regularApps` is the set of pids that are regular Dock apps (callers get it from NSRunningApplication).
    static func flags(_ list: [ProcessDetail], growing: [Int32: UInt64], limits: WatchLimits,
                      me: UInt32, regularApps: Set<Int32>) -> [ProcessFlag] {
        // One entry per pid, so flag ids are always unique even if the source repeats a pid.
        var seenPids = Set<Int32>()
        let list = list.filter { seenPids.insert($0.pid).inserted }
        var out: [ProcessFlag] = []
        // Pids placed in simulators, container or orphan flags: longRunning never repeats them.
        var claimed = Set<Int32>()

        // 1. Simulators.
        let simProcs = list.filter { $0.path.contains("CoreSimulator") || $0.path.contains("SimulatorRuntime") }
        var simPaths = Set<String>()
        if let oldest = simProcs.map(\.age).max(), oldest >= limits.simulatorHours * 3600 {
            // Each simulator process counts the shared runtime in its footprint, so summed footprints
            // can exceed the Mac's RAM. Resident size is the believable figure for the group.
            let sum = simProcs.reduce(UInt64(0)) { saturating($0, $1.resident > 0 ? min($1.memory, $1.resident) : $1.memory) }
            out.append(ProcessFlag(
                kind: .simulators, title: "iOS Simulator",
                detail: "\(simProcs.count) processes · \(fmtBytes(sum)) · running \(fmtAge(oldest))",
                pids: simProcs.map(\.pid), memory: sum, action: .shutdownSimulators, id: "simulators"))
            claimed.formUnion(simProcs.map(\.pid))
            simPaths = Set(simProcs.map(\.path))
        }

        // 2. Container VMs.
        let containerProcs = list.filter { containerNames.contains($0.name) }
        if let oldest = containerProcs.map(\.age).max() {
            let sum = containerProcs.reduce(UInt64(0)) { saturating($0, $1.memory) }
            out.append(ProcessFlag(
                kind: .container, title: "Container VM",
                detail: "\(fmtBytes(sum)) · running \(fmtAge(oldest))",
                pids: containerProcs.map(\.pid), memory: sum, action: .none, id: "container"))
            claimed.formUnion(containerProcs.map(\.pid))
        }

        // 3. Orphaned dev processes: one flag each.
        for p in list where p.uid == me && p.ppid == 1 && !p.hasTTY
            && p.age >= limits.orphanHours * 3600 && orphanNames.contains(lastComponent(p.path)) {
            out.append(ProcessFlag(
                kind: .orphan, title: p.name,
                detail: "No parent · \(fmtBytes(p.memory)) · running \(fmtAge(p.age))",
                pids: [p.pid], memory: p.memory, action: .terminate(pids: [p.pid]), id: "orphan.\(p.pid)"))
            claimed.insert(p.pid)
        }

        // 4. Duplicates: several copies of the same executable.
        var groups: [String: [ProcessDetail]] = [:]
        var order: [String] = []
        for p in list where p.uid == me && !p.path.isEmpty
            && !isSystem(p.path) && !simPaths.contains(p.path) {
            if groups[p.path] == nil { order.append(p.path) }
            groups[p.path, default: []].append(p)
        }
        for path in order {
            guard let group = groups[path], group.count >= limits.dupCount else { continue }
            let sum = group.reduce(UInt64(0)) { saturating($0, $1.memory) }
            guard Double(sum) >= limits.dupMB * mbBytes else { continue }
            out.append(ProcessFlag(
                kind: .duplicates, title: group[0].name,
                detail: "\(group.count) copies · \(fmtBytes(sum))",
                pids: group.map(\.pid), memory: sum, action: .none, id: "duplicates.\(path)"))
        }

        // 5. Growing: memory rose recently.
        let byPid = Dictionary(list.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        for (pid, gained) in growing {
            guard let p = byPid[pid], p.uid == me else { continue }
            out.append(ProcessFlag(
                kind: .growing, title: p.name,
                detail: "Up \(fmtBytes(gained)) recently · now \(fmtBytes(p.memory))",
                pids: [pid], memory: p.memory,
                action: regularApps.contains(pid) ? .quitApp(pid: pid) : .none,
                id: "growing.\(pid)"))
        }

        // 6. Long-running, memory-heavy processes: one flag each.
        for p in list where p.uid == me && p.age >= limits.longHours * 3600
            && Double(p.memory) >= limits.longMB * mbBytes
            && !isSystem(p.path) && !claimed.contains(p.pid) {
            out.append(ProcessFlag(
                kind: .longRunning, title: p.name,
                detail: "\(fmtBytes(p.memory)) · running \(fmtAge(p.age))",
                pids: [p.pid], memory: p.memory,
                action: regularApps.contains(p.pid) ? .quitApp(pid: p.pid) : .none,
                id: "long.\(p.pid)"))
        }

        // Largest first; ties by id so the order is stable between refreshes.
        return out.sorted { $0.memory != $1.memory ? $0.memory > $1.memory : $0.id < $1.id }
    }

    private static func isSystem(_ path: String) -> Bool {
        systemPrefixes.contains { path.hasPrefix($0) }
    }

    private static func lastComponent(_ path: String) -> String {
        String(path.split(separator: "/").last ?? "")
    }
}

extension SelfTest {
    static func rules() {
        let me: UInt32 = 501
        let limits = WatchLimits()

        /// A process with sensible defaults: the current user, parent launchd-like, a terminal, 6 minutes old, 10 MB.
        func proc(_ pid: Int32, _ name: String, path: String = "/Applications/Tools.app/Contents/MacOS/tool",
                  ppid: Int32 = 500, uid: UInt32 = 501, tty: Bool = true,
                  hours: Double = 0.1, mem: Double = 10) -> ProcessDetail {
            ProcessDetail(pid: pid, ppid: ppid, uid: uid, name: name, path: path, hasTTY: tty,
                          age: hours * 3600, cpuTime: 0, memory: UInt64(mem * 1_048_576))
        }
        func run(_ list: [ProcessDetail], growing: [Int32: UInt64] = [:], regular: Set<Int32> = []) -> [ProcessFlag] {
            WatchRules.flags(list, growing: growing, limits: limits, me: me, regularApps: regular)
        }
        func quitPid(_ action: WatchAction) -> Int32? {
            if case .quitApp(let pid) = action { return pid }
            return nil
        }
        func isNone(_ action: WatchAction) -> Bool {
            if case .none = action { return true }
            return false
        }

        // Ordinary list: nothing to show.
        let ordinary = [
            proc(1, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", hours: 1, mem: 300),
            proc(2, "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", hours: 100, mem: 400),
        ]
        expect(run([]).isEmpty, "empty list yields no flags")
        expect(run(ordinary).isEmpty, "ordinary list yields no flags")

        // Simulators.
        let sims = [
            proc(10, "com.apple.CoreSimulator.CoreSimulatorService",
                 path: "/Library/Developer/CoreSimulator/Profiles/Runtimes", hours: 7, mem: 500),
            proc(11, "launchd_sim",
                 path: "/Library/Developer/SimulatorRuntime/iOS.simruntime/bin/launchd_sim", hours: 2, mem: 300),
        ]
        let simFlags = run(sims)
        let sim = simFlags.first { $0.kind == .simulators }
        expect(sim != nil, "simulators fire when the oldest is past simulatorHours")
        expect(sim?.id == "simulators", "simulators flag has id simulators")
        expect(sim?.pids.sorted() == [10, 11], "simulators flag lists every simulator pid")
        expect(sim?.memory == UInt64(800 * 1_048_576), "simulators flag memory is the sum")
        if let sim { if case .shutdownSimulators = sim.action {} else { expect(false, "simulators action is shutdownSimulators") } }
        expect(!simFlags.contains { $0.id == "long.10" }, "simulator pid does not also appear as longRunning")

        let youngSims = [proc(12, "launchd_sim", path: "/Library/Developer/SimulatorRuntime/x", hours: 1, mem: 200)]
        expect(!run(youngSims).contains { $0.kind == .simulators }, "simulators younger than the limit do not fire")

        // Container VM.
        let container = run([proc(20, "colima", path: "/opt/homebrew/bin/colima", hours: 3, mem: 150)])
        expect(container.contains { $0.kind == .container && $0.id == "container" }, "container fires for colima")

        // Orphans.
        let orphan = run([proc(30, "node", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, hours: 2, mem: 80)])
        let orphanFlag = orphan.first { $0.kind == .orphan }
        expect(orphanFlag?.id == "orphan.30", "orphan fires for an unattached node with no parent")
        if let orphanFlag, case .terminate(let pids) = orphanFlag.action {
            expect(pids == [30], "orphan action terminates its own pid")
        } else {
            expect(false, "orphan action is terminate")
        }
        let orphanWithTTY = run([proc(31, "node", path: "/opt/homebrew/bin/node", ppid: 1, tty: true, hours: 2, mem: 80)])
        expect(!orphanWithTTY.contains { $0.id == "orphan.31" }, "orphan with a TTY does not fire")

        // Duplicates: three copies of one app, 1200 MB together.
        let copies = (40...42).map { proc(Int32($0), "foo", path: "/Applications/Foo.app/Contents/MacOS/foo", hours: 0.5, mem: 400) }
        let dup = run(copies).first { $0.kind == .duplicates }
        expect(dup?.id == "duplicates./Applications/Foo.app/Contents/MacOS/foo", "duplicates fire for three large copies")
        expect(dup?.pids.count == 3, "duplicates flag lists all copies")
        let fewCopies = (40...41).map { proc(Int32($0), "foo", path: "/Applications/Foo.app/Contents/MacOS/foo", hours: 0.5, mem: 900) }
        expect(!run(fewCopies).contains { $0.kind == .duplicates }, "two copies do not make duplicates")

        // Growing: a regular app gets a quit action.
        let grow = run([proc(50, "Bar", path: "/Applications/Bar.app/Contents/MacOS/bar", hours: 0.5, mem: 200)],
                       growing: [50: UInt64(50 * 1_048_576)], regular: [50])
        let growFlag = grow.first { $0.kind == .growing }
        expect(growFlag?.id == "growing.50", "growing fires for a process that gained memory")
        expect(growFlag.map { quitPid($0.action) == 50 } ?? false, "growing action quits a regular app")

        // Long-running: a regular app gets quit; a non-app gets none.
        let long = run([
            proc(60, "Big", path: "/Applications/Big.app/Contents/MacOS/big", hours: 25, mem: 300),
            proc(61, "Chrome", path: "/Applications/Chrome.app/Contents/MacOS/chrome", hours: 30, mem: 500),
        ], regular: [61])
        let bigFlag = long.first { $0.id == "long.60" }
        expect(bigFlag != nil, "longRunning fires for an old, heavy process")
        expect(bigFlag.map { isNone($0.action) } ?? false, "longRunning for a non-app has no action")
        let chromeFlag = long.first { $0.id == "long.61" }
        expect(chromeFlag.map { quitPid($0.action) == 61 } ?? false, "longRunning for a regular app quits it")

        // Another user's process never fires longRunning.
        let otherUser = run([proc(70, "rootd", path: "/Library/Foo/rootd", uid: 0, hours: 30, mem: 500)])
        expect(!otherUser.contains { $0.id == "long.70" }, "another uid never fires longRunning")

        // A /System/ path never fires longRunning.
        let system = run([proc(80, "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", hours: 30, mem: 500)])
        expect(!system.contains { $0.id == "long.80" }, "a /System/ path never fires longRunning")

        // Output is sorted by memory, largest first.
        let everything = run(sims + [
            proc(20, "colima", path: "/opt/homebrew/bin/colima", hours: 3, mem: 150),
            proc(30, "node", path: "/opt/homebrew/bin/node", ppid: 1, tty: false, hours: 2, mem: 80),
        ] + copies + [
            proc(60, "Big", path: "/Applications/Big.app/Contents/MacOS/big", hours: 25, mem: 300),
            proc(61, "Chrome", path: "/Applications/Chrome.app/Contents/MacOS/chrome", hours: 30, mem: 500),
        ], growing: [50: 1], regular: [61])
        expect(everything.count >= 6, "combined fixture yields several flags")
        expect(zip(everything, everything.dropFirst()).allSatisfy { a, b in
            a.memory > b.memory || (a.memory == b.memory && a.id < b.id)
        }, "flags are sorted by memory descending, ties by id")
    }
}
