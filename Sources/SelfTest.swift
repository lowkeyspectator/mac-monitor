import Foundation

/// Developer aid: `MacMonitor --selftest [name]` runs the built-in checks for the parsers and
/// rules (there is no separate test target), prints one line per check and exits non-zero if
/// any failed. Each area adds its checks in an `extension SelfTest` in its own file.
enum SelfTest {
    nonisolated(unsafe) private static var failures = 0
    nonisolated(unsafe) private static var checks = 0

    static var failureCount: Int { failures }
    static var checkCount: Int { checks }

    /// Records one check. Prints only failures, so a passing run stays short.
    static func expect(_ condition: Bool, _ what: String) {
        checks += 1
        if !condition { failures += 1; print("  FAIL: \(what)") }
    }

    private static var cases: [(String, () -> Void)] {
        var c: [(String, () -> Void)] = [("contracts", contracts), ("inspector", inspector), ("rules", rules),
                                         ("ports", ports), ("trend", trend), ("actions", actions)]
        c.append(("catalog", catalog))
        c.append(("scanner", scanner))
        c.append(("aitools", aitools))
        c.append(("downloads", downloads))
        c.append(("store", store))
        c.append(("guard", pathGuard))
        c.append(("agents", agents))
        c.append(("history", history))
        c.append(("cleaner", cleaner))
        c.append(("json", json))
        return c
    }

    /// Called at launch; runs and exits if `--selftest` was passed.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest") else { return }
        let only = i + 1 < args.count ? args[i + 1] : nil
        let selected = cases.filter { only == nil || $0.0 == only }
        if selected.isEmpty { print("no self-test named \(only ?? "")"); exit(2) }
        for (name, run) in selected {
            let before = failures
            run()
            print("\(failures == before ? "ok  " : "FAIL") \(name)")
        }
        print("\(checks) checks, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func contracts() {
        expect(fmtAge(30) == "1m", "fmtAge rounds under a minute up to 1m")
        expect(fmtAge(45 * 60) == "45m", "fmtAge minutes")
        expect(fmtAge(3 * 3600 + 12 * 60) == "3h 12m", "fmtAge hours")
        expect(fmtAge(86400 + 20 * 3600 + 59) == "1d 20h", "fmtAge days")
    }
}
