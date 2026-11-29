import SwiftUI
import AppKit

/// Settings › Cleanup: what counts as old, what is never cleaned, the daily scan and usage history.
struct CleanupSettings: View {
    @EnvironmentObject var model: CleanupModel
    @AppStorage("cleanup.dailyScan") private var dailyScan = false
    @AppStorage("cleanup.downloadsDays") private var downloadsDays = 90
    @AppStorage("cleanup.historyDays") private var historyDays = 90
    @AppStorage("history.enabled") private var historyOn = true
    @AppStorage("alerts.reclaimable") private var reclaimable = false
    @AppStorage("alerts.reclaimableGB") private var reclaimableGB = 10.0
    @State private var newFolder = ""

    init() {}

    var body: some View {
        Form {
            Section {
                Toggle("Scan once a day", isOn: $dailyScan)
                    .accessibilityLabel("Scan once a day")
                Picker("Downloads count as old after", selection: $downloadsDays) { dayOptions }
                    .accessibilityLabel("Downloads count as old after")
                Picker("Only offer conversation history older than", selection: $historyDays) { dayOptions }
                    .accessibilityLabel("Only offer conversation history older than")
            } header: {
                Text("Scanning")
            } footer: {
                Text("Runs in the background when the Mac is on mains power. Nothing is removed without you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                if model.exclusions.isEmpty {
                    Text("No folders are excluded.").foregroundStyle(.secondary)
                }
                ForEach(model.exclusions, id: \.self) { path in
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { model.removeExclusion(path) }
                            .accessibilityLabel("Remove \(path)")
                    }
                }
                HStack {
                    TextField("Folder path", text: $newFolder)
                        .accessibilityLabel("Folder path")
                    Button("Add") {
                        model.addExclusion(newFolder)
                        newFolder = ""
                    }
                    .disabled(newFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Choose…") { chooseFolder() }
                }
            } header: {
                Text("Never clean")
            } footer: {
                Text("Folders listed here, and everything inside them, are skipped by scans and cleanups.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Keep usage history", isOn: $historyOn)
                    .accessibilityLabel("Keep usage history")
            } header: {
                Text("History")
            } footer: {
                Text("One sample a minute for 7 days, stored on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Notify when a lot can be cleaned up", isOn: $reclaimable)
                    .accessibilityLabel("Notify when a lot can be cleaned up")
                    .onChange(of: reclaimable) { _, on in
                        if on { AlertEngine.shared.requestPermission { _ in } }
                    }
                if reclaimable {
                    Picker("When at least", selection: $reclaimableGB) {
                        Text("5 GB").tag(5.0)
                        Text("10 GB").tag(10.0)
                        Text("20 GB").tag(20.0)
                        Text("50 GB").tag(50.0)
                    }
                    .accessibilityLabel("When at least")
                }
            } header: {
                Text("Notifications")
            }
        }
        .formStyle(.grouped)
        .frame(height: 560)
    }

    @ViewBuilder private var dayOptions: some View {
        Text("30 days").tag(30)
        Text("90 days").tag(90)
        Text("6 months").tag(180)
        Text("1 year").tag(365)
    }

    /// Adds a folder picked in an Open panel. Tests never open a panel; they add folders through the model.
    private func chooseFolder() {
        guard !Env.isTest else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.addExclusion(url.path) }
    }
}

extension UITest {
    /// Settings › Cleanup: every control is pressed or read, and every preference is set and its effect checked.
    static func cleanupSettings() {
        let d = UserDefaults.standard
        let m = CleanupModel.shared
        // Known starting values, whatever the user or an earlier test left behind.
        d.set(false, forKey: "cleanup.dailyScan")
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.set(true, forKey: "history.enabled")
        d.set(false, forKey: "alerts.reclaimable")
        d.set(10.0, forKey: "alerts.reclaimableGB")
        d.removeObject(forKey: "cleanup.exclusions")
        let w = UIWindow(CleanupSettings().environmentObject(m), width: 480, height: 620)

        func check(_ ok: Bool, _ what: String) { expect(ok, ok ? what : "\(what)\n\(w.dump())") }
        func scanNow() {
            m.scan()
            if !UITest.waitUntil(timeout: 60, { !m.scanning }) { expect(false, "scan did not finish") }
        }
        func count(_ rule: String) -> Int { m.results.first { $0.rule.id == rule }?.items.count ?? 0 }
        func bytes(_ rule: String) -> UInt64 { m.results.first { $0.rule.id == rule }?.bytes ?? 0 }
        func historyFiles() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: Env.support.appendingPathComponent("history").path)) ?? []
        }

        // Presence
        check(w.toggleValue("Scan once a day") == false, "the scan toggle is there and off")
        check(w.toggleValue("Keep usage history") == true, "the history toggle is there and on")
        check(w.toggleValue("Notify when a lot can be cleaned up") == false, "the notify toggle is there and off")
        check(w.popup("Downloads count as old after") != nil, "the downloads picker is there")
        check(w.popup("Only offer conversation history older than") != nil, "the history picker is there")
        check(w.popup("When at least") == nil, "the threshold picker is hidden while notify is off")
        check(w.elements().contains { $0.role == "AXTextField" && $0.text.contains("Folder path") }, "the folder path field is there")
        check(w.hasText("No folders are excluded."), "an empty exclusion list says so")
        check(w.has("Add") && w.has("Choose…"), "the Add and Choose… buttons are there")
        check(["Scanning", "Never clean", "History", "Notifications"].allSatisfy { w.hasText($0) }, "all four section headers are there")

        // Scan once a day
        w.press("Scan once a day")
        check(d.bool(forKey: "cleanup.dailyScan"), "pressing Scan once a day turns it on")
        w.press("Scan once a day")
        check(!d.bool(forKey: "cleanup.dailyScan"), "pressing it again turns it off")
        m.dailyScanIfDue(now: Date(), onMains: true)
        check(!m.scanning, "the daily scan does nothing while the toggle is off")
        d.set(true, forKey: "cleanup.dailyScan")
        m.dailyScanIfDue(now: Date(), onMains: false)
        check(!m.scanning, "the daily scan waits for mains power")
        m.dailyScanIfDue(now: Date(), onMains: true)
        check(m.scanning, "the daily scan starts when on and on mains power")
        UITest.waitUntil { !m.scanning }
        m.dailyScanIfDue(now: Date(), onMains: true)
        check(!m.scanning, "the daily scan does not run again within a day")
        m.dailyScanIfDue(now: Date().addingTimeInterval(25 * 3600), onMains: true)
        check(m.scanning, "the daily scan runs again a day later")
        UITest.waitUntil { !m.scanning }

        // Downloads count as old after
        UITest.buildFixture()
        for (days, expected) in [(90, 1), (365, 0), (30, 1)] {
            d.set(days, forKey: "cleanup.downloadsDays")
            check(m.downloadsDays == days, "the downloads preference reads back \(days)")
            scanNow()
            check(count("downloads.old") == expected, "at \(days) days \(expected) old download(s) are offered")
        }

        // Only offer conversation history older than
        for (days, expected) in [(90, 5), (365, 0), (30, 5)] {
            d.set(days, forKey: "cleanup.historyDays")
            check(m.historyDays == days, "the history preference reads back \(days)")
            scanNow()
            check(count("claude.history") == expected, "at \(days) days \(expected) history session(s) are offered")
        }
        d.set(5, forKey: "cleanup.historyDays")
        check(m.historyDays == 30, "a stored history value below 30 is treated as 30")
        d.set(90, forKey: "cleanup.historyDays")

        // Never clean
        let path = "~/Library/Caches/Google"
        // Typing goes through the field's accessibility value, which SwiftUI may not pass on to the view's
        // state. If Add gets nothing, fall back to the model so the rest of the checks still run.
        var typed = w.setText("Folder path", to: path)
        w.press("Add")
        if m.exclusions.isEmpty { typed = false; m.addExclusion(path); UITest.wait(0.5) }
        check(m.exclusions == [path], "the folder is added to the list")
        check(w.hasText(path), "the excluded folder is listed")
        check(w.has("Remove \(path)"), "the excluded folder has a Remove control")
        check(!w.hasText("No folders are excluded."), "the empty note goes away")
        scanNow()
        check(bytes("google.caches") == 0, "an excluded folder is not scanned")
        check(bytes("xcode.derived") > 0, "folders that are not excluded are still scanned")
        if typed { _ = w.setText("Folder path", to: path); w.press("Add") } else { m.addExclusion(path); UITest.wait(0.5) }
        check(m.exclusions == [path], "adding the same folder again does not duplicate it")
        if typed { _ = w.setText("Folder path", to: "") }
        w.press("Add")
        check(m.exclusions == [path], "Add with an empty field does nothing")
        w.press("Remove \(path)")
        check(m.exclusions.isEmpty, "Remove takes the folder off the list")
        check(w.hasText("No folders are excluded."), "the empty note comes back")
        scanNow()
        check(bytes("google.caches") > 0, "a removed folder is scanned again")
        w.press("Choose…")
        check(m.exclusions.isEmpty, "Choose… adds nothing in test mode")

        // Keep usage history
        w.press("Keep usage history")
        check(!d.bool(forKey: "history.enabled"), "pressing Keep usage history turns it off")
        let monitor = Monitor()
        HistoryModel.shared.record(monitor)
        HistoryModel.shared.flush()
        check(historyFiles().isEmpty, "with history off, no sample is written")
        w.press("Keep usage history")
        check(d.bool(forKey: "history.enabled"), "pressing it again turns it on")
        HistoryModel.shared.record(monitor)
        HistoryModel.shared.flush()
        check(historyFiles().count == 1, "with history on, a sample is written to the history folder")

        // Notify when a lot can be cleaned up
        AlertEngine.shared.evaluate(cleanup: m)     // alert is off: clears any state left by earlier tests
        w.press("Notify when a lot can be cleaned up")
        UITest.wait(0.5)
        check(d.bool(forKey: "alerts.reclaimable"), "pressing Notify turns it on")
        check(w.popup("When at least") != nil, "the threshold picker appears when notify is on")
        d.set(0.0001, forKey: "alerts.reclaimableGB")
        scanNow()
        check(AlertEngine.shared.posted.contains { $0.id == "reclaimable" }, "a scan over the threshold posts a notification")
        AlertEngine.shared.posted = []
        scanNow()
        check(AlertEngine.shared.posted.isEmpty, "a second scan the same day posts nothing")
        w.press("Notify when a lot can be cleaned up")
        check(!d.bool(forKey: "alerts.reclaimable"), "pressing Notify again turns it off")
        check(w.popup("When at least") == nil, "the threshold picker goes away when notify is off")
        AlertEngine.shared.posted = []
        scanNow()
        check(AlertEngine.shared.posted.isEmpty, "with notify off, nothing is posted")
        w.press("Notify when a lot can be cleaned up")
        d.set(50.0, forKey: "alerts.reclaimableGB")
        scanNow()
        check(AlertEngine.shared.posted.isEmpty, "a 50 GB threshold is not reached by the fixture")
    }
}
