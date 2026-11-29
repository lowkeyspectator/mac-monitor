import SwiftUI
import AppKit

/// Developer aid: `MacMonitor --uitest [name]` hosts the app's real views in windows and drives them
/// through the accessibility tree: it finds each button and switch and presses it, then checks what
/// changed. Everything runs against a throw-away home folder (see `sandbox()`), commands are recorded
/// instead of run, and confirmation alerts are answered by `Confirm.autoAnswer`.
/// `MacMonitor --stress [name]` runs the heavy-load checks the same way.
@MainActor
enum UITest {
    static var cases: [(String, @MainActor () -> Void)] {
        var c: [(String, @MainActor () -> Void)] = [("harness", harness)]
        c.append(("insights", insights))
        c.append(("cleanup", cleanup))
        c.append(("aitools", aiToolsWindow))
        c.append(("settings", settings))
        c.append(("history", historyWindow))
        c.append(("panel", panel))
        c.append(("log", cleanupLog))
        c.append(("cleanupsettings", cleanupSettings))
        c.append(("journey", journey))
        c.append(("shots", shots))
        return c
    }

    static var stressCases: [(String, @MainActor () -> Void)] {
        var c: [(String, @MainActor () -> Void)] = []
        c.append(("scan", stressScan))
        c.append(("watch", stressWatch))
        c.append(("ui", stressUI))
        #if ST_PROBE
        c.append(("probe", memProbe))
        #endif
        return c
    }

    static func expect(_ condition: Bool, _ what: String) { SelfTest.expect(condition, what) }

    // MARK: running

    static func runIfRequested() {
        let args = CommandLine.arguments
        let ui = args.firstIndex(of: "--uitest"), stress = args.firstIndex(of: "--stress")
        guard let i = ui ?? stress else { return }
        let only = i + 1 < args.count ? args[i + 1] : nil
        let all = ui != nil ? cases : stressCases
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                // Tests change preferences; put the user's back afterwards whatever happens.
                let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
                let saved = UserDefaults.standard.persistentDomain(forName: domain)
                // Asking for the app's accessibility element is what makes SwiftUI build its tree.
                let app = AXUIElementCreateApplication(getpid())
                _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                let selected = all.filter { only == nil || $0.0 == only }
                if selected.isEmpty { print("no test named \(only ?? "")"); exit(2) }
                var failed = 0
                for (name, run) in selected {
                    let root = sandbox()
                    let began = Date()
                    let before = SelfTest.failureCount
                    autoreleasepool { run(); closeAll() }
                    try? FileManager.default.removeItem(at: root)
                    let ok = SelfTest.failureCount == before
                    if !ok { failed += 1 }
                    print("\(ok ? "ok  " : "FAIL") \(name)  (\(String(format: "%.1f", Date().timeIntervalSince(began))) s)")
                }
                if let saved { UserDefaults.standard.setPersistentDomain(saved, forName: domain) }
                else { UserDefaults.standard.removePersistentDomain(forName: domain) }
                print("\(SelfTest.checkCount) checks, \(SelfTest.failureCount) failed")
                exit(failed == 0 ? 0 : 1)
            }
        }
    }

    /// A fresh, empty home, temporary and support folder for one test, and clean recorded state.
    @discardableResult
    static func sandbox() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mm-uitest-\(UUID().uuidString)", isDirectory: true)
        for sub in ["home", "tmp", "support"] {
            try? FileManager.default.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        Env.home = root.appendingPathComponent("home", isDirectory: true)
        Env.tmp = root.appendingPathComponent("tmp", isDirectory: true)
        Env.support = root.appendingPathComponent("support", isDirectory: true)
        Env.isTest = true
        Shell.resetRecorded()
        Confirm.asked = []
        Confirm.autoAnswer = true
        AlertEngine.shared.reset()
        CleanupModel.shared.resetForTests()
        ProcessWatch.shared.reset()
        return root
    }

    /// Lets SwiftUI and background work catch up by running the main run loop for a while.
    static func wait(_ seconds: TimeInterval = 0.35) {
        autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date()) }
        autoreleasepool { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// Runs the run loop until `condition` is true. Returns false if it never was.
    @discardableResult
    static func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return false }
            autoreleasepool { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        }
        return true
    }

    private static var windows: [UIWindow] = []
    static func register(_ w: UIWindow) { windows.append(w) }
    /// A closed window is dropped at once, so a test that opens many does not keep them all alive.
    static func unregister(_ w: UIWindow) { windows.removeAll { $0 === w } }
    static func closeAll() { autoreleasepool { let all = windows; windows = []; all.forEach { $0.close() } } }

    // MARK: fixture

    /// Creates a file of `kb` kilobytes at a path under the sandbox ("~/…" or "/private/tmp/…"),
    /// last modified `ageDays` ago. Returns its URL.
    @discardableResult
    static func file(_ pattern: String, kb: Int = 64, ageDays: Double = 0) -> URL {
        let url = URL(fileURLWithPath: Env.expand(pattern))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x5A, count: max(1, kb) * 1024))
        age(url, days: ageDays)
        return url
    }

    /// Sets the modification date of a file or folder to `days` ago.
    static func age(_ url: URL, days: Double) {
        guard days > 0 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)],
                                               ofItemAtPath: url.path)
    }

    /// A small, known set of caches, downloads, AI-tool data and temp files in the sandbox.
    /// Sizes are in the comments so tests can check totals.
    static func buildFixture() {
        file("~/Library/Caches/Google/Chrome/data.bin", kb: 300)                 // google.caches   safe
        file("~/Library/Caches/Homebrew/pkg.tar", kb: 200)                       // brew.cache      safe, command
        file("~/Library/Caches/SomeApp/cache.bin", kb: 100)                      // app.caches      review
        file("~/Library/Developer/Xcode/DerivedData/ProjA/main.o", kb: 150)      // xcode.derived   safe
        file("~/Library/Logs/old.log", kb: 20, ageDays: 60)                      // logs.old        safe
        file("~/Library/Logs/new.log", kb: 20)                                   // too new
        file("~/Downloads/Installer.dmg", kb: 400)                               // downloads.installers
        file("~/Downloads/old-report.pdf", kb: 50, ageDays: 200)                 // downloads.old
        file("~/Downloads/new-notes.pdf", kb: 50)                                // neither
        for i in 1...25 {                                                        // claude.history: 5 of 25 qualify
            file("~/.claude/projects/proj/session-\(i).jsonl", kb: 10, ageDays: 100 + Double(i))
        }
        file("~/.claude/settings.json", kb: 1)                                   // never touched
        file("~/Library/Application Support/Claude/claude-code/1.0/claude", kb: 250, ageDays: 30)  // claude.versions (old one)
        file("~/Library/Application Support/Claude/claude-code/2.0/claude", kb: 250)               // newest, kept
        age(URL(fileURLWithPath: Env.expand("~/Library/Application Support/Claude/claude-code/1.0")), days: 30)
        file("~/.codex/packages/v1/pkg.bin", kb: 120, ageDays: 20)               // codex.packages (old one)
        file("~/.codex/packages/v2/pkg.bin", kb: 120)
        age(URL(fileURLWithPath: Env.expand("~/.codex/packages/v1")), days: 20)
        file("~/.grok/downloads/file.bin", kb: 80)                               // grok.downloads  review
        file("/private/tmp/claude-501/old-session/scratch.txt", kb: 90, ageDays: 5)   // tmp.claude safe
        age(URL(fileURLWithPath: Env.expand("/private/tmp/claude-501/old-session")), days: 5)
        file("/private/tmp/leftover/data.bin", kb: 70, ageDays: 10)              // tmp.other review
        age(URL(fileURLWithPath: Env.expand("/private/tmp/leftover")), days: 10)
        file("/private/tmp/fresh.txt", kb: 5)                                    // too new
    }

    /// A made-up process for Process Watch tests.
    static func process(_ pid: Int32, _ name: String, path: String? = nil, ppid: Int32 = 500, uid: UInt32 = getuid(),
                        tty: Bool = true, hours: Double = 1, mb: Double = 50) -> ProcessDetail {
        ProcessDetail(pid: pid, ppid: ppid, uid: uid, name: name, path: path ?? "/Applications/\(name).app/Contents/MacOS/\(name)",
                      hasTTY: tty, age: hours * 3600, cpuTime: 1, memory: UInt64(mb * 1_048_576), resident: UInt64(mb * 1_048_576))
    }

    /// Renders each new window with fixture data, to look at. Saves PNGs into the folder named by the
    /// MM_SHOTS environment variable; without it, only checks that every window can be drawn.
    static func shots() {
        let dir = ProcessInfo.processInfo.environment["MM_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("mm-shots-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let m = CleanupModel.shared, pw = ProcessWatch.shared, d = UserDefaults.standard
        d.set(90, forKey: "cleanup.downloadsDays"); d.set(90, forKey: "cleanup.historyDays")
        d.set(true, forKey: "history.enabled"); d.set("day", forKey: "history.range")
        d.set(true, forKey: "watch.enabled"); d.set(true, forKey: "popover.insights"); d.set(true, forKey: "popover.storage")
        buildFixture()
        m.scan(); waitUntil { !m.scanning && !m.results.isEmpty }
        pw.ingest([process(11, "Claude", hours: 30, mb: 600), process(12, "claude", path: "/Users/x/.claude/local/claude", hours: 3, mb: 250),
                   process(13, "codex", path: "/Users/x/.codex/bin/codex", hours: 1, mb: 120),
                   process(14, "node", path: "/usr/local/bin/node", ppid: 1, tty: false, hours: 5, mb: 90)]
                  + (0..<6).map { process(Int32(100 + $0), "SimApp", path: "/Library/Developer/CoreSimulator/x/SimApp\($0)", hours: 9, mb: 70) },
                  ports: [PortEntry(pid: 14, name: "node", port: 3000, address: "*"), PortEntry(pid: 12, name: "claude", port: 58422, address: "127.0.0.1")])
        let hm = HistoryModel.shared
        hm.reload(); waitUntil { !hm.loading }
        let now = Date()
        for i in 0..<180 {
            let x = Double(i)
            hm.store.add(HistorySample(at: now.addingTimeInterval(-(179 - x) * 60), cpu: 0.25 + 0.2 * sin(x / 9), memory: 0.6 + 0.1 * sin(x / 25),
                                       gpu: 0.1 + 0.08 * cos(x / 6), diskRead: 2e6 * abs(sin(x / 5)), diskWrite: 1e6, netDown: 4e5 * abs(cos(x / 7)),
                                       netUp: 5e4, topCPU: "Xcode", topMemory: "Claude"))
        }
        hm.flush()
        let monitor = Monitor()
        func shoot<V: View>(_ name: String, _ view: V, _ w: CGFloat, _ h: CGFloat) {
            let win = UIWindow(view, width: w, height: h)
            wait(0.8)
            expect(win.snapshot(to: dir.appendingPathComponent("\(name).png")), "\(name) can be drawn")
            expect(!win.texts().isEmpty, "\(name) has content")
        }
        for (tab, name) in [("storage", "cleanup-storage"), ("aiTools", "cleanup-aitools")] {
            d.set(tab, forKey: "cleanup.tab")
            shoot(name, CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw), 580, 760)
        }
        m.selected = ["google.caches", "xcode.derived"]
        m.cleanSelected(); waitUntil { !m.cleaning && !m.log.isEmpty }
        d.set("log", forKey: "cleanup.tab")
        shoot("cleanup-log", CleanupWindow(scansOnOpen: false).environmentObject(m).environmentObject(pw), 580, 420)
        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        shoot("history", HistoryView().environmentObject(hm), 540, 620)
        shoot("settings-cleanup", CleanupSettings().environmentObject(m), 480, 600)
        shoot("panel", MenuPanel().environmentObject(monitor), 340, 1250)
        monitor.onSample = nil
        d.set("storage", forKey: "cleanup.tab")
        if ProcessInfo.processInfo.environment["MM_SHOTS"] == nil { try? FileManager.default.removeItem(at: dir) } else { print("screenshots in \(dir.path)") }
    }

    // MARK: the harness's own check

    /// Proves the harness can see and press real controls before any other test relies on it.
    static func harness() {
        UserDefaults.standard.set(false, forKey: "uitest.flag")
        let w = UIWindow(HarnessProbe(), width: 300, height: 200)
        expect(w.hasText("Probe count 0"), "harness sees static text")
        expect(w.press("Add one"), "harness finds and presses a button")
        wait()
        expect(w.hasText("Probe count 1"), "pressing a button changes the view")
        if CommandLine.arguments.contains("--dump-tree") { print(w.dump()) }
        expect(w.toggleValue("Probe switch") == false, "harness reads a switch")
        expect(w.press("Probe switch"), "harness presses a switch")
        wait()
        expect(w.toggleValue("Probe switch") == true, "pressing a switch flips it")
        expect(UserDefaults.standard.bool(forKey: "uitest.flag"), "the switch wrote its preference")
        expect(!w.press("No such control"), "pressing a missing control reports false")
        UserDefaults.standard.removeObject(forKey: "uitest.flag")
    }
}

private struct HarnessProbe: View {
    @State private var count = 0
    @AppStorage("uitest.flag") private var flag = false
    var body: some View {
        VStack {
            Text("Probe count \(count)")
            Button("Add one") { count += 1 }
            Toggle("Probe switch", isOn: $flag)
        }
        .padding()
    }
}

/// One SwiftUI view hosted in a real window, with helpers to read and press what is in it.
@MainActor
final class UIWindow {
    struct Element {
        let object: NSObject
        let role: String, label: String, title: String, value: String
        var text: String { [label, title, value].filter { !$0.isEmpty }.joined(separator: " | ") }
    }

    let window: NSWindow
    /// The hosting view; released when the window closes so the SwiftUI view tree can be freed.
    private var host: NSView?

    init<V: View>(_ view: V, width: CGFloat = 480, height: CGFloat = 700) {
        let made: (NSView, NSWindow) = autoreleasepool {
            let h = NSHostingView(rootView: view.frame(width: width).frame(maxHeight: .infinity, alignment: .top))
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
                             styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = h
            w.orderFrontRegardless()
            return (h as NSView, w)
        }
        host = made.0
        window = made.1
        UITest.register(self)
        UITest.wait(0.5)
    }

    private var closed = false

    /// Closes the window and lets go of its view. Safe to call twice.
    func close() {
        guard !closed else { return }
        closed = true
        // A whole test runs inside one run-loop callback, and that callback's autorelease pool drains
        // only when the test ends. AppKit autoreleases a closing window into it, so without a pool of
        // its own here every closed window (and all its views) would stay alive until the run finished.
        autoreleasepool {
            window.contentView = nil
            window.close()
            host = nil
        }
        UITest.unregister(self)
    }

    private static func string(_ o: NSObject, _ selector: String) -> String {
        let sel = NSSelectorFromString(selector)
        guard o.responds(to: sel), let v = o.perform(sel)?.takeUnretainedValue() else { return "" }
        return "\(v)"
    }

    private static func children(_ o: NSObject) -> [NSObject] {
        let sel = NSSelectorFromString("accessibilityChildren")
        guard o.responds(to: sel), let v = o.perform(sel)?.takeUnretainedValue() as? [NSObject] else { return [] }
        return v
    }

    /// Every accessibility element in the window, depth first.
    func elements() -> [Element] {
        autoreleasepool { readElements() }
    }

    private func readElements() -> [Element] {
        var out: [Element] = []
        func walk(_ o: NSObject, _ depth: Int) {
            guard depth < 60 else { return }
            out.append(Element(object: o, role: Self.string(o, "accessibilityRole"), label: Self.string(o, "accessibilityLabel"),
                               title: Self.string(o, "accessibilityTitle"), value: Self.string(o, "accessibilityValue")))
            for c in Self.children(o) { walk(c, depth + 1) }
        }
        if let host { walk(host, 0) }
        return out
    }

    /// Everything readable in the window, one string per element.
    func texts() -> [String] { elements().map(\.text).filter { !$0.isEmpty } }
    func hasText(_ s: String) -> Bool { texts().contains { $0.contains(s) } }
    func count(ofText s: String) -> Int { texts().filter { $0.contains(s) }.count }

    static let pressable: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXLink", "AXMenuButton"]

    /// Controls that can be pressed (buttons, switches, radio buttons, disclosure arrows).
    func controls() -> [Element] { elements().filter { Self.pressable.contains($0.role) } }
    func control(_ text: String) -> Element? {
        let all = controls()
        return all.first { $0.label == text || $0.title == text } ?? all.first { $0.text.contains(text) }
    }
    func has(_ text: String) -> Bool { control(text) != nil }

    /// Presses the first control whose label or title is (or contains) `text`. False if there is none.
    @discardableResult
    func press(_ text: String) -> Bool {
        guard let e = control(text) else { return false }
        let sel = NSSelectorFromString("accessibilityPerformPress")
        guard e.object.responds(to: sel) else { return false }
        autoreleasepool { _ = e.object.perform(sel) }
        UITest.wait(0.25)
        return true
    }

    /// The on/off state of a switch or checkbox; nil if there is no such control.
    func toggleValue(_ text: String) -> Bool? {
        guard let e = control(text), e.role == "AXCheckBox" else { return nil }
        return e.value == "1"
    }

    /// Puts a switch in the wanted state by pressing it if needed. False if there is no such switch.
    @discardableResult
    func setToggle(_ text: String, _ on: Bool) -> Bool {
        guard let now = toggleValue(text) else { return false }
        return now == on ? true : press(text)
    }

    /// Types into the first text field whose label, title or placeholder contains `text`.
    @discardableResult
    func setText(_ text: String, to newValue: String) -> Bool {
        let fields = elements().filter { $0.role == "AXTextField" }
        guard let e = fields.first(where: { $0.text.contains(text) }) ?? (fields.count == 1 ? fields.first : nil) else { return false }
        let sel = NSSelectorFromString("setAccessibilityValue:")
        guard e.object.responds(to: sel) else { return false }
        _ = e.object.perform(sel, with: newValue as NSString)
        UITest.wait(0.25)
        return true
    }

    /// Pop-up menus (pickers) by label. Pressing one would open a menu and block, so tests read them here
    /// and change the preference behind them directly.
    func popups() -> [Element] { elements().filter { $0.role == "AXPopUpButton" } }
    func popup(_ text: String) -> Element? { popups().first { $0.text.contains(text) } }

    /// Saves what the window shows as a PNG. No screen-recording permission needed: the view draws itself.
    @discardableResult
    func snapshot(to url: URL) -> Bool {
        guard let host else { return false }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }

    /// The whole tree as text, for failure messages.
    func dump() -> String { elements().map { "\($0.role) \($0.text)" }.joined(separator: "\n") }
}
