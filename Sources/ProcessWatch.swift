import SwiftUI
import AppKit

/// Process Watch: looks at the process list once a minute (every 5 s while its card is on screen)
/// and publishes the things worth a look: long-running or orphaned processes, steady memory growth,
/// many copies of one program, booted simulators, and listening ports.
@MainActor
final class ProcessWatch: ObservableObject {
    static let shared = ProcessWatch()

    @Published private(set) var flags: [ProcessFlag] = []
    @Published private(set) var ports: [PortEntry] = []
    @Published private(set) var hasRun = false
    /// Running AI tools, one row per tool.
    @Published private(set) var agents: [AgentRow] = []

    private var history = FootprintHistory()
    private var timer: Timer?
    private var inFlight = false
    private var visibleRefs = 0
    private let d = UserDefaults.standard

    /// Memory growth worth flagging: at least this much, over at least this long.
    private static let growthBytes: UInt64 = 300 * 1_048_576
    private static let growthWindow: TimeInterval = 3600

    init() {
        guard !Snapshot.isActive else { return }
        reschedule()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reschedule() }
        }
    }

    private var enabled: Bool { d.bool(forKey: "watch.enabled") }
    private var isVisible: Bool { visibleRefs > 0 }

    /// The Insights card calls this as it appears and disappears, like Monitor.setDetailVisible.
    func setVisible(_ visible: Bool) {
        visibleRefs = max(0, visibleRefs + (visible ? 1 : -1))
        reschedule()
        if visible { refresh() }
    }

    private var interval: TimeInterval = 0

    /// One slow timer normally; a faster one only while the card is on screen. None when turned off.
    private func reschedule() {
        let wanted: TimeInterval = !enabled ? 0 : isVisible ? 5 : 60
        guard wanted != interval else { return }
        interval = wanted
        timer?.invalidate(); timer = nil
        guard wanted > 0 else { flags = []; ports = []; agents = []; hasRun = false; return }
        let t = Timer(timeInterval: wanted, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = wanted * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    /// Forgets everything seen so far (tests start each case clean).
    func reset() { history = FootprintHistory(); flags = []; ports = []; agents = []; hasRun = false }

    var limits: WatchLimits {
        var l = WatchLimits()
        if let v = d.object(forKey: "watch.longHours") as? Double, v > 0 { l.longHours = v }
        if let v = d.object(forKey: "watch.longMB") as? Double, v > 0 { l.longMB = v }
        return l
    }

    /// Gathers the process list (and ports, while visible) off the main thread, then applies the rules.
    func refresh(_ done: (@MainActor () -> Void)? = nil) {
        guard !inFlight else { return }
        inFlight = true
        let wantPorts = isVisible || done != nil
        let own = getpid()
        DispatchQueue.global(qos: .utility).async {
            let list = ProcessInspector.snapshot().filter { $0.pid != own }
            let ports = wantPorts ? PortScanner.listening() : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.inFlight = false
                    self.ingest(list, ports: ports)
                    done?()
                }
            }
        }
    }

    /// Applies the rules to a process list. Also the entry point for tests, which pass a made-up list.
    func ingest(_ raw: [ProcessDetail], ports newPorts: [PortEntry]?, at now: Date = Date()) {
        guard !raw.isEmpty else { return }        // ps failed: keep what we had
        var seen = Set<Int32>()
        let list = raw.filter { seen.insert($0.pid).inserted }     // one row per pid, whatever the source says
        history.record(list, at: now)
        agents = AgentGrouping.rows(list)
        let growing = history.growing(minBytes: Self.growthBytes, over: Self.growthWindow)
        let regular = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        flags = WatchRules.flags(list, growing: growing, limits: limits, me: getuid(), regularApps: regular)
        if let newPorts { ports = newPorts }
        hasRun = true
        AlertEngine.shared.evaluate(watch: self)
    }

    /// Flags the user can act on first, for the card's one-line summary.
    var summary: String {
        guard hasRun else { return "Checking…" }
        return flags.isEmpty ? "Nothing needs attention" : "\(flags.count) thing\(flags.count == 1 ? "" : "s") to look at"
    }

    /// Memory held by everything flagged, counting each process once.
    var flaggedMemory: UInt64 {
        var seen = Set<Int32>(), total: UInt64 = 0
        for f in flags where f.kind != .growing {
            let fresh = f.pids.filter { seen.insert($0).inserted }
            if fresh.count == f.pids.count { total += f.memory }
        }
        return total
    }
}
