import Foundation

extension UITest {
    /// Heavy-load checks for the storage scan, cleanup and put-back. Every path is inside the
    /// sandbox (Env.home, Env.tmp), except that a cleanup moves files to the real Trash, so each
    /// cleanup is put back before the test ends.
    static func stressScan() {
        let fm = FileManager.default
        let m = CleanupModel.shared
        let d = UserDefaults.standard
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.removeObject(forKey: "cleanup.exclusions")

        let googleRoot = Env.expand("~/Library/Caches/Google")
        let payload = Data(repeating: 0x5A, count: 1024)

        // 1. Big tree: 200 folders of 100 files, session files, a deep folder and odd names.
        let began = Date()
        for f in 0..<200 {
            let dir = googleRoot + "/g" + String(format: "%03ld", f)
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for j in 0..<100 { _ = fm.createFile(atPath: dir + "/part-\(j).bin", contents: payload) }
        }
        for p in 1...20 {
            let dir = Env.expand("~/.claude/projects/p\(p)")
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for j in 0..<100 {
                let path = dir + "/session-\(j).jsonl"
                _ = fm.createFile(atPath: path, contents: payload)
                try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(101 + j) * 86400)],
                                      ofItemAtPath: path)
            }
        }
        let deepRoot = Env.expand("~/Library/Caches/Deep")
        var deepPath = deepRoot
        for level in 1...60 { deepPath += "/L\(level)" }
        try? fm.createDirectory(atPath: deepPath, withIntermediateDirectories: true)
        _ = fm.createFile(atPath: deepPath + "/bottom.bin", contents: payload)

        let oddRoot = Env.expand("~/Library/Caches/Odd Names")
        try? fm.createDirectory(atPath: oddRoot, withIntermediateDirectories: true)
        let oddNames = ["with spaces.bin", "emoji \u{1F389} name.bin", "line\nbreak.bin",
                        String(repeating: "n", count: 196) + ".bin"]
        for name in oddNames { _ = fm.createFile(atPath: oddRoot + "/" + name, contents: payload) }

        expect(stressFileCount(googleRoot) == 20_000, "big tree: 20,000 files were written")
        expect(stressFileCount(Env.expand("~/.claude/projects")) == 2_000, "big tree: 2,000 session files were written")
        expect(stressFileCount(deepRoot) == 1, "big tree: the 60-level file was written")
        expect(stressFileCount(oddRoot) == 4, "big tree: the four odd names were written")
        stressPhase("big tree", Date().timeIntervalSince(began),
                    "20,000 files in 200 folders, 2,000 aged session files, 60-level folder, 4 odd names")

        // 2. Full scan.
        let first = stressScanWait(m, timeout: 120)
        expect(first.finished, "full scan finishes")
        expect(first.seconds < 60, "full scan takes under 60 s")
        let googleBytes = stressResult(m, "google.caches")?.bytes ?? 0
        expect(stressResult(m, "google.caches")?.items.count == 200, "google.caches has 200 items")
        expect(googleBytes >= 20_000 * 1024, "google.caches is at least 20,000 KB")
        expect(stressResult(m, "claude.history")?.items.count == 1_980, "claude.history has 1,980 items")
        let appItems = stressResult(m, "app.caches")?.items ?? []
        let appNames = appItems.map { $0.url.lastPathComponent }
        expect(appNames.contains("Deep") && appNames.contains("Odd Names"), "app.caches lists Deep and Odd Names")
        expect(!appNames.contains("Google"), "app.caches leaves out Google")
        let deepBytes = appItems.first(where: { $0.url.lastPathComponent == "Deep" })?.bytes ?? 0
        expect(deepBytes > 0, "the 60-level folder was measured")
        expect(m.results.flatMap({ $0.items }).allSatisfy { !$0.url.path.isEmpty }, "no item has an empty path")
        let claudeCount = stressResult(m, "claude.history")?.items.count ?? -1
        stressPhase("full scan", first.seconds, "google.caches \(stressResult(m, "google.caches")?.items.count ?? -1) items, \(googleBytes) bytes")

        // 3. Repeat the scan ten times.
        var times: [Double] = [], totals = Set<UInt64>()
        for _ in 0..<10 {
            let run = stressScanWait(m, timeout: 120)
            expect(run.finished, "repeat scan finishes")
            times.append(run.seconds)
            totals.insert(stressResult(m, "google.caches")?.bytes ?? 0)
        }
        expect(totals == [googleBytes], "google.caches total is identical on every repeat")
        stressPhase("repeat x10", times.reduce(0, +) / 10,
                    "min \(String(format: "%.2f", times.min() ?? 0)) s, max \(String(format: "%.2f", times.max() ?? 0)) s")

        // 4. Overlap: 25 scans started without waiting.
        let overlapBegan = Date()
        for _ in 0..<25 { m.scan() }
        let settled = waitUntil(timeout: 120) { !m.scanning }
        expect(settled, "overlapping scans settle")
        let ids = m.results.map(\.id)
        expect(Set(ids).count == ids.count, "one result set is left after overlap (unique ids)")
        expect(ids.count == m.rules.count + 1, "overlap leaves one result per rule (downloads split in two)")
        expect(stressResult(m, "google.caches")?.bytes == googleBytes, "overlap: google.caches total matches the full scan")
        expect(stressResult(m, "claude.history")?.items.count == claudeCount, "overlap: claude.history count matches")
        expect(m.progress.done <= m.progress.total, "progress.done does not pass progress.total")
        stressPhase("overlap x25", Date().timeIntervalSince(overlapBegan),
                    "\(ids.count) results, progress \(m.progress.done) of \(m.progress.total)")

        // 5. Cancel: start, wait 0.05 s, cancel; 20 times, then one full scan.
        let cancelBegan = Date()
        var cancelStopsAtOnce = true
        for _ in 0..<20 {
            m.scan()
            wait(0.05)
            m.cancelScan()
            if m.scanning { cancelStopsAtOnce = false }
        }
        expect(cancelStopsAtOnce, "cancelScan clears scanning at once, all 20 times")
        let afterCancel = stressScanWait(m, timeout: 120)
        expect(afterCancel.finished, "a scan after the cancels finishes")
        expect(stressResult(m, "google.caches")?.bytes == googleBytes, "scan after cancels: google.caches total is correct")
        expect(stressResult(m, "claude.history")?.items.count == 1_980, "scan after cancels: claude.history has 1,980 items")
        stressPhase("cancel x20", Date().timeIntervalSince(cancelBegan), "then a full scan in \(String(format: "%.2f", afterCancel.seconds)) s")

        // 6. Folders vanish while a scan runs.
        let googleBefore = stressChildren(googleRoot)
        let victims = Array(googleBefore.prefix(50))
        let vanishBegan = Date()
        let deleteGroup = DispatchGroup()
        m.scan()
        DispatchQueue.global(qos: .utility).async(group: deleteGroup) {
            for path in victims { try? FileManager.default.removeItem(atPath: path) }
        }
        let vanished = waitUntil(timeout: 120) { !m.scanning && !m.results.isEmpty }
        deleteGroup.wait()
        expect(vanished, "a scan finishes while folders are deleted under it")
        let vanishCount = stressResult(m, "google.caches")?.items.count ?? -1
        expect(vanishCount >= 150 && vanishCount <= 200, "google.caches has between 150 and 200 items (got \(vanishCount))")
        expect(stressChildren(googleRoot).count == googleBefore.count - 50, "50 Google folders were deleted")
        stressPhase("vanishing folders", Date().timeIntervalSince(vanishBegan), "google.caches counted \(vanishCount) items")

        // 7. An unreadable folder. Permissions are restored before the sandbox is deleted.
        let lockedBegan = Date()
        let locked = Env.expand("~/Library/Caches/Locked")
        do {
            try fm.createDirectory(atPath: locked, withIntermediateDirectories: true)
            _ = fm.createFile(atPath: locked + "/inside.bin", contents: payload)
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
            let locks = stressScanWait(m, timeout: 120)
            expect(locks.finished, "a scan finishes with an unreadable folder")
            expect(stressResult(m, "app.caches") != nil, "the unreadable folder does not stop app.caches")
        } catch {
            expect(false, "the unreadable folder could not be set up: \(error)")
        }
        stressPhase("unreadable folder", Date().timeIntervalSince(lockedBegan), "permissions restored to 0755")

        // 8. Symlink loop and a link out of the sandbox.
        let loopBegan = Date()
        let loopA = Env.expand("~/Library/Caches/Loop/a")
        try? fm.createDirectory(atPath: loopA, withIntermediateDirectories: true)
        _ = fm.createFile(atPath: loopA + "/payload.bin", contents: payload)
        try? fm.createSymbolicLink(atPath: loopA + "/back", withDestinationPath: Env.expand("~/Library/Caches/Loop"))
        try? fm.createSymbolicLink(atPath: Env.expand("~/Library/Caches/Escape"), withDestinationPath: "/usr")
        let loop = stressScanWait(m, timeout: 60)
        expect(loop.finished && loop.seconds < 30, "symlink loop scan finishes in under 30 s")
        let escape = stressResult(m, "app.caches")?.items.first(where: { $0.url.lastPathComponent == "Escape" })
        expect(escape != nil, "the Escape link is listed as an item")
        expect((escape?.bytes ?? UInt64.max) < 1_000_000, "the Escape link is not followed (under 1 MB)")
        if let appRule = m.rules.first(where: { $0.id == "app.caches" }) {
            let link = URL(fileURLWithPath: Env.expand("~/Library/Caches/Escape"))
            let inside = URL(fileURLWithPath: Env.expand("~/Library/Caches/Escape/bin"))
            print("note: PathGuard allows the Escape link item under app.caches: \(PathGuard.allowed(link, for: appRule, exclusions: []))")
            expect(!PathGuard.allowed(inside, for: appRule, exclusions: []), "PathGuard refuses Escape/bin under app.caches")
        } else {
            expect(false, "the app.caches rule exists")
        }
        stressPhase("symlink loop", Date().timeIntervalSince(loopBegan), "scan \(String(format: "%.2f", loop.seconds)) s")

        // 9. Clean google.caches, then put it all back.
        let cleanItems = stressResult(m, "google.caches")?.items ?? []
        let cleanBytes = cleanItems.reduce(UInt64(0)) { $0 + $1.bytes }
        let cleanNames = cleanItems.map { $0.url.lastPathComponent }
        let samplePath = cleanItems.first?.url.path ?? ""
        let sampleBefore = stressFileCount(samplePath)
        m.selected = ["google.caches"]
        let cleanBegan = Date()
        m.cleanSelected()
        let cleaned = waitUntil(timeout: 180) { !m.cleaning && m.message != nil }
        let cleanSeconds = Date().timeIntervalSince(cleanBegan)
        expect(cleaned, "clean of google.caches finishes")
        expect(stressChildren(googleRoot).isEmpty, "every Google child folder is gone after the clean")
        let logged = m.log.first
        expect(logged?.items.count == cleanItems.count, "the log lists every cleaned folder")
        expect((logged?.bytes ?? 0) >= cleanBytes, "the clean freed at least the folders' bytes")
        stressPhase("clean google.caches", cleanSeconds,
                    "\(cleanItems.count) folders, \(fmtBytes(logged?.bytes ?? 0)) freed; message: \(m.message ?? "")")

        let putBegan = Date()
        if let logged { m.putBack(logged) }
        let putSeconds = Date().timeIntervalSince(putBegan)
        let unrestored = m.log.first(where: { $0.id == logged?.id })?.items.count ?? 0
        expect(Set(stressNames(googleRoot)) == Set(cleanNames), "every Google folder is back under its name")
        expect(stressFileCount(samplePath) == sampleBefore, "a sample folder has the same file count after put back")
        if unrestored > 0 { print("put back: \(unrestored) item(s) could not be moved back from the Trash") }
        stressPhase("put back", putSeconds, "\(cleanItems.count - unrestored) of \(cleanItems.count) folders restored, \(unrestored) could not be put back")

        // 10. The log store under concurrent writes and reads.
        let storeBegan = Date()
        ScanStore.saveLog([])
        let writers = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: writers) {
            DispatchQueue.concurrentPerform(iterations: 300) { i in
                ScanStore.appendLog(stressLogEntry(i))
            }
        }
        var previous = 0, monotonic = true, largest = 0
        for _ in 0..<300 {
            let count = ScanStore.loadLog().count
            if count < previous { monotonic = false }
            previous = count
            largest = max(largest, count)
        }
        writers.wait()
        let finalLog = ScanStore.loadLog()
        expect(monotonic, "the log never shrinks or reads back empty while it grows")
        expect(largest <= ScanStore.maxLogEntries, "no read sees more than the cap")
        expect(finalLog.count == ScanStore.maxLogEntries, "final log count is the cap (200)")
        expect(Set(finalLog.map(\.id)).count == finalLog.count, "every entry is distinct and decodes")
        ScanStore.saveLog([])
        stressPhase("store under load", Date().timeIntervalSince(storeBegan), "300 appends, 300 loads, final count \(finalLog.count)")

        // 11. Nothing in the catalogue reaches outside the sandbox.
        var escapes: [String] = []
        var matchesChecked = 0
        let home = Env.home.path + "/", tmp = Env.tmp.path + "/"
        for rule in m.rules {
            for pattern in rule.paths {
                let expanded = Env.expand(pattern)
                if !(expanded.hasPrefix(home) || expanded.hasPrefix(tmp)) { escapes.append(pattern) }
                for url in StorageScanner.expand(pattern) {
                    matchesChecked += 1
                    if !(url.path.hasPrefix(home) || url.path.hasPrefix(tmp)) { escapes.append(url.path) }
                }
            }
        }
        expect(escapes.isEmpty, "every rule and match stays in the sandbox: \(escapes.prefix(5))")
        stressPhase("catalogue sandbox", 0, "\(m.rules.count) rules, \(matchesChecked) matches checked, \(escapes.count) escapes")

        // 12. Exclusions at scale.
        let fullRun = stressScanWait(m, timeout: 120)
        expect(fullRun.finished, "scan before the exclusion finishes")
        let full = stressResult(m, "google.caches")?.items.count ?? -1
        expect(full == stressChildren(googleRoot).count, "full count matches the folders on disk (\(full))")
        let exclusionBegan = Date()
        m.addExclusion("~/Library/Caches/Google")
        let excluded = stressScanWait(m, timeout: 120)
        expect(excluded.finished, "scan with the exclusion finishes")
        expect(stressResult(m, "google.caches")?.items.count == 0, "an excluded folder gives google.caches 0 items")
        m.removeExclusion("~/Library/Caches/Google")
        let restored = stressScanWait(m, timeout: 120)
        expect(restored.finished, "scan after removing the exclusion finishes")
        expect(stressResult(m, "google.caches")?.items.count == full, "after removing the exclusion google.caches is back to its full count")
        stressPhase("exclusions", Date().timeIntervalSince(exclusionBegan), "full \(full), excluded 0, restored \(stressResult(m, "google.caches")?.items.count ?? -1)")

        print("stress scan done")
    }

    // MARK: helpers

    /// Starts a scan and waits for it to finish. Returns whether it finished in time, and how long it took.
    private static func stressScanWait(_ m: CleanupModel, timeout: TimeInterval) -> (finished: Bool, seconds: Double) {
        let began = Date()
        m.scan()
        let finished = waitUntil(timeout: timeout) { !m.scanning && !m.results.isEmpty }
        return (finished, Date().timeIntervalSince(began))
    }

    /// The result for one rule id from the last scan, if it has one.
    private static func stressResult(_ m: CleanupModel, _ id: String) -> ScanResult? {
        m.results.first(where: { $0.id == id })
    }

    /// One line per phase, as the brief asks: "phase <name>: <seconds> s, <detail>".
    private static func stressPhase(_ name: String, _ seconds: Double, _ detail: String) {
        print("phase \(name): \(String(format: "%.2f", seconds)) s, \(detail)")
    }

    /// Full paths of the entries in a folder, sorted by name.
    private static func stressChildren(_ dir: String) -> [String] {
        stressNames(dir).map { dir + "/" + $0 }
    }

    /// Names of the entries in a folder, sorted.
    private static func stressNames(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    /// Regular files at any depth below a folder; 0 for a missing folder.
    private static func stressFileCount(_ dir: String) -> Int {
        guard let walker = FileManager.default.enumerator(atPath: dir) else { return 0 }
        var count = 0
        while walker.nextObject() != nil {
            if (walker.fileAttributes?[FileAttributeKey.type] as? FileAttributeType) == .typeRegular { count += 1 }
        }
        return count
    }

    /// A distinct log entry for the store stress test. Nonisolated so background threads can build it.
    private nonisolated static func stressLogEntry(_ n: Int) -> CleanupLogEntry {
        CleanupLogEntry(id: UUID(), at: Date(), ruleID: "stress.\(n)", title: "Stress \(n)", bytes: UInt64(n),
                        items: [TrashedItem(original: "/a/\(n)", trashed: "/t/\(n)")], command: nil)
    }
}
