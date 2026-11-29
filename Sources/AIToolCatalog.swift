import Foundation

/// What each AI coding tool leaves on disk: logs, caches, old versions, downloads and conversation history.
enum AIToolCatalog {
    /// Tool names in display order.
    static let tools = ["Claude", "Codex", "Cursor", "Grok", "ChatGPT", "Antigravity", "Ollama", "LM Studio"]

    /// Every rule has category .aiTools and a non-nil `tool` from `tools`.
    static let rules: [ScanRule] = [
        // Claude
        ScanRule(id: "claude.history", title: "Conversation history", category: .aiTools, tool: "Claude",
                 paths: ["~/.claude/projects/*/*.jsonl"], olderThanDays: 90, keepNewest: 20, risk: .userData,
                 method: .trash, note: "Past Claude Code sessions older than 90 days. The 20 newest are always kept."),
        ScanRule(id: "claude.filehistory", title: "File edit history", category: .aiTools, tool: "Claude",
                 paths: ["~/.claude/file-history/*"], olderThanDays: 30, keepNewest: 0, risk: .review,
                 method: .trash, note: "Undo checkpoints from sessions more than 30 days old."),
        ScanRule(id: "claude.snapshots", title: "Shell snapshots", category: .aiTools, tool: "Claude",
                 paths: ["~/.claude/shell-snapshots/*"], olderThanDays: 7, keepNewest: 0, risk: .safe,
                 method: .trash, note: "Shell environment captures from old sessions."),
        ScanRule(id: "claude.clicache", title: "CLI cache", category: .aiTools, tool: "Claude",
                 paths: ["~/Library/Caches/claude-cli-nodejs/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Rebuilt when Claude Code next runs."),
        ScanRule(id: "claude.versions", title: "Old Claude Code versions", category: .aiTools, tool: "Claude",
                 paths: ["~/Library/Application Support/Claude/claude-code/*"], keepNewest: 1, risk: .review,
                 method: .trash, note: "Earlier downloads of Claude Code; the newest is kept."),
        ScanRule(id: "claude.appcache", title: "Desktop app caches", category: .aiTools, tool: "Claude",
                 paths: ["~/Library/Application Support/Claude/Cache",
                         "~/Library/Application Support/Claude/Code Cache",
                         "~/Library/Application Support/Claude/GraphiteDawnCache"],
                 keepNewest: 0, risk: .safe, method: .trash, note: "Web caches the desktop app rebuilds."),
        ScanRule(id: "claude.logs", title: "Logs", category: .aiTools, tool: "Claude",
                 paths: ["~/Library/Logs/Claude/*"], olderThanDays: 7, keepNewest: 0, risk: .safe,
                 method: .trash, note: "Desktop app logs more than a week old."),

        // Codex
        ScanRule(id: "codex.runtimes", title: "Old runtimes", category: .aiTools, tool: "Codex",
                 paths: ["~/.cache/codex-runtimes/*"], keepNewest: 1, risk: .review,
                 method: .trash, note: "Earlier Codex runtimes; the newest is kept."),
        ScanRule(id: "codex.packages", title: "Packages", category: .aiTools, tool: "Codex",
                 paths: ["~/.codex/packages/*"], keepNewest: 1, risk: .review,
                 method: .trash, note: "Downloaded Codex packages; the newest is kept."),
        ScanRule(id: "codex.logs", title: "Logs", category: .aiTools, tool: "Codex",
                 paths: ["~/.codex/log/*", "~/.codex/logs_*.sqlite*"], olderThanDays: 7, keepNewest: 0,
                 risk: .safe, method: .trash, note: "Codex logs more than a week old."),
        ScanRule(id: "codex.history", title: "Conversation history", category: .aiTools, tool: "Codex",
                 paths: ["~/.codex/sessions/*/*/*/*.jsonl"], olderThanDays: 90, keepNewest: 20, risk: .userData,
                 method: .trash, note: "Past Codex sessions older than 90 days. The 20 newest are always kept."),

        // Cursor
        ScanRule(id: "cursor.plugins", title: "Plugins", category: .aiTools, tool: "Cursor",
                 paths: ["~/.cursor/plugins/*"], keepNewest: 0, risk: .review,
                 method: .reveal, note: "Installed Cursor plugins."),
        ScanRule(id: "cursor.history", title: "Chats", category: .aiTools, tool: "Cursor",
                 paths: ["~/.cursor/chats/*"], olderThanDays: 90, keepNewest: 20, risk: .userData,
                 method: .trash, note: "Cursor chats older than 90 days. The 20 newest are always kept."),
        ScanRule(id: "cursor.appcache", title: "App caches", category: .aiTools, tool: "Cursor",
                 paths: ["~/Library/Application Support/Cursor/Cache",
                         "~/Library/Application Support/Cursor/CachedData",
                         "~/Library/Application Support/Cursor/Code Cache"],
                 keepNewest: 0, risk: .safe, method: .trash, note: "Web caches the app rebuilds."),

        // Grok
        ScanRule(id: "grok.downloads", title: "Downloads", category: .aiTools, tool: "Grok",
                 paths: ["~/.grok/downloads/*"], keepNewest: 0, risk: .review,
                 method: .trash, note: "Files Grok downloaded while working."),
        ScanRule(id: "grok.cache", title: "Marketplace cache", category: .aiTools, tool: "Grok",
                 paths: ["~/.grok/marketplace-cache/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Refetched when needed."),

        // ChatGPT
        ScanRule(id: "chatgpt.cache", title: "App cache", category: .aiTools, tool: "ChatGPT",
                 paths: ["~/Library/Caches/com.openai.chat/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Rebuilt by the app."),

        // Antigravity
        ScanRule(id: "antigravity.cache", title: "App caches", category: .aiTools, tool: "Antigravity",
                 paths: ["~/Library/Application Support/Antigravity/Cache",
                         "~/Library/Application Support/Antigravity/CachedData",
                         "~/Library/Application Support/Antigravity/Code Cache"],
                 keepNewest: 0, risk: .safe, method: .trash, note: "Web caches the app rebuilds."),
        ScanRule(id: "antigravity.data", title: "Agent data", category: .aiTools, tool: "Antigravity",
                 paths: ["~/.gemini/antigravity/*"], keepNewest: 0, risk: .review,
                 method: .reveal, note: "Antigravity's working data."),

        // Ollama
        ScanRule(id: "ollama.models", title: "Models", category: .aiTools, tool: "Ollama",
                 paths: ["~/.ollama/models/blobs"], keepNewest: 0, risk: .review,
                 method: .reveal, note: "Downloaded models. Remove them with `ollama rm`."),

        // LM Studio
        ScanRule(id: "lmstudio.models", title: "Models", category: .aiTools, tool: "LM Studio",
                 paths: ["~/.lmstudio/models/*"], keepNewest: 0, risk: .review,
                 method: .reveal, note: "Downloaded models."),
    ]

    /// Names that must never be matched by any rule's final path component (sign-in, settings, memory).
    static let protectedNames = ["auth.json", "credentials.json", ".credentials.json", "config.toml", "config.json",
                                 "settings.json", "settings.local.json", "CLAUDE.md", "AGENTS.md", "memory",
                                 "Cookies", "Local Storage", "IndexedDB", "Keychains", ".ssh"]

    /// The rules owned by one tool, in catalog order.
    static func rules(for tool: String) -> [ScanRule] {
        rules.filter { $0.tool == tool }
    }
}

extension SelfTest {
    static func aitools() {
        let all = AIToolCatalog.rules
        expect(all.count == 21, "aitools should have 21 rules, has \(all.count)")

        // Ids are unique and each starts with the lowercased tool key (spaces dropped) plus ".".
        expect(Set(all.map(\.id)).count == all.count, "aitools rule ids must be unique")
        for r in all {
            let key = (r.tool ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            expect(r.id.hasPrefix(key + "."), "rule \(r.id) should start with \(key).")
            expect(r.category == .aiTools, "rule \(r.id) should be in the AI tools category")
            expect(r.tool.map { AIToolCatalog.tools.contains($0) } ?? false, "rule \(r.id) has an unknown tool")
            expect(!r.note.isEmpty && r.note.hasSuffix("."), "rule \(r.id) note should be non-empty and end with '.'")
            expect(!isCommand(r.method), "rule \(r.id) must not use a command method")
            expect(!r.paths.isEmpty, "rule \(r.id) has no paths")

            if r.risk == .userData {
                expect(r.method == .trash, "rule \(r.id) is user data and must use .trash")
                expect((r.olderThanDays ?? 0) >= 30, "rule \(r.id) is user data and must keep items 30 days or more")
                expect(r.keepNewest >= 20, "rule \(r.id) is user data and must keep the 20 newest")
            }
            if r.title == "Models" {
                expect(r.method == .reveal, "rule \(r.id) is a models rule and must reveal, not delete")
            }

            for p in r.paths {
                expect(p.hasPrefix("~/"), "path \(p) in \(r.id) should start with ~/")
                expect(!p.contains(".."), "path \(p) in \(r.id) must not contain ..")
                var parts = p.split(separator: "/").map(String.init)
                if parts.last == "*" { parts.removeLast() }
                if let last = parts.last {
                    expect(!AIToolCatalog.protectedNames.contains(last),
                           "path \(p) in \(r.id) ends in a protected name")
                }
                expect(!parts.contains(".ssh") && !parts.contains("Keychains"),
                       "path \(p) in \(r.id) reaches into .ssh or Keychains")
            }
        }

        // Every tool has rules, and rules(for:) returns exactly those.
        for tool in AIToolCatalog.tools {
            let owned = all.filter { $0.tool == tool }.map(\.id)
            expect(!owned.isEmpty, "tool \(tool) has no rules")
            expect(AIToolCatalog.rules(for: tool).map(\.id) == owned,
                   "rules(for: \(tool)) should return exactly that tool's rules")
        }
        expect(AIToolCatalog.rules(for: "Nope").isEmpty, "rules(for: Nope) should be empty")
    }

    /// True when a cleanup method runs a command. Kept outside the check so the comparison stays readable.
    private static func isCommand(_ m: CleanMethod) -> Bool {
        if case .command = m { return true }
        return false
    }
}
