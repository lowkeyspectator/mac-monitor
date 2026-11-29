import SwiftUI

/// The storage part of the Cleanup window: scan, review by category, preview and clean.
/// Everything shown comes from CleanupModel, and every removal goes through it, so this view never deletes anything itself.
struct CleanupView: View {
    @EnvironmentObject var model: CleanupModel
    let categories: [CleanCategory]

    init(categories: [CleanCategory] = [.devCaches, .appCaches, .temp, .downloads]) {
        self.categories = categories
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            listArea
            footer
        }
        .padding(16)
    }

    /// The listed categories that have something to show.
    private var shown: [CleanCategory] { categories.filter { !model.results(in: $0).isEmpty } }
    /// Preview and Clean Up need something ticked and nothing else running.
    private var cleanDisabled: Bool { model.selectedBytes == 0 || model.scanning || model.cleaning }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(fmtBytes(model.reclaimable))
                .font(.title2.weight(.semibold)).monospacedDigit()
            Text("safe to clean up").foregroundStyle(.secondary)
            Text(model.status).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if model.scanning {
                ProgressView().controlSize(.small)
                Button("Stop") { model.cancelScan() }
            } else {
                Button("Scan") { model.scan() }.disabled(model.cleaning)
            }
        }
    }

    /// The list, or one of the two empty states in its place.
    @ViewBuilder
    private var listArea: some View {
        Group {
            if model.results.isEmpty && !model.scanning {
                emptyState("Scan to see what can be cleaned up.")
            } else if !model.scanning && shown.isEmpty {
                emptyState("Nothing to clean up here.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(shown) { category in section(category) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One category: its header with the total, then a row per result, then a divider.
    private func section(_ category: CleanCategory) -> some View {
        let total = fmtBytes(model.bytes(in: category))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: category.symbol).foregroundStyle(.secondary)
                Text(category.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(total).font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(category.title), \(total)")
            ForEach(model.results(in: category)) { result in
                CleanupRow(result: result)
            }
            Divider()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Text("Selected: \(fmtBytes(model.selectedBytes))").monospacedDigit()
            Button("Preview") { model.cleanSelected(dryRun: true) }
                .disabled(cleanDisabled)
            Button("Clean Up") { model.cleanSelected() }
                .buttonStyle(.borderedProminent)
                .disabled(cleanDisabled)
        }
    }
}

extension UITest {
    /// Names of the items inside one scan result, as the user sees them.
    private static func names(_ r: ScanResult?) -> [String] { (r?.items ?? []).map { $0.url.lastPathComponent } }

    /// True when a path under the sandbox exists ("~/…" or "/private/tmp/…").
    private static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: Env.expand(path)) }

    /// The footer's "Selected: …" text, as the window shows it now.
    private static func selectedText(_ w: UIWindow) -> String { w.texts().first { $0.contains("Selected:") } ?? "" }

    /// The Cleanup window's storage part, driven through its real controls against a known fixture.
    static func cleanup() {
        let d = UserDefaults.standard
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.removeObject(forKey: "cleanup.exclusions")
        let m = CleanupModel.shared
        let w = UIWindow(CleanupView().environmentObject(m), width: 560, height: 900)

        // Before any scan
        expect(w.hasText("Scan to see what can be cleaned up."), "before a scan the empty state is shown\n" + w.dump())
        expect(w.has("Scan"), "a Scan button is shown before a scan\n" + w.dump())
        expect(w.has("Preview"), "a Preview button is shown before a scan\n" + w.dump())
        expect(w.has("Clean Up"), "a Clean Up button is shown before a scan\n" + w.dump())
        expect(m.selectedBytes == 0, "nothing is selected before a scan")
        expect(!w.hasText("Developer caches"), "no category header is shown before a scan")

        // Scan the fixture
        UITest.buildFixture()
        expect(w.press("Scan"), "Scan is pressed\n" + w.dump())
        expect(waitUntil { !m.scanning && !m.results.isEmpty }, "the scan finishes with results")
        wait()
        expect(m.status.hasPrefix("Scanned"), "the status line says Scanned, got \(m.status)")
        expect(!w.hasText("Scan to see what can be cleaned up."), "the empty state is gone after a scan")
        expect(w.hasText("Developer caches"), "the Developer caches header is shown\n" + w.dump())
        expect(w.hasText("App caches"), "the App caches header is shown\n" + w.dump())
        expect(w.hasText("Temporary files"), "the Temporary files header is shown\n" + w.dump())
        expect(w.hasText("Downloads"), "the Downloads header is shown\n" + w.dump())
        expect(!w.hasText("AI tools"), "the AI tools header is not shown by default")
        expect(w.hasText("Chrome and Google caches"), "row Chrome and Google caches is shown")
        expect(w.hasText("Homebrew downloads"), "row Homebrew downloads is shown")
        expect(w.hasText("Xcode build data"), "row Xcode build data is shown")
        expect(w.hasText("Old logs"), "row Old logs is shown")
        expect(w.hasText("Other app caches"), "row Other app caches is shown")
        expect(w.hasText("Claude scratch folders"), "row Claude scratch folders is shown")
        expect(w.hasText("Other temporary folders"), "row Other temporary folders is shown")
        expect(w.hasText("Installers and archives"), "row Installers and archives is shown")
        expect(w.hasText("Old downloads"), "row Old downloads is shown")

        // Double counting: a broad rule gives up what a narrower rule covers
        let appCaches = m.results.first { $0.id == "app.caches" }
        expect(names(appCaches).contains("SomeApp"), "Other app caches keeps SomeApp")
        expect(!names(appCaches).contains("Google"), "Other app caches leaves out Google, which Chrome covers")
        expect(!names(appCaches).contains("Homebrew"), "Other app caches leaves out Homebrew, which Homebrew covers")
        let tmpOther = m.results.first { $0.id == "tmp.other" }
        expect(names(tmpOther).contains("leftover"), "Other temporary folders keeps leftover")
        expect(!names(tmpOther).contains("claude-501"), "Other temporary folders leaves out claude-501")

        // Age rules
        let logs = m.results.first { $0.id == "logs.old" }
        expect(logs?.items.count == 1, "Old logs has exactly one item")
        expect(names(logs) == ["old.log"], "Old logs holds old.log")
        expect(names(m.results.first { $0.id == "downloads.old" }) == ["old-report.pdf"], "Old downloads holds only old-report.pdf")
        expect(names(m.results.first { $0.id == "downloads.installers" }) == ["Installer.dmg"], "Installers and archives holds only Installer.dmg")
        let everything = m.results.flatMap { names($0) }
        expect(!everything.contains("new-notes.pdf"), "a recent download is in no result")
        expect(!everything.contains("fresh.txt"), "a recent temporary file is in no result")
        expect(!everything.contains("new.log"), "a recent log is in no result")

        // Default selection
        expect(w.toggleValue("Select Chrome and Google caches") == true, "a safe result is ticked by default")
        expect(w.toggleValue("Select Other app caches") == false, "a review result is not ticked by default")
        expect(m.isSelected("google.caches") && !m.isSelected("app.caches"), "the model agrees with the default selection")

        // Ticking a review result, then unticking it
        let before = selectedText(w)
        expect(w.setToggle("Select Other app caches", true), "the Other app caches tick box is found\n" + w.dump())
        wait()
        expect(m.isSelected("app.caches"), "pressing the tick box selects Other app caches")
        expect(w.toggleValue("Select Other app caches") == true, "the tick box shows as ticked")
        expect(selectedText(w) != before, "the Selected total changes when a result is ticked")
        expect(w.press("Select Other app caches"), "the tick box is pressed again\n" + w.dump())
        wait()
        expect(!m.isSelected("app.caches"), "pressing again deselects Other app caches")
        expect(selectedText(w) == before, "the Selected total goes back when it is unticked")

        // Showing and hiding the items of a result
        expect(w.press("Show items of Xcode build data"), "Show items of Xcode build data is pressed\n" + w.dump())
        expect(w.hasText("Item ProjA"), "the items of Xcode build data are listed\n" + w.dump())
        expect(w.press("Hide items of Xcode build data"), "Hide items of Xcode build data is pressed\n" + w.dump())
        wait()
        expect(!w.hasText("Item ProjA"), "the items are hidden again")

        // Show in Finder
        expect(w.press("Show Chrome and Google caches in Finder"), "Show in Finder is pressed\n" + w.dump())
        expect(Shell.recorded.contains { $0.count == 3 && $0[0] == "/usr/bin/open" && $0[1] == "-R" },
               "Show in Finder asks Finder to reveal the item (open -R)")

        // Preview: frees nothing, asks nothing
        expect(w.press("Preview"), "Preview is pressed\n" + w.dump())
        expect(waitUntil { m.message != nil && !m.cleaning }, "the preview finishes")
        expect(m.message?.hasPrefix("Would free") == true, "the preview says what it would free, got \(m.message ?? "nothing")")
        expect(exists("~/Library/Caches/Google/Chrome/data.bin"), "a preview leaves Chrome's cache in place")
        expect(exists("~/Library/Developer/Xcode/DerivedData/ProjA/main.o"), "a preview leaves DerivedData in place")
        expect(exists("~/Library/Logs/old.log") && exists("/private/tmp/claude-501/old-session/scratch.txt"),
               "a preview leaves the old log and the Claude folder in place")
        expect(m.log.isEmpty, "a preview writes nothing to the cleanup log")
        expect(Confirm.asked.isEmpty, "a preview does not ask for confirmation")

        // Cancelled clean: asked once, nothing removed
        Confirm.autoAnswer = false
        expect(w.press("Clean Up"), "Clean Up is pressed, then cancelled\n" + w.dump())
        wait()
        expect(Confirm.asked.count == 1, "Clean Up asks once")
        expect(exists("~/Library/Caches/Google/Chrome/data.bin"), "a cancelled clean keeps Chrome's cache")
        expect(exists("~/Library/Developer/Xcode/DerivedData/ProjA/main.o"), "a cancelled clean keeps DerivedData")
        expect(m.log.isEmpty, "a cancelled clean writes nothing to the cleanup log")
        Confirm.autoAnswer = true

        // Real clean
        let reclaimBefore = m.reclaimable
        expect(w.press("Clean Up"), "Clean Up is pressed\n" + w.dump())
        expect(waitUntil { !m.cleaning && m.message?.hasPrefix("Freed") == true }, "the clean finishes with a Freed message")
        wait()
        expect(Confirm.asked.count == 2, "the real clean asks once more")
        expect(!exists("~/Library/Caches/Google/Chrome"), "the Chrome cache folder is gone")
        expect(!exists("~/Library/Developer/Xcode/DerivedData/ProjA"), "DerivedData/ProjA is gone")
        expect(!exists("~/Library/Logs/old.log"), "the old log is gone")
        expect(!exists("/private/tmp/claude-501/old-session"), "the Claude scratch folder is gone")
        expect(exists("~/Library/Caches/SomeApp/cache.bin"), "SomeApp, unticked, is still there")
        expect(exists("~/Library/Logs/new.log"), "the recent log is still there")
        if let brew = Cleaner.resolve(tool: "brew") {
            expect(Shell.recorded.contains { $0 == [brew, "cleanup", "-s"] }, "Homebrew's own cleanup command is run")
        } else {
            expect(m.message?.contains("could not be removed") == true, "without brew installed the clean reports what it could not remove")
            expect(w.hasText("Homebrew downloads"), "without brew installed the Homebrew row stays")
        }
        expect(!m.log.isEmpty, "the clean is written to the cleanup log")
        expect(!w.hasText("Chrome and Google caches"), "the cleaned Chrome row is gone from the window")
        expect(!w.hasText("Old logs"), "the cleaned Old logs row is gone from the window")
        expect(!w.hasText("Xcode build data"), "the cleaned Xcode row is gone from the window")
        expect(m.reclaimable < reclaimBefore, "the reclaimable total drops after a clean")

        // Put everything back so the user's Trash is left clean
        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        wait()
        expect(exists("~/Library/Caches/Google/Chrome/data.bin"), "putting back restores Chrome's cache")
        expect(exists("~/Library/Logs/old.log"), "putting back restores the old log")
        expect(m.message?.hasPrefix("Put back") == true, "the put-back message is shown")

        // Stop: a large scan can be cancelled, and the app stays responsive
        for i in 0..<3000 { file("~/Library/Caches/Big/item-\(i).bin", kb: 1) }
        // Pressed without the usual pause, so the scan is still running when Stop is looked for.
        expect(w.control("Scan") != nil, "the Scan button is found for the large tree\n" + w.dump())
        if let scanButton = w.control("Scan") {
            _ = scanButton.object.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        wait(0.05)
        if m.scanning {
            expect(w.has("Stop"), "Stop shows while a scan runs\n" + w.dump())
            expect(w.press("Stop"), "Stop is pressed\n" + w.dump())
        }
        expect(waitUntil(timeout: 10) { !m.scanning }, "after Stop the scan is no longer running")
        expect(!m.scanning, "the app is not left scanning")

        // Disabled states: with nothing ticked, Clean Up and Preview do nothing
        m.selected = []
        wait()
        let askedBefore = Confirm.asked.count
        let messageBefore = m.message
        let logBefore = m.log.count
        expect(m.selectedBytes == 0, "nothing is ticked")
        expect(w.press("Clean Up"), "Clean Up is pressed with nothing ticked\n" + w.dump())
        wait()
        expect(Confirm.asked.count == askedBefore, "with nothing ticked Clean Up does not ask")
        expect(exists("~/Library/Caches/Google/Chrome/data.bin"), "with nothing ticked Clean Up removes nothing")
        expect(w.press("Preview"), "Preview is pressed with nothing ticked\n" + w.dump())
        wait()
        expect(m.message == messageBefore, "with nothing ticked Preview changes nothing")
        expect(m.log.count == logBefore, "the cleanup log is untouched by the disabled buttons")
    }
}
