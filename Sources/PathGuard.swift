import Darwin
import Foundation

/// Decides whether one path may be removed for one rule. Every removal asks here at the moment
/// it happens, because this is the last line of defence before anything goes to the Trash.
/// When in doubt, the answer is no.
enum PathGuard {
    /// File or folder names that are never removed, wherever they are.
    static let neverTouch: Set<String> = [
        "auth.json", "credentials.json", ".credentials.json", "config.toml", "config.json",
        "settings.json", "settings.local.json", "CLAUDE.md", "AGENTS.md", "memory", ".ssh",
        ".gnupg", "Keychains", "Cookies", "Local Storage", "IndexedDB", ".git", ".env",
    ]
    /// First-level home folders nothing inside may be removed from.
    static let protectedHomeFolders: Set<String> = [
        "Documents", "Desktop", "Pictures", "Movies", "Music", "Applications", "Public",
    ]

    static func allowed(_ url: URL, for rule: ScanRule, exclusions: [String]) -> Bool {
        refusal(url, for: rule, exclusions: exclusions) == nil
    }

    /// Why a path is refused, for the self-tests and logs; nil when it is allowed.
    static func refusal(_ url: URL, for rule: ScanRule, exclusions: [String]) -> String? {
        // Checked on the path as given, before normalising can hide a "..".
        guard url.isFileURL, url.path.hasPrefix("/") else { return "is not an absolute file path" }
        guard !url.path.split(separator: "/").contains(where: { $0 == ".." }) else { return "contains .." }

        let p = norm(url.path)
        let h = norm(Env.home.path)
        let t = norm(Env.tmp.path)

        // Strictly inside the home folder or the temporary folder. An item inside both gets both checks.
        let inHome = within(p, h)
        let inTmp = within(p, t)
        guard inHome || inTmp else {
            return p == h || p == t ? "is a root folder itself" : "is outside the home and temporary folders"
        }

        // The item must exist. A dangling symlink still has attributes, so it counts.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: p) else {
            return "does not exist or cannot be read"
        }

        if inHome {
            let rel = components(String(p.dropFirst(h.count + 1)))
            guard rel.count >= 2 else { return "is directly inside the home folder" }
            guard !protectedHomeFolders.contains(rel[0]) else { return "is inside protected folder \(rel[0])" }
            if rel[0] == "Library" {
                guard rel.count >= 3 else { return "is the Library folder itself" }
                if rel[1] == "Application Support" {
                    guard rel.count >= 4 else { return "is the Application Support folder itself" }
                }
            }
        }
        if inTmp {
            guard let owner = attrs[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid() else {
                return "is not owned by you"
            }
        }

        let parts = components(p)
        if let bad = parts.first(where: { neverTouch.contains($0) }) {
            return "contains \(bad), which is never removed"
        }
        guard rule.method == .trash else { return "rule does not move files to the Trash" }

        // Same number of components, each matched with fnmatch, so "*" never spans a folder boundary.
        let matchesPattern = rule.paths.contains { pattern in
            let pc = components(norm(Env.expand(pattern)))
            return pc.count == parts.count && zip(pc, parts).allSatisfy { fnmatch($0.0, $0.1, 0) == 0 }
        }
        guard matchesPattern else { return "does not match any path of the rule" }

        // Only the parent is resolved: a symlink item is fine if the folder holding it stays put.
        // The parent may equal a root (a file directly in the temporary folder), so equal counts too.
        let parent = norm(URL(fileURLWithPath: p).deletingLastPathComponent().resolvingSymlinksInPath().path)
        let roots = [h, t, resolved(h), resolved(t)]
        guard roots.contains(where: { parent == $0 || within(parent, $0) }) else {
            return "is reached through a symlink that leaves the home and temporary folders"
        }

        for entry in exclusions where !entry.trimmingCharacters(in: .whitespaces).isEmpty {
            let e = norm(Env.expand(entry))
            if p == e || within(p, e) { return "is excluded by \(entry)" }
        }
        return nil
    }

    // MARK: - Helpers

    /// Standardised absolute path with no trailing slash.
    private static func norm(_ path: String) -> String {
        var s = URL(fileURLWithPath: path).standardizedFileURL.path
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Fully symlink-resolved form of a path, for comparing against resolved symlink targets.
    private static func resolved(_ path: String) -> String {
        norm(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    /// True only for paths strictly below `root`; `root + "/"` stops "/a/bc" matching "/a/b".
    private static func within(_ p: String, _ root: String) -> Bool {
        p.hasPrefix(root + "/")
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }
}

extension SelfTest {
    static func pathGuard() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pathguard-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let tmp = root.appendingPathComponent("tmp", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let oldHome = Env.home, oldTmp = Env.tmp
        Env.home = home
        Env.tmp = tmp
        defer {
            Env.home = oldHome
            Env.tmp = oldTmp
            try? fm.removeItem(at: root)
        }

        func at(_ rel: String) -> URL { URL(fileURLWithPath: home.path + "/" + rel) }
        func folder(_ url: URL) { try? fm.createDirectory(at: url, withIntermediateDirectories: true) }
        func file(_ url: URL) {
            folder(url.deletingLastPathComponent())
            _ = fm.createFile(atPath: url.path, contents: Data("x".utf8))
        }
        func link(_ at: URL, to target: URL) { try? fm.createSymbolicLink(at: at, withDestinationURL: target) }
        func rule(_ paths: [String], _ method: CleanMethod = .trash) -> ScanRule {
            ScanRule(id: "test.guard", title: "Test", category: .devCaches, paths: paths,
                     risk: .safe, method: method, note: "")
        }
        func ok(_ url: URL, _ r: ScanRule, _ ex: [String] = []) -> Bool {
            PathGuard.allowed(url, for: r, exclusions: ex)
        }

        // Set up real folders, files and symlinks inside the temporary test root.
        for dir in ["Library/Caches/Google/Chrome/Default", "Library/Caches/Google/Other/inner",
                    "Library/Application Support/Claude/Cache", "Pictures", "Movies", "Music",
                    "Applications", "Public", "Desktop", "Documents", ".claude/projects/proj-1"] {
            folder(at(dir))
        }
        for f in PathGuard.protectedHomeFolders.sorted() { file(at(f + "/x")) }
        file(at("Library/x"))
        file(at("Library/Application Support/Claude/Cache/keep.txt"))
        folder(outside)
        file(outside.appendingPathComponent("target.txt"))
        link(at("Links"), to: outside)
        link(at("Library/Caches/Google/Link"), to: outside.appendingPathComponent("target.txt"))
        link(at("Library/Caches/Google/Dangling"), to: outside.appendingPathComponent("missing.txt"))
        file(at(".claude/projects/proj-1/session.jsonl"))
        file(at(".claude/projects/proj-1/session.txt"))
        let tmpFile = tmp.appendingPathComponent("file.txt")
        file(tmpFile)

        let google = rule(["~/Library/Caches/Google/*"])
        let googleDeep = rule(["~/Library/Caches/Google/*/*"])
        let claudeCache = rule(["~/Library/Application Support/Claude/*"])
        let chrome = at("Library/Caches/Google/Chrome")
        let chromeDefault = at("Library/Caches/Google/Chrome/Default")

        // Happy path and the shape of a rule.
        expect(ok(chrome, google), "allowed: a child of the rule's folder")
        expect(PathGuard.refusal(chrome, for: google, exclusions: []) == nil, "refusal is nil for an allowed path")
        expect(!ok(at("Library/Caches/Google"), google), "refused: the rule's own folder, one level up")
        expect(!ok(chromeDefault, google), "refused: one level deeper than the rule")
        expect(ok(chromeDefault, googleDeep), "allowed: one level deeper when the rule asks for it")
        expect(!ok(at("Library/Application Support/Claude/Cache"), google), "refused: under a different rule's folder")
        expect(!ok(chrome, claudeCache), "refused: a rule for a different folder")
        expect(!ok(home, rule(["~"])), "refused: the home folder itself")
        expect(!ok(tmp, rule([tmp.path])), "refused: the temporary folder itself")
        expect(!ok(at("Documents/x"), rule(["~/Documents/*"])), "refused: Documents is protected")
        expect(!ok(at("Library/x"), rule(["~/Library/*"])), "refused: Library needs a third level")
        expect(!ok(at("Library/Application Support/Claude"), rule(["~/Library/Application Support/*"])),
               "refused: Application Support needs a fourth level")
        expect(ok(at("Library/Application Support/Claude/Cache"), claudeCache), "allowed: Claude's cache folder")
        for f in PathGuard.protectedHomeFolders.sorted() {
            expect(!ok(at("\(f)/x"), rule(["~/\(f)/*"])), "refused: \(f) is a protected home folder")
        }

        // Names that are never removed, as the last and as a middle component.
        for name in PathGuard.neverTouch.sorted() {
            folder(at("Library/Caches/Google/\(name)/inner"))
            expect(!ok(at("Library/Caches/Google/\(name)"), google), "neverTouch \(name) refused as the last component")
            expect(!ok(at("Library/Caches/Google/\(name)/inner"), googleDeep),
                   "neverTouch \(name) refused as a middle component")
        }
        expect(ok(at("Library/Caches/Google/Other/inner"), googleDeep), "control: the same shape with an ordinary name is allowed")

        // Paths that must never be read as allowed.
        expect(!ok(at("Library/Caches/Google/../Google/Chrome"), google), "refused: contains .. though it normalises to an allowed path")
        if let relative = URL(string: "Library/Caches/Google/Chrome") {
            expect(!ok(relative, google), "refused: a relative path")
        } else {
            expect(false, "relative test URL could be built")
        }
        expect(!ok(at("Library/Caches/Google/Nope"), google), "refused: a path that does not exist")

        // Symlinks.
        expect(!ok(at("Links/target.txt"), rule(["~/Links/*"])), "refused: parent folder is a symlink pointing outside")
        expect(ok(at("Library/Caches/Google/Link"), google), "allowed: a symlink item inside an allowed folder")
        expect(ok(at("Library/Caches/Google/Dangling"), google), "allowed: a dangling symlink item inside an allowed folder")

        // Rule kinds that never remove files.
        expect(!ok(chrome, rule(["~/Library/Caches/Google/*"], .command(tool: "brew", args: ["cleanup"]))),
               "refused: a command rule never removes paths")
        expect(!ok(chrome, rule(["~/Library/Caches/Google/*"], .reveal)), "refused: a reveal rule never removes paths")

        // Exclusions.
        let ex = ["~/Library/Caches/Google/Chrome"]
        expect(!ok(chrome, google, ex), "excluded: the folder itself")
        expect(!ok(chromeDefault, googleDeep, ex), "excluded: its children")
        expect(ok(at("Library/Caches/Google/Other"), google, ex), "not excluded: a sibling")
        expect(ok(at("Library/Caches/Google/Other/inner"), googleDeep, ex), "not excluded: a sibling's child")
        expect(!ok(chrome, google, ["~/Library/Caches/Google/Chrome/"]), "excluded: a trailing slash in the exclusion")
        expect(!ok(chrome, google, [home.path + "/Library/Caches/Google/Chrome"]), "excluded: an absolute exclusion")
        expect(ok(chrome, google, [""]), "empty exclusion entries are ignored")
        expect(ok(chrome, google, ["~/Library/Caches/Google/Chrome2"]), "an exclusion does not cover a longer name")

        // Temporary folder.
        expect(ok(tmpFile, rule(["/private/tmp/*"])), "allowed: a file under the temporary folder for /private/tmp/*")
        expect(!ok(tmp.appendingPathComponent("nope.txt"), rule(["/private/tmp/*"])), "refused: a nonexistent temporary path")
        expect(!ok(URL(fileURLWithPath: "/usr/bin/true"), rule(["/usr/bin/*"])),
               "refused: outside both the home and temporary folders")

        // A wildcard in the middle of a pattern.
        let jsonl = rule(["~/.claude/projects/*/*.jsonl"])
        expect(ok(at(".claude/projects/proj-1/session.jsonl"), jsonl), "allowed: a .jsonl matching the middle wildcard")
        expect(!ok(at(".claude/projects/proj-1/session.txt"), jsonl), "refused: a .txt beside it")
        expect(!ok(at(".claude/projects/proj-1"), jsonl), "refused: the folder the wildcard stands in")

        // refusal is nil exactly when allowed is true.
        let samples: [(URL, ScanRule)] = [
            (chrome, google), (chromeDefault, google), (at("Documents/x"), rule(["~/Documents/*"])),
            (at("Library/Caches/Google/Link"), google), (at("Links/target.txt"), rule(["~/Links/*"])),
            (home, rule(["~"])), (tmpFile, rule(["/private/tmp/*"])),
        ]
        for (u, r) in samples {
            let refused = PathGuard.refusal(u, for: r, exclusions: []) != nil
            expect(refused == !PathGuard.allowed(u, for: r, exclusions: []),
                   "refusal is nil exactly when allowed: \(u.lastPathComponent)")
        }
    }
}
