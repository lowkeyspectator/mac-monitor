# Mac Monitor

A lightweight, native macOS system monitor for the menu bar, written in SwiftUI. It covers CPU (including per-core usage), GPU, memory (split between CPU and GPU), storage and disk activity, network and battery, and shows which apps are using each one. Click the menu bar item to see everything at a glance, then expand any section for details. An optional desktop widget collapses to rings or expands to the full view, and notifications can warn you when something runs high.

<p>
  <img src="docs/panel-collapsed-dark.png" width="320" alt="Menu bar panel, collapsed">
  <img src="docs/panel-expanded-dark.png" width="320" alt="Menu bar panel with every section expanded">
</p>

## Features

- **Customizable menu bar item:** shows everything by default (CPU, GPU, memory, storage, network upload and download, and battery). Turn any of them off in Settings, and choose one of five styles: percentage only, icon and percentage, label and percentage, mini bars, or mini graphs. The item follows the menu bar's light and dark appearance.

  <img src="docs/menubar-styles.png" width="560" alt="Menu bar styles">

- **Click for an overview:** the panel shows a card for each area. Click a card to expand its details, or use the button in the top-right corner to expand or collapse them all.
  - **CPU:** user and system load, a history graph, per-core graphs for every core (with the number of each core type on Apple Silicon), load average, uptime, thermal state, and the **top apps by CPU**.
  - **GPU:** device, renderer and tiler utilisation, a history graph, the memory the GPU is using, and the **top apps by GPU time**.
  - **Memory:** a split bar of CPU/apps, GPU and free memory; app, wired, compressed and cached memory; swap; memory pressure; and the **top apps by memory**.
  - **Storage:** disk read and write speed with a graph, the **top apps by disk activity**, and every writable volume.
  - **Network:** download and upload speed with a graph, interface, local IP address, totals since startup, and the **top apps by network traffic**.
  - **Battery** (on Macs that have one): level, charging state and time remaining, cycle count, maximum capacity, condition, power adapter, the **top apps by energy impact** (the same figure Activity Monitor shows), and an **Energy Mode switch: Automatic, Low Power or High Power** (High Power on Max-chip MacBook Pros). Automatic is macOS's default. Changing the mode asks for your administrator password, because macOS offers no other way for apps to change it.
- **Steady layout:** numbers use fixed-width slots, so the menu bar item and panel don't shift when a value goes from one to two or three digits.
- **Per-app lists are collected only while their card is expanded and actually on screen.** They stop as soon as the panel closes or the widget is hidden or covered, so Mac Monitor stays light the rest of the time.
- **Right-click any app in a list** to Quit it, Force Quit it (with a confirmation), show it in Finder, or copy its process ID, as in Activity Monitor. Quit and Force Quit are offered only for regular apps, never background system processes.
- **Accessible:** rings, per-core graphs and app rows have VoiceOver descriptions, and animations are turned off when Reduce Motion is on.
- **Light:** about 2–3% of one CPU core and about 25–45 MB of memory with half-second updates. The menu bar item is drawn with plain AppKit drawing, not by rendering SwiftUI to an image, which on its own held about 200 MB of graphics memory.
- **Accurate, and checked against macOS's own tools:** per-app CPU is the CPU time used between two samples (as in Activity Monitor), per-app memory is the physical footprint where macOS allows reading it, and Mac Monitor's own helper processes are left out of every list. Memory, disk, battery, network totals and GPU values match `vm_stat`, `df`, `pmset`, `netstat` and `ioreg`.
- **Insights:** a card under Battery that checks the process list once a minute and lists what is worth a look: processes that have run for days and hold real memory, developer processes whose parent has gone, memory that keeps growing, many copies of one program, booted iOS simulators, container VMs, running AI tools and listening ports. Each row offers the fitting action (Quit, End, or Shut Down for simulators), and anything that ends a process asks first. Turn it off in Settings › General.
- **Cleanup window** (the sparkles button in the panel footer, or the Storage card): scans developer caches, app caches, temporary files and Downloads, and shows what can be reclaimed by category. Nothing is deleted: files go to the Trash and can be put back from the Recent Cleanups tab, and tools with their own cleanup command (`brew cleanup`, `xcrun simctl delete unavailable`, `npm cache clean`) run that instead. Items marked Safe are ticked for you; items marked Review are not. Preview shows what a cleanup would free without doing it.
- **AI Tools tab:** for Claude, Codex, Cursor, Grok, ChatGPT, Antigravity, Ollama and LM Studio: what is running, and their logs, caches, old versions and downloads. Conversation history is offered only when older than the age you choose (90 days by default), always keeps the 20 newest sessions, and needs a second confirmation. Sign-in, settings and memory files are never touched.
- **History window** (the graph button in the footer): CPU, memory, GPU, disk and network over the last hour, day or week, from one sample a minute kept for 7 days on this Mac.
- **Alerts:** optional macOS notifications for sustained high CPU (averaged over the period you choose, so brief dips don't reset it), memory pressure, low disk space, low battery, or the Mac running hot. There are also optional alerts for long-running processes, a process that keeps using more memory, and a large amount that can be cleaned up. Set the limits in Settings › Alerts and Settings › Cleanup.
- **Desktop widget (optional):** a widget-style panel that can sit on the desktop behind your windows, float above them, or behave like a normal window. It shows rings when collapsed and the full panel when expanded. Drag it from anywhere on it to put it wherever you like, on any screen; it remembers its position the next time it opens. Hover over it for the expand, settings and close buttons. Click a ring to jump straight to that section's details.

  <img src="docs/widget-compact-dark.png" width="340" alt="Collapsed widget">

- **Native Settings window:** update interval (0.5 to 5 seconds), open at login, menu bar contents and style (with a live preview), widget position, and alerts.
- **Always a way back:** Mac Monitor has no Dock icon. If its menu bar item is hidden (by the Settings switch, by ⌘-dragging it out of the menu bar, or by macOS), open Mac Monitor again from Applications or Spotlight. That brings the item back and opens Settings.
- Uses only public APIs and the standard command-line tools (`ps`, `top`, `nettop`, `netstat`), so it needs no root access, helper tools or kernel extensions.

### Compared with Stats

[Stats](https://github.com/exelban/stats) is the mature open-source option. Mac Monitor now covers its CPU, GPU, memory, disk, network and battery modules, including per-app lists and notifications. Not included: temperature and fan sensors (on Apple Silicon these need private, undocumented Apple interfaces), fan control (needs a privileged helper), Bluetooth device batteries, and the clock module.

### About the CPU and GPU memory split

Apple Silicon Macs have unified memory: the CPU and GPU share one pool of RAM. The GPU figure is the memory the graphics driver reports as in use. That memory is already counted in wired and app memory, so the CPU figure is everything else that's in use.

## Install

**Requirements:** macOS 15 Sequoia or later, on Apple Silicon or Intel.

1. Download `MacMonitor.zip` from the [latest release](https://github.com/lowkeyspectator/mac-monitor/releases/latest).
2. Unzip it and drag **MacMonitor.app** into your **Applications** folder.
3. Open it. The app isn't notarized by Apple, so the first launch is blocked with a message that macOS couldn't verify it. To allow it:
   - Open **System Settings → Privacy & Security**, scroll down to the message about MacMonitor, click **Open Anyway** and confirm. Or
   - run this once in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/MacMonitor.app
     ```
4. The monitor appears in the menu bar; it has no Dock icon. Click it to see your usage. Use the gear button to open Settings, where you can customize the menu bar, turn on the desktop widget, and set it to open at login.

To uninstall, choose Quit from the panel (the power button) and delete `/Applications/MacMonitor.app`.

## Build from source

You only need the Xcode Command Line Tools (`xcode-select --install`). The full Xcode app isn't required.

```bash
git clone https://github.com/lowkeyspectator/mac-monitor.git
cd mac-monitor
./build.sh          # builds MacMonitor.app (universal binary)
open MacMonitor.app
```

`./build.sh --zip` also creates `MacMonitor.zip` for a release. Apps you build yourself aren't quarantined, so step 3 above doesn't apply to them.

Developer modes that run without showing any UI:

```bash
MacMonitor.app/Contents/MacOS/MacMonitor --snapshot docs/   # render the views to PNG (the screenshots above)
MacMonitor.app/Contents/MacOS/MacMonitor --dump             # print every value after 8 s, to compare with top, vm_stat, pmset, df, netstat
MacMonitor.app/Contents/MacOS/MacMonitor --json             # the same and more as one JSON object, for scripts; add --scan for a fresh storage scan
```

## Tests

There is no separate test target; the checks are built into the app and run with one script:

```bash
Scripts/test.sh          # everything
Scripts/test.sh unit     # parsers, rules, scanner, path guard, cleaner
Scripts/test.sh ui       # hosts the real views and presses their buttons and switches
Scripts/test.sh stress   # big folder trees, thousands of processes, rapid presses
```

The UI tests drive the views through the accessibility tree, the way VoiceOver does. Everything runs against a throw-away home folder, and anything that would change the Mac (quitting, shutting down simulators, a tool's cleanup command, login items) is recorded instead of run.

## Project layout

| File | Purpose |
| --- | --- |
| `Sources/Sampler.swift` | The `Monitor` model: samples everything once per interval and gathers per-app lists for expanded cards |
| `Sources/Readers.swift` | Network, disk I/O, process list, battery and system readers |
| `Sources/Collectors.swift` | Per-app GPU time, disk I/O, network (`nettop`) and energy (`top`) |
| `Sources/Alerts.swift` | Threshold alerts as macOS notifications |
| `Sources/Prefs.swift` | Default preferences |
| `Sources/EnergyMode.swift` | Energy Mode read (pmset) and change (admin prompt) |
| `Sources/Panel.swift` | Expandable metric cards and the shared UI pieces (bars, rings, sparklines) |
| `Sources/MenuBar.swift` | Menu bar label rendering and the menu bar panel |
| `Sources/Widget.swift` | Desktop widget window |
| `Sources/SettingsView.swift` | Settings window |
| `Sources/Snapshot.swift` | `--snapshot` screenshot renderer |
| `Sources/ProcessWatch.swift`, `ProcessInspector.swift`, `WatchRules.swift`, `FootprintHistory.swift`, `PortScanner.swift`, `AgentGrouping.swift`, `WatchActions.swift`, `InsightsCard.swift` | Insights: the process list, the rules that flag things, and the card |
| `Sources/CleanupModel.swift`, `StorageScanner.swift`, `ScanCatalog.swift`, `AIToolCatalog.swift`, `DownloadsScanner.swift`, `ScanStore.swift` | Storage scan: the rules, the measuring and the saved results |
| `Sources/PathGuard.swift`, `Cleaner.swift` | The only code that removes anything, and the check every removal passes first |
| `Sources/CleanupWindow.swift`, `CleanupView.swift`, `AIToolsView.swift`, `CleanupLogView.swift`, `CleanupRow.swift`, `CleanupSettings.swift` | The Cleanup window and its Settings tab |
| `Sources/HistoryStore.swift`, `HistoryModel.swift`, `HistoryView.swift` | Usage history |
| `Sources/JSONDump.swift` | `--json` output |
| `Sources/Contracts.swift`, `Env.swift` | Shared data types, and the seams tests use (home folder, command runner, confirmations) |
| `Sources/SelfTest.swift`, `UITest*.swift`, `Stress*.swift` | Built-in unit, UI and stress tests |
| `Scripts/make-icon.swift` | Generates the app icon |

