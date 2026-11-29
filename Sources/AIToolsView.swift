import SwiftUI

/// The AI Tools part of the Cleanup window: for each tool, what is running and what it keeps on disk.
/// Running processes come from Process Watch (live); the files come from the last scan. A tool shows
/// only when it has a process running or a scanned result with bytes, so the list stays short.
struct AIToolsView: View {
    @EnvironmentObject var model: CleanupModel
    @EnvironmentObject var watch: ProcessWatch

    init() {}

    /// Tools with something to show, in catalogue order.
    private var shown: [String] {
        AIToolCatalog.tools.filter { agent($0) != nil || !model.results(forTool: $0).isEmpty }
    }

    private func agent(_ tool: String) -> AgentRow? { watch.agents.first { $0.tool == tool } }

    private func diskBytes(_ tool: String) -> UInt64 {
        model.results(forTool: tool).reduce(0) { $0 + $1.bytes }
    }

    private func runningLine(_ row: AgentRow) -> String {
        "\(row.count) process\(row.count == 1 ? "" : "es") · \(fmtBytes(row.memory)) · up \(fmtAge(row.oldestAge))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if shown.isEmpty {
                        Text("No AI tools found. Scan to look for their caches, logs and old versions.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    ForEach(shown, id: \.self) { tool in
                        toolBlock(tool)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(16)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("AI tools").font(.system(size: 15, weight: .semibold))
            Text(watch.agents.isEmpty ? "No AI tools running" : AgentGrouping.summary(watch.agents))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(fmtBytes(model.bytes(in: .aiTools)))
                .font(.system(size: 13, weight: .medium)).monospacedDigit()
                .accessibilityLabel("AI tools total \(fmtBytes(model.bytes(in: .aiTools)))")
            if model.scanning {
                Button("Stop") { model.cancelScan() }.disabled(model.cleaning)
            } else {
                Button("Scan") { model.scan() }.disabled(model.cleaning)
            }
        }
    }

    private func toolBlock(_ tool: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tool).font(.system(size: 14, weight: .semibold))
                    .accessibilityLabel("Tool \(tool)")
                if let row = agent(tool) {
                    let line = runningLine(row)
                    Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                        .accessibilityLabel("\(tool) running: \(line)")
                } else {
                    Text("Not running").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(fmtBytes(diskBytes(tool)))
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .accessibilityLabel("\(tool) on disk \(fmtBytes(diskBytes(tool)))")
            }
            ForEach(model.results(forTool: tool)) { result in
                CleanupRow(result: result)
            }
            Divider()
        }
    }

    /// Preview and Clean Up act on everything ticked in the Cleanup window, so they follow its state.
    private var footer: some View {
        let busy = model.selectedBytes == 0 || model.scanning || model.cleaning
        return HStack(spacing: 8) {
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text("Selected: \(fmtBytes(model.selectedBytes))")
                .font(.system(size: 12)).monospacedDigit()
            Button("Preview") { model.cleanSelected(dryRun: true) }
                .disabled(busy)
            Button("Clean Up") { model.cleanSelected() }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
        }
    }
}

extension UITest {
    /// The AI Tools window: running agents, scanned rows per tool, keep-newest rules, the protected
    /// settings file, risk labels, the history preference, the two confirmations, reveal-only rows and Preview.
    static func aiToolsWindow() {
        let m = CleanupModel.shared, pw = ProcessWatch.shared
        let d = UserDefaults.standard
        d.set(90, forKey: "cleanup.historyDays")
        d.set(90, forKey: "cleanup.downloadsDays")
        d.removeObject(forKey: "cleanup.exclusions")
        let w = UIWindow(AIToolsView().environmentObject(CleanupModel.shared).environmentObject(ProcessWatch.shared),
                         width: 560, height: 900)

        /// Scans again and waits for it to finish. False if the Scan control is missing.
        func rescan() -> Bool {
            guard w.press("Scan") else { return false }
            return waitUntil { !m.scanning }
        }
        /// File names in one scanned rule's items.
        func items(_ rule: String) -> [String] {
            m.results.first { $0.rule.id == rule }?.items.map { $0.url.lastPathComponent } ?? []
        }
        /// How many entries a folder under the sandbox holds; -1 if it is missing.
        func dirCount(_ path: String) -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: Env.expand(path)))?.count ?? -1
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: Env.expand(path)) }
        /// Moves everything the cleanups trashed back where it was.
        func putBackAll() {
            for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        }
        let sessions = "~/.claude/projects/proj"

        // Empty: nothing scanned and nothing running.
        expect(w.hasText("No AI tools found. Scan to look for their caches, logs and old versions."),
               "empty state text is shown; \(w.dump())")
        expect(w.hasText("No AI tools running"), "header says no AI tools are running")
        expect(!w.hasText("Tool Claude"), "no tool block before anything is found")

        // Running agents: two Claude processes, one Codex, one Safari (not an agent).
        pw.ingest([
            process(101, "Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude", hours: 5, mb: 300),
            process(102, "claude", path: "/Users/x/.claude/local/claude", hours: 2, mb: 200),
            process(103, "codex", path: "/Users/x/.codex/bin/codex", hours: 1, mb: 100),
            process(104, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", hours: 3, mb: 800),
        ], ports: [])
        wait()
        expect(w.hasText("Tool Claude"), "a Claude block shows while Claude runs; \(w.dump())")
        expect(w.hasText("Tool Codex"), "a Codex block shows while Codex runs; \(w.dump())")
        expect(w.hasText("2 processes"), "Claude says 2 processes")
        expect(w.hasText("1 process ·"), "Codex says 1 process, singular")
        expect(!w.hasText("1 processes"), "a single process is never called 1 processes")
        expect(w.hasText("3 agent processes"), "header totals the 3 agent processes")
        expect(w.hasText("up 5h 0m"), "Claude's line shows the oldest process's age")
        expect(!w.hasText("Tool Safari") && !w.hasText("Safari"), "Safari gets no block")
        expect(!w.hasText("Tool Grok"), "a tool that is not running and has no files gets no block")
        expect(!w.hasText("No AI tools running") && !w.hasText("No AI tools found"),
               "neither empty message shows while agents run")

        // Scan: the rows for each tool appear.
        buildFixture()
        expect(w.press("Scan"), "Scan button is found and pressed; \(w.dump())")
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan finishes with results")
        wait()
        expect(w.hasText("Conversation history"), "Claude's conversation history row shows")
        expect(w.hasText("Old Claude Code versions"), "Claude's old versions row shows")
        expect(w.hasText("Packages"), "Codex's packages row shows")
        expect(w.hasText("Downloads"), "Grok's downloads row shows")
        expect(w.hasText("Tool Grok"), "a Grok block appears once it has files")
        expect(w.hasText("Not running"), "a tool with files but no process says Not running")

        // Keep-newest rules.
        expect(items("claude.history").count == 5, "25 sessions, 20 newest kept: 5 listed, has \(items("claude.history"))")
        expect(items("claude.versions") == ["1.0"], "old versions lists only 1.0, has \(items("claude.versions"))")
        expect(!items("claude.versions").contains("2.0"), "the newest Claude version is never listed")
        expect(items("codex.packages") == ["v1"], "Codex packages lists only v1, has \(items("codex.packages"))")
        expect(!m.results.contains { $0.items.contains { $0.url.path.hasSuffix("/.claude/settings.json") } },
               "~/.claude/settings.json is in no result")

        // Risk labels and default selection.
        expect(w.hasText("Risk: Your data"), "conversation history carries the Your data label")
        expect(w.hasText("Risk: Review"), "review rows carry the Review label")
        expect(w.toggleValue("Select Conversation history") == false, "conversation history is not selected by default")
        expect(!m.results.contains { $0.rule.risk != .safe && m.isSelected($0.id) },
               "nothing marked Your data or Review is selected by default")

        // History preference: a longer "older than" leaves nothing to clean, and the row goes.
        d.set(365, forKey: "cleanup.historyDays")
        expect(rescan(), "rescan with a 365-day history setting")
        expect(items("claude.history").isEmpty, "with 365 days no session is old enough")
        expect(!w.hasText("Conversation history"), "the conversation history row goes when it has no items")
        d.set(90, forKey: "cleanup.historyDays")
        expect(rescan(), "rescan back at 90 days")
        expect(items("claude.history").count == 5, "back at 90 days there are 5 sessions again")
        expect(w.hasText("Conversation history"), "the conversation history row is back")

        // Cleaning your data asks twice.
        expect(w.press("Select Conversation history"), "the history switch is pressed; \(w.dump())")
        expect(w.toggleValue("Select Conversation history") == true, "the history switch is now on")
        expect(w.press("Clean Up"), "Clean Up is pressed; \(w.dump())")
        expect(waitUntil { !m.cleaning }, "the clean-up finishes")
        expect(Confirm.asked.count == 2, "two questions were asked, has \(Confirm.asked.count)")
        expect(Confirm.asked.last?.lowercased().contains("conversation history") == true,
               "the second question mentions conversation history")
        expect(dirCount(sessions) == 20, "20 sessions remain after cleaning, has \(dirCount(sessions))")
        expect(!exists("\(sessions)/session-25.jsonl"), "the oldest session is gone")
        expect(exists("\(sessions)/session-1.jsonl"), "the newest session is kept")
        expect(exists("~/.claude/settings.json"), "settings.json still exists after cleaning")

        // Declining the second question stops the clean-up: nothing is removed.
        putBackAll()
        expect(dirCount(sessions) == 25, "putting back restores all 25 sessions, has \(dirCount(sessions))")
        expect(rescan(), "rescan before the decline test")
        expect(w.press("Select Conversation history"), "the history switch is pressed again; \(w.dump())")
        Confirm.autoAnswer = false
        let askedBefore = Confirm.asked.count
        expect(w.press("Clean Up"), "Clean Up is pressed for the decline test; \(w.dump())")
        expect(waitUntil { !m.cleaning }, "the declined clean-up finishes")
        expect(Confirm.asked.count == askedBefore + 1, "the clean-up stopped at the first question")
        expect(dirCount(sessions) == 25, "all 25 sessions remain after a decline, has \(dirCount(sessions))")
        Confirm.autoAnswer = true

        // Reveal-only rows: no tick box, but a Finder button that only reveals the item.
        UITest.file("~/.cursor/plugins/p1/x.bin", kb: 30)
        expect(rescan(), "rescan with a Cursor plugin on disk")
        expect(w.hasText("Tool Cursor"), "a Cursor block appears for its plugin")
        expect(w.control("Select Plugins") == nil, "the Plugins row has no tick box; \(w.dump())")
        expect(w.hasText("Show Plugins in Finder"), "the Plugins row has a Show in Finder button")
        expect(w.press("Show Plugins in Finder"), "the Show in Finder button is pressed; \(w.dump())")
        expect(Shell.recorded.contains { $0.count == 3 && $0[0] == "/usr/bin/open" && $0[1] == "-R"
                                         && $0[2].hasSuffix("/.cursor/plugins/p1") },
               "pressing it records open -R on the plugin, has \(Shell.recorded)")

        // Preview: reports what would be freed and removes nothing.
        expect(w.setToggle("Select Conversation history", true), "history is ticked for the preview; \(w.dump())")
        expect(w.press("Preview"), "Preview is pressed; \(w.dump())")
        expect(m.message?.hasPrefix("Would free") == true, "Preview says what would be freed, has \(m.message ?? "nothing")")
        expect(w.hasText("Would free"), "the footer shows the preview line")
        expect(dirCount(sessions) == 25, "Preview removes nothing, \(dirCount(sessions)) sessions remain")

        // Leave the Trash clean.
        putBackAll()
        expect(dirCount(sessions) == 25, "at the end all 25 session files are back, has \(dirCount(sessions))")
    }
}
