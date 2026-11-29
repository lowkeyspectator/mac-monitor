import Foundation

// Shared data types for Process Watch. Data only: the code that fills and reads these
// lives in ProcessInspector, WatchRules, PortScanner, FootprintHistory and ProcessWatch.

/// One running process, with the fields Process Watch needs beyond `ProcessEntry`.
struct ProcessDetail: Identifiable {
    var pid: Int32, ppid: Int32, uid: UInt32
    var name: String            // from processName(_:), else the ps command name
    var path: String            // full executable path; "" if unreadable
    var hasTTY: Bool            // attached to a terminal
    var age: TimeInterval       // seconds since the process started
    var cpuTime: Double         // total CPU seconds used so far
    var memory: UInt64          // physical footprint where readable, else resident size
    var resident: UInt64 = 0    // resident size; 0 if unknown
    var id: Int32 { pid }
}

enum FlagKind: String, CaseIterable {
    case longRunning, orphan, growing, duplicates, simulators, container
}

/// What the user can do about a flag.
enum WatchAction {
    case quitApp(pid: Int32)          // a regular app: ask it to quit
    case terminate(pids: [Int32])     // background processes: SIGTERM after confirmation
    case shutdownSimulators           // xcrun simctl shutdown all
    case none
}

/// Something worth the user's attention: one row in the Insights card.
struct ProcessFlag: Identifiable {
    var kind: FlagKind
    var title: String           // "iOS Simulator"
    var detail: String          // "475 processes · 1.9 GB · running 1d 20h"
    var pids: [Int32]
    var memory: UInt64          // combined, in bytes
    var action: WatchAction
    var id: String              // kind plus a stable key, so rows don't reshuffle between refreshes
}

/// Thresholds for WatchRules. Defaults match the preferences registered in Prefs.
struct WatchLimits {
    var longHours = 24.0        // longRunning: at least this old…
    var longMB = 200.0          // …and using at least this much memory
    var orphanHours = 1.0
    var dupCount = 3            // duplicates: at least this many copies…
    var dupMB = 1000.0          // …using at least this much memory together
    var simulatorHours = 6.0
}

/// A TCP port a process is listening on.
struct PortEntry: Identifiable {
    var pid: Int32, name: String, port: Int, address: String
    var id: String { "\(pid):\(port)" }
}

/// "1d 20h", "3h 12m", "45m": a process age, shortest sensible form.
func fmtAge(_ seconds: TimeInterval) -> String {
    let s = Int(max(0, seconds))
    let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
    if d > 0 { return "\(d)d \(h)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(max(1, m))m"
}

// MARK: - Cleanup

/// How careful to be with what a rule matches.
enum Risk: Int, Comparable, Codable {
    case safe          // regenerates on its own; selected by default
    case review        // probably unwanted, but look first; never selected by default
    case userData      // the user's own data (conversation history); needs a separate confirmation
    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    var label: String { switch self { case .safe: "Safe"; case .review: "Review"; case .userData: "Your data" } }
}

enum CleanCategory: String, CaseIterable, Codable, Identifiable {
    case devCaches, appCaches, temp, downloads, aiTools
    var id: String { rawValue }
    var title: String {
        switch self {
        case .devCaches: "Developer caches"; case .appCaches: "App caches"; case .temp: "Temporary files"
        case .downloads: "Downloads"; case .aiTools: "AI tools"
        }
    }
    var symbol: String {
        switch self {
        case .devCaches: "hammer"; case .appCaches: "app.badge"; case .temp: "clock.arrow.circlepath"
        case .downloads: "arrow.down.circle"; case .aiTools: "sparkles"
        }
    }
}

/// How a rule's matches are removed. The app itself never deletes: it moves to the Trash,
/// runs the owning tool's own cleanup command, or only shows the item in Finder.
enum CleanMethod: Equatable {
    case trash
    case command(tool: String, args: [String])   // tool is a bare name ("brew"); Cleaner resolves it from an allowlist
    case reveal
}

/// One thing the scanner looks for. Rules are plain data.
struct ScanRule: Identifiable {
    var id: String               // "brew.cache"
    var title: String            // "Homebrew downloads"
    var category: CleanCategory
    var tool: String? = nil      // "Claude", "Codex"…; nil outside the AI tools module
    /// Patterns. "~/" means the home folder. "*" matches within one path component.
    /// Each path that matches is one item, so "~/Library/Caches/Google/*" yields that folder's children.
    var paths: [String]
    var olderThanDays: Int? = nil    // keep only items not modified for this many days
    var keepNewest: Int = 0          // always leave out the N most recently modified items
    var risk: Risk
    var method: CleanMethod
    var note: String             // one sentence shown to the user
}

struct ScanItem: Identifiable, Equatable {
    var url: URL, bytes: UInt64, modified: Date
    var id: URL { url }
}

struct ScanResult: Identifiable {
    var rule: ScanRule
    var items: [ScanItem]        // largest first
    var bytes: UInt64            // sum of items
    var scannedAt: Date
    var id: String { rule.id }
}

/// What ScanStore keeps between launches, so the last totals show before a new scan.
struct CachedScan: Codable, Equatable {
    var ruleID: String, bytes: UInt64, itemCount: Int, scannedAt: Date
}

struct TrashedItem: Codable, Equatable {
    var original: String         // where it was
    var trashed: String          // where it is in the Trash; "" if unknown
}

struct CleanupLogEntry: Codable, Identifiable, Equatable {
    var id: UUID, at: Date, ruleID: String, title: String, bytes: UInt64
    var items: [TrashedItem]     // empty for command rules
    var command: String?         // the command that ran, for command rules
}

/// Result of cleaning one ScanResult.
struct CleanOutcome {
    var freed: UInt64 = 0
    var removed: [TrashedItem] = []
    var refused: [String] = []   // paths PathGuard would not allow
    var failed: [String] = []    // paths (or the command) that could not be removed
    var command: String? = nil
    var log: CleanupLogEntry? = nil      // nil for a dry run or when nothing was removed
}

/// One AI tool's running processes, for the Insights card and the AI Tools window.
struct AgentRow: Identifiable, Equatable {
    var tool: String, count: Int, memory: UInt64, oldestAge: TimeInterval
    var id: String { tool }
}

/// One minute of history: averages of what the panel shows.
struct HistorySample: Codable, Equatable {
    var at: Date
    var cpu: Double, memory: Double, gpu: Double          // 0…1
    var diskRead: Double, diskWrite: Double               // bytes per second
    var netDown: Double, netUp: Double                    // bytes per second
    var topCPU: String, topMemory: String                 // process names; "" if unknown
}

/// Adds two sizes without ever overflowing (a nonsense reading must not crash the app).
func saturating(_ a: UInt64, _ b: UInt64) -> UInt64 {
    let (sum, overflow) = a.addingReportingOverflow(b)
    return overflow ? .max : sum
}
