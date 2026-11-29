import SwiftUI
import AppKit
import Darwin

/// U1: the Insights card. Made-up process lists go into Process Watch, and each row, button, threshold,
/// alert and the on/off switch is checked as the card shows it.
extension UITest {
    static func insights() {
        let pw = ProcessWatch.shared
        let d = UserDefaults.standard
        d.set(false, forKey: "uitest.insights")
        d.set(true, forKey: "watch.enabled")
        d.set(24.0, forKey: "watch.longHours")
        d.set(200.0, forKey: "watch.longMB")
        d.set(false, forKey: "alerts.longRunning")
        d.set(false, forKey: "alerts.memoryGrowth")

        let w = UIWindow(InsightsCard(prefix: "uitest").environmentObject(pw), width: 340, height: 700)
        let base = Date()

        // Collapsed: only the header.
        uiCheck(w, headerButton(w) != nil, "the Insights header control exists")
        uiCheck(w, w.hasText("Checking…"), "summary reads Checking… before any data")
        expect(!w.hasText("Listening ports"), "collapsed card does not show Listening ports")

        // Expand by pressing the header.
        pressHeader(w)
        expect(UITest.waitUntil(timeout: 3) { d.bool(forKey: "uitest.insights") },
               "pressing the header saves uitest.insights = true")
        uiCheck(w, w.hasText("Listening ports"), "expanded card shows Listening ports")
        uiCheck(w, w.hasText("None"), "expanded card shows None for ports")
        uiCheck(w, w.hasText("Checking…"), "empty detail reads Checking… before any data")

        // Ordinary list: three young, small processes, no ports.
        pw.reset()
        pw.ingest([
            process(101, "Notes", hours: 0.2, mb: 60),
            process(102, "Calc", hours: 0.1, mb: 30),
            process(103, "Maps", hours: 0.5, mb: 90),
        ], ports: [], at: base)
        UITest.wait()
        expect(pw.summary == "Nothing needs attention", "an ordinary list gives the summary Nothing needs attention")
        uiCheck(w, w.hasText("Nothing needs attention"), "the card reads Nothing needs attention")
        uiCheck(w, w.hasText("No long-running, orphaned or growing processes."),
                "the card says no long-running, orphaned or growing processes")

        // Long-running: 30 h old and 500 MB, under /Applications, not a regular app.
        pw.reset()
        let bigTool = process(110, "BigTool", hours: 30, mb: 500)
        pw.ingest([bigTool], ports: [], at: base)
        UITest.wait()
        expect(pw.summary == "1 thing to look at", "one long-running process gives the singular summary")
        uiCheck(w, w.hasText("1 thing to look at"), "the card reads 1 thing to look at")
        uiCheck(w, w.hasText("BigTool"), "the long-running row shows the process name")
        uiCheck(w, w.hasText("running 1d 6h"), "the long-running row shows running 1d 6h")
        expect(pw.flaggedMemory == UInt64(500 * 1_048_576), "the header's memory figure is the flagged 500 MB")
        uiCheck(w, !w.controls().contains { $0.text.contains("BigTool") },
                "the long-running row has no button, since the made-up pid is not a running app")

        // Thresholds: the preferences decide the flag.
        d.set(48.0, forKey: "watch.longHours")
        pw.ingest([bigTool], ports: nil, at: base)
        UITest.wait()
        expect(!pw.flags.contains { $0.kind == .longRunning }, "longHours 48: a 30 h process is no longer flagged")
        uiCheck(w, !w.hasText("BigTool"), "longHours 48: the row is gone")
        d.set(24.0, forKey: "watch.longHours")
        d.set(1000.0, forKey: "watch.longMB")
        pw.ingest([bigTool], ports: nil, at: base)
        UITest.wait()
        expect(!pw.flags.contains { $0.kind == .longRunning }, "longMB 1000: a 500 MB process is no longer flagged")
        uiCheck(w, !w.hasText("BigTool"), "longMB 1000: the row is gone")
        d.set(200.0, forKey: "watch.longMB")
        pw.ingest([bigTool], ports: nil, at: base)
        UITest.wait()
        expect(pw.flags.contains { $0.kind == .longRunning }, "back at 24 h and 200 MB the process is flagged again")
        uiCheck(w, w.hasText("BigTool"), "back at the defaults the row returns")

        // Simulators: five processes, eight hours old.
        pw.reset()
        let sims = (0..<5).map {
            process(Int32(120 + $0), "launchd_sim", path: "/Library/Developer/CoreSimulator/Devices/launchd_sim",
                    hours: 8, mb: 100)
        }
        pw.ingest(sims, ports: [], at: base)
        UITest.wait()
        uiCheck(w, w.hasText("iOS Simulator"), "the simulator row is titled iOS Simulator")
        uiCheck(w, w.hasText("5 processes"), "the simulator row counts 5 processes")
        uiCheck(w, hasRowButton(w, row: "iOS Simulator", title: "Shut Down"), "the simulator row has a Shut Down button")

        Confirm.autoAnswer = false
        expect(Confirm.asked.isEmpty, "no question has been asked before Shut Down is pressed")
        clickRowButton(w, row: "iOS Simulator")
        expect(Confirm.asked.count == 1, "declining asks exactly one question")
        expect(Confirm.asked.first?.contains("Simulators") ?? false, "the question mentions Simulators")
        expect(Shell.recorded.isEmpty, "declining runs no command")

        Confirm.autoAnswer = true
        clickRowButton(w, row: "iOS Simulator")
        expect(UITest.waitUntil { !Shell.recorded.isEmpty }, "confirming runs the simulator shutdown command")
        expect(Shell.recorded == [["/usr/bin/xcrun", "simctl", "shutdown", "all"]],
               "the recorded command is exactly xcrun simctl shutdown all")
        UITest.wait(2.0)   // the action schedules a refresh about 1.5 s later; let it run before the next section

        // Orphan with a real process: a child we own, so End has something real to end.
        pw.reset()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["600"]
        do { try child.run() } catch {
            expect(false, "the sleep fixture could not be started: \(error)")
            return
        }
        defer { if child.isRunning { child.terminate() } }
        pw.ingest([process(child.processIdentifier, "node", path: "/usr/local/bin/node", ppid: 1,
                           tty: false, hours: 2, mb: 80)], ports: [], at: base)
        UITest.wait()
        uiCheck(w, w.hasText("No parent"), "the orphan row says No parent")
        uiCheck(w, hasRowButton(w, row: "node", title: "End"), "the orphan row has an End button")

        Confirm.autoAnswer = false
        clickRowButton(w, row: "node")
        expect(child.isRunning, "declining End leaves the process running")
        expect(Confirm.asked.last?.hasPrefix("End") ?? false, "End asks for confirmation first")
        Confirm.autoAnswer = true
        clickRowButton(w, row: "node")
        let ended = UITest.waitUntil(timeout: 5) { !child.isRunning }
        expect(ended, "confirming End stops the process")
        if ended {   // terminationReason raises if the process is still running
            expect(child.terminationReason == .uncaughtSignal, "the process ended by a signal")
            expect(child.terminationStatus == SIGTERM, "the signal was SIGTERM (15)")
        }
        UITest.wait(2.0)

        // Safety: nothing is allowed for pids 1, 0 or this app, so terminate asks nothing.
        expect(WatchActions.allowed([1, 0, getpid()]).isEmpty, "allowed() refuses pids 1, 0 and this app")
        let askedBefore = Confirm.asked.count
        WatchActions.perform(.terminate(pids: [1]), title: "x") {}
        expect(Confirm.asked.count == askedBefore, "terminate on pid 1 asks nothing")

        // An orphan with a terminal, and an orphan of another user: no rows.
        pw.reset()
        pw.ingest([
            process(301, "node", path: "/usr/local/bin/node", ppid: 1, tty: true, hours: 2, mb: 80),
            process(302, "node", path: "/usr/local/bin/node", ppid: 1, uid: 0, tty: false, hours: 2, mb: 80),
        ], ports: [], at: base)
        UITest.wait()
        expect(!pw.flags.contains { $0.kind == .orphan }, "an orphan with a terminal or of another user has no row")
        uiCheck(w, w.hasText("Nothing needs attention"), "neither orphan appears on the card")

        // Duplicates: four copies of one program, 300 MB each.
        pw.reset()
        pw.ingest((0..<4).map {
            process(Int32(310 + $0), "Copies", path: "/Applications/Copies.app/Contents/MacOS/Copies", hours: 0.1, mb: 300)
        }, ports: [], at: base)
        UITest.wait()
        uiCheck(w, w.hasText("4 copies"), "four copies give a row that says 4 copies")
        uiCheck(w, !w.controls().contains { $0.text.contains("4 copies") }, "the duplicates row has no button")

        // Container VM.
        pw.reset()
        pw.ingest([process(320, "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend",
                           hours: 1, mb: 100)], ports: [], at: base)
        UITest.wait()
        uiCheck(w, w.hasText("Container VM"), "a Docker backend process gives a Container VM row")

        // Growing: 100 MB rising 50 MB every 5 minutes for an hour.
        pw.reset()
        for i in 0..<13 {
            pw.ingest([process(330, "Grower", path: "/Applications/Grower.app/Contents/MacOS/Grower",
                               hours: 1, mb: 100 + Double(i) * 50)],
                      ports: [], at: base.addingTimeInterval(Double(i) * 300))
        }
        UITest.wait()
        expect(pw.flags.contains { $0.kind == .growing && $0.pids == [330] }, "600 MB gained in an hour is flagged as growing")
        uiCheck(w, w.texts().contains { $0.contains("Up") && $0.contains("recently") },
                "the growing row says Up … recently")

        // Memory that goes up and down (net +600 MB but only half the steps rise) is not growing.
        pw.reset()
        for i in 0..<13 {
            let mb = i % 2 == 0 ? 100 + 50 * i : 600 + 50 * i
            pw.ingest([process(340, "Saw", path: "/Applications/Saw.app/Contents/MacOS/Saw", hours: 1, mb: Double(mb))],
                      ports: [], at: base.addingTimeInterval(Double(i) * 300))
        }
        expect(!pw.flags.contains { $0.kind == .growing }, "memory that keeps falling back is not flagged as growing")

        // Sorting: the first flag holds the most memory.
        pw.reset()
        pw.ingest([
            process(400, "BigTool", hours: 30, mb: 500),
            process(401, "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend",
                    hours: 1, mb: 100),
            process(402, "node", path: "/usr/local/bin/node", ppid: 1, tty: false, hours: 2, mb: 80),
        ], ports: [], at: base)
        UITest.wait()
        expect(pw.flags.count >= 3, "three flags are present for the sorting check")
        let top = pw.flags.first?.memory ?? 0
        expect(pw.flags.dropFirst().allSatisfy { top >= $0.memory }, "the first flag has the most memory")
        let texts = w.texts()
        let bigAt = texts.firstIndex { $0.contains("BigTool") }
        let containerAt = texts.firstIndex { $0.contains("Container VM") }
        uiCheck(w, (bigAt ?? Int.max) < (containerAt ?? 0), "the BigTool row is drawn above the Container VM row")

        // Ports: ten listeners, eight shown.
        pw.reset()
        var ports = [PortEntry(pid: 4242, name: "devserver", port: 5000, address: "*")]
        for i in 0..<9 {
            ports.append(PortEntry(pid: Int32(4300 + i), name: "helper\(i)", port: 6000 + i, address: "127.0.0.1"))
        }
        pw.ingest([process(101, "Notes", hours: 0.2, mb: 60)], ports: ports, at: base)
        UITest.wait()
        let portRows = w.elements().filter { $0.label.contains(", port ") }
        expect(portRows.count == 8, "eight port rows are shown for ten listeners")
        uiCheck(w, portRows.contains { $0.label == "devserver, port 5000" }, "the devserver row reads port 5000")
        uiCheck(w, w.texts().contains { $0.contains("port 5000") }, "the devserver port reads 5000")
        expect(!w.texts().contains { $0.contains("5,000") }, "the port number has no thousands separator")
        uiCheck(w, w.hasText("and 2 more"), "the card says and 2 more")

        // Alerts: nothing posts while the preference is off; one longRunning alert a day when it is on.
        pw.reset()
        // The live Monitor sampler can post its own alerts too, so only the ids this card makes are counted.
        AlertEngine.shared.posted = []
        pw.ingest([bigTool], ports: nil, at: base)
        expect(postCount("longRunning") == 0, "with alerts.longRunning off nothing is posted")
        d.set(true, forKey: "alerts.longRunning")
        pw.ingest([bigTool], ports: nil, at: base)
        expect(postCount("longRunning") == 1, "with alerts.longRunning on one longRunning alert is posted")
        let mine = AlertEngine.shared.posted.first { $0.id == "longRunning" }
        expect(mine?.body.contains("BigTool") ?? false, "the longRunning alert body names the process")
        pw.ingest([bigTool], ports: nil, at: base)
        expect(postCount("longRunning") == 1, "ingesting again posts no second longRunning alert that day")
        d.set(false, forKey: "alerts.longRunning")

        // Same for memory growth.
        d.set(true, forKey: "alerts.memoryGrowth")
        pw.reset()
        for i in 0..<13 {
            pw.ingest([process(330, "Grower", path: "/Applications/Grower.app/Contents/MacOS/Grower",
                               hours: 1, mb: 100 + Double(i) * 50)],
                      ports: [], at: base.addingTimeInterval(Double(i) * 300))
        }
        expect(postCount("memoryGrowth") == 1, "growing memory posts one memoryGrowth alert")
        expect(AlertEngine.shared.posted.contains { $0.id == "memoryGrowth" && $0.body.contains("Grower") },
               "the memoryGrowth alert names the process")
        d.set(false, forKey: "alerts.memoryGrowth")

        // Turning Process Watch off. Under --uitest, ProcessWatch neither watches UserDefaults nor runs its
        // timer (Snapshot.isActive), and the card does not report its visibility, so the switch is applied
        // the way a visible card applies it: a visible check arms the timer, the preference is switched off,
        // and hiding the card re-evaluates the setting.
        pw.reset()
        pw.setVisible(true)
        expect(UITest.waitUntil(timeout: 5) { pw.hasRun }, "a visible card runs a check")
        pw.ingest([bigTool], ports: nil, at: base)
        expect(pw.flags.contains { $0.kind == .longRunning }, "the card holds a flag before it is switched off")
        d.set(false, forKey: "watch.enabled")
        pw.setVisible(false)
        expect(pw.flags.isEmpty, "turning Process Watch off clears its flags")
        expect(pw.summary == "Checking…", "turned off, the summary reads Checking…")
        UITest.wait()
        uiCheck(w, w.hasText("Checking…"), "turned off, the card reads Checking…")

        // Back on: a visible check runs again.
        d.set(true, forKey: "watch.enabled")
        pw.setVisible(true)
        expect(UITest.waitUntil(timeout: 5) { pw.hasRun }, "turning Process Watch back on runs a check")
        pw.setVisible(false)
        UITest.wait(1.5)   // hiding schedules one more check; let it land before the agents are fed
        pw.reset()

        // Collapse by pressing the header again.
        pressHeader(w)
        expect(UITest.waitUntil(timeout: 3) { !d.bool(forKey: "uitest.insights") },
               "pressing the header again saves uitest.insights = false")
        UITest.wait(0.6)
        expect(!w.hasText("Listening ports"), "collapsed again, Listening ports is gone")

        // Agents: two processes under Claude.app make one Claude row with a count of 2.
        pw.ingest([
            process(500, "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude", hours: 0.5, mb: 200),
            process(501, "claude-helper", path: "/Applications/Claude.app/Contents/Helpers/claude-helper", hours: 0.5, mb: 80),
        ], ports: nil, at: base)
        expect(pw.agents.count == 1, "two Claude.app processes make one agent row")
        expect(pw.agents.first?.tool == "Claude" && pw.agents.first?.count == 2,
               "the agent row is Claude with a count of 2")

        pw.reset()
    }

    // MARK: helpers

    /// A failed check also prints the window's accessibility tree, to show what the card had.
    private static func uiCheck(_ w: UIWindow, _ ok: Bool, _ what: String) {
        expect(ok, ok ? what : "\(what); window tree:\n\(w.dump())")
    }

    private static func headerButton(_ w: UIWindow) -> UIWindow.Element? {
        w.controls().first { $0.label.hasPrefix("Insights,") }
    }

    private static func pressHeader(_ w: UIWindow) {
        guard let header = headerButton(w) else { return }
        _ = header.object.perform(NSSelectorFromString("accessibilityPerformPress"))
        UITest.wait(0.6)
    }

    /// How many alerts with this id were posted in this test.
    private static func postCount(_ id: String) -> Int {
        AlertEngine.shared.posted.filter { $0.id == id }.count
    }

    /// A flag row's action button is its own accessibility element, labelled "<action> <row title>".
    private static func hasRowButton(_ w: UIWindow, row: String, title: String) -> Bool {
        w.controls().contains { $0.role == "AXButton" && $0.label == "\(title) \(row)" }
    }

    /// Presses the action button of the flag row titled `row` through accessibility, as VoiceOver would.
    @discardableResult
    private static func clickRowButton(_ w: UIWindow, row: String) -> Bool {
        guard let e = w.controls().first(where: {
            $0.role == "AXButton" && $0.label.hasSuffix(" \(row)") && !$0.label.hasPrefix("Insights")
        }) else { return false }
        return w.press(e.label)
    }
}
