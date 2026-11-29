import SwiftUI
import AppKit

extension UITest {
    /// One session through the Cleanup features against one fixture: the three tabs, a selection shared
    /// between them, one cleanup across both, what survives a relaunch, Put Back, scan-on-open, the daily
    /// scan, the reclaimable alert, alert timing by moving the clock, Process Watch as JSON, the exclusion
    /// list, and a protected file that is never trashed.
    static func journey() {
        let d = UserDefaults.standard
        let m = CleanupModel.shared, pw = ProcessWatch.shared
        // The monitor's own timer must not feed the alert engine: the alert steps call evaluate by hand.
        let monitor = Monitor()
        monitor.onSample = nil

        d.set("storage", forKey: "cleanup.tab")
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.set(false, forKey: "cleanup.dailyScan")
        d.set(true, forKey: "history.enabled")
        journeySetAlerts([])
        d.removeObject(forKey: "cleanup.exclusions")

        // MARK: 1. Window and tabs

        buildFixture()
        let w = UIWindow(CleanupWindow().environmentObject(m).environmentObject(pw), width: 580, height: 900)
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "opening the window starts a scan by itself\n" + w.dump())
        expect(w.has("Tab Storage") && w.has("Tab AI Tools") && w.has("Tab Recent Cleanups"),
               "the three tab buttons are shown\n" + w.dump())
        expect(w.hasText("Developer caches") && !w.hasText("AI tools") && !w.hasText("Recent cleanups"),
               "Storage is shown first, with the others hidden\n" + w.dump())

        expect(w.press("Tab AI Tools"), "Tab AI Tools is pressed\n" + w.dump())
        expect(waitUntil { w.hasText("AI tools") }, "the AI Tools tab shows its header\n" + w.dump())
        expect(d.string(forKey: "cleanup.tab") == "aiTools", "the AI Tools tab stores aiTools")
        expect(!w.hasText("Developer caches") && !w.hasText("Recent cleanups"),
               "the AI Tools tab hides the storage and log content\n" + w.dump())

        expect(w.press("Tab Recent Cleanups"), "Tab Recent Cleanups is pressed\n" + w.dump())
        expect(waitUntil { w.hasText("Recent cleanups") }, "the log tab shows its header\n" + w.dump())
        expect(d.string(forKey: "cleanup.tab") == "log", "the log tab stores log")
        expect(!w.hasText("AI tools") && !w.hasText("Developer caches"),
               "the log tab hides the other tabs' content\n" + w.dump())

        expect(w.press("Tab Storage"), "Tab Storage is pressed\n" + w.dump())
        expect(waitUntil { w.hasText("Developer caches") }, "the Storage tab shows its categories again\n" + w.dump())
        expect(d.string(forKey: "cleanup.tab") == "storage", "the Storage tab stores storage")
        expect(!w.hasText("Recent cleanups") && !w.hasText("AI tools"),
               "the Storage tab hides the other tabs' content\n" + w.dump())

        expect(w.press("Tab AI Tools"), "Tab AI Tools is pressed again\n" + w.dump())
        expect(waitUntil { w.hasText("AI tools") }, "the AI Tools tab is shown again\n" + w.dump())
        d.set("zzz", forKey: "cleanup.tab")
        expect(waitUntil { w.hasText("Developer caches") }, "a nonsense stored tab shows Storage\n" + w.dump())
        expect(!w.hasText("AI tools"), "a nonsense stored tab hides the AI Tools content")

        // MARK: 2. Selection is shared between tabs

        expect(w.press("Tab Storage"), "Tab Storage is pressed before the selection check\n" + w.dump())
        expect(waitUntil { w.hasText("Developer caches") }, "the Storage tab is shown\n" + w.dump())
        let storageBefore = m.selectedBytes
        expect(w.press("Tab AI Tools"), "Tab AI Tools is pressed for the selection check\n" + w.dump())
        expect(waitUntil { w.hasText("AI tools") }, "the AI Tools tab is shown\n" + w.dump())
        let versionBytes = m.results.first { $0.id == "claude.versions" }?.bytes ?? 0
        expect(versionBytes > 0, "Old Claude Code versions has bytes in the scan")
        expect(w.toggleValue("Select Old Claude Code versions") == false,
               "Old Claude Code versions is not ticked by default\n" + w.dump())
        expect(waitUntil { w.has("Select Old Claude Code versions") }, "the Old Claude Code versions tick box is shown\n" + w.dump())
        expect(w.press("Select Old Claude Code versions"), "Old Claude Code versions is ticked\n" + w.dump())
        expect(m.isSelected("claude.versions"), "the model has Old Claude Code versions selected")
        expect(m.selectedBytes == storageBefore + versionBytes,
               "the selected total grows by that row's bytes, got \(m.selectedBytes) from \(storageBefore)")
        expect(w.press("Tab Storage"), "Tab Storage is pressed to read the total\n" + w.dump())
        let selectedAfter = m.selectedBytes
        expect(waitUntil { w.hasText("Selected: " + fmtBytes(selectedAfter)) },
               "the Storage tab's Selected line shows \(fmtBytes(selectedAfter))\n" + w.dump())

        // MARK: 3. One cleanup across both tabs

        let reclaimBefore = m.reclaimable
        expect(w.press("Tab AI Tools"), "Tab AI Tools is pressed for the clean\n" + w.dump())
        expect(waitUntil { w.hasText("AI tools") }, "the AI Tools tab is shown for the clean\n" + w.dump())
        expect(waitUntil { w.has("Clean Up") }, "the Clean Up button is shown on the AI Tools tab\n" + w.dump())
        expect(w.press("Clean Up"), "Clean Up is pressed on the AI Tools tab\n" + w.dump())
        expect(waitUntil { !m.cleaning && m.message?.hasPrefix("Freed") == true },
               "the clean finishes with a Freed message, message \(m.message ?? "none")")
        expect(Confirm.asked.count == 1, "one confirmation is asked for the whole clean, asked \(Confirm.asked)")
        expect(!Confirm.asked.contains { $0.contains("conversation history") },
               "no conversation history question, since none is selected")
        expect(!journeyExists("~/Library/Caches/Google/Chrome"), "the Chrome cache folder is gone")
        expect(!journeyExists("~/Library/Developer/Xcode/DerivedData/ProjA"), "DerivedData/ProjA is gone")
        expect(!journeyExists("~/Library/Logs/old.log"), "the old log is gone")
        expect(!journeyExists("/private/tmp/claude-501/old-session"), "the old Claude scratch folder is gone")
        expect(!journeyExists("~/Library/Application Support/Claude/claude-code/1.0"),
               "the old Claude Code version 1.0 is gone")
        expect(journeyExists("~/Library/Application Support/Claude/claude-code/2.0"),
               "the newest Claude Code version 2.0 remains")
        for rule in ["google.caches", "xcode.derived", "logs.old", "tmp.claude", "claude.versions"] {
            expect(m.log.contains { $0.ruleID == rule }, "the cleanup log has an entry for \(rule)")
        }
        if Cleaner.resolve(tool: "brew") != nil {
            expect(m.log.contains { $0.ruleID == "brew.cache" }, "the cleanup log has Homebrew's command entry")
        } else {
            expect(m.message?.contains("could not be removed") == true,
                   "without brew installed the clean reports Homebrew could not be removed")
        }
        expect(m.reclaimable < reclaimBefore, "the reclaimable total drops after the clean")
        expect(w.press("Tab Storage"), "Tab Storage is pressed to read the headline\n" + w.dump())
        expect(waitUntil { w.hasText(fmtBytes(m.reclaimable)) },
               "the Storage headline shows \(fmtBytes(m.reclaimable))\n" + w.dump())
        expect(w.press("Tab Recent Cleanups"), "Tab Recent Cleanups is pressed to list the clean\n" + w.dump())
        expect(waitUntil { w.hasText("Recent cleanups") }, "the log tab is shown\n" + w.dump())
        for title in ["Chrome and Google caches", "Xcode build data", "Old logs", "Claude scratch folders",
                      "Old Claude Code versions"] {
            expect(w.hasText(title), "Recent Cleanups lists \(title)\n" + w.dump())
        }

        // MARK: 4. Persistence across a relaunch

        let logCount = m.log.count
        expect(!ScanStore.loadLog().isEmpty, "the cleanup log is saved to disk")
        expect(!ScanStore.loadScan().isEmpty, "the last scan totals are saved to disk")
        m.resetForTests()
        expect(m.log.count == logCount, "after a relaunch the log has the same entries, \(m.log.count) of \(logCount)")
        expect(m.results.isEmpty, "after a relaunch there are no results until a scan")
        let cachedTotals = ScanStore.loadScan()
        let safeRules = Set(m.rules.filter { $0.risk == .safe && $0.method != .reveal }.map(\.id))
        let implied = cachedTotals.filter { safeRules.contains($0.ruleID) }.reduce(UInt64(0)) { $0 + $1.bytes }
        expect(implied > 0, "a safe rule still has bytes after the clean (Homebrew's cache)")
        expect(m.reclaimable == implied, "reclaimable after a relaunch is the cached safe total, \(m.reclaimable) of \(implied)")
        expect(m.lastScan != nil, "the time of the last scan is restored")
        expect(m.status.hasPrefix("Scanned"), "the status starts with Scanned, got \(m.status)")

        // MARK: 5. Put Back from the log tab

        expect(w.press("Tab Recent Cleanups"), "Tab Recent Cleanups is pressed for Put Back\n" + w.dump())
        expect(waitUntil { w.hasText("Recent cleanups") }, "the log tab is shown for Put Back\n" + w.dump())
        var rounds = 0
        while rounds < 20, let button = w.controls().first(where: { $0.label.hasPrefix("Put back ") }) {
            w.press(button.label)
            rounds += 1
        }
        expect(rounds > 0, "there was something to put back")
        expect(!w.controls().contains { $0.label.hasPrefix("Put back ") },
               "no Put back control is left after pressing each one\n" + w.dump())
        expect(journeyExists("~/Library/Caches/Google/Chrome/data.bin"), "Put Back restores the Google fixture")
        expect(journeyExists("~/Library/Application Support/Claude/claude-code/1.0/claude"),
               "Put Back restores claude-code/1.0")
        expect(m.log.allSatisfy { $0.items.isEmpty }, "no log entry with items is left after Put Back")

        // MARK: 6. Scan on open does not rescan when results exist

        m.scan()
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "a scan fills the results")
        let scannedAt = m.lastScan
        _ = UIWindow(CleanupWindow().environmentObject(m).environmentObject(pw), width: 580, height: 900)
        expect(!m.scanning, "a second window does not start a scan when results exist")
        expect(m.lastScan == scannedAt, "the last scan time is unchanged by the second window")

        // MARK: 7. A window that does not scan on open

        m.resetForTests()
        _ = UIWindow(CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw), width: 580, height: 900)
        expect(!m.scanning, "a window opened with scansOnOpen false does not scan")
        expect(m.results.isEmpty, "no results appear without a scan")

        // MARK: 8. Daily scan

        d.set(true, forKey: "cleanup.dailyScan")
        ScanStore.saveScan([])
        m.resetForTests()
        expect(m.lastScan == nil, "with no saved totals there is no last scan")
        m.dailyScanIfDue(now: Date(), onMains: false)
        expect(!m.scanning, "the daily scan waits for mains power")
        m.dailyScanIfDue(now: Date(), onMains: true)
        expect(m.scanning, "the daily scan starts when there is no last scan")
        expect(waitUntil { !m.scanning }, "the daily scan finishes")
        let dailyAt = m.lastScan
        m.dailyScanIfDue(now: Date(), onMains: true)
        expect(!m.scanning && m.lastScan == dailyAt, "a second call within a day does nothing")
        m.dailyScanIfDue(now: Date().addingTimeInterval(25 * 3600), onMains: false)
        expect(!m.scanning, "25 hours later on battery the daily scan does not run")
        m.dailyScanIfDue(now: Date().addingTimeInterval(25 * 3600), onMains: true)
        expect(m.scanning, "25 hours later on mains power the daily scan runs again")
        expect(waitUntil { !m.scanning }, "the second daily scan finishes")
        expect(m.lastScan != dailyAt, "the second daily scan updates the last scan time")
        d.set(false, forKey: "cleanup.dailyScan")
        m.dailyScanIfDue(now: Date().addingTimeInterval(50 * 3600), onMains: true)
        expect(!m.scanning, "with the daily scan switched off nothing runs")

        // MARK: 9. Reclaimable alert, end to end

        journeySetAlerts(["reclaimable"])
        d.set(0.0001, forKey: "alerts.reclaimableGB")
        AlertEngine.shared.reset()
        m.scan()
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan for the alert finishes")
        let reclaimAlerts = AlertEngine.shared.posted.filter { $0.id == "reclaimable" }
        expect(reclaimAlerts.count == 1, "one reclaimable alert is posted after a scan over the limit, got \(reclaimAlerts.count)")
        expect(reclaimAlerts.first.map { $0.title.contains("MB") || $0.title.contains("GB") } == true,
               "the alert title names a size, got \(reclaimAlerts.first?.title ?? "none")")
        m.scan()
        expect(waitUntil { !m.scanning }, "the second scan finishes")
        expect(journeyAlertCount("reclaimable") == 1, "a second scan posts no second reclaimable alert")

        // MARK: 10. Alert timing, by moving the clock

        let t0 = Date()
        func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }
        monitor.volumes = [VolumeInfo(name: "Test", path: "/", total: 500_000_000_000, available: 400_000_000_000)]

        // Memory: held for 10 s at level 4, once per episode.
        journeySetAlerts(["memory"])
        d.set(4, forKey: "alerts.memoryLevel")
        AlertEngine.shared.reset()
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("memory") == 0, "pressure 4 at once posts nothing")
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(11))
        expect(journeyAlertCount("memory") == 1, "pressure 4 held for 11 s posts one memory alert")
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(12))
        expect(journeyAlertCount("memory") == 1, "pressure 4 still held at 12 s posts nothing more")
        monitor.memory.pressure = 1
        AlertEngine.shared.evaluate(monitor, now: at(13))
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(14))
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(25))
        expect(journeyAlertCount("memory") == 2, "after pressure clears and returns, a second memory alert follows")

        // Memory at level 2: pressure 1 never alerts.
        AlertEngine.shared.reset()
        d.set(2, forKey: "alerts.memoryLevel")
        monitor.memory.pressure = 2
        AlertEngine.shared.evaluate(monitor, now: at(100))
        monitor.memory.pressure = 2
        AlertEngine.shared.evaluate(monitor, now: at(111))
        expect(journeyAlertCount("memory") == 1, "at level 2, pressure 2 held for 11 s posts")
        AlertEngine.shared.reset()
        for step in [0.0, 11.0, 22.0] {
            monitor.memory.pressure = 1
            AlertEngine.shared.evaluate(monitor, now: at(200 + step))
        }
        expect(journeyAlertCount("memory") == 0, "at level 2, pressure 1 never posts")

        // Thermal: serious for 6 s posts once; nominal never does.
        journeySetAlerts(["thermal"])
        AlertEngine.shared.reset()
        monitor.system.thermal = .serious
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("thermal") == 0, "serious at once posts nothing")
        monitor.system.thermal = .serious
        AlertEngine.shared.evaluate(monitor, now: at(6))
        expect(journeyAlertCount("thermal") == 1, "serious held for 6 s posts one thermal alert")
        AlertEngine.shared.reset()
        for step in [0.0, 6.0, 12.0] {
            monitor.system.thermal = .nominal
            AlertEngine.shared.evaluate(monitor, now: at(step))
        }
        expect(journeyAlertCount("thermal") == 0, "a nominal thermal state posts nothing")

        // CPU: the average over 30 s at a 90% limit.
        journeySetAlerts(["cpu"])
        d.set(0.9, forKey: "alerts.cpuLimit")
        d.set(30.0, forKey: "alerts.cpuSeconds")
        AlertEngine.shared.reset()
        for second in 0...25 {
            monitor.cpuTotal = 1.0
            AlertEngine.shared.evaluate(monitor, now: at(Double(second)))
        }
        expect(journeyAlertCount("cpu") == 0,
               "CPU at 100% once a second for 25 s posts nothing, posted \(journeyAlertCount("cpu"))")
        for second in 26...31 {
            monitor.cpuTotal = 1.0
            AlertEngine.shared.evaluate(monitor, now: at(Double(second)))
        }
        expect(journeyAlertCount("cpu") == 1, "CPU at 100% for 31 s posts exactly one cpu alert, posted \(journeyAlertCount("cpu"))")

        AlertEngine.shared.reset()
        for second in 0...60 {
            monitor.cpuTotal = 0.5
            AlertEngine.shared.evaluate(monitor, now: at(Double(second)))
        }
        expect(journeyAlertCount("cpu") == 0, "CPU averaging 50% for 60 s posts nothing")

        AlertEngine.shared.reset()
        d.set(0.7, forKey: "alerts.cpuLimit")
        for second in 0...31 {
            monitor.cpuTotal = 0.8
            AlertEngine.shared.evaluate(monitor, now: at(Double(second)))
        }
        expect(journeyAlertCount("cpu") == 1, "with a 70% limit a steady 80% for 31 s posts")
        d.set(0.9, forKey: "alerts.cpuLimit")

        // Battery: 15% on battery alerts; on AC, or at 50%, it does not.
        journeySetAlerts(["battery"])
        d.set(0.2, forKey: "alerts.batteryLimit")
        AlertEngine.shared.reset()
        monitor.battery = journeyBattery(level: 0.15, onAC: false)
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("battery") == 1, "15% on battery posts one battery alert")
        AlertEngine.shared.reset()
        monitor.battery = journeyBattery(level: 0.15, onAC: true)
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("battery") == 0, "15% on power adapter posts nothing")
        AlertEngine.shared.reset()
        monitor.battery = journeyBattery(level: 0.5, onAC: false)
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("battery") == 0, "50% on battery posts nothing")

        // Repeat interval: an active disk alert repeats only after 15 minutes.
        journeySetAlerts(["disk"])
        d.set(20.0, forKey: "alerts.diskGB")
        AlertEngine.shared.reset()
        monitor.volumes = [VolumeInfo(name: "Test", path: "/", total: 500_000_000_000, available: 5_000_000_000)]
        AlertEngine.shared.evaluate(monitor, now: at(0))
        expect(journeyAlertCount("disk") == 1, "low disk space posts at once")
        AlertEngine.shared.evaluate(monitor, now: at(600))
        expect(journeyAlertCount("disk") == 1, "ten minutes later the same alert does not repeat")
        AlertEngine.shared.evaluate(monitor, now: at(960))
        expect(journeyAlertCount("disk") == 2, "sixteen minutes later the alert repeats")

        // Every switch off: nothing is posted for the same inputs.
        journeySetAlerts([])
        AlertEngine.shared.reset()
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(0))
        monitor.memory.pressure = 4
        AlertEngine.shared.evaluate(monitor, now: at(30))
        monitor.system.thermal = .serious
        AlertEngine.shared.evaluate(monitor, now: at(0))
        monitor.system.thermal = .serious
        AlertEngine.shared.evaluate(monitor, now: at(10))
        for second in 0...40 {
            monitor.cpuTotal = 1.0
            AlertEngine.shared.evaluate(monitor, now: at(Double(second)))
        }
        monitor.battery = journeyBattery(level: 0.15, onAC: false)
        AlertEngine.shared.evaluate(monitor, now: at(0))
        monitor.volumes = [VolumeInfo(name: "Test", path: "/", total: 500_000_000_000, available: 5_000_000_000)]
        AlertEngine.shared.evaluate(monitor, now: at(0))
        AlertEngine.shared.evaluate(monitor, now: at(30))
        expect(AlertEngine.shared.posted.isEmpty,
               "with every alert switch off nothing is posted, posted \(AlertEngine.shared.posted.map(\.id))")

        // MARK: 11. Process Watch into JSON and alerts

        pw.reset()
        pw.ingest([
            process(400, "Hog", hours: 30, mb: 500),
            process(401, "claude", path: "/Users/x/.claude/local/claude", hours: 2, mb: 200),
        ], ports: [PortEntry(pid: 401, name: "claude", port: 8787, address: "127.0.0.1")])
        let obj = JSONDump.object(monitor: monitor, watch: pw, cleanup: m)
        let watchObj = obj["watch"] as? [String: Any] ?? [:]
        let flags = watchObj["flags"] as? [[String: Any]] ?? []
        expect(flags.contains { $0["kind"] as? String == "longRunning" },
               "watch.flags has the long-running flag, has \(flags.count) flags")
        let agents = watchObj["agents"] as? [[String: Any]] ?? []
        expect(agents.contains { $0["tool"] as? String == "Claude" }, "watch.agents has Claude")
        let ports = watchObj["ports"] as? [[String: Any]] ?? []
        expect(ports.contains { $0["port"] as? Int == 8787 && $0["pid"] as? Int == 401 },
               "watch.ports has the Claude port as an integer")
        let cleanupObj = obj["cleanup"] as? [String: Any] ?? [:]
        expect(cleanupObj["log"] as? Int == m.log.count, "cleanup.log equals the log count")
        let jsonResults = cleanupObj["results"] as? [[String: Any]] ?? []
        expect(jsonResults.count == m.results.filter { $0.bytes > 0 }.count,
               "cleanup.results has one entry per result with bytes, has \(jsonResults.count)")
        let text = JSONDump.string(monitor: monitor, watch: pw, cleanup: m)
        let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        expect(parsed != nil, "JSONDump.string parses back with JSONSerialization")
        expect((parsed?["watch"] as? [String: Any])?["flags"] != nil, "the parsed text keeps watch.flags")
        pw.reset()

        // MARK: 12. Exclusion, end to end through Settings and the window

        d.set("storage", forKey: "cleanup.tab")
        let settingsWindow = UIWindow(CleanupSettings().environmentObject(m), width: 480, height: 620)
        m.addExclusion("~/Library/Developer")
        expect(waitUntil { settingsWindow.has("Remove ~/Library/Developer") },
               "the excluded folder has a Remove control in Settings\n" + settingsWindow.dump())
        expect(settingsWindow.hasText("~/Library/Developer"), "the excluded folder's row is shown in Settings\n" + settingsWindow.dump())
        let cleanWindow = UIWindow(CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw),
                                   width: 580, height: 900)
        expect(waitUntil { cleanWindow.has("Scan") }, "the Cleanup window shows its Scan button\n" + cleanWindow.dump())
        expect(cleanWindow.press("Scan"), "Scan is pressed in the Cleanup window\n" + cleanWindow.dump())
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan with the exclusion finishes")
        expect(!cleanWindow.hasText("Xcode build data"),
               "with ~/Library/Developer excluded, Xcode build data is not shown\n" + cleanWindow.dump())
        expect((m.results.first { $0.id == "xcode.derived" }?.bytes ?? 0) == 0,
               "the excluded DerivedData is not counted")
        expect(settingsWindow.press("Remove ~/Library/Developer"),
               "Remove is pressed in Settings\n" + settingsWindow.dump())
        expect(m.exclusions.isEmpty, "Remove takes the folder off the exclusion list")
        expect(waitUntil { !m.scanning && cleanWindow.has("Scan") }, "the Scan button is shown again\n" + cleanWindow.dump())
        expect(cleanWindow.press("Scan"), "Scan is pressed again\n" + cleanWindow.dump())
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan without the exclusion finishes")
        expect(waitUntil { cleanWindow.hasText("Xcode build data") },
               "Xcode build data is back once the exclusion is removed\n" + cleanWindow.dump())

        // MARK: 13. A file that is never touched

        let chrome = "~/Library/Caches/Google/Chrome"
        let protectedFolder = "~/Library/Caches/Google/settings.json"
        file("\(protectedFolder)/inner.bin", kb: 4)
        expect(waitUntil { !m.scanning && cleanWindow.has("Scan") }, "the Scan button is shown for the protected-file check\n" + cleanWindow.dump())
        expect(cleanWindow.press("Scan"), "Scan is pressed for the protected-file check\n" + cleanWindow.dump())
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan for the protected-file check finishes")
        expect(m.isSelected("google.caches"), "Chrome and Google caches is ticked by default")
        m.selected = ["google.caches"]
        expect(waitUntil { cleanWindow.has("Clean Up") }, "the Clean Up button is shown for the protected-file check\n" + cleanWindow.dump())
        expect(cleanWindow.press("Clean Up"), "Clean Up is pressed for the protected-file check\n" + cleanWindow.dump())
        expect(waitUntil { !m.cleaning && m.message?.contains("protected") == true },
               "the clean finishes and says protected items were skipped, message \(m.message ?? "none")")
        expect(!journeyExists(chrome), "Chrome is trashed")
        expect(journeyExists(protectedFolder), "settings.json is still there after the clean")
        expect(journeyExists("\(protectedFolder)/inner.bin"), "the file inside settings.json is still there")
        expect(m.message?.contains("protected") == true, "the message mentions protected items, got \(m.message ?? "none")")
        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        expect(journeyExists(chrome), "putting back restores Chrome")
        expect(journeyExists(protectedFolder), "settings.json is still there after Put Back")

        // MARK: Leave the Trash clean and the preferences as they were

        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        expect(m.log.allSatisfy { $0.items.isEmpty }, "the Trash is left clean: no log entry with items")
        journeySetAlerts([])
        d.set(false, forKey: "cleanup.dailyScan")
        pw.reset()
    }

    // MARK: helpers

    /// Sets the eight "alerts.*" switches: on for the kinds listed, off for the rest.
    private static func journeySetAlerts(_ on: [String]) {
        for kind in ["cpu", "memory", "disk", "battery", "thermal", "longRunning", "memoryGrowth", "reclaimable"] {
            UserDefaults.standard.set(on.contains(kind), forKey: "alerts.\(kind)")
        }
    }

    /// How many alerts with this id the test-mode engine has posted.
    private static func journeyAlertCount(_ id: String) -> Int {
        AlertEngine.shared.posted.filter { $0.id == id }.count
    }

    /// True when a path under the sandbox exists ("~/…" or "/private/tmp/…").
    private static func journeyExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: Env.expand(path))
    }

    /// A made-up battery reading: present, at this level, on battery or on the power adapter.
    private static func journeyBattery(level: Double, onAC: Bool) -> BatteryInfo {
        var b = BatteryInfo()
        b.present = true
        b.level = level
        b.onAC = onAC
        return b
    }
}
