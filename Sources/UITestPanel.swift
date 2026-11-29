import SwiftUI
import AppKit

extension UITest {
    /// The menu bar panel (MenuPanel), the desktop widget (WidgetView) and the menu bar label images.
    /// Monitor values are pinned through `Monitor.onSample`: the sampler's timer would otherwise overwrite
    /// them between an assignment and the check that reads it. (This replaces the alert hook that
    /// `AlertEngine.attach` set on this monitor; the hook is cleared at the end.)
    static func panel() {
        let d = UserDefaults.standard
        let monitor = Monitor()
        let menuKeys = ["cpu", "gpu", "memory", "storage", "network", "battery"]
        let gb: UInt64 = 1 << 30

        let pins = Box<[String: (Monitor) -> Void]>([:])
        func pin(_ key: String, _ apply: @escaping (Monitor) -> Void) {
            pins.value[key] = apply
            apply(monitor)
            monitor.onSample = { m in pins.value.values.forEach { $0(m) } }
        }
        func unpin(_ key: String) { pins.value[key] = nil }
        func setKeys(_ prefix: String, _ on: Bool) {
            for k in menuKeys { d.set(on, forKey: "\(prefix).\(k)") }
            d.set(on, forKey: "\(prefix).insights")
        }

        // Known starting preferences: nothing below depends on the defaults.
        setKeys("popover", false)
        setKeys("widget", false)
        d.set(false, forKey: "widget.expanded")
        d.set(false, forKey: "showWidget")
        d.set(WidgetLevel.desktop.rawValue, forKey: "widget.level")
        d.set(true, forKey: "watch.enabled")
        d.set(MenuStyle.icon.rawValue, forKey: "mb.style")
        for k in menuKeys { d.set(true, forKey: "mb.\(k)") }
        let hasBattery = monitor.battery.present

        // MARK: A. Menu bar panel

        let panelWin = UIWindow(MenuPanel().environmentObject(monitor), width: 340, height: 1400)
        for k in menuKeys + ["insights"] {
            panelCheck(panelWin, d.bool(forKey: "popover.\(k)") == false, "popover.\(k) starts false")
        }
        panelCheck(panelWin, d.bool(forKey: "watch.enabled"), "watch.enabled starts true")
        panelCheck(panelWin, panelShows(panelWin, "Mac Monitor"), "the panel shows the title Mac Monitor")
        panelCheck(panelWin, panelWin.hasText(monitor.cpuName), "the panel shows the CPU name line")
        for name in ["CPU", "GPU", "Memory", "Storage", "Network"] {
            panelCheck(panelWin, panelHeader(panelWin, name) != nil, "the panel has a \(name) card header")
        }
        panelCheck(panelWin, (panelHeader(panelWin, "Battery") != nil) == hasBattery,
                   "the Battery card header is shown only on a Mac with a battery")
        panelCheck(panelWin, panelHeader(panelWin, "Insights") != nil, "the panel has the Insights card header")

        // Values the cards show. Pinned, so each stays put until the check below has read it.
        let memUsed: UInt64 = 8 * gb, memTotal: UInt64 = 16 * gb
        let freeBytes: UInt64 = 100_000_000_000, totalBytes: UInt64 = 500_000_000_000
        let downRate = 1_200_000.0, upRate = 340_000.0
        pin("cpu") { $0.cpuTotal = 0.42 }
        pin("memory") { m in
            m.memory.total = memTotal
            m.memory.app = 6 * gb
            m.memory.wired = 2 * gb
            m.memory.compressed = 0
        }
        pin("volumes") { $0.volumes = [VolumeInfo(name: "Test", path: "/", total: totalBytes, available: freeBytes)] }
        pin("network") { m in
            m.network.interface = "en0"
            m.network.localIP = "192.168.1.20"
            m.network.downRate = downRate
            m.network.upRate = upRate
        }
        if hasBattery { pin("battery.cycles") { $0.battery.cycleCount = 123 } }

        let shownCPU = UITest.waitUntil(timeout: 3) { panelLabel(panelWin, "CPU").contains("42%") }
        panelCheck(panelWin, shownCPU, "the CPU header shows 42% for cpuTotal 0.42, got \(panelLabel(panelWin, "CPU"))")
        let memText = "\(fmtBytes(memUsed)) / \(fmtBytes(memTotal))"
        let shownMem = UITest.waitUntil(timeout: 3) { panelLabel(panelWin, "Memory").contains(memText) }
        panelCheck(panelWin, shownMem, "the Memory header shows \(memText), got \(panelLabel(panelWin, "Memory"))")
        let freeText = "\(fmtDisk(freeBytes)) free"
        let shownFree = UITest.waitUntil(timeout: 3) { panelLabel(panelWin, "Storage").contains(freeText) }
        panelCheck(panelWin, shownFree, "the Storage header shows \(freeText), got \(panelLabel(panelWin, "Storage"))")
        let rateText = "↓ \(fmtRate(downRate))"
        let shownRate = UITest.waitUntil(timeout: 3) { panelLabel(panelWin, "Network").contains(rateText) }
        panelCheck(panelWin, shownRate, "the Network header shows \(rateText), got \(panelLabel(panelWin, "Network"))")

        // Each card: its key, its detail text, and the collapse.
        panelCycleCards(panelWin, prefix: "popover", hasBattery: hasBattery, d)

        // Show all details / Collapse all
        let allKeys = menuKeys.map { "popover.\($0)" } + ["popover.insights"]
        panelCheck(panelWin, panelPress(panelButton(panelWin, "Show all details")), "the header button Show all details is pressed")
        let allOn = UITest.waitUntil(timeout: 3) { allKeys.allSatisfy { d.bool(forKey: $0) } }
        let notOn = allKeys.filter { !d.bool(forKey: $0) }
        panelCheck(panelWin, allOn, "Show all details sets every popover key to true, still false: \(notOn)")
        let collapseLabel = UITest.waitUntil(timeout: 3) { panelButton(panelWin, "Collapse all") != nil }
        panelCheck(panelWin, collapseLabel, "after Show all details the header button reads Collapse all")
        panelCheck(panelWin, panelShows(panelWin, "Load average") && panelShows(panelWin, "Swap used")
                   && panelShows(panelWin, "Renderer") && panelShows(panelWin, "Interface"),
                   "with every card open the CPU, GPU, Memory and Network details are shown")
        panelCheck(panelWin, panelPress(panelButton(panelWin, "Collapse all")), "the header button Collapse all is pressed")
        let allOff = UITest.waitUntil(timeout: 3) { allKeys.allSatisfy { !d.bool(forKey: $0) } }
        let stillOn = allKeys.filter { d.bool(forKey: $0) }
        panelCheck(panelWin, allOff, "Collapse all sets every popover key to false, still true: \(stillOn)")
        let showLabel = UITest.waitUntil(timeout: 3) { panelButton(panelWin, "Show all details") != nil }
        panelCheck(panelWin, showLabel, "after Collapse all the header button reads Show all details")

        // Per-app lists: each card is opened, its list is pinned empty and then with one app, and it closes again.
        func listCheck(_ card: String, _ key: String, empty: String, row: UsageRow,
                       _ setList: @escaping (Monitor, [UsageRow]) -> Void) {
            let rowLabel = "\(row.name), \(row.text)"
            let pinKey = "list.\(key)"
            panelPress(panelHeader(panelWin, card))
            panelCheck(panelWin, d.bool(forKey: "popover.\(key)"), "pressing \(card) opens its details for the app list")
            pin(pinKey) { setList($0, []) }
            let isEmpty = UITest.waitUntil(timeout: 3) { panelShows(panelWin, empty) }
            panelCheck(panelWin, isEmpty, "the \(card) card with no apps shows \(empty)")
            pin(pinKey) { setList($0, [row]) }
            let hasRow = UITest.waitUntil(timeout: 3) { panelShows(panelWin, rowLabel) }
            panelCheck(panelWin, hasRow, "the \(card) card lists the app as \(rowLabel)")
            unpin(pinKey)
            panelPress(panelHeader(panelWin, card))
            let closed = UITest.waitUntil(timeout: 3) { !d.bool(forKey: "popover.\(key)") }
            panelCheck(panelWin, closed, "the \(card) card closes again after its list check")
        }
        let fakeCPU = UsageRow(pid: 1, name: "FakeApp", value: 0.5, text: "50%")
        listCheck("CPU", "cpu", empty: "Measuring…", row: fakeCPU) { $0.topCPU = $1 }
        listCheck("Memory", "memory", empty: "Measuring…",
                  row: UsageRow(pid: 1, name: "FakeApp", value: 2e9, text: "2 GB")) { $0.topMemory = $1 }
        listCheck("GPU", "gpu", empty: "No app is using the GPU",
                  row: UsageRow(pid: 1, name: "FakeApp", value: 0.3, text: "30%")) { $0.topGPU = $1 }
        listCheck("Storage", "storage", empty: "No disk activity from your apps",
                  row: UsageRow(pid: 1, name: "FakeApp", value: 2e6, text: "R 1.0 MB/s  W 2.0 MB/s")) { $0.topDisk = $1 }
        listCheck("Network", "network", empty: "No network activity",
                  row: UsageRow(pid: 1, name: "FakeApp", value: 1.34e6, text: "↓ 1.0 MB/s  ↑ 2.0 MB/s")) { $0.topNetwork = $1 }
        if hasBattery {
            listCheck("Battery", "battery", empty: "Measuring…",
                      row: UsageRow(pid: 1, name: "FakeApp", value: 12.5, text: "12.5")) { $0.topEnergy = $1 }
        }

        // Storage card: the volume, Open Cleanup, and the scan it starts.
        panelPress(panelHeader(panelWin, "Storage"))
        panelCheck(panelWin, panelShows(panelWin, "Test"), "the Storage card lists the volume Test")
        panelCheck(panelWin, panelShows(panelWin, "\(fmtDisk(freeBytes)) free of \(fmtDisk(totalBytes))"),
                   "the volume row shows its free space of its total")
        panelCheck(panelWin, panelShows(panelWin, "Not scanned yet"), "before any scan the Storage card says Not scanned yet")
        panelCheck(panelWin, panelButton(panelWin, "Open Cleanup") != nil, "the Storage card has an Open Cleanup button")
        Shell.resetRecorded()
        panelPress(panelButton(panelWin, "Open Cleanup"))
        panelCheck(panelWin, Shell.recorded == [["open-window", "cleanup"]],
                   "Open Cleanup records [open-window, cleanup], got \(Shell.recorded)")
        UITest.buildFixture()
        CleanupModel.shared.scan()
        let scanned = UITest.waitUntil(timeout: 20) { !CleanupModel.shared.scanning && CleanupModel.shared.lastScan != nil }
        panelCheck(panelWin, scanned, "the cleanup scan finishes")
        let reclaim = CleanupModel.shared.reclaimable
        panelCheck(panelWin, reclaim > 0, "the fixture scan finds a non-zero size to clean up, got \(reclaim)")
        let safeText = "\(fmtBytes(reclaim)) safe to clean up"
        let showsSafe = UITest.waitUntil(timeout: 3) { panelShows(panelWin, safeText) }
        panelCheck(panelWin, showsSafe, "after the scan the Storage card shows \(safeText)")
        panelCheck(panelWin, !panelShows(panelWin, "Not scanned yet"), "after the scan the Storage card no longer says Not scanned yet")
        panelPress(panelHeader(panelWin, "Storage"))

        // Battery card: energy mode control and the pmset call it makes.
        if hasBattery {
            panelPress(panelHeader(panelWin, "Battery"))
            monitor.refreshEnergyMode()
            UITest.waitUntil(timeout: 5) { monitor.energyMode != nil }
            panelCheck(panelWin, panelShows(panelWin, "Energy mode"), "the Battery card shows the Energy mode control")
            panelCheck(panelWin, panelShows(panelWin, "Low Power") && panelShows(panelWin, "Automatic"),
                       "the Energy mode control offers Low Power and Automatic")
            Shell.resetRecorded()
            let target: EnergyMode = monitor.energyMode == .low ? .automatic : .low
            monitor.setEnergyMode(target)
            panelCheck(panelWin, Shell.recorded.contains { $0.first == "/usr/bin/pmset" },
                       "changing the energy mode records a /usr/bin/pmset call, got \(Shell.recorded)")
            panelCheck(panelWin, monitor.energyModeError == nil, "changing the energy mode shows no error")
            panelCheck(panelWin, !panelShows(panelWin, "Couldn't change the energy mode."), "no energy mode error text is shown")
            // A segment that is not the current mode, if the segments can be pressed.
            let titles = EnergyMode.allCases.map(\.title)
            let other = panelWin.controls().first { e in
                e.role == "AXRadioButton" && e.value != "1" && titles.contains { e.label == $0 || e.title == $0 }
            }
            if other != nil {
                Shell.resetRecorded()
                panelPress(other)
                panelCheck(panelWin, Shell.recorded.contains { $0.first == "/usr/bin/pmset" },
                           "pressing an energy mode segment records a /usr/bin/pmset call, got \(Shell.recorded)")
            } else {
                print("note: no energy mode segment is an accessibility radio button here, so no segment was pressed")
            }
            panelPress(panelHeader(panelWin, "Battery"))
        } else {
            panelCheck(panelWin, panelHeader(panelWin, "Battery") == nil, "no battery means no Battery card")
        }

        // Battery-less Mac: pin the battery as absent, the card goes; then restore.
        if hasBattery {
            pin("battery.present") { $0.battery.present = false }
            let gone = UITest.waitUntil(timeout: 5) { panelHeader(panelWin, "Battery") == nil }
            panelCheck(panelWin, gone, "without a battery the panel has no Battery card")
            unpin("battery.present")
            unpin("battery.cycles")
            let back = UITest.waitUntil(timeout: 6) { panelHeader(panelWin, "Battery") != nil }
            panelCheck(panelWin, back, "with the battery back the Battery card returns")
        }

        // Footer buttons. The test process runs the app's own scenes, so Show Widget, Cleanup, History and
        // Settings open real windows; the ones left open are closed again after the footer checks.
        Shell.resetRecorded()
        panelPress(panelButton(panelWin, "Show Widget"))
        let widgetUp = UITest.waitUntil(timeout: 5) { d.bool(forKey: "showWidget") }
        panelCheck(panelWin, widgetUp, "Show Widget opens the widget window: showWidget becomes true")
        let hideLabel = UITest.waitUntil(timeout: 3) { panelButton(panelWin, "Hide Widget") != nil }
        panelCheck(panelWin, hideLabel, "with the widget open the footer button reads Hide Widget")
        panelPress(panelButton(panelWin, "Hide Widget"))
        let widgetDown = UITest.waitUntil(timeout: 5) { !d.bool(forKey: "showWidget") }
        panelCheck(panelWin, widgetDown, "Hide Widget closes the widget window: showWidget becomes false")
        panelCheck(panelWin, Shell.recorded.isEmpty, "Show Widget and Hide Widget record no command, got \(Shell.recorded)")
        Shell.resetRecorded()
        panelPress(panelButton(panelWin, "Activity Monitor"))
        panelCheck(panelWin, Shell.recorded == [["/usr/bin/open", "-a", "Activity Monitor"]],
                   "Activity Monitor records open -a Activity Monitor, got \(Shell.recorded)")
        for label in ["Cleanup", "History", "Settings"] {
            panelCheck(panelWin, panelButton(panelWin, label)?.label == label, "the footer has the \(label) button")
            panelPress(panelButton(panelWin, label))
            panelCheck(panelWin, panelWin.hasText("Mac Monitor"), "pressing \(label) does not crash the panel")
        }
        panelCloseScenes()
        Shell.resetRecorded()
        panelPress(panelButton(panelWin, "Quit Mac Monitor"))
        panelCheck(panelWin, Shell.recorded == [["quit"]], "Quit Mac Monitor records [quit], got \(Shell.recorded)")
        panelCheck(panelWin, kill(getpid(), 0) == 0, "the app is still running after Quit Mac Monitor (recorded only)")

        // Insights card follows the Show Insights switch
        panelCheck(panelWin, panelHeader(panelWin, "Insights") != nil, "with Show Insights on the Insights card is in the panel")
        d.set(false, forKey: "watch.enabled")
        let insightsGone = UITest.waitUntil(timeout: 3) { panelHeader(panelWin, "Insights") == nil }
        panelCheck(panelWin, insightsGone, "with Show Insights off the Insights card is gone from the panel")
        d.set(true, forKey: "watch.enabled")
        let insightsBack = UITest.waitUntil(timeout: 3) { panelHeader(panelWin, "Insights") != nil }
        panelCheck(panelWin, insightsBack, "with Show Insights on again the Insights card returns")
        panelWin.close()

        // MARK: B. Desktop widget

        let widget = UIWindow(WidgetView().environmentObject(monitor), width: 380, height: 900)
        panelCheck(widget, d.bool(forKey: "showWidget"), "WidgetView sets showWidget when it appears")
        panelCheck(widget, d.bool(forKey: "widget.expanded") == false, "the widget starts collapsed")
        for name in ["CPU", "GPU", "Memory", "Storage"] {
            panelCheck(widget, panelRing(widget, name) != nil, "the collapsed widget has a \(name) ring with an accessibility label")
        }
        // Not reachable through accessibility in this harness (see the report): the rings' values read empty,
        // the Expand/Settings/Close buttons sit under a hover-only overlay (opacity 0, so left out of the tree),
        // and a ring's tap is a tap gesture that an accessibility press does not run.
        print("note: widget ring values, Expand, Settings and Close, and ring taps are not reachable here")

        // The expanded widget is the same UsagePanel as the menu bar panel, with prefix "widget". WidgetView
        // reads widget.expanded, so the state is set directly (the Expand button writes the same key).
        d.set(true, forKey: "widget.expanded")
        let widgetOpen = UITest.waitUntil(timeout: 3) { panelShows(widget, "Mac Monitor") }
        panelCheck(widget, widgetOpen, "with widget.expanded on the widget shows its title")
        for name in ["CPU", "GPU", "Memory", "Storage", "Network", "Insights"] + (hasBattery ? ["Battery"] : []) {
            panelCheck(widget, panelHeader(widget, name) != nil, "the expanded widget has the \(name) card")
        }
        panelCycleCards(widget, prefix: "widget", hasBattery: hasBattery, d)
        d.set(false, forKey: "widget.expanded")
        let ringsBack = UITest.waitUntil(timeout: 3) { panelRing(widget, "GPU") != nil }
        panelCheck(widget, ringsBack, "with widget.expanded off the rings come back")
        widget.close()
        d.set(false, forKey: "widget.expanded")
        d.set(false, forKey: "showWidget")

        // MARK: C. Menu bar label

        for style in MenuStyle.allCases {
            d.set(style.rawValue, forKey: "mb.style")
            for only in menuKeys {
                for k in menuKeys { d.set(k == only, forKey: "mb.\(k)") }
                let items = panelLabelItems(monitor, d)
                if only == "battery" && !monitor.battery.present {
                    expect(items.isEmpty, "\(style.rawValue): a Mac without a battery draws no battery item")
                    continue
                }
                let img = renderStatusImage(items: items, style: style)
                expect(img.map { $0.size.height == 22 && $0.size.width > 0 } ?? false,
                       "\(style.rawValue) draws the menu bar label with only \(only) switched on")
            }
        }
        for k in menuKeys { d.set(true, forKey: "mb.\(k)") }
        for style in MenuStyle.allCases {
            d.set(style.rawValue, forKey: "mb.style")
            let img = renderStatusImage(items: panelLabelItems(monitor, d), style: style)
            expect(img != nil, "\(style.rawValue) draws the label with every metric on")
        }
        for k in menuKeys { d.set(false, forKey: "mb.\(k)") }
        let none = panelLabelItems(monitor, d)
        expect(none.isEmpty, "with every metric off the label has no items")
        expect(renderStatusImage(items: none, style: .icon) == nil, "with every metric off nothing is drawn and nothing crashes")

        // MARK: end: collapse everything, restore preferences, drop the hook

        setKeys("popover", false)
        setKeys("widget", false)
        d.set(false, forKey: "widget.expanded")
        d.set(false, forKey: "showWidget")
        d.set(true, forKey: "watch.enabled")
        d.set(MenuStyle.icon.rawValue, forKey: "mb.style")
        for k in menuKeys { d.set(true, forKey: "mb.\(k)") }
        pins.value = [:]
        monitor.onSample = nil
    }
}

// MARK: - Helpers for the panel test

/// Records a check; on failure the window's accessibility tree is added to the message.
@MainActor
private func panelCheck(_ w: UIWindow, _ ok: Bool, _ what: String) {
    UITest.expect(ok, ok ? what : "\(what)\n\(w.dump())")
}

/// True if an element's label, title or value is exactly `text`.
@MainActor
private func panelShows(_ w: UIWindow, _ text: String) -> Bool {
    w.elements().contains { $0.label == text || $0.title == text || $0.value == text }
}

/// A card's header button: its label starts with "<name>, " (the value follows).
@MainActor
private func panelHeader(_ w: UIWindow, _ name: String) -> UIWindow.Element? {
    w.controls().first { $0.role == "AXButton" && $0.label.hasPrefix("\(name), ") }
}

@MainActor
private func panelLabel(_ w: UIWindow, _ name: String) -> String {
    panelHeader(w, name)?.label ?? ""
}

/// A control by its exact label, or else the first control that contains the text.
@MainActor
private func panelButton(_ w: UIWindow, _ label: String) -> UIWindow.Element? {
    w.control(label)
}

/// The accessibility element of a widget ring (ignores its children, so its label is the metric name).
@MainActor
private func panelRing(_ w: UIWindow, _ name: String) -> UIWindow.Element? {
    w.elements().first { $0.label == name }
}

/// Presses a control through accessibility. False if there is nothing to press.
@MainActor
@discardableResult
private func panelPress(_ e: UIWindow.Element?) -> Bool {
    guard let e else { return false }
    let sel = NSSelectorFromString("accessibilityPerformPress")
    guard e.object.responds(to: sel) else { return false }
    _ = e.object.perform(sel)
    UITest.wait(0.3)
    return true
}

/// The expandable cards: the metric (or Insights), its key suffix and a detail line only it shows.
@MainActor
private func panelCards() -> [(name: String, key: String, detail: String)] {
    [("CPU", "cpu", "Load average"), ("GPU", "gpu", "Renderer"), ("Memory", "memory", "Swap used"),
     ("Storage", "storage", "Read"), ("Network", "network", "Interface"),
     ("Battery", "battery", "Cycle count"), ("Insights", "insights", "Listening ports")]
}

/// Presses each card's header open and closed, checking its key and its detail line each time.
@MainActor
private func panelCycleCards(_ w: UIWindow, prefix: String, hasBattery: Bool, _ d: UserDefaults) {
    for card in panelCards() where card.key != "battery" || hasBattery {
        let key = "\(prefix).\(card.key)"
        panelCheck(w, d.bool(forKey: key) == false, "\(key) starts false")
        panelCheck(w, panelShows(w, card.detail) == false, "\(card.detail) is hidden while \(card.name) is collapsed")
        panelPress(panelHeader(w, card.name))
        panelCheck(w, d.bool(forKey: key), "pressing the \(card.name) header sets \(key) to true")
        let shown = UITest.waitUntil(timeout: 3) { panelShows(w, card.detail) }
        panelCheck(w, shown, "the \(card.name) card shows \(card.detail)")
        panelPress(panelHeader(w, card.name))
        panelCheck(w, d.bool(forKey: key) == false, "pressing the \(card.name) header again sets \(key) to false")
        let hidden = UITest.waitUntil(timeout: 3) { !panelShows(w, card.detail) }
        panelCheck(w, hidden, "the \(card.name) card hides \(card.detail) again")
    }
}

/// The menu bar items for the metrics switched on, as StatusLabel builds them.
@MainActor
private func panelLabelItems(_ m: Monitor, _ d: UserDefaults) -> [LabelItem] {
    Metric.menuBarMetrics
        .filter { d.bool(forKey: "mb.\($0.rawValue)") && ($0 != .battery || m.battery.present) }
        .map { LabelItem.make($0, m) }
}

/// Closes the app's own windows that the footer buttons opened during the test (not the test's UIWindows, which have no title).
@MainActor
private func panelCloseScenes() {
    for w in NSApp.windows {
        let t = w.title
        if t == "Cleanup" || t == "History" || t.hasPrefix("Mac Monitor Widget") || t.contains("Settings") { w.close() }
    }
}
