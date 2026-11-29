import Foundation

/// The storage rules outside the AI tools module: developer caches, app caches, temp files.
enum ScanCatalog {
    static let rules: [ScanRule] = [
        // Developer caches
        ScanRule(id: "brew.cache", title: "Homebrew downloads", category: .devCaches,
                 paths: ["~/Library/Caches/Homebrew"], keepNewest: 0, risk: .safe,
                 method: .command(tool: "brew", args: ["cleanup", "-s"]),
                 note: "Installers Homebrew has already used."),
        ScanRule(id: "xcode.derived", title: "Xcode build data", category: .devCaches,
                 paths: ["~/Library/Developer/Xcode/DerivedData/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Rebuilt the next time each project is built."),
        ScanRule(id: "xcode.simulators", title: "Unavailable simulators", category: .devCaches,
                 paths: ["~/Library/Developer/CoreSimulator/Devices"], keepNewest: 0, risk: .safe,
                 method: .command(tool: "xcrun", args: ["simctl", "delete", "unavailable"]),
                 note: "Simulators for iOS versions that are no longer installed."),
        ScanRule(id: "xcode.archives", title: "Xcode archives", category: .devCaches,
                 paths: ["~/Library/Developer/Xcode/Archives/*"], keepNewest: 0, risk: .review,
                 method: .reveal,
                 note: "Past app builds. Keep any you may need to symbolicate crashes."),
        ScanRule(id: "xcode.devicesupport", title: "iOS device support", category: .devCaches,
                 paths: ["~/Library/Developer/Xcode/iOS DeviceSupport/*"], keepNewest: 1, risk: .review,
                 method: .trash,
                 note: "Debug symbols for devices you have connected; the newest is kept."),
        ScanRule(id: "npm.cache", title: "npm cache", category: .devCaches,
                 paths: ["~/.npm/_cacache"], keepNewest: 0, risk: .safe,
                 method: .command(tool: "npm", args: ["cache", "clean", "--force"]),
                 note: "Downloaded packages; npm fetches them again when needed."),
        ScanRule(id: "nodegyp.cache", title: "node-gyp headers", category: .devCaches,
                 paths: ["~/Library/Caches/node-gyp/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Node headers for native builds."),
        ScanRule(id: "pnpm.store", title: "pnpm store", category: .devCaches,
                 paths: ["~/Library/pnpm/store"], keepNewest: 0, risk: .safe,
                 method: .command(tool: "pnpm", args: ["store", "prune"]),
                 note: "Packages no project links to any more."),
        ScanRule(id: "yarn.cache", title: "Yarn cache", category: .devCaches,
                 paths: ["~/Library/Caches/Yarn/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Downloaded packages."),
        ScanRule(id: "pip.cache", title: "pip cache", category: .devCaches,
                 paths: ["~/Library/Caches/pip/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Downloaded Python packages."),
        ScanRule(id: "gradle.caches", title: "Gradle caches", category: .devCaches,
                 paths: ["~/.gradle/caches/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Build caches and downloaded dependencies."),
        ScanRule(id: "cargo.registry", title: "Cargo registry cache", category: .devCaches,
                 paths: ["~/.cargo/registry/cache/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Downloaded crates."),
        ScanRule(id: "cocoapods.cache", title: "CocoaPods cache", category: .devCaches,
                 paths: ["~/Library/Caches/CocoaPods/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Downloaded pods."),
        ScanRule(id: "playwright.browsers", title: "Playwright browsers", category: .devCaches,
                 paths: ["~/Library/Caches/ms-playwright/*"], keepNewest: 1, risk: .review,
                 method: .trash, note: "Test browsers; the newest is kept."),
        ScanRule(id: "pub.cache", title: "Dart and Flutter packages", category: .devCaches,
                 paths: ["~/.pub-cache/hosted/*"], keepNewest: 0, risk: .review,
                 method: .reveal, note: "Downloaded Dart packages."),
        ScanRule(id: "docker.data", title: "Docker images and build cache", category: .devCaches,
                 paths: ["~/Library/Containers/com.docker.docker/Data/vms"], keepNewest: 0, risk: .review,
                 method: .command(tool: "docker", args: ["system", "prune", "-f"]),
                 note: "Stopped containers, unused networks and dangling images."),

        // App caches
        ScanRule(id: "google.caches", title: "Chrome and Google caches", category: .appCaches,
                 paths: ["~/Library/Caches/Google/*"], keepNewest: 0, risk: .safe,
                 method: .trash, note: "Browser and updater caches."),
        ScanRule(id: "app.caches", title: "Other app caches", category: .appCaches,
                 paths: ["~/Library/Caches/*"], keepNewest: 0, risk: .review,
                 method: .trash,
                 note: "Each app rebuilds its cache, but may be slower at first."),
        ScanRule(id: "logs.old", title: "Old logs", category: .appCaches,
                 paths: ["~/Library/Logs/*"], olderThanDays: 30, keepNewest: 0, risk: .safe,
                 method: .trash, note: "Log files not written to for 30 days."),

        // Temporary files
        ScanRule(id: "tmp.claude", title: "Claude scratch folders", category: .temp,
                 paths: ["/private/tmp/claude-*/*"], olderThanDays: 2, keepNewest: 0, risk: .safe,
                 method: .trash, note: "Working folders from past Claude sessions."),
        ScanRule(id: "tmp.other", title: "Other temporary folders", category: .temp,
                 paths: ["/private/tmp/*"], olderThanDays: 7, keepNewest: 0, risk: .review,
                 method: .trash,
                 note: "Left in the temporary folder for more than a week."),
    ]

    /// Folders a rule may never name itself. A rule may still reach their children with "/*".
    private static let protectedFolders: Set<String> = [
        "~", "~/Library", "~/Documents", "~/Desktop", "~/Downloads",
        "~/Library/Application Support", "/private/tmp",
    ]

    /// Problems with a rule list, as human-readable strings; empty means valid. Used by the self-tests of every catalogue.
    static func problems(in rules: [ScanRule]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for r in rules {
            let name = r.id.isEmpty ? "(rule with no id)" : r.id
            if r.id.isEmpty {
                out.append("\(name): id is empty")
            } else if !seen.insert(r.id).inserted {
                out.append("\(name): id is not unique")
            }
            if r.title.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append("\(name): title is empty")
            }
            if r.note.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append("\(name): note is empty")
            }
            if r.paths.isEmpty {
                out.append("\(name): no paths")
            }
            for p in r.paths {
                if !(p.hasPrefix("~/") || p.hasPrefix("/private/tmp/")) {
                    out.append("\(name): path \(p) must start with ~/ or /private/tmp/")
                }
                // Children of a protected folder are fine ("~/Documents/*"); the folder itself is not.
                let children = p.hasSuffix("/*")
                let base = children ? String(p.dropLast(2)) : p
                if !children && protectedFolders.contains(base) {
                    out.append("\(name): path \(p) would match a protected folder; use \(p)/* for its children")
                }
                if p.contains("..") {
                    out.append("\(name): path \(p) contains ..")
                }
            }
            if case .command(let tool, let args) = r.method {
                if r.risk == .userData {
                    out.append("\(name): a rule for your own data must not run a command")
                }
                if tool.isEmpty || tool.contains("/") {
                    out.append("\(name): command tool \"\(tool)\" must be a bare name without /")
                }
                if args.isEmpty {
                    out.append("\(name): command has no arguments")
                }
            }
            if r.keepNewest < 0 {
                out.append("\(name): keepNewest is negative")
            }
            if let days = r.olderThanDays, days <= 0 {
                out.append("\(name): olderThanDays must be above zero")
            }
        }
        return out
    }
}

extension SelfTest {
    static func catalog() {
        let problems = ScanCatalog.problems(in: ScanCatalog.rules)
        expect(problems.isEmpty, "catalog has problems: " + problems.joined(separator: "; "))
        expect(ScanCatalog.rules.count == 21, "catalog should have 21 rules, has \(ScanCatalog.rules.count)")

        func good() -> ScanRule {
            ScanRule(id: "test.good", title: "Test", category: .temp, paths: ["~/Library/Caches/Test/*"],
                     olderThanDays: 3, keepNewest: 1, risk: .safe, method: .trash, note: "A test rule.")
        }
        expect(ScanCatalog.problems(in: [good()]).isEmpty, "a good rule should have no problems")

        var children = good()
        children.paths = ["~/Documents/*", "/private/tmp/*", "~/Library/Application Support/*"]
        expect(ScanCatalog.problems(in: [children]).isEmpty, "children of protected folders should be allowed")

        // Each validation rule, broken on its own.
        var empty = good(); empty.id = ""
        var noTitle = good(); noTitle.title = "  "
        var noNote = good(); noNote.note = ""
        var noPaths = good(); noPaths.paths = []
        var badPrefix = good(); badPrefix.paths = ["/Users/someone/Library/Caches/x/*"]
        var protectedHome = good(); protectedHome.paths = ["~"]
        var protectedLibrary = good(); protectedLibrary.paths = ["~/Library"]
        var protectedDocs = good(); protectedDocs.paths = ["~/Documents"]
        var protectedDesktop = good(); protectedDesktop.paths = ["~/Desktop"]
        var protectedDownloads = good(); protectedDownloads.paths = ["~/Downloads"]
        var protectedSupport = good(); protectedSupport.paths = ["~/Library/Application Support"]
        var protectedTmp = good(); protectedTmp.paths = ["/private/tmp"]
        var dotdot = good(); dotdot.paths = ["~/Library/Caches/../Documents/*"]
        var userDataCommand = good()
        userDataCommand.risk = .userData
        userDataCommand.method = .command(tool: "rm", args: ["-rf"])
        var toolPath = good(); toolPath.method = .command(tool: "/bin/rm", args: ["-rf"])
        var noArgs = good(); noArgs.method = .command(tool: "brew", args: [])
        var negativeKeep = good(); negativeKeep.keepNewest = -1
        var zeroDays = good(); zeroDays.olderThanDays = 0
        var negativeDays = good(); negativeDays.olderThanDays = -3

        let bad: [(String, [ScanRule])] = [
            ("empty id", [empty]),
            ("empty title", [noTitle]),
            ("empty note", [noNote]),
            ("no paths", [noPaths]),
            ("path outside home and tmp", [badPrefix]),
            ("protected home", [protectedHome]),
            ("protected Library", [protectedLibrary]),
            ("protected Documents", [protectedDocs]),
            ("protected Desktop", [protectedDesktop]),
            ("protected Downloads", [protectedDownloads]),
            ("protected Application Support", [protectedSupport]),
            ("protected /private/tmp", [protectedTmp]),
            ("path with ..", [dotdot]),
            ("user data with a command", [userDataCommand]),
            ("command tool with a slash", [toolPath]),
            ("command with no args", [noArgs]),
            ("negative keepNewest", [negativeKeep]),
            ("zero olderThanDays", [zeroDays]),
            ("negative olderThanDays", [negativeDays]),
            ("duplicate ids", [good(), good()]),
        ]
        for (name, list) in bad {
            expect(!ScanCatalog.problems(in: list).isEmpty, "validator should reject: \(name)")
        }
    }
}
