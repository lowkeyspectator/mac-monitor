import SwiftUI
import AppKit

/// The Cleanup window's model: runs storage scans, remembers the last totals, and carries out
/// cleanups (always through Cleaner, which moves to the Trash or runs a tool's own command).
@MainActor
final class CleanupModel: ObservableObject {
    static let shared = CleanupModel()

    /// Results of the last scan this launch, in catalogue order. Empty until a scan has run.
    @Published private(set) var results: [ScanResult] = []
    /// Totals remembered from the last scan of any launch, shown before a new scan.
    @Published private(set) var cached: [CachedScan] = []
    @Published private(set) var scanning = false
    @Published private(set) var cleaning = false
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    @Published private(set) var lastScan: Date?
    /// Rule ids ticked for cleaning.
    @Published var selected: Set<String> = []
    @Published private(set) var log: [CleanupLogEntry] = []
    /// One line about the last cleanup or put-back, for the window's status row.
    @Published private(set) var message: String?

    private let scanner = StorageScanner()
    private let d = UserDefaults.standard
    private var timer: Timer?
    private var scanGeneration = 0

    /// Rules whose patterns are deliberately broad; anything another rule also covers is left to that rule.
    nonisolated static let broadRules: Set<String> = ["app.caches", "tmp.other"]
    private static let downloadsRawID = "downloads.raw"

    init() {
        cached = ScanStore.loadScan()
        log = ScanStore.loadLog()
        lastScan = cached.map(\.scannedAt).max()
        guard !Snapshot.isActive else { return }
        // Daily scan: checked hourly; runs only if turned on, on mains power, and a day has passed.
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dailyScanIfDue() }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Tests give each case a fresh support folder; reload from it and forget the last scan.
    func resetForTests() {
        cancelScan()
        results = []; selected = []; message = nil; cleaning = false
        cached = ScanStore.loadScan()
        log = ScanStore.loadLog()
        lastScan = cached.map(\.scannedAt).max()
    }

    // MARK: preferences

    var exclusions: [String] { d.stringArray(forKey: "cleanup.exclusions") ?? [] }
    func addExclusion(_ path: String) {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !exclusions.contains(p) else { return }
        d.set(exclusions + [p], forKey: "cleanup.exclusions")
        objectWillChange.send()
    }
    func removeExclusion(_ path: String) {
        d.set(exclusions.filter { $0 != path }, forKey: "cleanup.exclusions")
        objectWillChange.send()
    }
    var downloadsDays: Int { max(0, d.integer(forKey: "cleanup.downloadsDays")) }
    var historyDays: Int { max(30, d.integer(forKey: "cleanup.historyDays")) }

    /// Every rule the scanner runs, with the user's "older than" preferences applied.
    var rules: [ScanRule] {
        let ai = AIToolCatalog.rules.map { r -> ScanRule in
            var r = r
            if r.risk == .userData { r.olderThanDays = historyDays }
            return r
        }
        let downloads = ScanRule(id: Self.downloadsRawID, title: "Downloads", category: .downloads,
                                 paths: ["~/Downloads/*"], risk: .review, method: .trash, note: "")
        return ScanCatalog.rules + [downloads] + ai
    }

    // MARK: scanning

    /// Starts a scan (replacing one already running). `done` is called on the main actor when it finishes.
    func scan(_ done: (@MainActor () -> Void)? = nil) {
        scanGeneration += 1
        let gen = scanGeneration
        let rules = self.rules, days = downloadsDays, excluded = exclusions
        scanning = true
        message = nil
        progress = (0, rules.count)
        var collected: [ScanResult] = []          // touched only on the main actor, below
        scanner.scan(rules, progress: { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard gen == self.scanGeneration else { return }
                    if result.rule.id == Self.downloadsRawID {
                        collected += DownloadsScanner.results(from: result.items, olderThanDays: days, now: Date())
                    } else {
                        collected.append(result)
                    }
                    self.progress.done += 1
                }
            }
        }, done: {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard gen == self.scanGeneration else { return }
                    self.finishScan(Self.tidy(collected, rules: rules, exclusions: excluded))
                    done?()
                }
            }
        })
    }

    func cancelScan() {
        guard scanning else { return }
        scanGeneration += 1
        scanner.cancel()
        scanning = false
    }

    private func finishScan(_ tidy: [ScanResult]) {
        results = tidy
        scanning = false
        lastScan = Date()
        cached = ScanStore.cached(from: tidy)
        ScanStore.saveScan(cached)
        // Tick what is safe to remove; everything else is the user's choice.
        selected = Set(tidy.filter { $0.rule.risk == .safe && $0.bytes > 0 && $0.rule.method != .reveal }.map(\.id))
        AlertEngine.shared.evaluate(cleanup: self)
    }

    /// Removes double counting and excluded folders: a broad rule gives up anything a narrower rule covers.
    nonisolated static func tidy(_ results: [ScanResult], rules: [ScanRule], exclusions: [String]) -> [ScanResult] {
        let patterns: [(id: String, parts: [String])] = rules.flatMap { r in
            r.paths.map { (r.id, Env.expand($0).split(separator: "/").map(String.init)) }
        }
        let excluded = exclusions.filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: Env.expand($0)).standardizedFileURL.path }
        return results.map { result in
            var r = result
            let broad = broadRules.contains(r.rule.id)
            r.items = r.items.filter { item in
                let path = item.url.standardizedFileURL.path
                if excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
                guard broad else { return true }
                let parts = path.split(separator: "/").map(String.init)
                return !patterns.contains { other in
                    other.id != r.rule.id && !broadRules.contains(other.id) && covers(other.parts, parts)
                }
            }
            r.bytes = r.items.reduce(0) { $0 + $1.bytes }
            return r
        }
    }

    /// True when `item` is the thing a pattern matches, an ancestor of it, or inside it.
    nonisolated static func covers(_ pattern: [String], _ item: [String]) -> Bool {
        for (p, c) in zip(pattern, item) where fnmatch(p, c, 0) != 0 { return false }
        return true
    }

    // MARK: reading results

    func results(in category: CleanCategory) -> [ScanResult] {
        results.filter { $0.rule.category == category && $0.bytes > 0 }
    }
    func results(forTool tool: String) -> [ScanResult] {
        results.filter { $0.rule.tool == tool && $0.bytes > 0 }
    }
    func bytes(in category: CleanCategory) -> UInt64 { results(in: category).reduce(0) { $0 + $1.bytes } }

    /// What could be freed without touching anything marked for review: the headline number.
    var reclaimable: UInt64 {
        if !results.isEmpty {
            return results.filter { $0.rule.risk == .safe && $0.rule.method != .reveal }.reduce(0) { $0 + $1.bytes }
        }
        let safe = Set(rules.filter { $0.risk == .safe && $0.method != .reveal }.map(\.id))
        return cached.filter { safe.contains($0.ruleID) }.reduce(0) { $0 + $1.bytes }
    }
    var totalFound: UInt64 { results.reduce(0) { $0 + $1.bytes } }
    var selectedResults: [ScanResult] { results.filter { selected.contains($0.id) && $0.bytes > 0 && $0.rule.method != .reveal } }
    var selectedBytes: UInt64 { selectedResults.reduce(0) { $0 + $1.bytes } }

    func isSelected(_ id: String) -> Bool { selected.contains(id) }
    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    /// "Scanned 2 hours ago", "Not scanned yet", "Scanning 12 of 44…"
    var status: String {
        if scanning { return "Scanning \(progress.done) of \(progress.total)…" }
        if cleaning { return "Cleaning…" }
        guard let lastScan else { return "Not scanned yet" }
        let age = Date().timeIntervalSince(lastScan)
        return age < 90 ? "Scanned just now" : "Scanned \(fmtAge(age)) ago"
    }

    // MARK: cleaning

    /// Cleans everything ticked. Asks first; conversation history needs a second yes.
    /// `done` gets the bytes freed (0 if the user said no or nothing was removed).
    func cleanSelected(dryRun: Bool = false, _ done: (@MainActor (UInt64) -> Void)? = nil) {
        let targets = selectedResults
        guard !targets.isEmpty, !cleaning, !scanning else { done?(0); return }
        if !dryRun {
            let total = fmtBytes(targets.reduce(0) { $0 + $1.bytes })
            guard Confirm.ask(message: "Clean up \(total)?",
                              info: "Files are moved to the Trash, so you can put them back. Tools with their own cleanup command run that instead.",
                              button: "Clean Up") else { done?(0); return }
            if targets.contains(where: { $0.rule.risk == .userData }) {
                guard Confirm.ask(message: "Include your conversation history?",
                                  info: "Old sessions will be moved to the Trash. Their tools will no longer be able to resume them.",
                                  button: "Include History") else { done?(0); return }
            }
        }
        cleaning = true
        let excluded = exclusions
        DispatchQueue.global(qos: .utility).async {
            var outcomes: [(ScanResult, CleanOutcome)] = []
            for t in targets { outcomes.append((t, Cleaner.run(t, dryRun: dryRun, exclusions: excluded))) }
            // Measure the cleaned rules again so the window shows what is really left.
            let fresh = dryRun ? [] : targets.map { StorageScanner.measure($0.rule, now: Date(), isCancelled: { false }) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finishClean(outcomes, fresh: fresh, dryRun: dryRun, exclusions: excluded)
                    done?(outcomes.reduce(0) { $0 + $1.1.freed })
                }
            }
        }
    }

    private func finishClean(_ outcomes: [(ScanResult, CleanOutcome)], fresh: [ScanResult], dryRun: Bool, exclusions: [String]) {
        cleaning = false
        let freed = outcomes.reduce(UInt64(0)) { $0 + $1.1.freed }
        let refused = outcomes.reduce(0) { $0 + $1.1.refused.count }
        let failed = outcomes.reduce(0) { $0 + $1.1.failed.count }
        var parts = [dryRun ? "Would free \(fmtBytes(freed))" : "Freed \(fmtBytes(freed))"]
        if refused > 0 { parts.append("\(refused) protected item\(refused == 1 ? "" : "s") skipped") }
        if failed > 0 { parts.append("\(failed) could not be removed") }
        message = parts.joined(separator: " · ")
        guard !dryRun else { return }
        for (_, o) in outcomes { if let entry = o.log { ScanStore.appendLog(entry) } }
        log = ScanStore.loadLog()
        // The downloads rules share one scan, so they are not re-measured here; drop what was removed instead.
        let removed = Set(outcomes.flatMap { $0.1.removed.map(\.original) })
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let updated = results.map { r -> ScanResult in
            if r.rule.category != .downloads, let f = byID[r.id] { return f }
            var r = r
            r.items.removeAll { removed.contains($0.url.path) }
            r.bytes = r.items.reduce(0) { $0 + $1.bytes }
            return r
        }
        results = Self.tidy(updated, rules: rules, exclusions: exclusions)
        selected.subtract(outcomes.map { $0.0.id })
        cached = ScanStore.cached(from: results)
        ScanStore.saveScan(cached)
    }

    /// Moves a past cleanup's files from the Trash back to where they were.
    func putBack(_ entry: CleanupLogEntry) {
        var left: [TrashedItem] = [], restored = 0
        let fm = FileManager.default
        for item in entry.items {
            guard !item.trashed.isEmpty, fm.fileExists(atPath: item.trashed),
                  !fm.fileExists(atPath: item.original) else { left.append(item); continue }
            do {
                try fm.createDirectory(atPath: (item.original as NSString).deletingLastPathComponent,
                                       withIntermediateDirectories: true)
                try fm.moveItem(atPath: item.trashed, toPath: item.original)
                restored += 1
            } catch { left.append(item) }
        }
        var entries = ScanStore.loadLog()
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            if left.isEmpty { entries.remove(at: i) } else { entries[i].items = left }
        }
        ScanStore.saveLog(entries)
        log = entries
        message = left.isEmpty ? "Put back \(restored) item\(restored == 1 ? "" : "s")"
            : "Put back \(restored); \(left.count) could not be moved. Open the Trash to restore them."
    }

    func reveal(_ url: URL) {
        guard !Env.isTest else { Shell.run("/usr/bin/open", ["-R", url.path]); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: daily scan

    func dailyScanIfDue(now: Date = Date(), onMains: Bool? = nil) {
        guard d.bool(forKey: "cleanup.dailyScan"), !scanning, !cleaning else { return }
        if let lastScan, now.timeIntervalSince(lastScan) < 86400 { return }
        let b = BatteryReader.read()
        guard onMains ?? (!b.present || b.onAC) else { return }
        scan()
    }
}
