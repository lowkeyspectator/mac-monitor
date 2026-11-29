import Foundation

/// Measures what each ScanRule matches. Read-only: it never changes anything on disk.
final class StorageScanner: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "mac-monitor.storage-scanner", qos: .utility)
    // Guarded by `lock`. Each scan() takes the next generation number; a run whose number is no
    // longer current has been superseded. cancel() sets `cancelled` for the run in progress.
    private var generation = 0
    private var cancelled = false
    private var scanning = false

    init() {}

    var isScanning: Bool {
        lock.lock(); defer { lock.unlock() }
        return scanning
    }

    /// Measures the rules one at a time on a utility-priority background queue. `progress` is called
    /// once per rule (including rules that match nothing, with zero items), `done` once at the end
    /// or after cancel(). Both are called on the background queue.
    func scan(_ rules: [ScanRule], progress: @escaping @Sendable (ScanResult) -> Void, done: @escaping @Sendable () -> Void) {
        lock.lock()
        // A new scan supersedes any run still going: its stale check turns true at once.
        generation += 1
        let run = generation
        cancelled = false
        scanning = true
        lock.unlock()

        let now = Date()
        let stale: @Sendable () -> Bool = { self.isStale(run) }
        queue.async {
            for rule in rules {
                if stale() { break }
                let result = StorageScanner.measure(rule, now: now, isCancelled: stale)
                // A result measured while stale may be partial, so it is not reported.
                if stale() { break }
                progress(result)
            }
            self.finish(run)
            done()
        }
    }

    /// Stops the current scan as soon as possible. Safe to call from any thread, and when idle.
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private func isStale(_ run: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled || run != generation
    }

    /// Clears `scanning`, unless a newer scan has already started.
    private func finish(_ run: Int) {
        lock.lock(); defer { lock.unlock() }
        if run == generation { scanning = false }
    }

    /// Every existing path matching a rule pattern. Pattern rules: `Env.expand` first; then "*" matches
    /// any run of characters inside ONE path component (fnmatch-style, also in the middle: "claude-*", "*.jsonl").
    /// Hidden files match "*" too. A pattern with no "*" yields that path if it exists. Results sorted by path.
    static func expand(_ pattern: String) -> [URL] {
        let path = Env.expand(pattern)
        guard path.contains("*") else {
            return FileManager.default.fileExists(atPath: path) ? [URL(fileURLWithPath: path)] : []
        }
        // One component at a time. A literal component extends each candidate; a wildcard component
        // lists its folder, so a missing or unreadable folder simply yields no candidates.
        var candidates = [path.hasPrefix("/") ? "/" : "."]
        for part in path.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            var next: [String] = []
            for base in candidates {
                if part.contains("*") {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
                    for name in names where fnmatch(part, name, 0) == 0 {
                        next.append(join(base, name))
                    }
                } else {
                    next.append(join(base, part))
                }
            }
            candidates = next
        }
        var seen = Set<String>()
        return candidates.sorted()
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private static func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }

    /// Allocated size on disk of a file, or of everything inside a folder. Symlinks are NOT followed
    /// (a symlink counts as its own tiny size). Checks `isCancelled` at least every 256 files and returns
    /// what it has so far when cancelled.
    static func size(of url: URL, isCancelled: () -> Bool) -> UInt64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                      .isSymbolicLinkKey, .isRegularFileKey]
        // A missing path measures 0. A file or a symlink is its own size; only a real folder is walked.
        guard let top = try? url.resourceValues(forKeys: Set(keys + [.isDirectoryKey])) else { return 0 }
        guard top.isDirectory == true, top.isSymbolicLink != true else { return allocated(top) }
        // No skipping options, so hidden files count. Unreadable entries are skipped, not fatal.
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                          options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: UInt64 = 0
        while let entry = walker.nextObject() as? URL {
            if isCancelled() { break }
            if let values = try? entry.resourceValues(forKeys: Set(keys)) {
                total += allocated(values)
            }
        }
        return total
    }

    private static func allocated(_ values: URLResourceValues) -> UInt64 {
        UInt64(max(0, values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0))
    }

    /// One rule, synchronously: expand every path, drop items newer than `olderThanDays` (by content
    /// modification date, compared with `now`), then drop the `keepNewest` most recently modified items,
    /// measure the rest, and sort largest first. `bytes` is the sum.
    static func measure(_ rule: ScanRule, now: Date, isCancelled: () -> Bool) -> ScanResult {
        var seen = Set<String>()
        var found: [URL] = []
        for pattern in rule.paths {
            for url in expand(pattern) where !seen.contains(url.path) {
                seen.insert(url.path)
                found.append(url)
            }
        }

        // An item whose date cannot be read counts as modified at distantPast.
        var dated: [(url: URL, modified: Date)] = found.map { url in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (url, date ?? .distantPast)
        }
        if let days = rule.olderThanDays {
            let cutoff = now.addingTimeInterval(-Double(days) * 86400)
            dated = dated.filter { $0.modified <= cutoff }
        }
        dated.sort { $0.modified > $1.modified }
        dated = Array(dated.dropFirst(max(0, rule.keepNewest)))

        var items: [ScanItem] = []
        for entry in dated {
            if isCancelled() { break }
            let bytes = size(of: entry.url, isCancelled: isCancelled)
            items.append(ScanItem(url: entry.url, bytes: bytes, modified: entry.modified))
        }
        items.sort { a, b in a.bytes != b.bytes ? a.bytes > b.bytes : a.url.path < b.url.path }
        return ScanResult(rule: rule, items: items,
                          bytes: items.reduce(0) { $0 + $1.bytes }, scannedAt: now)
    }
}

/// Counts callbacks from a background scan so a self-test can check them from another thread.
private final class ScanTally: @unchecked Sendable {
    private let lock = NSLock()
    private var progressCount = 0
    private var doneCount = 0

    func progress() { lock.lock(); progressCount += 1; lock.unlock() }
    func finished() { lock.lock(); doneCount += 1; lock.unlock() }
    var counts: (progress: Int, done: Int) {
        lock.lock(); defer { lock.unlock() }
        return (progressCount, doneCount)
    }
}

/// A rule with only the fields the scanner reads; the rest are fixed defaults.
private func scanRule(_ id: String, _ paths: [String], old: Int? = nil, keep: Int = 0) -> ScanRule {
    ScanRule(id: id, title: id, category: .temp, paths: paths, olderThanDays: old,
             keepNewest: keep, risk: .safe, method: .reveal, note: "self-test")
}

/// Writes a file of `bytes` zero bytes, dated `daysOld` days before now.
private func scanFixture(_ url: URL, _ bytes: Int, daysOld: Double = 0) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: bytes).write(to: url)
    let date = Date().addingTimeInterval(-daysOld * 86400)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
}

extension SelfTest {
    /// StorageScanner checks, all inside one unique folder that serves as Env.home and Env.tmp.
    static func scanner() {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("mm-scanner-\(UUID().uuidString)", isDirectory: true)
        let oldHome = Env.home, oldTmp = Env.tmp
        Env.home = base.appendingPathComponent("home", isDirectory: true)
        Env.tmp = base.appendingPathComponent("tmp", isDirectory: true)
        defer { Env.home = oldHome; Env.tmp = oldTmp; try? fm.removeItem(at: base) }
        let home = Env.home
        let now = Date()

        do {
            try scanFixture(home.appendingPathComponent("a/f1.bin"), 100_000)
            try scanFixture(home.appendingPathComponent("a/f2.bin"), 50_000)
            try scanFixture(home.appendingPathComponent("a/.x"), 10)
            try scanFixture(home.appendingPathComponent("a/pre-1/x.jsonl"), 100)
            try scanFixture(home.appendingPathComponent("a/pre-1/y.txt"), 100)
            try scanFixture(home.appendingPathComponent("a/pre-2/z.jsonl"), 100)
            try scanFixture(home.appendingPathComponent("a/other/w.jsonl"), 100)
            try scanFixture(home.appendingPathComponent("a/pre-3"), 100)          // a file, not a folder
            try fm.createDirectory(at: home.appendingPathComponent("empty", isDirectory: true), withIntermediateDirectories: true)
            // s/link points at a 4 MB folder outside s/; it must not be followed.
            try scanFixture(base.appendingPathComponent("outside/big.bin"), 4_000_000)
            try scanFixture(home.appendingPathComponent("s/small.bin"), 100)
            try fm.createSymbolicLink(at: home.appendingPathComponent("s/link"),
                                      withDestinationURL: base.appendingPathComponent("outside", isDirectory: true))
            try scanFixture(home.appendingPathComponent("m/old1"), 10_000, daysOld: 100)
            try scanFixture(home.appendingPathComponent("m/old2"), 20_000, daysOld: 100)
            try scanFixture(home.appendingPathComponent("m/new"), 10_000)
            try scanFixture(home.appendingPathComponent("k/ka"), 1_000, daysOld: 1)
            try scanFixture(home.appendingPathComponent("k/kb"), 1_000, daysOld: 5)
            try scanFixture(home.appendingPathComponent("k/kc"), 1_000, daysOld: 10)
            try scanFixture(home.appendingPathComponent("l/l1"), 1_000)
            try scanFixture(home.appendingPathComponent("l/l2"), 50_000)
            try scanFixture(home.appendingPathComponent("l/l3"), 20_000)
            try scanFixture(Env.tmp.appendingPathComponent("x"), 10)
        } catch {
            expect(false, "scanner fixtures could not be created: \(error)")
            return
        }

        // size()
        let aURL = home.appendingPathComponent("a", isDirectory: true)
        let sizeA = StorageScanner.size(of: aURL, isCancelled: { false })
        expect(sizeA > 0 && sizeA >= 150_000, "size of a folder is at least the sum of its files")
        expect(StorageScanner.size(of: home.appendingPathComponent("a/f1.bin"), isCancelled: { false }) >= 100_000,
               "size of a single file is at least its length")
        expect(StorageScanner.size(of: home.appendingPathComponent("empty", isDirectory: true), isCancelled: { false }) == 0,
               "an empty folder measures 0")
        expect(StorageScanner.size(of: home.appendingPathComponent("missing"), isCancelled: { false }) == 0,
               "a missing path measures 0")
        let sizeS = StorageScanner.size(of: home.appendingPathComponent("s", isDirectory: true), isCancelled: { false })
        expect(sizeS > 0 && sizeS < 1_000_000, "a symlink to a folder outside is not followed")
        expect(StorageScanner.size(of: aURL, isCancelled: { true }) <= sizeA, "a cancelled size returns without crashing")

        // expand()
        let aNames = StorageScanner.expand("~/a/*").map { $0.lastPathComponent }
        expect(aNames.contains(".x") && aNames.contains("f1.bin") && aNames.contains("pre-1"),
               "expand(~/a/*) lists children including hidden files")
        let jsonl = StorageScanner.expand("~/a/pre-*/*.jsonl").map { $0.path.replacingOccurrences(of: home.path + "/", with: "") }
        expect(jsonl == ["a/pre-1/x.jsonl", "a/pre-2/z.jsonl"],
               "expand(pre-*/*.jsonl) matches only the right files across two folders")
        expect(StorageScanner.expand("~/a/f1.bin").map { $0.lastPathComponent } == ["f1.bin"],
               "expand of an existing plain path returns it")
        expect(StorageScanner.expand("~/a/none.bin").isEmpty, "expand of a missing plain path is empty")
        expect(StorageScanner.expand("~/nope/*/x").isEmpty, "expand through a missing folder is empty")
        let tmpMatches = StorageScanner.expand("/private/tmp/x")
        expect(tmpMatches.count == 1 && tmpMatches[0].path == Env.tmp.path + "/x",
               "/private/tmp paths resolve under Env.tmp")

        // measure()
        let oldRes = StorageScanner.measure(scanRule("test.old", ["~/m/*"], old: 30), now: now, isCancelled: { false })
        expect(Set(oldRes.items.map { $0.url.lastPathComponent }) == ["old1", "old2"],
               "olderThanDays keeps only items not modified recently")
        let keepRes = StorageScanner.measure(scanRule("test.keep", ["~/k/*"], keep: 1), now: now, isCancelled: { false })
        expect(Set(keepRes.items.map { $0.url.lastPathComponent }) == ["kb", "kc"],
               "keepNewest: 1 leaves out exactly the newest item")
        let big = StorageScanner.measure(scanRule("test.big", ["~/l/*"]), now: now, isCancelled: { false })
        expect(big.items.count == 3, "measure returns every match")
        expect(big.items.first?.url.lastPathComponent == "l2", "items come back largest first")
        expect(zip(big.items, big.items.dropFirst()).allSatisfy { pair in pair.0.bytes >= pair.1.bytes },
               "items are sorted by size")
        expect(big.bytes == big.items.reduce(0) { $0 + $1.bytes }, "bytes is the sum of the items")
        expect(big.scannedAt == now, "the result is stamped with the scan time")
        let none = StorageScanner.measure(scanRule("test.none", ["~/nothing/*"]), now: now, isCancelled: { false })
        expect(none.items.isEmpty && none.bytes == 0, "a rule that matches nothing has no items")
        let cancelled = StorageScanner.measure(scanRule("test.cancel", ["~/l/*"]), now: now, isCancelled: { true })
        expect(cancelled.rule.id == "test.cancel", "a cancelled measure returns a result without crashing")

        // scan()
        let rules = [scanRule("test.a", ["~/a/*"]), scanRule("test.none", ["~/nothing/*"]), scanRule("test.l", ["~/l/*"])]
        let idle = StorageScanner()
        idle.cancel()
        expect(!idle.isScanning, "an idle scanner is not scanning, even after cancel()")

        let tally = ScanTally()
        let sem = DispatchSemaphore(value: 0)
        let scanner = StorageScanner()
        scanner.scan(rules, progress: { _ in tally.progress() }, done: { tally.finished(); sem.signal() })
        let finished = sem.wait(timeout: .now() + 10) == .success
        Thread.sleep(forTimeInterval: 0.2)          // a second done() call would show up here
        expect(finished, "scan() finishes within 10 seconds")
        expect(tally.counts.progress == 3, "scan() reports each of three rules once")
        expect(tally.counts.done == 1, "scan() calls done exactly once")
        expect(!scanner.isScanning, "scanner is idle after done")

        let emptyTally = ScanTally()
        let emptySem = DispatchSemaphore(value: 0)
        StorageScanner().scan([], progress: { _ in emptyTally.progress() }, done: { emptyTally.finished(); emptySem.signal() })
        let emptyFinished = emptySem.wait(timeout: .now() + 10) == .success
        expect(emptyFinished && emptyTally.counts.progress == 0 && emptyTally.counts.done == 1,
               "scan() of no rules calls done only")

        // A second scan() supersedes a running one: both finish, each calling done once.
        let supersededSem = DispatchSemaphore(value: 0), latestSem = DispatchSemaphore(value: 0)
        let superseded = ScanTally(), latest = ScanTally()
        let twice = StorageScanner()
        twice.scan(rules, progress: { _ in superseded.progress() }, done: { superseded.finished(); supersededSem.signal() })
        twice.scan(rules, progress: { _ in latest.progress() }, done: { latest.finished(); latestSem.signal() })
        let latestDone = latestSem.wait(timeout: .now() + 10) == .success
        let supersededDone = supersededSem.wait(timeout: .now() + 10) == .success
        Thread.sleep(forTimeInterval: 0.2)
        expect(latestDone && supersededDone, "a superseded scan still finishes")
        expect(latest.counts.progress == 3 && latest.counts.done == 1, "the newest scan reports all rules and done once")
        expect(superseded.counts.done == 1, "the superseded scan calls done once")

        // Cancelling a running scan still ends it with one done() call.
        let cancelSem = DispatchSemaphore(value: 0)
        let cancelTally = ScanTally()
        let stopper = StorageScanner()
        stopper.scan(rules, progress: { _ in cancelTally.progress() }, done: { cancelTally.finished(); cancelSem.signal() })
        stopper.cancel()
        let stopped = cancelSem.wait(timeout: .now() + 10) == .success
        Thread.sleep(forTimeInterval: 0.2)
        expect(stopped && cancelTally.counts.done == 1, "a cancelled scan calls done once")
        expect(!stopper.isScanning, "a cancelled scan leaves the scanner idle")
    }
}
