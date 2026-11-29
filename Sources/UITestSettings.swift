import SwiftUI
import AppKit

extension UITest {
    /// The Settings tabs, each hosted on its own. Every tab starts from its documented defaults.
    /// Alert behaviour is driven by assigning to the monitor and calling its onSample hook at once,
    /// in the same run-loop turn, so the monitor's own timer cannot overwrite the values in between.
    static func settings() {
        let d = UserDefaults.standard
        let monitor = Monitor()
        AlertEngine.shared.attach(monitor)

        // MARK: General

        settingsDefaults(["interval": 1.0, "watch.enabled": true])
        let general = UIWindow(GeneralSettings().environmentObject(monitor), width: 480, height: 420)
        settingsVerify(general, settingsPopup(general, "Update every") != nil, "General: the Update every picker is shown")

        // Count every sample so the sampling interval is checked, not only that nothing crashed.
        let samples = Box(0)
        let previousHook = monitor.onSample
        monitor.onSample = { m in samples.value += 1; previousHook?(m) }
        for value in [0.5, 1.0, 2.0, 5.0, 0.0, -1.0] {
            d.set(value, forKey: "interval")
            UITest.wait(0.3)
            settingsVerify(general, settingsPopup(general, "Update every") != nil,
                           "the Update every picker is still shown after interval \(value)")
        }
        // Zero and negative intervals must fall back to a sane one: the monitor keeps sampling.
        for value in [0.0, -1.0] {
            d.set(value, forKey: "interval")
            let before = samples.value
            UITest.wait(1.6)
            settingsVerify(general, samples.value > before, "the monitor keeps sampling with interval \(value)")
        }
        d.set(1.0, forKey: "interval")

        // Open at login: test mode records the login-item request instead of changing the real login items.
        settingsVerify(general, settingsValue(general, "Open at login") != nil, "General: the Open at login switch is shown")
        if settingsValue(general, "Open at login") == true {
            settingsPress(general, "Open at login") { Shell.recorded.count == 1 }
        }
        Shell.resetRecorded()
        settingsPress(general, "Open at login") { Shell.recorded.count == 1 }
        settingsVerify(general, Shell.recorded == [["login-item", "register"]],
                       "turning Open at login on records register only, got \(Shell.recorded)")
        settingsVerify(general, settingsValue(general, "Open at login") == true, "Open at login shows on after pressing")
        settingsPress(general, "Open at login") { Shell.recorded.count == 2 }
        settingsVerify(general, Shell.recorded == [["login-item", "register"], ["login-item", "unregister"]],
                       "turning Open at login off records unregister, got \(Shell.recorded)")
        settingsVerify(general, settingsValue(general, "Open at login") == false, "Open at login shows off after pressing again")

        settingsFlip(general, "Show Insights", key: "watch.enabled")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        settingsVerify(general, general.hasText("Version") && general.hasText(version), "General: Version and its value are shown")
        settingsVerify(general, general.hasText("Source"), "General: the Source row is shown")
        settingsVerify(general, general.has("github.com/lowkeyspectator/mac-monitor"), "General: the Source link is shown")
        settingsVerify(general, general.hasText("Checks once a minute"), "General: the Insights footer is shown")

        // MARK: Menu Bar

        let metricKeys: [(label: String, key: String)] = [
            ("CPU usage", "mb.cpu"), ("GPU usage", "mb.gpu"), ("Memory usage", "mb.memory"),
            ("Storage used", "mb.storage"), ("Network upload and download speed", "mb.network"),
        ]
        let allMetricKeys = metricKeys.map(\.key) + ["mb.battery"]
        settingsDefaults(["mb.visible": true, "mb.style": MenuStyle.icon.rawValue,
                          "mb.cpu": true, "mb.gpu": true, "mb.memory": true,
                          "mb.storage": true, "mb.network": true, "mb.battery": true])
        let bar = UIWindow(MenuBarSettings().environmentObject(monitor), width: 480, height: 600)
        for item in metricKeys { settingsFlip(bar, item.label, key: item.key) }
        if BatteryInfo.hasBattery {
            settingsFlip(bar, "Battery level", key: "mb.battery")
        } else {
            settingsVerify(bar, !settingsHas(bar, "Battery level"), "Menu Bar: no battery switch on a Mac without a battery")
        }

        for key in allMetricKeys { d.set(false, forKey: key) }
        UITest.wait(0.3)
        settingsPress(bar, "Show All") { allMetricKeys.allSatisfy { d.bool(forKey: $0) } }
        for key in allMetricKeys {
            settingsVerify(bar, d.bool(forKey: key), "Show All turns \(key) on")
        }

        settingsVerify(bar, settingsPopup(bar, "Style") != nil, "Menu Bar: the Style picker is shown")
        let sample = [
            LabelItem(metric: .cpu, value: 0.42, history: [0.1, 0.3, 0.42]),
            LabelItem(metric: .storage, value: 0.6, history: []),
            LabelItem(metric: .network, value: 0.2, history: [0.1, 0.2], up: 1_200_000, down: 340_000, symbol: "network"),
        ]
        for style in MenuStyle.allCases {
            d.set(style.rawValue, forKey: "mb.style")
            UITest.wait(0.3)
            let width = renderStatusImage(items: sample, style: style)?.size.width ?? 0
            settingsVerify(bar, width > 0, "style \(style.rawValue) draws the menu bar label with a width")
            settingsVerify(bar, settingsPopup(bar, "Style") != nil, "the Style picker is still shown with \(style.rawValue)")
        }
        settingsVerify(bar, renderStatusImage(items: [], style: .icon) == nil, "an empty item list draws no label")

        for key in allMetricKeys { d.set(false, forKey: key) }
        UITest.wait(0.3)
        settingsVerify(bar, settingsPopup(bar, "Style") != nil, "Menu Bar: the tab still works with every metric off")
        settingsVerify(bar, bar.hasText("Preview"), "Menu Bar: the preview is still shown with every metric off")
        for key in allMetricKeys { d.set(true, forKey: key) }
        UITest.wait(0.3)

        settingsVerify(bar, settingsValue(bar, "Show Mac Monitor in the menu bar") == true, "Menu Bar: the visibility switch is on")
        settingsPress(bar, "Show Mac Monitor in the menu bar") { !d.bool(forKey: "mb.visible") }
        settingsVerify(bar, !d.bool(forKey: "mb.visible"), "turning the visibility switch off sets mb.visible to false")
        settingsVerify(bar, bar.hasText("While hidden"), "Menu Bar: the hidden footer is shown")
        // Pressing it on again calls MenuBarItem.restore(), which clears AppKit's saved status item flags in
        // the app's own defaults. Not exercised here: the key is put back directly instead.
        d.set(true, forKey: "mb.visible")
        UITest.wait(0.3)
        settingsVerify(bar, bar.hasText("If the icon still doesn't appear"), "Menu Bar: the visible footer is shown again")

        // MARK: Widget

        settingsDefaults(["showWidget": false, "widget.level": WidgetLevel.desktop.rawValue, "widget.expanded": false])
        let widget = UIWindow(WidgetSettings().environmentObject(monitor), width: 480, height: 280)
        settingsVerify(widget, settingsValue(widget, "Show desktop widget") == false,
                       "Widget: the desktop widget switch follows showWidget (off)")
        // Pressing this switch calls openWindow or dismissWindow and never writes showWidget; WidgetView and
        // WindowConfigurator write that key. So the switch is checked for reading the key, not for pressing.
        d.set(true, forKey: "showWidget")
        UITest.wait(0.3)
        settingsVerify(widget, settingsValue(widget, "Show desktop widget") == true,
                       "Widget: the desktop widget switch follows showWidget (on)")
        d.set(false, forKey: "showWidget")
        UITest.wait(0.3)
        settingsVerify(widget, settingsValue(widget, "Show desktop widget") == false,
                       "Widget: the desktop widget switch follows showWidget (off again)")

        settingsFlip(widget, "Show details", key: "widget.expanded")
        settingsVerify(widget, settingsPopup(widget, "Position") != nil, "Widget: the Position picker is shown")
        for level in WidgetLevel.allCases {
            d.set(level.rawValue, forKey: "widget.level")
            UITest.wait(0.3)
            settingsVerify(widget, d.string(forKey: "widget.level") == level.rawValue, "Position stores \(level.rawValue)")
            settingsVerify(widget, settingsPopup(widget, "Position")?.text.contains(level.title) == true,
                           "the Position picker shows \(level.title)")
        }
        settingsVerify(widget, widget.hasText("Drag the widget anywhere"), "Widget: the footer is shown")

        // MARK: Alerts

        settingsDefaults([
            "alerts.cpu": false, "alerts.cpuLimit": 0.9, "alerts.cpuSeconds": 60.0,
            "alerts.memory": false, "alerts.memoryLevel": 4,
            "alerts.disk": false, "alerts.diskGB": 20.0,
            "alerts.battery": false, "alerts.batteryLimit": 0.2,
            "alerts.thermal": false, "alerts.longRunning": false, "alerts.memoryGrowth": false,
            "watch.enabled": true,
        ])
        let alerts = UIWindow(AlertSettings().environmentObject(monitor), width: 480, height: 600)
        settingsVerify(alerts, alerts.hasText("Notify me about"), "Alerts: the section header is shown")
        settingsVerify(alerts, alerts.hasText("Each alert is sent once"), "Alerts: the footer is shown")
        settingsAlertSwitch(alerts, "High CPU usage", key: "alerts.cpu", pickers: ["When above", "For at least"])
        settingsAlertSwitch(alerts, "Memory pressure", key: "alerts.memory", pickers: ["When pressure is"])
        settingsAlertSwitch(alerts, "Low disk space", key: "alerts.disk", pickers: ["When free space is below"])
        if BatteryInfo.hasBattery {
            settingsAlertSwitch(alerts, "Low battery", key: "alerts.battery", pickers: ["When at or below"])
        } else {
            settingsVerify(alerts, !settingsHas(alerts, "Low battery"), "Alerts: no battery alert on a Mac without a battery")
        }
        settingsFlip(alerts, "Mac running hot", key: "alerts.thermal")
        settingsFlip(alerts, "Long-running processes", key: "alerts.longRunning")
        settingsFlip(alerts, "A process that keeps using more memory", key: "alerts.memoryGrowth")

        d.set(false, forKey: "watch.enabled")
        UITest.wait(0.3)
        settingsVerify(alerts, !settingsHas(alerts, "Long-running processes"),
                       "Alerts: Long-running processes is hidden while Show Insights is off")
        settingsVerify(alerts, !settingsHas(alerts, "A process that keeps using more memory"),
                       "Alerts: the memory growth alert is hidden while Show Insights is off")
        settingsVerify(alerts, settingsHas(alerts, "Mac running hot"), "Alerts: the other switches stay while Show Insights is off")
        d.set(true, forKey: "watch.enabled")
        UITest.wait(0.3)
        settingsVerify(alerts, settingsHas(alerts, "Long-running processes"), "Alerts: Long-running processes returns with Show Insights")

        settingsPress(alerts, "Send Test Notification") { AlertEngine.shared.posted.contains { $0.id == "test" } }
        settingsVerify(alerts, AlertEngine.shared.posted.contains { $0.id == "test" && $0.title == "Mac Monitor alerts are on" },
                       "Send Test Notification posts the test entry")

        // Behaviour: assign to the monitor and call its hook at once, so no timer sample runs in between.
        func posted(_ id: String) -> Int { AlertEngine.shared.posted.filter { $0.id == id }.count }

        // Memory: the condition must hold for 10 seconds before anything is posted.
        settingsOnlyAlerts(["memory"])
        d.set(4, forKey: "alerts.memoryLevel")
        monitor.memory.pressure = 4
        AlertEngine.shared.posted = []
        monitor.onSample?(monitor)
        monitor.onSample?(monitor)
        settingsVerify(alerts, AlertEngine.shared.posted.isEmpty, "critical memory pressure does not alert before 10 seconds")

        // Disk: no hold time; one alert per problem, re-armed once the space is back.
        settingsOnlyAlerts(["disk"])
        d.set(20.0, forKey: "alerts.diskGB")
        monitor.volumes = settingsVolume(availableBytes: 5_000_000_000)
        AlertEngine.shared.posted = []
        monitor.onSample?(monitor)
        settingsVerify(alerts, posted("disk") == 1, "5 GB free on a 20 GB limit posts one disk alert")
        settingsVerify(alerts, AlertEngine.shared.posted.first { $0.id == "disk" }?.body.contains("Test") == true,
                       "the disk alert names the volume")
        monitor.onSample?(monitor)
        settingsVerify(alerts, posted("disk") == 1, "the same low disk condition does not post again")
        monitor.volumes = settingsVolume(availableBytes: 400_000_000_000)
        monitor.onSample?(monitor)
        monitor.volumes = settingsVolume(availableBytes: 5_000_000_000)
        monitor.onSample?(monitor)
        settingsVerify(alerts, posted("disk") == 2, "after space recovers, the low disk condition alerts again")

        d.set(10.0, forKey: "alerts.diskGB")
        AlertEngine.shared.posted = []
        monitor.volumes = settingsVolume(availableBytes: 15_000_000_000)
        monitor.onSample?(monitor)
        settingsVerify(alerts, AlertEngine.shared.posted.isEmpty, "15 GB free is not below a 10 GB limit")

        d.set(false, forKey: "alerts.disk")
        d.set(20.0, forKey: "alerts.diskGB")
        monitor.volumes = settingsVolume(availableBytes: 5_000_000_000)
        AlertEngine.shared.posted = []
        monitor.onSample?(monitor)
        settingsVerify(alerts, AlertEngine.shared.posted.isEmpty, "with Low disk space off nothing is posted")
        d.set(true, forKey: "alerts.disk")
        monitor.onSample?(monitor)
        settingsVerify(alerts, posted("disk") == 1, "turning Low disk space back on alerts again")

        // CPU: needs the average over the whole period, so one sample at 100% posts nothing.
        settingsOnlyAlerts(["cpu"])
        d.set(0.9, forKey: "alerts.cpuLimit")
        d.set(30.0, forKey: "alerts.cpuSeconds")
        monitor.cpuTotal = 1.0
        AlertEngine.shared.posted = []
        monitor.onSample?(monitor)
        settingsVerify(alerts, AlertEngine.shared.posted.isEmpty, "one CPU sample at 100% does not alert before the period is covered")

        // Thermal: needs 5 seconds of a serious or critical state, so one sample posts nothing.
        settingsOnlyAlerts(["thermal"])
        monitor.system.thermal = .critical
        AlertEngine.shared.posted = []
        monitor.onSample?(monitor)
        settingsVerify(alerts, AlertEngine.shared.posted.isEmpty, "a critical thermal state does not alert before 5 seconds")

        settingsOnlyAlerts([])
        for kind in ["cpu", "memory", "disk", "battery", "thermal", "longRunning", "memoryGrowth"] {
            settingsVerify(alerts, !d.bool(forKey: "alerts.\(kind)"), "alerts.\(kind) is off at the end")
        }
        // Samples from this monitor must not reach the alert engine after the test ends.
        monitor.onSample = nil
    }

    // MARK: helpers

    private static func settingsDefaults(_ values: [String: Any]) {
        for (key, value) in values { UserDefaults.standard.set(value, forKey: key) }
    }

    /// Sets the seven "alerts.*" switches: on for the kinds listed, off for the rest.
    private static func settingsOnlyAlerts(_ on: [String]) {
        for kind in ["cpu", "memory", "disk", "battery", "thermal", "longRunning", "memoryGrowth"] {
            UserDefaults.standard.set(on.contains(kind), forKey: "alerts.\(kind)")
        }
    }

    /// Records a check; on failure the window's accessibility tree is added to the message.
    private static func settingsVerify(_ w: UIWindow, _ condition: Bool, _ what: String) {
        expect(condition, condition ? what : "\(what)\n\(w.dump())")
    }

    /// The control for a label. In the grouped Forms a label is a static text beside its switch or pop-up,
    /// and the control itself has no title, so the control is the first one of `role` after the label.
    /// Buttons and links have their own title and are found by `control`.
    private static func settingsControl(_ w: UIWindow, _ label: String, role: String) -> UIWindow.Element? {
        let all = w.elements()
        if let i = all.firstIndex(where: { $0.role == "AXStaticText" && $0.text == label }) {
            return all[(i + 1)...].first { $0.role == role }
        }
        return w.control(label)
    }

    /// The switch with this label, or nil.
    private static func settingsSwitch(_ w: UIWindow, _ label: String) -> UIWindow.Element? {
        settingsControl(w, label, role: "AXCheckBox")
    }

    /// The pop-up picker with this label, or nil.
    private static func settingsPopup(_ w: UIWindow, _ label: String) -> UIWindow.Element? {
        let all = w.elements()
        if let i = all.firstIndex(where: { $0.role == "AXStaticText" && $0.text == label }) {
            return all[(i + 1)...].first { $0.role == "AXPopUpButton" }
        }
        return w.popups().first { $0.text.contains(label) }
    }

    /// True if a switch, button or link with this label is shown.
    private static func settingsHas(_ w: UIWindow, _ label: String) -> Bool {
        settingsSwitch(w, label) != nil || w.control(label) != nil
    }

    /// The on/off state of the switch with this label; nil if there is no such switch.
    private static func settingsValue(_ w: UIWindow, _ label: String) -> Bool? {
        guard let e = settingsSwitch(w, label) else { return nil }
        return e.value == "1"
    }

    /// Presses the switch, button or link with this label. The preference can lag the switch's on-screen
    /// state, so after the press this waits (up to 3 s) until `done` holds. False if there is no such control.
    @discardableResult
    private static func settingsPress(_ w: UIWindow, _ label: String, until done: () -> Bool = { true }) -> Bool {
        guard let e = settingsSwitch(w, label) ?? w.control(label) else { return false }
        let sel = NSSelectorFromString("accessibilityPerformPress")
        guard e.object.responds(to: sel) else { return false }
        _ = e.object.perform(sel)
        UITest.wait(0.25)
        UITest.waitUntil(timeout: 3) { done() }
        return true
    }

    /// Presses a switch and checks its preference follows, then presses it again to restore the preference.
    private static func settingsFlip(_ w: UIWindow, _ label: String, key: String) {
        let d = UserDefaults.standard
        let start = d.bool(forKey: key)
        settingsVerify(w, settingsValue(w, label) == start, "\(label) shows \(key) = \(start)")
        settingsPress(w, label) { d.bool(forKey: key) == !start }
        settingsVerify(w, d.bool(forKey: key) == !start, "pressing \(label) sets \(key) to \(!start)")
        settingsVerify(w, settingsValue(w, label) == !start, "\(label) shows its new state")
        settingsPress(w, label) { d.bool(forKey: key) == start }
        settingsVerify(w, d.bool(forKey: key) == start, "pressing \(label) again restores \(key)")
    }

    /// An alert switch: its key follows the press, and its dependent pickers show only while it is on.
    private static func settingsAlertSwitch(_ w: UIWindow, _ label: String, key: String, pickers: [String]) {
        let d = UserDefaults.standard
        settingsVerify(w, settingsValue(w, label) == false, "\(label) starts off")
        for p in pickers { settingsVerify(w, settingsPopup(w, p) == nil, "\(p) is hidden while \(label) is off") }
        settingsPress(w, label) { d.bool(forKey: key) }
        settingsVerify(w, d.bool(forKey: key), "pressing \(label) turns on \(key)")
        for p in pickers { settingsVerify(w, settingsPopup(w, p) != nil, "\(p) appears while \(label) is on") }
        settingsPress(w, label) { !d.bool(forKey: key) }
        settingsVerify(w, !d.bool(forKey: key), "pressing \(label) again turns \(key) off")
        for p in pickers { settingsVerify(w, settingsPopup(w, p) == nil, "\(p) hides again while \(label) is off") }
    }

    /// A volume named "Test" on the root path with the given free space; the total is 500 GB.
    private static func settingsVolume(availableBytes: UInt64) -> [VolumeInfo] {
        [VolumeInfo(name: "Test", path: "/", total: 500_000_000_000, available: availableBytes)]
    }
}
