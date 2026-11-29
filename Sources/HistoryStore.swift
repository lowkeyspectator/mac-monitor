import Foundation

/// Keeps one averaged sample per minute for the last 7 days, so the app can show what happened earlier.
/// One file per day, one JSON object per line, in `<dir>/history/`.
final class HistoryStore: @unchecked Sendable {
    static let keepDays = 7

    /// Day file names are "yyyy-MM-dd.jsonl" in the local calendar. Made once, since formatters are slow to build.
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar.current
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private let folder: URL
    private let encoder: JSONEncoder
    private let lock = NSLock()
    private var batch: [HistorySample] = []     // the minute being collected
    private var batchMinute: Int64?             // floor(at / 60) of every sample in `batch`

    /// `directory` is the parent folder; the files go in `directory/history/`.
    init(directory: URL) {
        folder = directory.appendingPathComponent("history", isDirectory: true)
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
    }

    /// Call with every live sample (about once a second). Samples are averaged in memory; when a sample
    /// arrives in a later wall-clock minute than the ones collected so far, the finished minute is
    /// averaged and appended to that day's file. Cheap: no disk access except once a minute.
    func add(_ s: HistorySample) {
        lock.lock(); defer { lock.unlock() }
        let m = Self.minute(of: s.at)
        // A different minute, earlier or later (the clock may have gone back), ends the current batch.
        if let current = batchMinute, current != m { flushLocked() }
        batchMinute = m
        batch.append(s)
    }

    /// Writes out the minute being collected (if any). Call before quitting.
    func flush() {
        lock.lock(); defer { lock.unlock() }
        flushLocked()
    }

    /// Everything stored with `at >= since`, oldest first. Reads from disk; call off the main thread.
    func load(since: Date) -> [HistorySample] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let firstDay = Calendar.current.startOfDay(for: since)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var out: [HistorySample] = []
        for name in names {
            guard let day = Self.day(ofFileName: name), day >= firstDay,
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { continue }
            // A bad line (a torn write, a stray edit) is skipped alone; the lines around it still load.
            for line in data.split(separator: 0x0A) {
                if let s = try? decoder.decode(HistorySample.self, from: Data(line)), s.at >= since {
                    out.append(s)
                }
            }
        }
        return out.sorted { $0.at < $1.at }
    }

    /// Deletes day files older than keepDays before `now`. Decided from the file name, not its dates,
    /// and the only place that deletes: nothing outside `history/` and no name that is not a day is touched.
    func prune(now: Date) {
        let calendar = Calendar.current
        guard let cutoffDay = calendar.date(byAdding: .day, value: -Self.keepDays, to: now) else { return }
        let cutoff = calendar.startOfDay(for: cutoffDay)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            guard let day = Self.day(ofFileName: name), day < cutoff else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Averages a non-empty batch: numeric fields are means, `at` is the start of the minute of the first
    /// sample, topCPU and topMemory are the most frequent non-empty name in the batch ("" if none).
    static func average(_ batch: [HistorySample]) -> HistorySample? {
        guard let first = batch.first else { return nil }
        let n = Double(batch.count)
        func mean(_ f: (HistorySample) -> Double) -> Double { batch.reduce(0.0) { $0 + f($1) } / n }
        return HistorySample(
            at: Date(timeIntervalSince1970: Double(minute(of: first.at)) * 60),
            cpu: mean { $0.cpu }, memory: mean { $0.memory }, gpu: mean { $0.gpu },
            diskRead: mean { $0.diskRead }, diskWrite: mean { $0.diskWrite },
            netDown: mean { $0.netDown }, netUp: mean { $0.netUp },
            topCPU: mostFrequent(batch.map { $0.topCPU }),
            topMemory: mostFrequent(batch.map { $0.topMemory }))
    }

    /// Reduces `samples` to at most `maxPoints` by averaging consecutive groups, for drawing. Order kept.
    /// Each point's time is its group's mean time, so a chart spreads the points evenly.
    static func downsample(_ samples: [HistorySample], maxPoints: Int) -> [HistorySample] {
        guard maxPoints > 0 else { return [] }
        guard samples.count > maxPoints else { return samples }
        let n = samples.count
        return (0..<maxPoints).compactMap { i in
            let group = Array(samples[(i * n / maxPoints)..<((i + 1) * n / maxPoints)])
            guard var point = average(group) else { return nil }
            point.at = Date(timeIntervalSince1970:
                group.reduce(0.0) { $0 + $1.at.timeIntervalSince1970 } / Double(group.count))
            return point
        }
    }

    /// "2026-11-26.jsonl" for the local day of `date`.
    static func fileName(for date: Date) -> String { dayFormatter.string(from: date) + ".jsonl" }

    // MARK: - Private

    /// Caller holds the lock.
    private func flushLocked() {
        let finished = Self.average(batch)
        batch = []
        batchMinute = nil
        guard let avg = finished, var line = try? encoder.encode(avg) else { return }
        line.append(0x0A)
        append(line, to: folder.appendingPathComponent(Self.fileName(for: avg.at)))
    }

    /// Appends one line. A file whose last line was torn (no newline) gets a newline first, so the new
    /// line is not glued onto the fragment. Any failure is ignored: losing a minute beats stopping the app.
    private func append(_ line: Data, to url: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) { _ = fm.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forUpdating: url)   // read too, for the torn-line check
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            var out = line
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([0x0A]) { out = Data([0x0A]) + line }
            }
            try handle.write(contentsOf: out)
        } catch {
            return
        }
    }

    /// Caller holds the lock or has no state to protect (the batch is not touched).
    private static func mostFrequent(_ names: [String]) -> String {
        var counts: [String: Int] = [:], firstSeen: [String: Int] = [:]
        for (i, name) in names.enumerated() where !name.isEmpty {
            counts[name, default: 0] += 1
            if firstSeen[name] == nil { firstSeen[name] = i }
        }
        // On a tie, the name seen first wins.
        return counts.max { a, b in
            a.value != b.value ? a.value < b.value : (firstSeen[a.key] ?? 0) > (firstSeen[b.key] ?? 0)
        }?.key ?? ""
    }

    /// The minute of a sample: floor(seconds since 1970 / 60).
    private static func minute(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / 60).rounded(.down))
    }

    /// The local midnight a day file is named for; nil unless the name is exactly "yyyy-MM-dd.jsonl".
    private static func day(ofFileName name: String) -> Date? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let stem = String(name.dropLast(".jsonl".count))
        guard let date = dayFormatter.date(from: stem), dayFormatter.string(from: date) == stem else { return nil }
        return date
    }
}

extension SelfTest {
    static func history() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)   // a whole minute

        func sample(_ at: Date, cpu: Double = 0.1, memory: Double = 0.5,
                    topCPU: String = "Safari", topMemory: String = "Xcode") -> HistorySample {
            HistorySample(at: at, cpu: cpu, memory: memory, gpu: 0.2, diskRead: 10, diskWrite: 20,
                          netDown: 30, netUp: 40, topCPU: topCPU, topMemory: topMemory)
        }
        func tempDir() -> URL {
            FileManager.default.temporaryDirectory.appendingPathComponent("history-test-\(UUID().uuidString)", isDirectory: true)
        }
        func dayFiles(_ dir: URL) -> [URL] {
            let folder = dir.appendingPathComponent("history", isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.filter { $0.hasSuffix(".jsonl") }.map { folder.appendingPathComponent($0) }
        }
        func lineCount(_ dir: URL) -> Int {
            dayFiles(dir).reduce(0) { total, url in
                total + ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").count
            }
        }

        // average()
        expect(HistoryStore.average([]) == nil, "average of nothing is nil")
        let trio = [sample(base + 10, cpu: 0.1, memory: 0.3, topCPU: "Safari", topMemory: ""),
                    sample(base + 20, cpu: 0.2, memory: 0.6, topCPU: "Xcode", topMemory: "Chrome"),
                    sample(base + 30, cpu: 0.6, memory: 0.9, topCPU: "Safari", topMemory: "Chrome")]
        if let avg = HistoryStore.average(trio) {
            expect(avg.at == base, "average is stamped with the start of the first sample's minute")
            expect(abs(avg.cpu - 0.3) < 1e-9, "average cpu is the mean")
            expect(abs(avg.memory - 0.6) < 1e-9, "average memory is the mean")
            expect(avg.topCPU == "Safari", "most frequent cpu name wins")
            expect(avg.topMemory == "Chrome", "empty names are not counted")
        } else {
            expect(false, "average of three samples is not nil")
        }
        expect(HistoryStore.average([sample(base + 59, topCPU: "", topMemory: "")])?.topCPU == "",
               "no non-empty name gives an empty name")
        expect(HistoryStore.average([sample(base + 59)])?.at == base, "a sample at :59 belongs to its minute")
        expect(HistoryStore.average([sample(base + 1, topCPU: "B"), sample(base + 2, topCPU: "A")])?.topCPU == "B",
               "a tie goes to the name seen first")

        // 180 samples over 3 minutes: flush timing, load, since
        let dirA = tempDir()
        defer { try? FileManager.default.removeItem(at: dirA) }
        let storeA = HistoryStore(directory: dirA)
        for i in 0..<180 { storeA.add(sample(base + Double(i), cpu: Double(i % 10) / 10)) }
        expect(lineCount(dirA) == 2, "two finished minutes on disk before flush")
        storeA.flush()
        expect(lineCount(dirA) == 3, "three minutes on disk after flush")
        let loadedA = storeA.load(since: base)
        expect(loadedA.count == 3, "load returns the three minutes")
        expect(loadedA.first?.at == base, "load keeps the minute start")
        expect(zip(loadedA, loadedA.dropFirst()).allSatisfy { $0.0.at < $0.1.at }, "load is oldest first")
        expect(loadedA.first.map { abs($0.cpu - 0.45) < 1e-9 } ?? false, "averaged values round-trip")
        expect(storeA.load(since: base + 60).count == 2, "since drops earlier minutes")
        expect(storeA.load(since: base + 120).count == 1, "since is inclusive of the minute start")
        expect(storeA.load(since: base + 121).isEmpty, "since after the last minute gives nothing")

        // exact round-trip of awkward values
        let dirB = tempDir()
        defer { try? FileManager.default.removeItem(at: dirB) }
        let storeB = HistoryStore(directory: dirB)
        storeB.add(sample(base + 0.123456789, cpu: 0.1234567891234, memory: 1.0 / 3.0, topCPU: "a b \"q\"", topMemory: ""))
        storeB.flush()
        if let back = storeB.load(since: .distantPast).first {
            expect(abs(back.cpu - 0.1234567891234) < 1e-9, "cpu round-trips within 1e-9")
            expect(abs(back.memory - 1.0 / 3.0) < 1e-9, "memory round-trips within 1e-9")
            expect(back.topCPU == "a b \"q\"", "names with spaces and quotes round-trip")
        } else {
            expect(false, "a single flushed sample loads back")
        }

        // garbage line in the middle, torn last line, and a later append after the tear
        let dirC = tempDir()
        defer { try? FileManager.default.removeItem(at: dirC) }
        let storeC = HistoryStore(directory: dirC)
        storeC.add(sample(base)); storeC.add(sample(base + 60)); storeC.add(sample(base + 120))
        storeC.flush()
        if let file = dayFiles(dirC).first,
           let text = try? String(contentsOf: file, encoding: .utf8) {
            let lines = text.split(separator: "\n").map(String.init)
            let damaged = lines[0] + "\nnot json at all\n" + lines[1] + "\n" + String(lines[2].prefix(20))
            try? damaged.write(to: file, atomically: true, encoding: .utf8)
            let loadedC = storeC.load(since: .distantPast)
            expect(loadedC.count == 2, "good lines around a garbage line and a torn line still load")
            expect(loadedC.last?.at == base + 60, "the good lines keep their order")
            storeC.add(sample(base + 180)); storeC.flush()
            expect(storeC.load(since: .distantPast).count == 3, "a line appended after a torn line is not lost")
        } else {
            expect(false, "a day file exists to damage")
        }

        // samples either side of local midnight
        let dirD = tempDir()
        defer { try? FileManager.default.removeItem(at: dirD) }
        let storeD = HistoryStore(directory: dirD)
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: base)) ?? base
        storeD.add(sample(midnight - 30)); storeD.add(sample(midnight + 30)); storeD.flush()
        expect(Set(dayFiles(dirD).map { $0.lastPathComponent }).count == 2, "samples either side of midnight make two day files")

        // prune: by file name, only *.jsonl, unparseable names ignored
        let dirE = tempDir()
        defer { try? FileManager.default.removeItem(at: dirE) }
        let folderE = dirE.appendingPathComponent("history", isDirectory: true)
        try? FileManager.default.createDirectory(at: folderE, withIntermediateDirectories: true)
        let tenDaysAgo = Calendar.current.date(byAdding: .day, value: -10, to: base) ?? base
        let sixDaysAgo = Calendar.current.date(byAdding: .day, value: -6, to: base) ?? base
        let oldName = HistoryStore.fileName(for: tenDaysAgo), recentName = HistoryStore.fileName(for: sixDaysAgo)
        for name in [oldName, recentName, "notes.txt", "bad-name.jsonl"] {
            try? "{}\n".write(to: folderE.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        HistoryStore(directory: dirE).prune(now: base)
        let left = Set((try? FileManager.default.contentsOfDirectory(atPath: folderE.path)) ?? [])
        expect(!left.contains(oldName), "prune removes a day file named 10 days ago")
        expect(left.contains(recentName), "prune keeps a day file named 6 days ago")
        expect(left.contains("notes.txt") && left.contains("bad-name.jsonl"), "prune ignores names that are not days")

        // a folder that does not exist yet
        let dirMissing = tempDir()
        expect(HistoryStore(directory: dirMissing).load(since: .distantPast).isEmpty, "load with no folder is empty")
        HistoryStore(directory: dirMissing).prune(now: base)

        // clock going backwards
        let dirF = tempDir()
        defer { try? FileManager.default.removeItem(at: dirF) }
        let storeF = HistoryStore(directory: dirF)
        storeF.add(sample(base + 300)); storeF.add(sample(base + 310))
        storeF.add(sample(base + 120)); storeF.add(sample(base + 130))
        storeF.flush()
        let loadedF = storeF.load(since: .distantPast)
        expect(loadedF.count == 2, "a clock that goes back keeps both minutes")
        expect(loadedF.first?.at == base + 120 && loadedF.last?.at == base + 300, "minutes stay in time order on load")

        // downsample
        let thousand = (0..<1000).map { sample(base + Double($0), cpu: Double($0)) }
        let down = HistoryStore.downsample(thousand, maxPoints: 100)
        expect(down.count == 100, "downsample to maxPoints")
        expect(zip(down, down.dropFirst()).allSatisfy { $0.0.cpu < $0.1.cpu }, "downsample keeps order")
        expect(down.first.map { abs($0.cpu - 4.5) < 1e-9 } ?? false, "downsample averages each group")
        expect(HistoryStore.downsample(Array(thousand.prefix(5)), maxPoints: 10) == Array(thousand.prefix(5)),
               "fewer samples than maxPoints come back unchanged")
        expect(HistoryStore.downsample(thousand, maxPoints: 0).isEmpty, "maxPoints 0 gives nothing")
        expect(HistoryStore.downsample(thousand, maxPoints: -3).isEmpty, "negative maxPoints gives nothing")
        expect(HistoryStore.downsample([], maxPoints: 10).isEmpty, "empty input gives nothing")

        // stress: 7 days of minute samples
        let dirH = tempDir()
        defer { try? FileManager.default.removeItem(at: dirH) }
        let storeH = HistoryStore(directory: dirH)
        let started = Date()
        for i in 0..<10_080 { storeH.add(sample(base + Double(i) * 60, cpu: 0.5)) }
        let beforeFlush = storeH.load(since: .distantPast).count
        expect(beforeFlush == 10_079, "7 days of minutes: 10,079 before flush")
        storeH.flush()
        let everything = storeH.load(since: .distantPast).count
        let elapsed = Date().timeIntervalSince(started)
        expect(everything == 10_080, "7 days of minutes: 10,080 after flush")
        expect(elapsed < 5, "7 days of minutes written and loaded in under 5 seconds")

        // concurrency: 8 threads adding at once
        let dirI = tempDir()
        defer { try? FileManager.default.removeItem(at: dirI) }
        let storeI = HistoryStore(directory: dirI)
        DispatchQueue.concurrentPerform(iterations: 8) { t in
            for i in 0..<1000 { storeI.add(sample(base + Double(i) * 0.7 + Double(t))) }
        }
        storeI.flush()
        expect(storeI.load(since: .distantPast).count >= 12, "8 threads adding concurrently keep their minutes")
    }
}
