import Foundation

/// Remembers each process's memory use over the last two hours, to spot steady growth (a likely leak).
struct FootprintHistory {
    static let sampleEvery: TimeInterval = 300      // keep at most one sample per process per 5 minutes
    static let window: TimeInterval = 7200          // keep 2 hours

    /// Samples per pid, oldest first.
    private var samples: [Int32: [(at: Date, bytes: UInt64)]] = [:]
    /// The executable path each pid was last seen with, to notice pid reuse.
    private var paths: [Int32: String] = [:]
    /// When samples were last stored; nil until the first record().
    private var lastSample: Date?

    init() {}

    /// Call on every refresh; it decides itself whether enough time has passed to store a new sample.
    mutating func record(_ list: [ProcessDetail], at now: Date) {
        if let last = lastSample, now.timeIntervalSince(last) < FootprintHistory.sampleEvery {
            // Between samples, still notice a pid that now belongs to another program (or has gone),
            // so its old samples are never read as the new program's growth.
            let current = Dictionary(list.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
            for (pid, path) in paths where current[pid] != path {
                samples[pid] = nil
                paths[pid] = nil
            }
            return
        }
        lastSample = now

        var kept: [Int32: [(at: Date, bytes: UInt64)]] = [:]
        var keptPaths: [Int32: String] = [:]
        for p in list {
            var history = samples[p.pid] ?? []
            // A different program now has this pid: its old samples are not its history.
            if paths[p.pid] != p.path { history = [] }
            history.append((at: now, bytes: p.memory))
            history.removeAll { now.timeIntervalSince($0.at) > FootprintHistory.window }
            kept[p.pid] = history
            keptPaths[p.pid] = p.path
        }
        // Pids missing from this list have exited, so they are forgotten (pids get reused).
        samples = kept
        paths = keptPaths
    }

    /// Processes whose memory grew by at least `minBytes` across at least `over` seconds of history,
    /// rising steadily. Returns pid -> bytes gained (newest sample minus oldest sample).
    func growing(minBytes: UInt64, over: TimeInterval) -> [Int32: UInt64] {
        var result: [Int32: UInt64] = [:]
        for (pid, history) in samples {
            guard history.count >= 4, let first = history.first, let last = history.last else { continue }
            guard last.at.timeIntervalSince(first.at) >= over else { continue }
            guard last.bytes > first.bytes else { continue }
            let gain = last.bytes - first.bytes
            guard gain >= minBytes else { continue }

            var pairs = 0, rising = 0
            for i in 1..<history.count {
                pairs += 1
                if history[i].bytes >= history[i - 1].bytes { rising += 1 }
            }
            // At least 80% of consecutive pairs non-decreasing, in integer arithmetic.
            guard rising * 5 >= pairs * 4 else { continue }

            result[pid] = gain
        }
        return result
    }
}

extension SelfTest {
    static func trend() {
        let mb: UInt64 = 1_000_000
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func at(_ i: Int) -> Date { t0.addingTimeInterval(Double(i) * FootprintHistory.sampleEvery) }
        func proc(_ pid: Int32, _ path: String, _ bytes: UInt64) -> ProcessDetail {
            ProcessDetail(pid: pid, ppid: 1, uid: 501, name: "p\(pid)", path: path, hasTTY: false,
                          age: 3600, cpuTime: 1, memory: bytes)
        }

        // Steady growth: 50 MB per sample, 12 samples over 55 minutes.
        var steady = FootprintHistory()
        for i in 0..<12 { steady.record([proc(1, "/bin/leak", 100 * mb + UInt64(i) * 50 * mb)], at: at(i)) }
        expect(steady.growing(minBytes: 100 * mb, over: 3000)[1] == 550 * mb,
               "steady growth is reported with the gain from oldest to newest sample")

        // Flat process.
        var flat = FootprintHistory()
        for i in 0..<12 { flat.record([proc(1, "/bin/flat", 100 * mb)], at: at(i)) }
        expect(flat.growing(minBytes: 1, over: 0)[1] == nil, "a flat process is not reported")

        // Sawtooth: 100, 150, 100, 150, ... only about half the pairs rise.
        var saw = FootprintHistory()
        for i in 0..<12 { saw.record([proc(1, "/bin/saw", i % 2 == 0 ? 100 * mb : 150 * mb)], at: at(i)) }
        expect(saw.growing(minBytes: 10 * mb, over: 0)[1] == nil, "a sawtooth is not reported")

        // Growth below minBytes: 1 MB per sample, 11 MB in all.
        var slow = FootprintHistory()
        for i in 0..<12 { slow.record([proc(1, "/bin/slow", 100 * mb + UInt64(i) * mb)], at: at(i)) }
        expect(slow.growing(minBytes: 50 * mb, over: 0)[1] == nil, "growth smaller than minBytes is not reported")
        expect(slow.growing(minBytes: 10 * mb, over: 0)[1] == 11 * mb, "the same slow growth is reported at a lower minBytes")

        // Fewer than 4 samples.
        var few = FootprintHistory()
        for i in 0..<3 { few.record([proc(1, "/bin/few", 100 * mb + UInt64(i) * 50 * mb)], at: at(i)) }
        expect(few.growing(minBytes: 1, over: 0)[1] == nil, "fewer than 4 samples is not reported")

        // History shorter than `over`: the 12 steady samples span 3300 s.
        expect(steady.growing(minBytes: 1, over: 4000)[1] == nil, "history shorter than `over` is not reported")

        // A pid that disappears is forgotten; when it reappears it starts from scratch.
        var gone = FootprintHistory()
        for i in 0..<12 { gone.record([proc(1, "/bin/gone", 100 * mb + UInt64(i) * 50 * mb), proc(2, "/bin/other", 10 * mb)], at: at(i)) }
        gone.record([proc(2, "/bin/other", 10 * mb)], at: at(12))
        for i in 13..<17 { gone.record([proc(1, "/bin/gone", 900 * mb + UInt64(i - 13) * 50 * mb), proc(2, "/bin/other", 10 * mb)], at: at(i)) }
        expect(gone.growing(minBytes: 1, over: 0)[1] == 150 * mb,
               "a pid that disappeared and reappeared counts only its new samples")
        expect(gone.growing(minBytes: 1, over: 0)[2] == nil, "the other pid is not reported as growing")

        // A pid whose path changes starts from scratch.
        var reused = FootprintHistory()
        for i in 0..<12 { reused.record([proc(1, "/bin/old", 100 * mb + UInt64(i) * 50 * mb)], at: at(i)) }
        for i in 12..<16 { reused.record([proc(1, "/bin/new", 100 * mb + UInt64(i - 12) * 50 * mb)], at: at(i)) }
        expect(reused.growing(minBytes: 1, over: 0)[1] == 150 * mb,
               "a pid whose path changed discards the old program's samples")

        // Two record() calls within sampleEvery store only one sample.
        var throttled = FootprintHistory()
        throttled.record([proc(1, "/bin/t", 100 * mb)], at: at(0))
        throttled.record([proc(1, "/bin/t", 150 * mb)], at: at(0).addingTimeInterval(100))
        throttled.record([proc(1, "/bin/t", 200 * mb)], at: at(1))
        throttled.record([proc(1, "/bin/t", 250 * mb)], at: at(2))
        throttled.record([proc(1, "/bin/t", 300 * mb)], at: at(3))
        expect(throttled.growing(minBytes: 1, over: 0)[1] == 200 * mb,
               "a record() within sampleEvery of the last stored sample is ignored")

        // Samples older than the window are dropped: 40 samples span 11700 s; the window keeps 25 (t15...t39).
        var long = FootprintHistory()
        for i in 0..<40 { long.record([proc(1, "/bin/long", 100 * mb + UInt64(i) * 50 * mb)], at: at(i)) }
        expect(long.growing(minBytes: 1, over: 0)[1] == 1200 * mb,
               "samples older than the 2 hour window are dropped")
    }
}
