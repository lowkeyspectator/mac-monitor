import Foundation

/// `MacMonitor --json`: everything the app knows right now as one JSON object, for scripts and agents.
/// Numbers stay numbers, byte counts are integers, fractions are 0…1, and non-finite doubles become 0
/// so the output always parses.
@MainActor
enum JSONDump {
    static let schemaVersion = 1

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func object(monitor m: Monitor, watch: ProcessWatch, cleanup: CleanupModel) -> [String: Any] {
        let mem = m.memory
        return [
            "schema": schemaVersion,
            "generatedAt": isoFormatter.string(from: Date()),
            "cpu": [
                "total": num(m.cpuTotal),
                "user": num(m.cpuUser),
                "system": num(m.cpuSystem),
                "perCore": m.perCore.map(num),
                "name": m.cpuName,
                "top": rows(m.topCPU),
            ] as [String: Any],
            "gpu": [
                "utilization": num(m.gpuUtil),
                "top": rows(m.topGPU),
            ] as [String: Any],
            "memory": [
                "total": int(mem.total),
                "used": int(mem.used),
                "app": int(mem.app),
                "wired": int(mem.wired),
                "compressed": int(mem.compressed),
                "cached": int(mem.cached),
                "free": int(mem.free),
                "swapUsed": int(mem.swapUsed),
                "pressure": mem.pressure,
                "fraction": num(mem.fraction),
                "top": rows(m.topMemory),
            ] as [String: Any],
            "storage": [
                "readRate": num(m.diskReadRate),
                "writeRate": num(m.diskWriteRate),
                "volumes": m.volumes.map { v in
                    ["name": v.name, "path": v.path, "total": int(v.total), "available": int(v.available)] as [String: Any]
                },
                "top": rows(m.topDisk),
            ] as [String: Any],
            "network": [
                "interface": m.network.interface,
                "localIP": m.network.localIP,
                "downRate": num(m.network.downRate),
                "upRate": num(m.network.upRate),
                "totalDown": int(m.network.totalDown),
                "totalUp": int(m.network.totalUp),
                "top": rows(m.topNetwork),
            ] as [String: Any],
            "battery": batteryObject(m.battery),
            "watch": [
                "flags": watch.flags.map { f in
                    [
                        "kind": f.kind.rawValue,
                        "title": f.title,
                        "detail": f.detail,
                        "pids": f.pids.map { Int($0) },
                        "memory": int(f.memory),
                        "action": actionName(f.action),
                    ] as [String: Any]
                },
                "ports": watch.ports.map { p in
                    ["pid": Int(p.pid), "name": p.name, "port": p.port, "address": p.address] as [String: Any]
                },
                "agents": watch.agents.map { a in
                    ["tool": a.tool, "count": a.count, "memory": int(a.memory), "oldestAge": num(a.oldestAge)] as [String: Any]
                },
                "flaggedMemory": int(watch.flaggedMemory),
            ] as [String: Any],
            "cleanup": cleanupObject(cleanup),
        ]
    }

    /// Pretty-printed with sorted keys; "{}" if encoding fails.
    static func string(monitor: Monitor, watch: ProcessWatch, cleanup: CleanupModel) -> String {
        let obj = object(monitor: monitor, watch: watch, cleanup: cleanup)
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: - Sections

    private static func batteryObject(_ b: BatteryInfo) -> [String: Any] {
        var out: [String: Any] = ["present": b.present, "level": num(b.level), "charging": b.charging, "onAC": b.onAC]
        if let cycles = b.cycleCount { out["cycleCount"] = cycles }
        return out
    }

    private static func cleanupObject(_ c: CleanupModel) -> [String: Any] {
        let lastScan: Any = c.lastScan.map { isoFormatter.string(from: $0) as Any } ?? NSNull()
        let results: [[String: Any]] = c.results.filter { $0.bytes > 0 }.map { r in
            let tool: Any = r.rule.tool.map { $0 as Any } ?? NSNull()
            return [
                "id": r.id,
                "title": r.rule.title,
                "category": r.rule.category.rawValue,
                "tool": tool,
                "risk": riskName(r.rule.risk),
                "method": methodName(r.rule.method),
                "bytes": int(r.bytes),
                "items": r.items.count,
            ] as [String: Any]
        }
        return [
            "reclaimable": int(c.reclaimable),
            "totalFound": int(c.totalFound),
            "lastScan": lastScan,
            "scanning": c.scanning,
            "results": results,
            "log": c.log.count,
        ]
    }

    /// Each process row for the "top" lists.
    private static func rows(_ list: [UsageRow]) -> [[String: Any]] {
        list.map { r in
            ["pid": Int(r.pid), "name": r.name, "value": num(r.value), "text": r.text] as [String: Any]
        }
    }

    private static func actionName(_ a: WatchAction) -> String {
        switch a {
        case .quitApp: "quit"
        case .terminate: "end"
        case .shutdownSimulators: "shutdownSimulators"
        case .none: "none"
        }
    }

    private static func riskName(_ r: Risk) -> String {
        switch r {
        case .safe: "safe"
        case .review: "review"
        case .userData: "userData"
        }
    }

    private static func methodName(_ m: CleanMethod) -> String {
        switch m {
        case .trash: "trash"
        case .command: "command"
        case .reveal: "reveal"
        }
    }

    // MARK: - Value helpers

    /// JSON has no NaN or infinity: such values become 0.
    private static func num(_ v: Double) -> Double { v.isFinite ? v : 0 }

    /// Byte counts as JSON integers; clamps the (unreachable in practice) values above Int.max.
    private static func int(_ v: UInt64) -> Int { Int(clamping: v) }
}

// MARK: - Self-test

extension SelfTest {
    /// `json`: the `--json` object from made-up Process Watch data, parsed back and checked.
    static func json() {
        MainActor.assumeIsolated {
            let m = Monitor()
            let watch = ProcessWatch.shared
            let cleanup = CleanupModel.shared
            defer { watch.reset() }
            let me = getuid()
            let long = ProcessDetail(pid: 4242, ppid: 1, uid: me, name: "X",
                                     path: "/Applications/X.app/Contents/MacOS/X", hasTTY: false,
                                     age: 30 * 3600, cpuTime: 120, memory: 500 * 1_048_576)
            let quiet = ProcessDetail(pid: 4243, ppid: 1, uid: me, name: "sleep", path: "/bin/sleep",
                                      hasTTY: false, age: 60, cpuTime: 0, memory: 1_048_576)
            let port = PortEntry(pid: 4242, name: "X", port: 8080, address: "127.0.0.1")
            watch.ingest([long, quiet], ports: [port])

            let obj = JSONDump.object(monitor: m, watch: watch, cleanup: cleanup)
            expect(JSONSerialization.isValidJSONObject(obj), "object() is valid JSON")
            expect(finiteTree(obj), "no NaN or infinite value in the object tree")

            let text = JSONDump.string(monitor: m, watch: watch, cleanup: cleanup)
            guard let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                expect(false, "string() parses back into a dictionary")
                return
            }
            let topKeys: Set<String> = ["schema", "generatedAt", "cpu", "gpu", "memory", "storage",
                                        "network", "battery", "watch", "cleanup"]
            expect(Set(parsed.keys) == topKeys, "top-level keys are exactly the ten documented ones")
            expect(parsed["schema"] as? Int == 1, "schema is 1")
            expect(parsed["generatedAt"] is String, "generatedAt is a string")

            let cpu = parsed["cpu"] as? [String: Any]
            let cpuTotal = cpu?["total"] as? Double ?? -1
            expect(cpuTotal >= 0 && cpuTotal <= 1, "cpu.total is a fraction between 0 and 1")
            expect(cpu?["perCore"] is [Any], "cpu.perCore is an array")

            let mem = parsed["memory"] as? [String: Any]
            expect(mem?["total"] as? Int == Int(ProcessInfo.processInfo.physicalMemory),
                   "memory.total equals physical memory")

            let w = parsed["watch"] as? [String: Any]
            let flags = w?["flags"] as? [[String: Any]] ?? []
            let longFlag = flags.first { $0["kind"] as? String == "longRunning" }
            expect(longFlag != nil, "watch.flags contains a longRunning flag")
            let action = longFlag?["action"] as? String
            expect(action == "none" || action == "quit", "longRunning flag action is none or quit")
            let ports = w?["ports"] as? [[String: Any]] ?? []
            expect(ports.contains { $0["port"] as? Int == 8080 && $0["pid"] as? Int == 4242 },
                   "watch.ports has the made-up port with an integer port")
            expect(w?["agents"] is [Any], "watch.agents is an array")

            let c = parsed["cleanup"] as? [String: Any]
            expect(c?["results"] is [Any], "cleanup.results is an array")
            expect(c?["lastScan"] is String || c?["lastScan"] is NSNull, "cleanup.lastScan is a string or null")

            let s = text
            if let b = s.range(of: "\"battery\""), let cp = s.range(of: "\"cpu\""), let wt = s.range(of: "\"watch\"") {
                expect(b.lowerBound < cp.lowerBound && cp.lowerBound < wt.lowerBound,
                       "pretty output has sorted keys (battery, cpu, watch)")
            } else {
                expect(false, "pretty output contains battery, cpu and watch keys")
            }

            let t0 = Date()
            for _ in 0..<200 { _ = JSONDump.string(monitor: m, watch: watch, cleanup: cleanup) }
            expect(Date().timeIntervalSince(t0) < 2, "200 calls to string() take under 2 seconds")

            // Edge case: nothing flagged, no ports, no agents still gives a valid object.
            watch.reset()
            let empty = JSONDump.object(monitor: m, watch: watch, cleanup: cleanup)
            expect(JSONSerialization.isValidJSONObject(empty), "empty watch state still gives valid JSON")
            expect((empty["watch"] as? [String: Any])?["flags"] as? [Any] != nil, "empty watch has a flags array")
        }
    }

    /// True when no Double or Float in the tree is NaN or infinite.
    private static func finiteTree(_ v: Any) -> Bool {
        if let d = v as? Double { return d.isFinite }
        if let f = v as? Float { return f.isFinite }
        if let a = v as? [Any] { return a.allSatisfy { finiteTree($0) } }
        if let d = v as? [String: Any] { return d.values.allSatisfy { finiteTree($0) } }
        return true
    }
}
