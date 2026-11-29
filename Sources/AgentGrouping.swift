import Foundation

/// Groups running processes by the AI tool they belong to. Pure: no I/O.
enum AgentGrouping {
    /// Which tool a process belongs to, or nil. Matching is case-sensitive, so a name that only
    /// starts with a tool's name ("claudette", "codexplorer") does not count.
    static func tool(for p: ProcessDetail) -> String? {
        // Helper processes have a path; a process with no readable path is matched by name.
        let path = p.path.isEmpty ? p.name : p.path
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        func has(_ fragments: String...) -> Bool { fragments.contains { path.contains($0) } }

        if has("/Claude.app/", "/claude-code/", "/.claude/") || last == "claude" { return "Claude" }
        if has("/Codex.app/", "/.codex/", "/codex-runtimes/") || last == "codex" { return "Codex" }
        if has("/Cursor.app/", "/.cursor/") { return "Cursor" }
        if has("/ChatGPT.app/", "/ChatGPT Atlas.app/") { return "ChatGPT" }
        if has("/Antigravity.app/", "/.gemini/antigravity/") { return "Antigravity" }
        if has("/Grok.app/", "/.grok/") || last == "grok" { return "Grok" }
        if has("/Ollama.app/") || last == "ollama" || last.hasPrefix("ollama_llama_server") { return "Ollama" }
        if has("/LM Studio.app/", "/.lmstudio/") { return "LM Studio" }
        return nil
    }

    /// One row per tool that has at least one process, largest memory first (ties by tool name).
    /// Memory uses `resident` when it is > 0 and smaller than `memory`, otherwise `memory`:
    /// helper processes of one app share memory, which footprints count more than once.
    static func rows(_ list: [ProcessDetail]) -> [AgentRow] {
        var byTool: [String: AgentRow] = [:]
        for p in list {
            guard let tool = tool(for: p) else { continue }
            let memory = (p.resident > 0 && p.resident < p.memory) ? p.resident : p.memory
            var row = byTool[tool] ?? AgentRow(tool: tool, count: 0, memory: 0, oldestAge: 0)
            row.count += 1
            row.memory = saturating(row.memory, memory)
            row.oldestAge = max(row.oldestAge, p.age)
            byTool[tool] = row
        }
        return byTool.values.sorted {
            $0.memory != $1.memory ? $0.memory > $1.memory : $0.tool < $1.tool
        }
    }

    /// "3 agents" style one-liner for the Insights card; "" when there are no rows.
    static func summary(_ rows: [AgentRow]) -> String {
        guard !rows.isEmpty else { return "" }
        let count = rows.reduce(0) { $0 + $1.count }
        let memory = rows.reduce(UInt64(0)) { saturating($0, $1.memory) }
        return "\(count) agent process\(count == 1 ? "" : "es") · \(fmtBytes(memory))"
    }
}

extension SelfTest {
    static func agents() {
        func proc(_ name: String, path: String, memory: UInt64 = 100, resident: UInt64 = 0,
                  age: TimeInterval = 60) -> ProcessDetail {
            ProcessDetail(pid: 1, ppid: 1, uid: 501, name: name, path: path, hasTTY: false,
                          age: age, cpuTime: 0, memory: memory, resident: resident)
        }

        // Each tool's fixture path maps to that tool.
        let fixtures: [(String, String)] = [
            ("Claude", "/Applications/Claude.app/Contents/MacOS/Claude"),
            ("Claude", "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)"),
            ("Claude", "/Users/x/Library/Application Support/Claude/claude-code/2.1.330/abc/claude.app/Contents/MacOS/claude"),
            ("Codex", "/Applications/Codex.app/Contents/MacOS/Codex"),
            ("Codex", "/Users/x/.codex/bin/codex"),
            ("Cursor", "/Applications/Cursor.app/Contents/MacOS/Cursor"),
            ("ChatGPT", "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            ("ChatGPT", "/Applications/ChatGPT Atlas.app/Contents/MacOS/ChatGPT Atlas"),
            ("Antigravity", "/Users/x/.gemini/antigravity/bin/language_server"),
            ("Grok", "/Users/x/.grok/bin/grok"),
            ("Ollama", "/Applications/Ollama.app/Contents/Resources/ollama"),
            ("Ollama", "/usr/local/bin/ollama"),
            ("Ollama", "/usr/local/lib/ollama_llama_server_v2"),
            ("LM Studio", "/Applications/LM Studio.app/Contents/MacOS/LM Studio"),
            ("LM Studio", "/Users/x/.lmstudio/bin/lms"),
        ]
        for (tool, path) in fixtures {
            expect(AgentGrouping.tool(for: proc("x", path: path)) == tool, "\(path) belongs to \(tool)")
        }

        // Names that only look like a tool, and unrelated apps, match nothing.
        expect(AgentGrouping.tool(for: proc("codexplorer", path: "/usr/bin/codexplorer")) == nil,
               "codexplorer is not Codex")
        expect(AgentGrouping.tool(for: proc("claudette", path: "/usr/local/bin/claudette")) == nil,
               "claudette is not Claude")
        expect(AgentGrouping.tool(for: proc("Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari")) == nil,
               "Safari is not an agent")
        expect(AgentGrouping.tool(for: proc("launchd", path: "")) == nil, "launchd with no path is not an agent")
        expect(AgentGrouping.tool(for: proc("claude", path: "")) == "Claude", "empty path falls back to name claude")
        expect(AgentGrouping.tool(for: proc("Claude", path: "")) == nil, "matching is case-sensitive")
        expect(AgentGrouping.tool(for: proc("", path: "")) == nil, "empty name and path match nothing")

        // rows: count, memory (resident rule), oldest age, sorted by memory descending.
        let mixed = [
            proc("Claude", path: "/Applications/Claude.app/Contents/MacOS/Claude",
                 memory: 500, resident: 300, age: 100),                  // uses resident: 300
            proc("Claude Helper", path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper",
                 memory: 200, resident: 0, age: 5000),                   // resident unknown: 200
            proc("codex", path: "/usr/local/bin/codex",
                 memory: 100, resident: 150, age: 50),                   // resident > memory: 100
            proc("ollama_llama_server", path: "/usr/local/bin/ollama_llama_server",
                 memory: 1000, resident: 900, age: 10),                  // uses resident: 900
            proc("Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari",
                 memory: 9000, resident: 9000, age: 9999),               // not an agent
        ]
        let r = AgentGrouping.rows(mixed)
        expect(r.map(\.tool) == ["Ollama", "Claude", "Codex"], "rows sorted by memory descending")
        expect(r.map(\.count) == [1, 2, 1], "rows count processes per tool")
        expect(r.map(\.memory) == [900, 500, 100], "rows use resident only when smaller than memory")
        expect(r.map(\.oldestAge) == [10, 5000, 50], "rows take the oldest age per tool")

        // Ties in memory are ordered by tool name.
        let tie = AgentGrouping.rows([
            proc("Grok", path: "/Users/x/.grok/bin/grok", memory: 100),
            proc("Cursor", path: "/Applications/Cursor.app/Contents/MacOS/Cursor", memory: 100),
        ])
        expect(tie.map(\.tool) == ["Cursor", "Grok"], "equal memory sorts by tool name")

        // Empty input.
        expect(AgentGrouping.rows([]).isEmpty, "no processes gives no rows")
        expect(AgentGrouping.rows([proc("Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari")]).isEmpty,
               "only non-agent processes give no rows")
        expect(AgentGrouping.summary([]) == "", "empty rows give an empty summary")

        // summary: plural, then singular for exactly one process.
        let sum = AgentGrouping.summary(r)
        expect(sum == "4 agent processes · " + fmtBytes(1500), "summary totals processes and memory: \(sum)")
        let one = AgentGrouping.summary([AgentRow(tool: "Grok", count: 1, memory: 2048, oldestAge: 1)])
        expect(one == "1 agent process · " + fmtBytes(2048), "summary singular for one process: \(one)")

        // Large input: 5,000 processes spread across the tools and some non-agents.
        let paths = [
            "/Applications/Claude.app/Contents/MacOS/Claude", "/Applications/Codex.app/Contents/MacOS/Codex",
            "/Applications/Cursor.app/Contents/MacOS/Cursor", "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT",
            "/Users/x/.gemini/antigravity/bin/ag", "/Users/x/.grok/bin/grok",
            "/usr/local/bin/ollama", "/Users/x/.lmstudio/bin/lms", "/usr/bin/codexplorer",
        ]
        var big: [ProcessDetail] = []
        big.reserveCapacity(5000)
        for i in 0..<5000 {
            big.append(proc("p\(i)", path: paths[i % paths.count], memory: UInt64(i + 1), age: TimeInterval(i)))
        }
        let bigRows = AgentGrouping.rows(big)
        let total = bigRows.reduce(0) { $0 + $1.count }
        expect(total == big.filter { AgentGrouping.tool(for: $0) != nil }.count,
               "5,000 processes: row counts add up to the agent processes")
        expect(bigRows.count == 8, "5,000 processes: one row per tool that has processes")
        expect(AgentGrouping.summary(bigRows).hasPrefix("\(total) agent processes · "),
               "5,000 processes: summary carries the total")
    }
}
