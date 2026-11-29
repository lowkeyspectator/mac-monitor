import Foundation

/// Carries out a cleanup for one scan result. Never deletes: files go to the Trash, or the owning
/// tool's own cleanup command runs. Every path is checked with PathGuard at the moment it is removed.
/// This is the only code in the app that removes anything, so when in doubt an item is skipped and reported.
enum Cleaner {
    /// Where each allowed tool may live. A tool not listed here can never be run.
    static let toolPaths: [String: [String]] = [
        "brew": ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
        "xcrun": ["/usr/bin/xcrun"],
        "npm": ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"],
        "pnpm": ["/opt/homebrew/bin/pnpm", "/usr/local/bin/pnpm"],
        "docker": ["/usr/local/bin/docker", "/opt/homebrew/bin/docker"],
    ]

    /// The first existing, executable path for an allowed tool; nil if the tool is not allowed or not installed.
    static func resolve(tool: String) -> String? {
        // A name with a slash would bypass the table, so it is never resolved.
        guard !tool.contains("/"), let paths = toolPaths[tool] else { return nil }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ result: ScanResult, dryRun: Bool, exclusions: [String]) -> CleanOutcome {
        switch result.rule.method {
        case .reveal:
            return CleanOutcome()
        case .trash:
            return trash(result, dryRun: dryRun, exclusions: exclusions)
        case .command(let tool, let args):
            return runCommand(tool: tool, args: args, result, dryRun: dryRun)
        }
    }

    private static func trash(_ result: ScanResult, dryRun: Bool, exclusions: [String]) -> CleanOutcome {
        var outcome = CleanOutcome()
        let rule = result.rule
        for item in result.items {
            let path = item.url.path
            // Asked again for every item, at the moment it would be removed.
            guard PathGuard.allowed(item.url, for: rule, exclusions: exclusions) else {
                outcome.refused.append(path)
                continue
            }
            if dryRun {
                outcome.freed += item.bytes
                outcome.removed.append(TrashedItem(original: path, trashed: ""))
                continue
            }
            var resulting: NSURL?
            do {
                try FileManager.default.trashItem(at: item.url, resultingItemURL: &resulting)
                outcome.freed += item.bytes
                outcome.removed.append(TrashedItem(original: path, trashed: resulting?.path ?? ""))
            } catch {
                // A failed move is reported and left alone. Deleting instead would be irreversible.
                outcome.failed.append(path)
            }
        }
        if !dryRun && !outcome.removed.isEmpty {
            outcome.log = CleanupLogEntry(id: UUID(), at: Date(), ruleID: rule.id, title: rule.title,
                                          bytes: outcome.freed, items: outcome.removed, command: nil)
        }
        return outcome
    }

    private static func runCommand(tool: String, args: [String], _ result: ScanResult, dryRun: Bool) -> CleanOutcome {
        var outcome = CleanOutcome()
        guard let path = resolve(tool: tool) else {
            outcome.failed = [tool]
            return outcome
        }
        let command = ([path] + args).joined(separator: " ")
        outcome.command = command
        if dryRun {
            outcome.freed = result.bytes
            return outcome
        }
        let before = measure(result.rule)
        guard Shell.run(path, args) == 0 else {
            outcome.failed = [command]
            return outcome
        }
        let after = measure(result.rule)
        // Test mode runs nothing, so the sizes cannot differ. The scan's figure lets tests see a number.
        outcome.freed = Env.isTest ? result.bytes : (before > after ? before - after : 0)
        outcome.log = CleanupLogEntry(id: UUID(), at: Date(), ruleID: result.rule.id, title: result.rule.title,
                                      bytes: outcome.freed, items: [], command: command)
        return outcome
    }

    /// Total size of everything the rule's patterns match right now.
    private static func measure(_ rule: ScanRule) -> UInt64 {
        var total: UInt64 = 0
        for pattern in rule.paths {
            for url in StorageScanner.expand(pattern) {
                total += StorageScanner.size(of: url, isCancelled: { false })
            }
        }
        return total
    }
}

extension SelfTest {
    /// Cleaner checks. Everything happens in one unique folder that serves as Env.home and Env.tmp.
    /// Trash moves are real, so the test removes its own Trash copies again at the end.
    static func cleaner() {
        Shell.resetRecorded()
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("mm-cleaner-\(UUID().uuidString)", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        let oldHome = Env.home, oldTmp = Env.tmp
        Env.home = home
        Env.tmp = base.appendingPathComponent("tmp", isDirectory: true)
        var trashCopies: [String] = []
        defer {
            // Only copies this test made: inside a Trash folder and named with the test prefix.
            for path in trashCopies where path.contains("/.Trash/")
                && URL(fileURLWithPath: path).lastPathComponent.hasPrefix("mm-selftest-") {
                try? fm.removeItem(atPath: path)
            }
            Env.home = oldHome
            Env.tmp = oldTmp
            try? fm.removeItem(at: base)
        }

        func fresh() -> String { "mm-selftest-\(UUID().uuidString).bin" }
        func make(_ rel: String) -> URL {
            let url = home.appendingPathComponent(rel)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = fm.createFile(atPath: url.path, contents: Data("x".utf8))
            return url
        }
        func googleFile() -> URL { make("Library/Caches/Google/" + fresh()) }
        func item(_ url: URL, _ bytes: UInt64) -> ScanItem { ScanItem(url: url, bytes: bytes, modified: Date()) }
        func rule(_ id: String, _ paths: [String], _ method: CleanMethod = .trash, risk: Risk = .safe) -> ScanRule {
            ScanRule(id: id, title: "Test \(id)", category: .appCaches, paths: paths, risk: risk,
                     method: method, note: "self-test")
        }
        func scanResult(_ r: ScanRule, _ items: [ScanItem], bytes: UInt64? = nil) -> ScanResult {
            ScanResult(rule: r, items: items, bytes: bytes ?? items.reduce(0) { $0 + $1.bytes }, scannedAt: Date())
        }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

        let googleRule = rule("test.cleaner.google", ["~/Library/Caches/Google/*"])

        // resolve()
        expect(Cleaner.resolve(tool: "xcrun") == "/usr/bin/xcrun", "resolve finds xcrun at /usr/bin/xcrun")
        expect(Cleaner.resolve(tool: "rm") == nil, "resolve refuses rm, which is not in the table")
        expect(Cleaner.resolve(tool: "/bin/rm") == nil, "resolve refuses a path")
        expect(Cleaner.resolve(tool: "") == nil, "resolve refuses an empty name")

        // Trash: dry run moves nothing.
        let a = googleFile(), b = googleFile()
        let dry = Cleaner.run(scanResult(googleRule, [item(a, 1111), item(b, 2222)]), dryRun: true, exclusions: [])
        expect(exists(a) && exists(b), "dry run moves nothing")
        expect(dry.freed == 3333, "dry run frees the sum of the item bytes")
        expect(dry.removed.map(\.original) == [a.path, b.path], "dry run lists both items in order")
        expect(dry.removed.allSatisfy { $0.trashed.isEmpty }, "dry run leaves trashed paths empty")
        expect(dry.log == nil && dry.refused.isEmpty && dry.failed.isEmpty, "dry run writes no log and reports no problems")

        // Trash: real run.
        let real = Cleaner.run(scanResult(googleRule, [item(a, 1111), item(b, 2222)]), dryRun: false, exclusions: [])
        trashCopies += real.removed.map(\.trashed)
        expect(!exists(a) && !exists(b), "real run takes both originals away")
        expect(real.removed.count == 2 && real.removed.allSatisfy { !$0.trashed.isEmpty && exists(URL(fileURLWithPath: $0.trashed)) },
               "each removed item exists at its trashed path")
        expect(real.freed == 3333, "real run frees the sum")
        expect(real.log?.ruleID == googleRule.id && real.log?.items.count == 2 && real.log?.bytes == 3333,
               "real run logs the rule and its two items")
        expect(real.failed.isEmpty && real.refused.isEmpty, "real run reports no problems")

        // Trash: items PathGuard refuses, beside an allowed one.
        let settings = make("Library/Caches/Google/settings.json")
        let deep = make("Library/Caches/Google/Sub/" + fresh())
        let keep = googleFile()
        let missing = home.appendingPathComponent("Library/Caches/Google/" + fresh())
        let dotdot = home.appendingPathComponent("Library/Caches/Google/../Google/" + fresh())
        let mixed = Cleaner.run(scanResult(googleRule, [item(settings, 1), item(deep, 2), item(missing, 3),
                                                        item(dotdot, 4), item(keep, 5)]),
                                dryRun: false, exclusions: [])
        trashCopies += mixed.removed.map(\.trashed)
        expect(exists(settings) && exists(deep), "refused items stay on disk")
        expect(mixed.refused.contains(settings.path), "settings.json is refused by name")
        expect(mixed.refused.contains(deep.path), "a path one level deeper than the pattern is refused")
        expect(mixed.refused.contains(dotdot.path), "a path containing .. is refused")
        expect(mixed.refused.contains(missing.path) || mixed.failed.contains(missing.path),
               "a missing item is reported, not a crash")
        expect(!exists(keep) && mixed.removed.map(\.original) == [keep.path],
               "the allowed item beside the refused ones is still cleaned")

        // Trash: an excluded folder.
        _ = make("Library/Caches/Google/Excluded/" + fresh())
        let excludedFolder = home.appendingPathComponent("Library/Caches/Google/Excluded", isDirectory: true)
        let excl = Cleaner.run(scanResult(googleRule, [item(excludedFolder, 7)]), dryRun: false,
                               exclusions: ["~/Library/Caches/Google/Excluded"])
        expect(excl.refused.contains(excludedFolder.path) && exists(excludedFolder),
               "an excluded folder is refused and kept")

        // Trash: your-data rules follow the same path; a dry run only counts.
        let personal = googleFile()
        let personalRule = rule("test.cleaner.personal", ["~/Library/Caches/Google/*"], risk: .userData)
        let personalDry = Cleaner.run(scanResult(personalRule, [item(personal, 64)]), dryRun: true, exclusions: [])
        expect(exists(personal) && personalDry.freed == 64, "a your-data rule dry run only counts its bytes")

        // Reveal changes nothing.
        let shown = googleFile()
        let reveal = Cleaner.run(scanResult(rule("test.cleaner.reveal", ["~/Library/Caches/Google/*"], .reveal),
                                             [item(shown, 9)]), dryRun: false, exclusions: [])
        expect(exists(shown) && reveal.freed == 0 && reveal.log == nil && reveal.removed.isEmpty,
               "reveal changes nothing and returns freed 0")

        // Command: the xcrun simctl command runs once, non-dry.
        let simctl = rule("test.cleaner.simctl", ["~/Library/Developer/CoreSimulator/Devices"],
                          .command(tool: "xcrun", args: ["simctl", "delete", "unavailable"]))
        let beforeRun = Shell.recorded
        let ran = Cleaner.run(scanResult(simctl, []), dryRun: false, exclusions: [])
        expect(Shell.recorded == beforeRun + [["/usr/bin/xcrun", "simctl", "delete", "unavailable"]],
               "the xcrun command is recorded exactly once")
        expect(ran.command == "/usr/bin/xcrun simctl delete unavailable", "outcome names the joined command")
        expect(ran.log != nil && ran.log?.command == ran.command && ran.removed.isEmpty,
               "a command run is logged with its command and no removed items")

        // Command: dry run records nothing and reports the scan's figure.
        let beforeDry = Shell.recorded
        let simDry = Cleaner.run(scanResult(simctl, [], bytes: 5000), dryRun: true, exclusions: [])
        expect(Shell.recorded == beforeDry, "a dry command run records nothing")
        expect(simDry.log == nil && simDry.freed == 5000, "a dry command run frees the scan's figure and logs nothing")

        // Command: a tool not on the allowlist never runs.
        let beforeRm = Shell.recorded
        let rmRule = rule("test.cleaner.rm", ["~/Library/Caches/Google/*"], .command(tool: "rm", args: ["--version"]))
        let rmOut = Cleaner.run(scanResult(rmRule, []), dryRun: false, exclusions: [])
        expect(Shell.recorded == beforeRm, "a tool outside the allowlist records nothing")
        expect(rmOut.failed == ["rm"] && rmOut.log == nil, "rm is reported as failed and logged nowhere")

        // Edge: an empty result cleans nothing.
        let none = Cleaner.run(scanResult(googleRule, []), dryRun: false, exclusions: [])
        expect(none.freed == 0 && none.removed.isEmpty && none.log == nil, "an empty result cleans nothing")

        // Stress: 300 files in one run.
        var stress: [ScanItem] = []
        var stressURLs: [URL] = []
        var stressBytes: UInt64 = 0
        for i in 0..<300 {
            let url = googleFile()
            let bytes = UInt64(i + 1)
            stress.append(item(url, bytes))
            stressURLs.append(url)
            stressBytes += bytes
        }
        let big = Cleaner.run(scanResult(googleRule, stress), dryRun: false, exclusions: [])
        trashCopies += big.removed.map(\.trashed)
        expect(big.removed.count == 300 && big.freed == stressBytes, "300 files are all trashed, with the sum of their bytes")
        expect(stressURLs.allSatisfy { !exists($0) }, "none of the 300 originals is left behind")
        expect(big.log?.items.count == 300, "the log lists all 300 items")
    }
}
