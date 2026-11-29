import SwiftUI

/// The History window: how CPU, memory, GPU, disk and network looked over the last hour, day or week.
struct HistoryView: View {
    @EnvironmentObject var model: HistoryModel
    /// 0 = oldest, 1 = newest. The moment shown under the graphs.
    @State private var position = 1.0

    private static let momentFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text(model.summary)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if !model.samples.isEmpty {
                metrics
                momentRow
            }
        }
        .padding(16)
        .onAppear { model.reload() }
    }

    // MARK: pieces

    private var header: some View {
        HStack(spacing: 8) {
            ForEach(HistoryRange.allCases) { r in
                ChoiceButton(title: r.title, selected: model.range == r) {
                    model.range = r
                    model.reload()
                }
                .accessibilityLabel("Range \(r.title)")
                .accessibilityAddTraits(model.range == r ? .isSelected : [])
            }
            Spacer()
            if model.loading {
                ProgressView().controlSize(.small)
            }
            Button("Refresh") { model.reload() }
        }
    }

    private var metrics: some View {
        let s = model.samples
        return VStack(alignment: .leading, spacing: 12) {
            metric("CPU", values: s.map(\.cpu), color: .blue, format: pct)
            metric("Memory", values: s.map(\.memory), color: .purple, format: pct)
            metric("GPU", values: s.map(\.gpu), color: .green, format: pct)
            let disk = s.map { $0.diskRead + $0.diskWrite }
            metric("Disk", values: disk, drawn: normalized(disk), color: .orange, format: fmtRate)
            let network = s.map { $0.netDown + $0.netUp }
            metric("Network", values: network, drawn: normalized(network), color: .cyan, format: fmtRate)
        }
    }

    /// One metric: its title, its graph, and the average and peak of the stored values.
    /// `drawn` is what the graph shows (0…1); `values` is what the numbers are about.
    private func metric(_ name: String, values: [Double], drawn: [Double]? = nil,
                        color: Color, format: (Double) -> String) -> some View {
        let s = Self.stats(values)
        let line = "\(name) average \(format(s.average)), peak \(format(s.peak))"
        return VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: 12, weight: .medium))
            Sparkline(values: drawn ?? values, color: color, capacity: max(values.count, 2))
                .frame(height: 44)
            Text(line)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityLabel(line)
        }
    }

    /// Step between two neighbouring stored samples along the position slider.
    private var step: Double { 1 / Double(max(1, model.samples.count - 1)) }

    private var momentRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Earlier") { position = max(0, position - step) }
                    .disabled(position <= 0)
                Button("Later") { position = min(1, position + step) }
                    .disabled(position >= 1)
            }
            if let moment = model.sample(at: position) {
                Text(Self.moment(moment))
                    .font(.system(size: 11))
                    .accessibilityLabel("Selected moment")
                    .accessibilityValue(Self.moment(moment))
            }
        }
    }

    // MARK: pure helpers

    /// Average and peak of a list of values; (0, 0) for none.
    static func stats(_ values: [Double]) -> (average: Double, peak: Double) {
        guard !values.isEmpty else { return (0, 0) }
        return (values.reduce(0, +) / Double(values.count), values.max() ?? 0)
    }

    /// One line describing a stored sample: time, CPU, memory and the top process names when known.
    static func moment(_ s: HistorySample) -> String {
        var text = "\(momentFormatter.string(from: s.at)) · CPU \(pct(s.cpu)) · Memory \(pct(s.memory))"
        if !s.topCPU.isEmpty { text += " · Top CPU: \(s.topCPU)" }
        if !s.topMemory.isEmpty { text += " · Top memory: \(s.topMemory)" }
        return text
    }
}

/// Reports a check, printing the whole window tree when the control it looks for is missing.
@MainActor
private func expectShown(_ condition: Bool, _ what: String, _ w: UIWindow) {
    UITest.expect(condition, condition ? what : "\(what)\n\(w.dump())")
}

/// The text of the "Selected moment" element, if the window shows one.
@MainActor
private func momentText(_ w: UIWindow) -> String? {
    w.texts().first { $0.contains("Selected moment") }
}

extension UITest {
    static func historyWindow() {
        let hm = HistoryModel.shared
        let d = UserDefaults.standard
        d.set(true, forKey: "history.enabled")
        d.set("day", forKey: "history.range")
        // The model is a singleton that follows the sandbox folder on its next use; make it follow now.
        hm.reload()
        expect(waitUntil { !hm.loading }, "the model finishes its first load")

        // stats
        expect(HistoryView.stats([]).average == 0 && HistoryView.stats([]).peak == 0, "stats of nothing is (0, 0)")
        let st = HistoryView.stats([0.2, 0.4, 0.9])
        expect(abs(st.average - 0.5) < 1e-9, "stats average is the mean")
        expect(abs(st.peak - 0.9) < 1e-9, "stats peak is the largest value")
        expect(abs(HistoryView.stats([7]).average - 7) < 1e-9 && HistoryView.stats([7]).peak == 7, "stats of one value")

        // empty
        let w = UIWindow(HistoryView().environmentObject(hm), width: 520, height: 720)
        expect(waitUntil { !hm.loading }, "the empty window finishes loading")
        UITest.wait()
        expectShown(w.hasText("No history yet"), "empty: says there is no history yet", w)
        expectShown(w.has("Range Last hour"), "empty: Last hour range button exists", w)
        expectShown(w.has("Range Last 24 hours"), "empty: Last 24 hours range button exists", w)
        expectShown(w.has("Range Last 7 days"), "empty: Last 7 days range button exists", w)
        expectShown(w.has("Refresh"), "empty: Refresh button exists", w)
        expectShown(!w.hasText("Selected moment"), "empty: no selected moment", w)

        // disabled
        d.set(false, forKey: "history.enabled")
        expectShown(w.press("Refresh"), "disabled: Refresh is pressed", w)
        expectShown(waitUntil { w.hasText("turned off") }, "disabled: says history is turned off", w)
        d.set(true, forKey: "history.enabled")

        // fill the store with known data: 120 minutes, one spike at minute 60
        let now = Date()
        for i in 0..<120 {
            let spike = i == 60
            hm.store.add(HistorySample(at: now - Double(119 - i) * 60,
                                       cpu: spike ? 0.95 : 0.25, memory: 0.5, gpu: 0.1,
                                       diskRead: 1000, diskWrite: 3000, netDown: 2000, netUp: 500,
                                       topCPU: spike ? "Spike" : "Alpha", topMemory: "Beta"))
        }
        hm.flush()

        expectShown(w.press("Range Last 24 hours"), "filled: Last 24 hours is pressed", w)
        expectShown(w.press("Refresh"), "filled: Refresh is pressed", w)
        expect(waitUntil { !hm.loading && !hm.samples.isEmpty }, "filled: samples load")
        UITest.wait()
        expect((118...121).contains(hm.samples.count), "filled: about 120 samples load, got \(hm.samples.count)")
        expectShown(w.hasText("CPU average"), "filled: CPU line shows", w)
        expectShown(w.hasText("Memory average 50%"), "filled: Memory average is 50%", w)
        expectShown(w.hasText("GPU average 10%"), "filled: GPU average is 10%", w)
        expectShown(w.hasText("Disk average"), "filled: Disk line shows", w)
        expectShown(w.hasText("Disk average 4.0 KB/s"), "filled: Disk average is 4.0 KB/s", w)
        expectShown(w.hasText("Network average"), "filled: Network line shows", w)
        expectShown(w.hasText("Network average 2.5 KB/s"), "filled: Network average is 2.5 KB/s", w)
        expectShown(w.hasText("peak 95%"), "filled: CPU peak is 95%", w)
        expectShown(w.hasText("Selected moment"), "filled: selected moment shows", w)
        expectShown(w.hasText("Top CPU: Alpha"), "filled: newest moment names the top CPU process", w)
        expectShown(w.hasText("Top memory: Beta"), "filled: newest moment names the top memory process", w)

        // range buttons
        expectShown(w.press("Range Last hour"), "range: Last hour is pressed", w)
        expect(d.string(forKey: "history.range") == "hour", "range: Last hour is saved")
        expect(waitUntil { !hm.loading }, "range: hour reload finishes")
        expect((58...62).contains(hm.samples.count), "range: last hour has 58 to 62 samples, got \(hm.samples.count)")
        expectShown(w.press("Range Last 7 days"), "range: Last 7 days is pressed", w)
        expect(d.string(forKey: "history.range") == "week", "range: Last 7 days is saved")
        expect(waitUntil { !hm.loading }, "range: week reload finishes")
        expect((118...121).contains(hm.samples.count), "range: last 7 days has about 120 samples, got \(hm.samples.count)")
        expect(hm.range == .week, "range: the model reports the week range")

        // earlier and later
        let newest = momentText(w)
        expect(newest != nil, "moments: a selected moment is shown at the newest position")
        expectShown(w.press("Later"), "moments: Later is pressed at the newest position", w)
        expect(momentText(w) == newest, "moments: Later at the newest position changes nothing")
        for _ in 0..<3 { expectShown(w.press("Earlier"), "moments: Earlier is pressed", w) }
        let older = momentText(w)
        expect(older != nil && older != newest, "moments: Earlier changes the selected moment")
        for _ in 0..<3 { expectShown(w.press("Later"), "moments: Later is pressed", w) }
        expect(momentText(w) == newest, "moments: three Later presses return to the newest moment")
        for _ in 0..<200 { w.press("Earlier") }
        UITest.wait()
        if let oldest = hm.sample(at: 0) {
            expectShown(w.hasText(HistoryView.moment(oldest)), "moments: 200 Earlier presses end at the oldest sample", w)
        } else {
            expect(false, "moments: there is an oldest sample")
        }

        // downsampling: 3 more days of minute samples, then the week range
        for i in 0..<4320 {
            hm.store.add(HistorySample(at: now - Double(4320 - i) * 60, cpu: 0.4, memory: 0.4, gpu: 0.2,
                                       diskRead: 500, diskWrite: 500, netDown: 100, netUp: 100,
                                       topCPU: "Gamma", topMemory: "Delta"))
        }
        hm.flush()
        expectShown(w.press("Range Last 7 days"), "downsample: Last 7 days is pressed", w)
        expectShown(w.press("Refresh"), "downsample: Refresh is pressed", w)
        expect(waitUntil { !hm.loading && !hm.samples.isEmpty }, "downsample: the week loads")
        expect(hm.samples.count <= HistoryModel.maxPoints && hm.samples.count > 0,
               "downsample: at most \(HistoryModel.maxPoints) points, got \(hm.samples.count)")
        expect(zip(hm.samples, hm.samples.dropFirst()).allSatisfy { $0.at <= $1.at },
               "downsample: points are in time order")

        // corrupt file: a garbage line in the newest day file
        let folder = Env.support.appendingPathComponent("history", isDirectory: true)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }
        if let newestDay = names.max() {
            let url = folder.appendingPathComponent(newestDay)
            if var data = try? Data(contentsOf: url) {
                data.append(Data("{ this line is not a sample\n".utf8))
                try? data.write(to: url)
            }
        }
        expect(!names.isEmpty, "corrupt: a day file exists to damage")
        expectShown(w.press("Refresh"), "corrupt: Refresh is pressed", w)
        expect(waitUntil { !hm.loading && !hm.samples.isEmpty }, "corrupt: samples still load")
        expect(hm.samples.count > 0, "corrupt: good lines still show, got \(hm.samples.count)")

        // a stored range that does not exist falls back to the day
        d.set("nonsense", forKey: "history.range")
        expect(hm.range == .day, "bad range: an unknown stored range falls back to the day")
        d.set("day", forKey: "history.range")
    }
}
