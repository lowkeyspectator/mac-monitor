import SwiftUI
import AppKit
import Darwin

// Stress checks for the UI: every window open at once, card and tab hammering, cleanup and history
// under repeated use, preference churn with valid and invalid values, and resident memory before and after.
// Built with -D ST_S3 and run as `MacMonitor --stress ui`.

/// This process's resident memory in MB (task_info with MACH_TASK_BASIC_INFO); 0 if the call fails.
private func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { q in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), q, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / 1_048_576
}

/// A fixed-seed generator, so every run makes the same choices.
private struct UIStressRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// Presses the first control with this text, then waits 0.02 s. False if there is no such control.
@MainActor
private func uiPress(_ w: UIWindow, _ text: String) -> Bool {
    guard let e = w.control(text) else { return false }
    return uiPerform(e)
}

/// Performs the press action on an element from the tree, then waits 0.02 s. False if it cannot be pressed.
@MainActor
private func uiPerform(_ e: UIWindow.Element) -> Bool {
    let sel = NSSelectorFromString("accessibilityPerformPress")
    guard e.object.responds(to: sel) else { return false }
    _ = e.object.perform(sel)
    UITest.wait(0.02)
    return true
}

/// Like uiPress and uiPerform, but without the pause: for presses fired while work runs in the background.
@MainActor
private func uiPressNow(_ w: UIWindow, _ text: String) -> Bool {
    guard let e = w.control(text) else { return false }
    return uiPerformNow(e)
}

@MainActor
private func uiPerformNow(_ e: UIWindow.Element) -> Bool {
    let sel = NSSelectorFromString("accessibilityPerformPress")
    guard e.object.responds(to: sel) else { return false }
    _ = e.object.perform(sel)
    return true
}

/// The Expand-all / Collapse-all header button of the menu panel, whichever it currently says.
@MainActor
private func uiExpandAll(_ w: UIWindow) -> UIWindow.Element? {
    w.controls().first { $0.label == "Show all details" || $0.label == "Collapse all" }
}

/// Every tick box of a Cleanup row ("Select …") in the window.
@MainActor
private func uiSelectBoxes(_ w: UIWindow) -> [UIWindow.Element] {
    w.controls().filter { $0.role == "AXCheckBox" && ($0.label.hasPrefix("Select ") || $0.title.hasPrefix("Select ")) }
}

/// True when a path under the sandbox exists ("~/…" or "/private/tmp/…").
private func uiExists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: Env.expand(path))
}

extension UITest {
    /// Every window at once, then the controls and preferences hammered while they stay open.
    /// Memory is compared before the phases start doing work and after everything is closed again.
    static func stressUI() {
        let m = CleanupModel.shared, pw = ProcessWatch.shared
        let monitor = Monitor()
        let d = UserDefaults.standard
        var rng = UIStressRandom(state: 0x5EED_0003)
        var phaseStart = Date()
        func report(_ name: String, _ detail: String) {
            let seconds = String(format: "%.2f", Date().timeIntervalSince(phaseStart))
            print("phase \(name): \(seconds) s, resident \(String(format: "%.1f", residentMB())) MB, \(detail)")
            phaseStart = Date()
        }

        // Known starting preferences, whatever the user or an earlier test left behind.
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.set(true, forKey: "watch.enabled")
        d.set(true, forKey: "history.enabled")
        d.set("storage", forKey: "cleanup.tab")
        for key in ["alerts.cpu", "alerts.memory", "alerts.disk", "alerts.battery", "alerts.thermal",
                    "alerts.longRunning", "alerts.memoryGrowth", "alerts.reclaimable"] {
            d.set(false, forKey: key)
        }
        d.removeObject(forKey: "cleanup.exclusions")
        d.set(1.0, forKey: "interval")
        d.set(MenuStyle.icon.rawValue, forKey: "mb.style")
        for key in ["mb.cpu", "mb.gpu", "mb.memory", "mb.storage", "mb.network", "mb.battery", "mb.visible"] {
            d.set(true, forKey: key)
        }
        d.set(24.0, forKey: "watch.longHours")
        d.set(200.0, forKey: "watch.longMB")
        d.set("day", forKey: "history.range")
        d.set(false, forKey: "showWidget")
        for key in ["cpu", "gpu", "memory", "storage", "network", "battery", "insights"] {
            d.set(false, forKey: "popover.\(key)")
        }
        report("start", "preferences set")

        // Phase 1: every window at once and each open while the phases below run.
        let menu = UIWindow(MenuPanel().environmentObject(monitor), width: 340, height: 900)
        let cleanupWin = UIWindow(CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw),
                                  width: 580, height: 900)
        let history = UIWindow(HistoryView().environmentObject(HistoryModel.shared), width: 520, height: 720)
        let general = UIWindow(GeneralSettings().environmentObject(monitor), width: 480, height: 420)
        let menuBar = UIWindow(MenuBarSettings().environmentObject(monitor), width: 480, height: 600)
        let widget = UIWindow(WidgetSettings().environmentObject(monitor), width: 480, height: 280)
        let alerts = UIWindow(AlertSettings().environmentObject(monitor), width: 480, height: 600)
        let cleanupSettings = UIWindow(CleanupSettings().environmentObject(m), width: 480, height: 620)
        // The brief lists eight windows; the ninth is the AI Tools view, which is also a window of the Cleanup area.
        let aiTools = UIWindow(AIToolsView().environmentObject(m).environmentObject(pw), width: 560, height: 900)
        var open: [UIWindow] = [menu, cleanupWin, history, general, menuBar, widget, alerts, cleanupSettings, aiTools]
        let named: [(name: String, window: UIWindow)] = [
            ("menu panel", menu), ("cleanup", cleanupWin), ("history", history), ("general", general),
            ("menu bar", menuBar), ("widget", widget), ("alerts", alerts), ("cleanup settings", cleanupSettings),
            ("ai tools", aiTools),
        ]
        for (name, w) in named {
            expect(!w.texts().isEmpty, "the \(name) window shows text while all windows are open\n\(w.dump())")
        }
        expect(menu.hasText("Mac Monitor"), "the menu panel shows its title")
        let residentAfterPhase1 = residentMB()
        report("1 all windows", "\(open.count) windows open together")

        // Phase 2: card headers pressed round-robin, 40 times each, with 0.02 s between presses.
        let cardNames = ["CPU", "GPU", "Memory", "Storage", "Network", "Insights"] + (monitor.battery.present ? ["Battery"] : [])
        let cardKeys = cardNames.map { "popover.\($0.lowercased())" }
        let cardStart = cardKeys.map { d.bool(forKey: $0) }
        var cardMissed = 0
        for _ in 0..<40 {
            for name in cardNames where !uiPress(menu, name) {
                cardMissed += 1
            }
        }
        UITest.wait(0.5)
        expect(cardMissed == 0, "every card header was found and pressed, \(cardMissed) missing\n\(menu.dump())")
        for (key, start) in zip(cardKeys, cardStart) {
            expect(d.bool(forKey: key) == start, "\(key) is back to \(start) after 40 presses")
        }
        expect(cardNames.allSatisfy { menu.has($0) }, "the panel still has every card header\n\(menu.dump())")
        report("2 card hammering", "\(cardNames.count * 40) header presses, \(cardMissed) missed")

        // Phase 3: Show all details / Collapse all, 60 times: back to the starting state.
        let expandStart = cardKeys.map { d.bool(forKey: $0) }
        var expandMissed = 0
        for _ in 0..<60 {
            guard let e = uiExpandAll(menu), uiPerform(e) else {
                expandMissed += 1
                continue
            }
        }
        UITest.wait(0.5)
        expect(expandMissed == 0, "the expand-all button was found on all 60 presses, \(expandMissed) missing")
        for (key, start) in zip(cardKeys, expandStart) {
            expect(d.bool(forKey: key) == start, "\(key) is back to \(start) after 60 expand-all presses")
        }
        expect(menu.has("Show all details"), "the panel offers Show all details again\n\(menu.dump())")
        report("3 expand all", "60 presses of the expand-all button")

        // Phase 4: the three Cleanup tabs in random order, 300 presses.
        let tabs: [(label: String, raw: String)] = [
            ("Tab Storage", "storage"), ("Tab AI Tools", "aiTools"), ("Tab Recent Cleanups", "log"),
        ]
        let tabMarkers = ["storage": "safe to clean up", "aiTools": "AI tools total", "log": "Recent cleanups"]
        var lastTab = tabs[0]
        var tabMissed = 0
        for _ in 0..<300 {
            lastTab = tabs[rng.below(tabs.count)]
            if !uiPress(cleanupWin, lastTab.label) { tabMissed += 1 }
        }
        UITest.wait(0.5)
        expect(tabMissed == 0, "every tab press found its button, \(tabMissed) missing")
        expect(d.string(forKey: "cleanup.tab") == lastTab.raw,
               "cleanup.tab is \(lastTab.raw) after the last press, got \(d.string(forKey: "cleanup.tab") ?? "nothing")")
        for (raw, marker) in tabMarkers {
            if raw == lastTab.raw {
                expect(cleanupWin.hasText(marker), "the \(raw) tab content is shown after the last press\n\(cleanupWin.dump())")
            } else {
                expect(!cleanupWin.hasText(marker), "the \(raw) tab content is not shown after the last press")
            }
        }
        report("4 tab hammering", "300 presses, last tab \(lastTab.raw)")

        // Phase 5: scan, select two rules, clean, check, put back; 15 times.
        UITest.buildFixture()
        var cycleTimes: [Double] = []
        var firstTotals: [String: UInt64] = [:]
        var lastTotals: [String: UInt64] = [:]
        for cycle in 1...15 {
            let began = Date()
            m.scan()
            expect(UITest.waitUntil(timeout: 60) { !m.scanning }, "cycle \(cycle): the scan finishes")
            let totals = Dictionary(uniqueKeysWithValues: m.results.map { ($0.id, $0.bytes) })
            if cycle == 1 { firstTotals = totals }
            if cycle == 15 { lastTotals = totals }
            m.selected = ["google.caches", "xcode.derived"]
            m.cleanSelected()
            expect(UITest.waitUntil(timeout: 60) { !m.cleaning }, "cycle \(cycle): the clean finishes")
            expect(!uiExists("~/Library/Caches/Google/Chrome") && !uiExists("~/Library/Developer/Xcode/DerivedData/ProjA"),
                   "cycle \(cycle): both fixture folders are gone after the clean")
            for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
            expect(uiExists("~/Library/Caches/Google/Chrome/data.bin") && uiExists("~/Library/Developer/Xcode/DerivedData/ProjA/main.o"),
                   "cycle \(cycle): both fixture folders are back after put back")
            cycleTimes.append(Date().timeIntervalSince(began))
        }
        expect(lastTotals == firstTotals, "totals after the 15th scan equal those after the 1st: \(firstTotals) vs \(lastTotals)")
        expect(m.log.allSatisfy { $0.items.isEmpty }, "the log ends with no entry that has items")
        let averageCycle = cycleTimes.reduce(0, +) / Double(max(1, cycleTimes.count))
        report("5 scan and clean cycles", "15 cycles, average \(String(format: "%.2f", averageCycle)) s each")

        // Phase 6: presses while a scan runs, then while a clean runs. Bigger folders keep both running a while.
        _ = uiPress(cleanupWin, "Tab Storage")
        for i in 0..<12_000 { UITest.file("~/Library/Caches/Big/item-\(i).bin", kb: 1) }
        for i in 0..<1500 { UITest.file("~/Library/Developer/Xcode/DerivedData/Proj\(i)/main.o", kb: 1) }
        let logBeforeScan = m.log.count
        m.scan()
        // The run loop is not turned here, so the scan cannot finish under these presses: they are
        // fired back to back, with no pause, while m.scanning stays true. Each round has its own
        // autorelease pool, so the accessibility objects of one round are freed before the next.
        var scanRounds = 0, cleaningDuringScan = false
        while m.scanning && scanRounds < 300 {
            scanRounds += 1
            autoreleasepool {
                _ = uiPressNow(cleanupWin, "Clean Up")
                _ = uiPressNow(cleanupWin, "Preview")
                for box in uiSelectBoxes(cleanupWin) { _ = uiPerformNow(box) }
                for t in tabs { _ = uiPressNow(cleanupWin, t.label) }
                _ = uiPressNow(cleanupWin, "Tab Storage")
            }
            if m.cleaning { cleaningDuringScan = true }
        }
        expect(UITest.waitUntil(timeout: 60) { !m.scanning }, "the scan still finishes after presses during it")
        expect(!cleaningDuringScan, "m.cleaning was never true while a scan ran")
        expect(m.log.count == logBeforeScan, "no cleanup was logged during the scan")
        expect(!m.results.isEmpty, "the scan that ran under presses has results")
        report("6a presses during scan", "\(scanRounds) rounds of presses while scanning")

        m.selected = ["google.caches", "xcode.derived"]
        let logBeforeClean = m.log.count
        _ = uiPress(cleanupWin, "Clean Up")
        var cleanRounds = 0, scanStartedDuringClean = false
        while m.cleaning && cleanRounds < 2000 {
            cleanRounds += 1
            _ = uiPress(cleanupWin, "Scan")
            _ = uiPress(cleanupWin, "Clean Up")
            if m.scanning { scanStartedDuringClean = true }
        }
        expect(UITest.waitUntil(timeout: 120) { !m.cleaning }, "the clean finishes")
        expect(UITest.waitUntil(timeout: 60) { !m.scanning }, "no scan is left running after the clean")
        expect(!scanStartedDuringClean, "no scan started while a clean was running")
        expect(m.log.count - logBeforeClean == 2, "the clean logged one entry per cleaned rule, got \(m.log.count - logBeforeClean)")
        expect(!uiExists("~/Library/Caches/Google/Chrome") && !uiExists("~/Library/Developer/Xcode/DerivedData/Proj0"),
               "the cleaned folders are gone before put back")
        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        expect(uiExists("~/Library/Caches/Google/Chrome/data.bin") && uiExists("~/Library/Developer/Xcode/DerivedData/Proj0/main.o"),
               "put back restores the cleaned folders")
        report("6b presses during clean", "\(cleanRounds) rounds of presses while cleaning")

        // Phase 7: 2,000 random writes to the preferences, valid and invalid values alike.
        let churn: [(key: String, values: [Any])] = [
            ("interval", [0.5, 1.0, 2.0, 5.0, 0.0, -3.0, 1e9] as [Any]),
            ("mb.style", MenuStyle.allCases.map { $0.rawValue as Any } + ["bogus" as Any]),
            ("mb.cpu", [true, false] as [Any]),
            ("mb.gpu", [true, false] as [Any]),
            ("mb.memory", [true, false] as [Any]),
            ("mb.storage", [true, false] as [Any]),
            ("mb.network", [true, false] as [Any]),
            ("mb.battery", [true, false] as [Any]),
            ("watch.enabled", [true, false] as [Any]),
            ("watch.longHours", [24.0, 0.0, -1.0, 1e12] as [Any]),
            ("watch.longMB", [200.0, 0.0, -5.0] as [Any]),
            ("cleanup.downloadsDays", [30, 90, 0, -10, 100_000] as [Any]),
            ("cleanup.historyDays", [30, 5, -1, 999_999] as [Any]),
            ("history.range", ["hour", "day", "week", "x"] as [Any]),
            ("history.enabled", [true, false] as [Any]),
            ("cleanup.tab", ["storage", "aiTools", "log", "?"] as [Any]),
            ("alerts.reclaimableGB", [10.0, 0.0, -1.0] as [Any]),
        ]
        for i in 0..<2000 {
            let entry = churn[rng.below(churn.count)]
            d.set(entry.values[rng.below(entry.values.count)], forKey: entry.key)
            if (i + 1) % 50 == 0 { UITest.wait(0.002) }
        }
        let restore: [(key: String, value: Any)] = [
            ("interval", 1.0), ("mb.style", MenuStyle.icon.rawValue), ("mb.cpu", true), ("mb.gpu", true),
            ("mb.memory", true), ("mb.storage", true), ("mb.network", true), ("mb.battery", true),
            ("watch.enabled", true), ("watch.longHours", 24.0), ("watch.longMB", 200.0),
            ("cleanup.downloadsDays", 90), ("cleanup.historyDays", 90), ("history.range", "day"),
            ("history.enabled", true), ("cleanup.tab", "storage"), ("alerts.reclaimableGB", 10.0),
        ]
        for entry in restore { d.set(entry.value, forKey: entry.key) }
        UITest.wait(1)
        for (name, w) in named {
            expect(!w.texts().isEmpty, "the \(name) window still has content after the churn\n\(w.dump())")
        }
        expect(uiPress(menu, "CPU"), "the CPU header still presses after the churn")
        _ = uiPress(menu, "CPU")
        report("7 preference churn", "2,000 writes, every key restored")

        // Phase 8: Insights expanded while 400 made-up process lists are ingested.
        d.set(true, forKey: "popover.insights")
        UITest.wait(0.5)
        var lastFlagCount = 0
        var flaggedAfterLast = -1
        for n in 0..<400 {
            let k = rng.below(61)
            var list = [UITest.process(10, "Filler", hours: 1, mb: 50)]
            for j in 0..<k {
                list.append(UITest.process(Int32(100_000 + n * 100 + j), "Hog\(n)-\(j)",
                                           path: "/Applications/Hog\(n)-\(j).app/Contents/MacOS/Hog", hours: 30, mb: 300))
            }
            pw.ingest(list, ports: nil)
            lastFlagCount = k
            if n == 399 {
                flaggedAfterLast = pw.flags.count
            } else {
                UITest.wait(0.01)
            }
        }
        expect(flaggedAfterLast == lastFlagCount,
               "the last ingest's \(lastFlagCount) flags equal the model's flag count, got \(flaggedAfterLast)")
        UITest.wait(0.5)
        expect(menu.hasText(pw.summary), "the Insights header shows the model's summary \"\(pw.summary)\"\n\(menu.dump())")
        d.set(false, forKey: "popover.insights")
        UITest.wait(0.3)
        report("8 insights churn", "400 ingests, last one \(lastFlagCount) flags")

        // Phase 9: history range pressed 150 times in random order, then the last load is checked.
        let hm = HistoryModel.shared
        hm.reload()
        UITest.waitUntil { !hm.loading }
        let now = Date()
        for i in 0..<3000 {
            hm.store.add(HistorySample(at: now - Double(3000 - i) * 60, cpu: 0.3, memory: 0.5, gpu: 0.1,
                                       diskRead: 1000, diskWrite: 1000, netDown: 2000, netUp: 500,
                                       topCPU: "Alpha", topMemory: "Beta"))
        }
        hm.flush()
        let ranges: [(label: String, raw: String)] = [
            ("Range Last hour", "hour"), ("Range Last 24 hours", "day"), ("Range Last 7 days", "week"),
        ]
        var lastRange = ranges[0]
        var rangeMissed = 0
        for _ in 0..<150 {
            lastRange = ranges[rng.below(ranges.count)]
            if !uiPress(history, lastRange.label) { rangeMissed += 1 }
        }
        expect(rangeMissed == 0, "every range button press was found, \(rangeMissed) missing")
        expect(UITest.waitUntil(timeout: 30) { !hm.loading }, "the last history load finishes")
        UITest.wait(0.3)
        expect(hm.range == HistoryRange(rawValue: lastRange.raw), "the model reports the last range pressed (\(lastRange.raw))")
        let shown = hm.samples
        let oldestAge = Date().timeIntervalSince(shown.first?.at ?? Date())
        switch lastRange.raw {
        case "hour":
            expect((58...62).contains(shown.count), "last hour shows 58 to 62 samples, got \(shown.count)")
            expect(oldestAge <= 3660, "last hour shows nothing older than an hour, oldest is \(Int(oldestAge)) s old")
        case "day":
            expect(shown.count == HistoryModel.maxPoints, "last 24 hours is drawn at \(HistoryModel.maxPoints) points, got \(shown.count)")
            expect(oldestAge > 3600 && oldestAge <= 86460, "last 24 hours is older than an hour and within a day, oldest is \(Int(oldestAge)) s old")
        default:
            expect(shown.count == HistoryModel.maxPoints, "last 7 days is drawn at \(HistoryModel.maxPoints) points, got \(shown.count)")
            expect(oldestAge > 86400, "last 7 days shows data older than a day, oldest is \(Int(oldestAge)) s old")
        }
        expect(zip(shown, shown.dropFirst()).allSatisfy { $0.at <= $1.at }, "the shown samples are in time order")
        report("9 history hammering", "150 presses, last range \(lastRange.raw), \(shown.count) points shown")

        // Phase 10: 150 Cleanup windows opened and closed one after another.
        for _ in 0..<150 {
            let w = UIWindow(CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw),
                             width: 580, height: 900)
            w.close()
        }
        report("10 open and close", "150 Cleanup windows opened and closed")

        // Phase 11: close everything opened above, wait, and compare resident memory with phase 1.
        for w in open { w.close() }
        open = []
        UITest.wait(2)
        let residentEnd = residentMB()
        let growth = residentEnd - residentAfterPhase1
        print("memory: after phase 1 \(String(format: "%.1f", residentAfterPhase1)) MB, "
              + "at the end \(String(format: "%.1f", residentEnd)) MB, difference \(String(format: "%.1f", growth)) MB")
        expect(growth < 300, "resident memory grew by \(String(format: "%.1f", growth)) MB over the run (limit 300 MB)")
        report("11 memory", "resident memory compared")
        // Diagnostic only: UITest keeps every window it made until closeAll(). Dropping that list shows how much
        // of the growth the harness itself still holds.
        closeAll()
        UITest.wait(2)
        print("memory after the harness drops its window list: \(String(format: "%.1f", residentMB())) MB")

        print("stress ui done")
        monitor.onSample = nil
        pw.reset()
    }
}
