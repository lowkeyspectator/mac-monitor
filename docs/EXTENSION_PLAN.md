# Mac Monitor extension plan: Insights and Cleanup

Status: phases 1 to 5 are implemented on `feature/insights` (uncommitted, version number not yet bumped).
Baseline is 1.6.0 (`dd93f00`). Written and built 2026-11-26.

What differs from the plan below:

- The thresholds type is `WatchLimits`; the three models are shared instances (`ProcessWatch.shared`,
  `CleanupModel.shared`, `HistoryModel.shared`) rather than injected from `App.swift`.
- `ScanRule` gained `keepNewest`; conversation-history cleanup is that plus `olderThanDays`, so there is
  no separate `SessionArchiver`.
- The confirm sheet became an in-window Preview button plus confirmation alerts; the undo log is the
  Recent Cleanups tab.
- Trash and Time Machine snapshot rules were left out (both need Full Disk Access).
- Tests: `Scripts/test.sh` runs unit checks (`--selftest`), UI tests that press the real controls through
  the accessibility tree (`--uitest`) and stress tests (`--stress`).
- Not reachable by the UI tests: the widget's hover-only buttons, typing into the "Folder path" field,
  right-click menus and the folder picker.
- Idle cost, fresh launch against fresh launch: 23.0 MB footprint and about 3% of one core, against
  22.3 MB and about 3% for 1.6.0.

This plan adds five things to Mac Monitor: a process watch, a storage scan, cleanup actions,
an AI-tools module and automation. Leaf code is written by Haiku 5.5 subagents. The main
session writes the type contracts, makes every edit to an existing file, and reviews and
merges each subagent's work.

## 1. Ground rules

These come from how the app is already built and apply to every task.

- **Flat sources.** `build.sh` compiles `Sources/*.swift` and `project.yml` includes the
  `Sources` folder, so a new file in `Sources/` needs no build change. Do not create
  subfolders: the glob does not recurse.
- **Swift 5 mode, no dependencies.** Only Foundation, AppKit, SwiftUI, IOKit, Darwin and
  UserNotifications. No packages, no new linker flags.
- **Public APIs and stock tools only.** No root, no helper, no private frameworks.
- **Every subprocess goes through `Process.runHelper()`** (`Sources/Readers.swift:158`), so
  the app's own helpers stay out of its lists.
- **Threading.** Slow work runs on `DispatchQueue.global(qos: .utility)` and publishes with
  `DispatchQueue.main.async { MainActor.assumeIsolated { … } }`, as `Sampler.swift` does.
- **Stay light.** Nothing new runs in the per-interval `sample()` loop. Process watch runs
  one `ps` per minute. Storage scans run on demand or once a day.
- **Nothing is deleted directly.** Cleanup moves items to the Trash or runs a tool's own
  cleanup command. Section 6 has the full safety rules.

## 2. Architecture

Two new model objects sit beside `Monitor`. Neither is a `Metric`, so the `Metric` enum
and its many `switch` statements stay untouched.

| Object | Owns | Refresh |
| --- | --- | --- |
| `ProcessWatch` | process list with ages, flags, listening ports, footprint history | every 60 s while enabled; every 5 s while its card is on screen |
| `CleanupModel` | scan catalogue, scan results, cleanup log | on demand, plus a daily scan if enabled |

New files, all in `Sources/`:

| File | Contents | Written by |
| --- | --- | --- |
| `Contracts.swift` | every shared type and function signature in section 4 | main session |
| `SelfTest.swift` | `--selftest` runner (the repo has no test target) | main session |
| `ProcessInspector.swift` | `ps` snapshot with age, parent, user, terminal | Haiku T1 |
| `WatchRules.swift` | pure functions that turn a process list into flags | Haiku T2 |
| `PortScanner.swift` | `lsof` listening-port parser | Haiku T3 |
| `FootprintHistory.swift` | per-process memory trend | Haiku T4 |
| `ProcessWatch.swift` | the model object; timer, wiring | main session |
| `InsightsCard.swift` | panel card listing flags and ports | Haiku T5 |
| `WatchActions.swift` | quit, terminate, shut down simulators | Haiku T6 |
| `ScanCatalog.swift` | developer-cache, app-cache and temp rules | Haiku T7 |
| `StorageScanner.swift` | size measurement engine, cancellable | Haiku T8 |
| `AIToolCatalog.swift` | per-tool rules for Claude, Codex, Cursor and others | Haiku T9 |
| `DownloadsScanner.swift` | installers and old items in Downloads | Haiku T10 |
| `ScanStore.swift` | cached results and cleanup log on disk | Haiku T11 |
| `CleanupModel.swift` | the model object | main session |
| `CleanupView.swift` | the Cleanup window | Haiku T12 |
| `PathGuard.swift` | decides whether a path may be removed | Haiku T13 |
| `Cleaner.swift` | executes trash and command actions | Haiku T14 |
| `CleanupConfirm.swift` | preview sheet and undo log view | Haiku T15 |
| `CleanupSettings.swift` | Settings tab: exclusions, schedule | Haiku T16 |
| `AgentGrouping.swift` | groups processes by AI tool | Haiku T17 |
| `AIToolsView.swift` | AI Tools section of the Cleanup window | Haiku T18 |
| `SessionArchiver.swift` | opt-in removal of old conversation files | Haiku T19 |
| `HistoryStore.swift` | minute averages kept for 7 days | Haiku T23 |
| `HistoryView.swift` | history graph | Haiku T24 |
| `JSONDump.swift` | `--json` output | Haiku T25 |

Edits to existing files, all made by the main session:

| Where | Change |
| --- | --- |
| `Sources/App.swift:8` | add `@StateObject` for `ProcessWatch` and `CleanupModel`; pass both with `.environmentObject` to the three scenes |
| `Sources/App.swift:29` | add `Window("Cleanup", id: "cleanup")` beside the widget window |
| `Sources/Panel.swift:114` | add `InsightsCard(prefix: prefix)` after the `ForEach` in `UsagePanel` |
| `Sources/Panel.swift:238` | add a "Reclaimable: X GB" row with a Clean Up button to `storageDetail` |
| `Sources/MenuBar.swift:281` | add an icon-only Cleanup `FooterButton`; the footer is 340 pt wide, so no title |
| `Sources/Alerts.swift:11` | add `longRunning`, `memoryGrowth`, `reclaimable` to `Kind` |
| `Sources/Alerts.swift:63` | make `check` internal so `ProcessWatch` and `CleanupModel` can call it |
| `Sources/SettingsView.swift:6` | add the Cleanup tab |
| `Sources/SettingsView.swift:240` | add the new alert toggles to the `onChange` array |
| `Sources/Prefs.swift:6` | register the new defaults listed in section 5 |
| `Sources/Snapshot.swift:10` | add `--selftest` and `--json` to `isActive`; add dump lines |
| `build.sh:9`, `project.yml` | version bump per release; run `xcodegen` to refresh the project |

## 3. How the Haiku subagents are used

### Division of work

- **Main session:** `Contracts.swift`, the two model objects, every edit to an existing
  file, review, build, merge.
- **Haiku 5.5 subagent:** one new file per task, 100 to 250 lines, filling in bodies whose
  signatures already exist in `Contracts.swift`.

Haiku is fast and cheap but needs a tight brief. Three rules follow from that:

1. A task never edits an existing file. Shared files are where two agents collide and
   where a small mistake breaks the whole build.
2. A task never invents a type. If it needs one that is missing, it stops and reports.
3. Every task ends with commands that either pass or fail.

### Running a wave

Tasks in the same wave touch different files and run in parallel, each in its own git
worktree:

```
Agent(model: "haiku", isolation: "worktree", subagent_type: "general-purpose",
      description: "T1 ProcessInspector", prompt: <brief below>)
```

After a wave returns, the main session reads each diff, runs the checks itself, merges the
branches, then makes that wave's edits to existing files. A subagent's report is not taken
as proof.

### Brief template

```
You are implementing one file in Mac Monitor, a macOS menu bar app in Swift.
Repo: this worktree. Read first: docs/EXTENSION_PLAN.md sections 1 and 4, and
Sources/Contracts.swift. Read <reference file> for the house style.

Task <id>: create Sources/<File>.swift implementing <signatures from Contracts.swift>.

Behaviour:
<numbered rules from the task entry>

Constraints:
- Create only this file. Do not edit any existing file. Do not add types to
  Contracts.swift; if one is missing, stop and say so.
- Swift 5, no dependencies. Launch subprocesses with Process.runHelper().
- Add your cases to SelfTest by defining `extension SelfTest { static func <name>() }`
  in your file, using SelfTest.expect(_:_:).

Done when both pass:
  ./build.sh 2>&1 | grep -E "warning:|error:"        (prints nothing)
  MacMonitor.app/Contents/MacOS/MacMonitor --selftest <name>   (exits 0)

Report: what you built, the output of both commands, and anything you were unsure of.
```

### Review gate after each wave

1. `./build.sh` prints no warnings or errors.
2. `--selftest` exits 0.
3. `--dump` output for existing values is unchanged from 1.6.0.
4. Idle CPU with the panel closed stays within 0.5 points of the 1.6.0 figure.
5. Wave 3 only: a `/code-review` pass over `PathGuard.swift` and `Cleaner.swift` before
   merge. These are the only files that can lose data.

## 4. Contracts

The main session writes this file first, with empty bodies where needed so the build
passes. Subagents then fill in the bodies in their own files.

```swift
// MARK: Process watch
struct ProcessDetail: Identifiable {
    var pid: Int32, ppid: Int32, uid: UInt32
    var name: String            // from processName(_:)
    var path: String            // from proc_pidpath; "" if unreadable
    var hasTTY: Bool
    var age: TimeInterval       // seconds since start
    var cpuTime: Double
    var memory: UInt64          // physical footprint, else resident size
    var id: Int32 { pid }
}

enum FlagKind: String, CaseIterable { case longRunning, orphan, growing, duplicates, simulators, container }

struct ProcessFlag: Identifiable {
    var kind: FlagKind
    var title: String           // "iOS Simulator"
    var detail: String          // "475 processes · 1.9 GB · running 1d 20h"
    var pids: [Int32]
    var memory: UInt64
    var action: WatchAction
    var id: String              // kind + stable key, so rows don't reshuffle
}

enum WatchAction { case quitApp(pid: Int32), terminate(pids: [Int32]), shutdownSimulators, none }

struct PortEntry: Identifiable {
    var pid: Int32, name: String, port: Int, address: String
    var id: String { "\(pid):\(port)" }
}

enum ProcessInspector { static func snapshot() -> [ProcessDetail] }                    // T1
enum WatchRules {                                                                       // T2
    struct Limits { var longHours = 24.0, longMB = 200.0, orphanHours = 1.0
                    var dupCount = 3, dupMB = 1000.0, simulatorHours = 6.0 }
    static func flags(_ list: [ProcessDetail], growing: [Int32: UInt64],
                      limits: Limits, me: UInt32) -> [ProcessFlag]
}
enum PortScanner {                                                                      // T3
    static func parse(_ lsofOutput: String) -> [PortEntry]
    static func listening() -> [PortEntry]
}
struct FootprintHistory {                                                               // T4
    mutating func record(_ list: [ProcessDetail], at: Date)
    func growing(minBytes: UInt64, over: TimeInterval) -> [Int32: UInt64]   // pid → bytes gained
}
enum WatchActions { @MainActor static func perform(_ a: WatchAction, title: String) }  // T6

// MARK: Cleanup
enum Risk: Int, Comparable { case safe, review, userData }
enum CleanCategory: String, CaseIterable { case devCaches, appCaches, temp, downloads, aiTools, trash, snapshots }

enum CleanMethod {
    case trash                                   // move matched paths to the Trash
    case command(path: String, args: [String])   // the tool's own cleanup command
    case reveal                                  // show in Finder only; never removed by the app
}

struct ScanRule: Identifiable {
    var id: String               // "brew.cache"
    var title: String            // "Homebrew downloads"
    var category: CleanCategory
    var tool: String?            // "Claude", "Codex"; nil outside the AI module
    var paths: [String]          // "~"-relative; a trailing "/*" means the folder's children
    var olderThanDays: Int?      // only items not modified for this long
    var risk: Risk
    var method: CleanMethod
    var note: String             // one sentence shown to the user
}

struct ScanItem: Identifiable { var url: URL, bytes: UInt64, modified: Date; var id: URL { url } }
struct ScanResult: Identifiable {
    var rule: ScanRule, items: [ScanItem], bytes: UInt64, scannedAt: Date
    var id: String { rule.id }
}

enum ScanCatalog { static let rules: [ScanRule] }                                       // T7
enum AIToolCatalog { static let rules: [ScanRule] }                                     // T9
final class StorageScanner {                                                            // T8
    func scan(_ rules: [ScanRule], progress: @escaping @Sendable (ScanResult) -> Void,
              done: @escaping @Sendable () -> Void)
    func cancel()
    static func size(of url: URL, isCancelled: () -> Bool) -> UInt64
}
enum DownloadsScanner { static func results(olderThanDays: Int) -> [ScanResult] }       // T10
enum ScanStore {                                                                        // T11
    static func save(_ r: [ScanResult]); static func load() -> [ScanResult]
    static func log(_ e: CleanupLogEntry); static func recentLog() -> [CleanupLogEntry]
}
struct CleanupLogEntry: Codable, Identifiable {
    var id: UUID, at: Date, ruleID: String, title: String, bytes: UInt64
    var trashed: [String]        // original paths, for "Put Back"
}
enum PathGuard { static func allowed(_ url: URL, for rule: ScanRule, exclusions: [String]) -> Bool }  // T13
enum Cleaner {                                                                          // T14
    struct Outcome { var freed: UInt64, failed: [String], log: CleanupLogEntry? }
    static func run(_ result: ScanResult, dryRun: Bool, exclusions: [String]) -> Outcome
}
```

## 5. Phases and tasks

Each phase ends in a release that is useful on its own. T-numbers are Haiku tasks; M-numbers
are main-session steps.

### Phase 0: foundations (main session, serial)

- **M0.1** Create `feature/insights`. The checkout is on `notarized-release` with an
  uncommitted `.gitignore` change and an untracked `project.yml`; decide first whether the
  new branch starts from that work or from `main`.
- **M0.2** Write `Contracts.swift` with stub bodies.
- **M0.3** Write `SelfTest.swift`: `--selftest [name]` runs registered checks, prints one
  line each, exits non-zero on failure. Add the flag to `Snapshot.isActive`.
- **M0.4** Record the 1.6.0 baseline: `--dump` output and idle CPU over 60 s.

### Phase 1: Process Watch → 1.7.0

Wave 1, four agents in parallel:

- **T1 `ProcessInspector.swift`.** Run `ps -Axo pid=,ppid=,uid=,tty=,etime=,time=,rss=,comm=`.
  Parse `etime` in the forms `MM:SS`, `HH:MM:SS` and `DD-HH:MM:SS`. Reuse
  `ProcessReader.parseCPUTime`, `ProcessReader.footprint` and `processName`. Skip rows where
  `isOwnHelper(pid)` is true. Self-test: the three `etime` forms and a row whose command
  contains spaces. Reference: `Readers.swift:162-203`.
- **T2 `WatchRules.swift`.** Pure function, no I/O. Rules, using `Limits`:
  1. `simulators`: all processes whose path contains `CoreSimulator` or `SimulatorRuntime`
     become one flag with summed memory, if the oldest is older than `simulatorHours`.
  2. `longRunning`: `uid == me`, age ≥ `longHours`, memory ≥ `longMB`, path not under
     `/System/`, `/usr/libexec/` or `/usr/sbin/`, and not already in the simulator flag.
  3. `orphan`: `ppid == 1`, `uid == me`, no terminal, age ≥ `orphanHours`, and executable
     name in a fixed set (`node`, `python`, `python3`, `ruby`, `bun`, `deno`, `esbuild`,
     `java`, `uvicorn`, `gunicorn`, `vite`, `next-server`, `tsserver`).
  4. `duplicates`: at least `dupCount` processes with the same path and combined memory
     ≥ `dupMB`.
  5. `growing`: one flag per pid in the `growing` argument.
  6. `container`: a process named `com.docker.virtualization`, `qemu-system-aarch64`,
     `limactl` or `OrbStack Helper`.
  Sort by memory, largest first. Self-test: one fixture list per rule plus a list that
  triggers nothing.
- **T3 `PortScanner.swift`.** Run `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -F pcn` and parse
  the field output (`p` pid, `c` command, `n` address:port). Drop duplicate pid and port
  pairs from IPv4 and IPv6. Self-test: a fixture with an IPv6 line and a `*:5000` line.
- **T4 `FootprintHistory.swift`.** Keep one sample per process every 5 minutes for
  2 hours. `growing` returns processes that gained at least `minBytes` over the window
  with at least 80% of consecutive samples rising. Forget pids that have exited.
  Self-test: steady growth, a sawtooth, and an exited pid.

Then:

- **M1.1** Write `ProcessWatch.swift`: a 60 s timer, 5 s while visible, with the same
  `processesInFlight` guard `Sampler.swift` uses. Wire it into `App.swift`.

Wave 2, two agents in parallel:

- **T5 `InsightsCard.swift`.** A card in the style of `MetricCard`, with the same
  expand and collapse `@AppStorage` key pattern (`"\(prefix).insights"`). Collapsed
  header: "Insights" and a count such as "2 things to look at". Expanded: one row per flag
  with icon, title, detail and an action button, then a "Listening ports" list. Use
  `VisibilityReporter` to tell `ProcessWatch` when it is on screen. VoiceOver labels on
  every row, as `ProcessList` has. Reference: `Panel.swift:123-200` and `442-475`.
- **T6 `WatchActions.swift`.** `quitApp` uses `NSRunningApplication.terminate()`.
  `terminate` sends `SIGTERM` after an `NSAlert` confirmation that names the processes.
  `shutdownSimulators` runs `/usr/bin/xcrun simctl shutdown all` after a confirmation.
  Never send `SIGKILL`. Refuse any pid whose `uid` is not the current user.
  Reference: `Panel.swift:477-514`.

Then:

- **M1.2** Add the card to `UsagePanel`, the defaults to `Prefs`, a dump line, and the
  `longRunning` and `memoryGrowth` alert kinds. Release 1.7.0.

New defaults: `watch.enabled` true, `watch.longHours` 24, `watch.longMB` 200,
`alerts.longRunning` false, `alerts.memoryGrowth` false.

### Phase 2: Storage scan, read-only → 1.8.0

Wave 3, five agents in parallel:

- **T7 `ScanCatalog.swift`.** The rules in section 7, tables A to C. Every rule is data
  only. Self-test: ids are unique, every path starts with `~/` or `/private/`, and no path
  is `~`, `~/Library`, `~/Documents` or `~/Desktop`.
- **T8 `StorageScanner.swift`.** Expand `~` and a trailing `/*`. Measure with
  `FileManager.enumerator` and `.totalFileAllocatedSizeKey`, falling back to
  `.fileAllocatedSizeKey`. Do not follow symlinks. Apply `olderThanDays` to top-level
  items by modification date. Check a cancel flag every 256 files. Run at utility
  priority, one rule at a time. Self-test: a temp folder of known size, a symlink that
  must not be followed, and cancellation.
- **T9 `AIToolCatalog.swift`.** The rules in section 7, table D. Conversation history
  rules have `risk: .userData`. Self-test: no rule path ends in a file or folder on the
  never-touch list in section 6.
- **T10 `DownloadsScanner.swift`.** Two results from `~/Downloads`: installers and archives
  (`dmg`, `pkg`, `iso`, `zip`, `tar.gz`, `xip`), and anything not opened or modified for
  `olderThanDays`. Both have `risk: .review` and `method: .trash`.
- **T11 `ScanStore.swift`.** Save and load JSON in
  `~/Library/Application Support/MacMonitor/`. Keep the last 200 log entries. Tolerate a
  missing or corrupt file by returning empty.

Then:

- **M2.1** Write `CleanupModel.swift` and add the Cleanup window to `App.swift`.

Wave 4, one agent:

- **T12 `CleanupView.swift`.** A 560 pt wide window. Top: total reclaimable, last scan
  time, Scan button with progress. Body: results grouped by `CleanCategory`, each row with
  title, size, a risk badge and the rule's note; a disclosure shows the largest ten items.
  No clean buttons yet. An empty result is hidden, not shown as 0 bytes.

Then:

- **M2.2** Add the footer button and the Storage card's "Reclaimable" row. Release 1.8.0.

### Phase 3: Cleanup actions → 1.9.0

Wave 5, two agents in parallel:

- **T13 `PathGuard.swift`.** Returns true only if all of these hold after resolving
  symlinks: the path is strictly inside one of the rule's expanded paths; it is inside the
  home folder or `/private/tmp`; it is at least three components deep under home; no
  component matches the never-touch list in section 6; it is not in the user's exclusions.
  Self-test: at least 20 cases, including `..` traversal, a symlink pointing outside, the
  home folder itself, and each never-touch name.
- **T15 `CleanupConfirm.swift`.** A sheet listing exactly what will be removed, the total,
  and where it goes ("Moved to the Trash" or the command to be run). A log view listing
  past cleanups with Put Back for trashed items. `userData` rules need a second, explicit
  checkbox.

Wave 6, one agent, after T13 is merged:

- **T14 `Cleaner.swift`.** For `.trash`: call `PathGuard.allowed` on every item, then
  `FileManager.trashItem`. For `.command`: run only if the executable path is in a fixed
  allowlist (`/opt/homebrew/bin/brew`, `/usr/local/bin/brew`, `/usr/bin/xcrun`, and `npm`,
  `pnpm`, `yarn`, `pip3`, `docker` at their resolved paths) and the arguments equal the
  rule's arguments exactly. `dryRun` reports what would happen and changes nothing.
  Never call `removeItem`. Self-test: dry run on a temp folder changes nothing; a real run
  on a temp folder moves it to the Trash; a guarded path is refused.

Wave 7, one agent:

- **T16 `CleanupSettings.swift`.** Settings tab: excluded folders (add, remove), "old"
  threshold for Downloads, daily scan toggle, and a Full Disk Access explainer with a
  button that opens the right System Settings pane.

Then:

- **M3.1** Wire the Clean buttons into `CleanupView`, add the Settings tab, run the
  review gate including `/code-review` on T13 and T14. Release 1.9.0.

New defaults: `cleanup.dailyScan` false, `cleanup.downloadsDays` 90, `cleanup.exclusions` [].

### Phase 4: AI tools → 1.10.0

Wave 8, three agents in parallel:

- **T17 `AgentGrouping.swift`.** Pure function from `[ProcessDetail]` to one row per tool:
  name, process count, combined memory, oldest age. Match on executable path fragments:
  `claude`, `codex`, `Cursor`, `ollama`, `LM Studio`, `Antigravity`, `ChatGPT`, `grok`.
  Self-test: fixtures for each tool and a list with none.
- **T18 `AIToolsView.swift`.** A section of the Cleanup window with one block per tool:
  running sessions from T17, then footprint split into logs, caches, old versions,
  downloads and history. Tools that are not installed are hidden.
- **T19 `SessionArchiver.swift`.** For `userData` rules only: list session files older than
  N days and trash them through `Cleaner`. Off by default; N defaults to 90. Never touches
  the newest 20 sessions regardless of age.

Then:

- **M4.1** Add an "AI agents" line to `InsightsCard`. Release 1.10.0.

### Phase 5: automation and history → 2.0.0

Wave 9, three agents in parallel:

- **T23 `HistoryStore.swift`.** One line per minute (averages of CPU, memory, GPU, disk
  and network rates, plus the top CPU and memory process names) in a daily file; keep
  7 days. Written from a `Monitor.onSample` wrapper the main session provides.
- **T24 `HistoryView.swift`.** A window with a 24 hour and a 7 day graph per metric, using
  the existing `Sparkline` drawing. Clicking a point shows that minute's top processes.
- **T25 `JSONDump.swift`.** `--json` prints one JSON object with every `--dump` value plus
  flags, ports and scan totals, then exits.

Then:

- **M5.1** Daily scan: at most once per 24 h, only on AC power, at utility priority.
- **M5.2** `reclaimable` alert kind ("12 GB can be reclaimed") and a Clean Up action on the
  low-disk notification that opens the Cleanup window.
- **M5.3** README, screenshots through `--snapshot`. Release 2.0.0.

### Later, not scheduled

MCP server on top of `--json`; login items and launch agents audit; leftovers of
uninstalled apps; Bluetooth device batteries; Wi-Fi quality.

## 6. Cleanup safety rules

1. The app never calls `removeItem`. Files go to the Trash, or a tool's own command runs.
2. Every path passes `PathGuard` at the moment of removal, not only at scan time.
3. Never touched, whatever a rule says: `auth.json`, `credentials*`, `*.key`, `*.pem`,
   `config.toml`, `config.json`, `settings.json`, `settings.local.json`, `CLAUDE.md`,
   `AGENTS.md`, `memory/`, `.ssh`, `.gnupg`, `Keychains`, `Cookies`, `Local Storage`,
   `IndexedDB`, `.git`.
4. Three risk levels. `safe` items regenerate and are selected by default. `review` items
   are shown but not selected. `userData` items need a separate confirmation each time.
5. A dry run is the default the first time each rule is used.
6. Everything removed is logged with its original path so it can be put back.
7. No rule may match a folder shallower than three levels under the home folder.
8. A running tool's cache is skipped: if the owning app is running, the row says so.

## 7. Scan catalogue

Sizes are from this Mac on 2026-11-26. "Unverified" means the tool was not installed here,
so the path must be confirmed before the rule ships.

**A. Developer caches**

| Rule | Path | Method | Risk | Seen here |
| --- | --- | --- | --- | --- |
| Homebrew downloads | `~/Library/Caches/Homebrew` | `brew cleanup -s` | safe | 2.2 GB |
| Xcode build data | `~/Library/Developer/Xcode/DerivedData/*` | trash | safe | 526 MB |
| Unavailable simulators | `~/Library/Developer/CoreSimulator/Devices` | `xcrun simctl delete unavailable` | safe | 7.1 GB total |
| Xcode archives | `~/Library/Developer/Xcode/Archives/*` | reveal | review | none |
| iOS device support | `~/Library/Developer/Xcode/iOS DeviceSupport/*` | trash | review | none |
| npm cache | `~/.npm/_cacache` | `npm cache clean --force` | safe | 149 MB |
| node-gyp | `~/Library/Caches/node-gyp` | trash | safe | 64 MB |
| Dart and Flutter packages | `~/.pub-cache` | reveal | review | 787 MB |
| pnpm, Yarn, pip, Gradle, Cargo registry, CocoaPods, Playwright | standard cache folders | trash or own command | safe | unverified |
| Docker | Docker data | `docker system prune` | review | unverified |

**B. App caches**

| Rule | Path | Method | Risk | Seen here |
| --- | --- | --- | --- | --- |
| Chrome and Google caches | `~/Library/Caches/Google/*` | trash | safe | 1.5 GB |
| Other app caches over 50 MB | `~/Library/Caches/*` | trash | review | 4.5 GB total |
| Logs older than 30 days | `~/Library/Logs/*` | trash | safe | 23 MB |

**C. Temp, Downloads, Trash**

| Rule | Path | Method | Risk | Seen here |
| --- | --- | --- | --- | --- |
| Claude scratch folders | `/private/tmp/claude-*/*`, 2 days old | trash | safe | 1.6 GB |
| Other temp folders | `/private/tmp/*`, 7 days old, owned by user | trash | review | 65 MB |
| Installers and archives | `~/Downloads` | trash | review | 930 MB |
| Trash | `~/.Trash` | reveal | review | needs Full Disk Access |
| Time Machine local snapshots | `tmutil listlocalsnapshots /` | reveal | review | 1 snapshot |

**D. AI tools**

| Tool | Component | Path | Risk | Seen here |
| --- | --- | --- | --- | --- |
| Claude Code | conversation history | `~/.claude/projects/*/*.jsonl` | userData | 62 MB |
| Claude Code | file history, shell snapshots | `~/.claude/file-history`, `~/.claude/shell-snapshots` | review | 0.7 MB |
| Claude Code | CLI cache | `~/Library/Caches/claude-cli-nodejs` | safe | 1.6 MB |
| Claude desktop | old Claude Code versions | `~/Library/Application Support/Claude/claude-code/*` except newest | review | 347 MB |
| Claude desktop | browser caches | `…/Claude/Cache`, `Code Cache`, `GraphiteDawnCache` | safe | 300 MB |
| Claude desktop | logs | `~/Library/Logs/Claude` | safe | 3.1 MB |
| Codex | runtimes | `~/.cache/codex-runtimes/*` except newest | review | 1.3 GB |
| Codex | packages | `~/.codex/packages` | review | 891 MB |
| Codex | logs | `~/.codex/logs_*.sqlite*`, `~/.codex/log` | safe | 3 MB |
| Codex | sessions | `~/.codex/sessions` | userData | small |
| Cursor | plugins | `~/.cursor/plugins` | review | 88 MB |
| Cursor | chats | `~/.cursor/chats`, `~/.cursor/projects` | userData | 5 MB |
| Cursor | app caches | `~/Library/Application Support/Cursor/Cache*` | safe | unverified |
| Grok | downloads | `~/.grok/downloads` | review | 182 MB |
| Grok | marketplace cache | `~/.grok/marketplace-cache` | safe | 28 MB |
| ChatGPT | app cache | `~/Library/Caches/com.openai.chat` | safe | unverified |
| Antigravity | data and caches | `~/.gemini/antigravity`, `~/Library/Application Support/Antigravity` | review | unverified |
| Ollama, LM Studio | models | `~/.ollama/models`, `~/.lmstudio/models` | reveal only | unverified |

## 8. Risks

| Risk | Handling |
| --- | --- |
| A Haiku task drifts from the contract | it may create only one file; the build fails if signatures differ |
| A wrong path deletes user data | `PathGuard`, the never-touch list, Trash only, dry run first, and a stronger-model review of T13 and T14 |
| Process watch flags normal system processes | rules cover only the current user's processes outside system folders; thresholds are preferences |
| The app gets heavier | one `ps` a minute, scans on demand; the review gate measures idle CPU each wave |
| Trash and some folders are unreadable | rows show "needs Full Disk Access" with a button, never a silent zero |
| AI tool folder layouts change between versions | each rule is plain data in one file; unverified rules ship disabled |
| An in-use cache is removed under a running app | rows for running apps are marked and not selected |

## 9. Open decisions

1. Branch base for `feature/insights`: from `notarized-release` or from `main`.
2. Whether Cleanup lives in its own window, as planned here, or inside the panel.
3. Whether conversation-history cleanup (T19) ships at all, or stays "reveal only".
