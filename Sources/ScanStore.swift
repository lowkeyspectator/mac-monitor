import Foundation

/// Keeps the last scan totals and the cleanup log on disk, as JSON in `Env.support`.
/// Both files are a cache: anything missing, empty or corrupt loads as an empty array, and a
/// failed save is ignored, so the app never stops because of them.
enum ScanStore {
    static let maxLogEntries = 200

    /// One lock for every disk call. appendLog is a read-modify-write, so two callers must not interleave.
    private static let lock = NSLock()

    /// Read at each call, because tests point `Env.support` at a temporary folder.
    private static func fileURL(_ name: String) -> URL {
        Env.support.appendingPathComponent(name)
    }

    private static func read<T: Decodable>(_ type: T.Type, _ name: String) -> [T] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL(name)),
              let items = try? decoder.decode([T].self, from: data) else { return [] }
        return items
    }

    private static func write<T: Encodable>(_ items: [T], _ name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: Env.support, withIntermediateDirectories: true)
            try encoder.encode(items).write(to: fileURL(name), options: .atomic)
        } catch {
            // Not fatal: the next scan simply shows no previous totals.
        }
    }

    static func saveScan(_ scans: [CachedScan]) {
        lock.lock(); defer { lock.unlock() }
        write(scans, "scan.json")
    }

    static func loadScan() -> [CachedScan] {
        lock.lock(); defer { lock.unlock() }
        return read(CachedScan.self, "scan.json")
    }

    /// Adds one entry (newest first) and trims to maxLogEntries.
    static func appendLog(_ entry: CleanupLogEntry) {
        lock.lock(); defer { lock.unlock() }
        var entries = read(CleanupLogEntry.self, "cleanup-log.json")
        entries.insert(entry, at: 0)
        if entries.count > maxLogEntries { entries.removeLast(entries.count - maxLogEntries) }
        write(entries, "cleanup-log.json")
    }

    static func loadLog() -> [CleanupLogEntry] {
        lock.lock(); defer { lock.unlock() }
        return read(CleanupLogEntry.self, "cleanup-log.json")
    }

    /// Replaces the whole log (used when an entry is put back).
    static func saveLog(_ entries: [CleanupLogEntry]) {
        lock.lock(); defer { lock.unlock() }
        write(entries, "cleanup-log.json")
    }

    /// Turns fresh scan results into the small records kept between launches. Pure, so no lock.
    static func cached(from results: [ScanResult]) -> [CachedScan] {
        results.map {
            CachedScan(ruleID: $0.rule.id, bytes: $0.bytes, itemCount: $0.items.count, scannedAt: $0.scannedAt)
        }
    }
}

extension SelfTest {
    static func store() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mm-store-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let oldSupport = Env.support
        Env.support = root.appendingPathComponent("support", isDirectory: true)
        defer {
            Env.support = oldSupport
            try? fm.removeItem(at: root)
        }

        // iso8601 keeps whole seconds only, so the test dates have none.
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        func scan(_ id: String, _ bytes: UInt64) -> CachedScan {
            CachedScan(ruleID: id, bytes: bytes, itemCount: 3, scannedAt: t0)
        }
        func entry(_ id: String, _ n: Int) -> CleanupLogEntry {
            CleanupLogEntry(id: UUID(), at: t0.addingTimeInterval(Double(n)), ruleID: id, title: "Rule \(id)",
                            bytes: UInt64(n), items: [TrashedItem(original: "/a/\(n)", trashed: "/t/\(n)")],
                            command: n % 2 == 0 ? "brew cleanup" : nil)
        }

        // Nothing saved yet.
        expect(ScanStore.loadScan().isEmpty, "loadScan is [] before anything is saved")
        expect(ScanStore.loadLog().isEmpty, "loadLog is [] before anything is saved")

        // Scan round trip.
        let scans = [scan("brew.cache", 10), scan("xcode.derived", 20_000_000_000)]
        ScanStore.saveScan(scans)
        expect(ScanStore.loadScan() == scans, "saveScan then loadScan round-trips exactly")
        ScanStore.saveScan([])
        expect(ScanStore.loadScan().isEmpty, "saveScan([]) then loadScan is []")

        // Log: appendLog puts the newest first; saveLog replaces everything.
        let first = entry("r-first", 1), second = entry("r-second", 2)
        ScanStore.appendLog(first)
        ScanStore.appendLog(second)
        expect(ScanStore.loadLog() == [second, first], "appendLog puts the newest entry first")
        ScanStore.saveLog([first])
        expect(ScanStore.loadLog() == [first], "saveLog replaces the whole log")
        ScanStore.saveLog([])
        expect(ScanStore.loadLog().isEmpty, "saveLog([]) then loadLog is []")

        // Trimming: 205 appends keep the newest 200 and drop the 5 oldest.
        for i in 0..<205 { ScanStore.appendLog(entry("r\(i)", i)) }
        let trimmed = ScanStore.loadLog()
        expect(trimmed.count == ScanStore.maxLogEntries, "205 appends leave exactly maxLogEntries entries")
        expect(trimmed.first?.ruleID == "r204", "after trimming the newest entry is first")
        expect(trimmed.last?.ruleID == "r5", "after trimming the oldest kept entry is r5")
        expect(!trimmed.contains { ["r0", "r1", "r2", "r3", "r4"].contains($0.ruleID) },
               "the 5 oldest entries are gone after trimming")
        ScanStore.saveLog([])

        // Corrupt files: garbage, truncated, empty and binary all load as [].
        ScanStore.saveScan(scans)
        let scanFile = Env.support.appendingPathComponent("scan.json")
        let logFile = Env.support.appendingPathComponent("cleanup-log.json")
        try? Data("not json {".utf8).write(to: scanFile)
        expect(ScanStore.loadScan().isEmpty, "garbage text in scan.json loads as []")
        try? Data([0xff, 0xfe, 0x00, 0x01, 0x80]).write(to: scanFile)
        expect(ScanStore.loadScan().isEmpty, "binary garbage in scan.json loads as []")
        ScanStore.saveScan(scans)
        let whole = (try? Data(contentsOf: scanFile)) ?? Data()
        try? whole.prefix(whole.count / 2).write(to: scanFile)
        expect(ScanStore.loadScan().isEmpty, "truncated scan.json loads as []")
        try? Data().write(to: scanFile)
        expect(ScanStore.loadScan().isEmpty, "empty scan.json loads as []")

        ScanStore.appendLog(first)
        try? Data("{\"broken\":".utf8).write(to: logFile)
        expect(ScanStore.loadLog().isEmpty, "garbage in cleanup-log.json loads as []")
        ScanStore.appendLog(first)
        try? Data().write(to: logFile)
        expect(ScanStore.loadLog().isEmpty, "empty cleanup-log.json loads as []")
        ScanStore.appendLog(first)
        expect(ScanStore.loadLog() == [first], "appendLog recovers after a corrupt file")
        ScanStore.saveLog([])

        // Unwritable: the folder's parent is a regular file, so the folder cannot be created.
        let blocker = root.appendingPathComponent("blocker")
        try? Data("I am a file".utf8).write(to: blocker)
        Env.support = blocker.appendingPathComponent("sub", isDirectory: true)
        ScanStore.saveScan(scans)
        ScanStore.appendLog(first)
        ScanStore.saveLog([first])
        expect(!fm.fileExists(atPath: Env.support.path), "save does not create a folder under a file")
        expect(ScanStore.loadScan().isEmpty, "loadScan is [] when the folder cannot exist")
        expect(ScanStore.loadLog().isEmpty, "loadLog is [] when the folder cannot exist")
        Env.support = root.appendingPathComponent("support", isDirectory: true)

        // cached(from:) copies the fields of each result.
        let rule = ScanRule(id: "test.rule", title: "Test", category: .temp, paths: ["~/x"],
                            risk: .safe, method: .trash, note: "Test rule.")
        let result = ScanResult(rule: rule,
                                items: [ScanItem(url: URL(fileURLWithPath: "/tmp/a"), bytes: 4, modified: t0),
                                        ScanItem(url: URL(fileURLWithPath: "/tmp/b"), bytes: 5, modified: t0)],
                                bytes: 9, scannedAt: t0)
        expect(ScanStore.cached(from: [result]) == [CachedScan(ruleID: "test.rule", bytes: 9, itemCount: 2, scannedAt: t0)],
               "cached(from:) maps rule id, bytes, item count and scan date")
        expect(ScanStore.cached(from: []).isEmpty, "cached(from: []) is []")

        // Stress: concurrent appends must not lose or duplicate entries.
        ScanStore.saveLog([])
        DispatchQueue.concurrentPerform(iterations: 50) { i in
            ScanStore.appendLog(entry("c\(i)", i))
        }
        let stressed = ScanStore.loadLog()
        expect(stressed.count == 50, "50 concurrent appendLog calls leave exactly 50 entries")
        expect(Set(stressed.map { $0.id }).count == 50, "the 50 concurrent entries have distinct ids")
    }
}
