import SwiftUI

enum HistoryRange: String, CaseIterable, Identifiable {
    case hour, day, week
    var id: String { rawValue }
    var title: String { switch self { case .hour: "Last hour"; case .day: "Last 24 hours"; case .week: "Last 7 days" } }
    var seconds: TimeInterval { switch self { case .hour: 3600; case .day: 86400; case .week: 7 * 86400 } }
}

/// Feeds live samples into HistoryStore and loads them back for the History window.
@MainActor
final class HistoryModel: ObservableObject {
    static let shared = HistoryModel()

    private(set) var store: HistoryStore
    private var directory: URL
    @Published private(set) var samples: [HistorySample] = []
    @Published private(set) var loading = false
    private var lastPrune = Date.distantPast
    private var loadGeneration = 0

    /// Most points a graph draws; a week of minutes is reduced to this.
    nonisolated static let maxPoints = 240

    init() {
        directory = Env.support
        store = HistoryStore(directory: Env.support)
    }

    var enabled: Bool { UserDefaults.standard.bool(forKey: "history.enabled") }
    var range: HistoryRange {
        get { HistoryRange(rawValue: UserDefaults.standard.string(forKey: "history.range") ?? "") ?? .day }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "history.range"); objectWillChange.send() }
    }

    /// Tests move the support folder; follow it.
    private func followSupportFolder() {
        guard directory != Env.support else { return }
        store.flush()
        directory = Env.support
        store = HistoryStore(directory: Env.support)
        samples = []
    }

    /// Called after every live sample.
    func record(_ m: Monitor, at now: Date = Date()) {
        guard enabled else { return }
        followSupportFolder()
        store.add(HistorySample(at: now, cpu: m.cpuTotal, memory: m.memory.fraction, gpu: m.gpuUtil,
                                diskRead: m.diskReadRate, diskWrite: m.diskWriteRate,
                                netDown: m.network.downRate, netUp: m.network.upRate,
                                topCPU: m.topCPU.first?.name ?? "", topMemory: m.topMemory.first?.name ?? ""))
        if now.timeIntervalSince(lastPrune) > 6 * 3600 {
            lastPrune = now
            let s = store
            DispatchQueue.global(qos: .utility).async { s.prune(now: now) }
        }
    }

    func flush() { store.flush() }

    /// Loads the chosen range off the main thread. `done` is called on the main actor.
    func reload(now: Date = Date(), _ done: (@MainActor () -> Void)? = nil) {
        followSupportFolder()
        loadGeneration += 1
        let gen = loadGeneration, s = store, since = now.addingTimeInterval(-range.seconds)
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            s.flush()
            let loaded = HistoryStore.downsample(s.load(since: since), maxPoints: Self.maxPoints)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard gen == self.loadGeneration else { return }
                    self.samples = loaded
                    self.loading = false
                    done?()
                }
            }
        }
    }

    /// The stored sample closest to a point along the graph (0 = oldest, 1 = newest).
    func sample(at fraction: Double) -> HistorySample? {
        guard !samples.isEmpty else { return nil }
        let i = Int((min(max(fraction, 0), 1) * Double(samples.count - 1)).rounded())
        return samples[i]
    }

    var summary: String {
        if loading { return "Loading…" }
        guard let first = samples.first, let last = samples.last else {
            return enabled ? "No history yet. It builds up while Mac Monitor runs." : "History is turned off in Settings."
        }
        let f = DateFormatter()
        f.dateStyle = range == .week ? .short : .none
        f.timeStyle = .short
        return "\(f.string(from: first.at)) to \(f.string(from: last.at))"
    }
}
