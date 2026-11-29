import SwiftUI

/// Past cleanups, newest first, with Put Back for anything that went to the Trash.
/// Command rules (a tool's own cleanup) have nothing in the Trash, so they show what ran instead.
struct CleanupLogView: View {
    @EnvironmentObject var model: CleanupModel

    init() {}

    /// Shared by every row; a date formatter is slow to build, and rows redraw often.
    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private var totalBytes: UInt64 { model.log.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent cleanups").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text("\(model.log.count) \(model.log.count == 1 ? "entry" : "entries") · \(fmtBytes(totalBytes)) freed")
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.log.isEmpty {
                Text("Nothing has been cleaned up yet.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.log.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider().padding(.vertical, 6) }
                            row(entry)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// One past cleanup: its title and size, when it ran, what it left in the Trash or what ran,
    /// and Put Back when there is something to bring back.
    private func row(_ entry: CleanupLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title).font(.system(size: 13))
                Spacer(minLength: 8)
                Text(fmtBytes(entry.bytes)).font(.system(size: 13)).monospacedDigit()
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(Self.dateFormat.string(from: entry.at)) · \(detail(entry))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !entry.items.isEmpty {
                    Spacer(minLength: 8)
                    Button("Put Back") { model.putBack(entry) }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .accessibilityLabel("Put back \(entry.title)")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func detail(_ entry: CleanupLogEntry) -> String {
        if let command = entry.command { return "Ran \(command)" }
        let n = entry.items.count
        return "\(n) item\(n == 1 ? "" : "s") in the Trash"
    }
}

extension UITest {
    /// The log window: an empty state, a cleanup into the Trash, Put Back (including a conflict),
    /// and a command cleanup that cannot be put back. Leaves nothing of the test's in the Trash.
    static func cleanupLog() {
        let m = CleanupModel.shared
        let d = UserDefaults.standard
        d.set(90, forKey: "cleanup.downloadsDays")
        d.set(90, forKey: "cleanup.historyDays")
        d.removeObject(forKey: "cleanup.exclusions")
        let w = UIWindow(CleanupLogView().environmentObject(m), width: 520, height: 700)
        let chrome = Env.expand("~/Library/Caches/Google/Chrome/data.bin")
        let xcode = Env.expand("~/Library/Developer/Xcode/DerivedData/ProjA/main.o")

        // Empty state.
        expect(w.hasText("Nothing has been cleaned up yet."), "empty log says nothing has been cleaned up. \(w.dump())")
        expect(w.hasText("0 entries"), "empty header counts 0 entries. \(w.dump())")
        expect(!w.has("Put back"), "no Put Back control while the log is empty. \(w.dump())")

        // Clean two Trash rules.
        UITest.buildFixture()
        m.scan()
        expect(UITest.waitUntil { !m.scanning && !m.results.isEmpty }, "scan finishes with results")
        m.selected = ["google.caches", "xcode.derived"]
        m.cleanSelected()
        expect(UITest.waitUntil { !m.cleaning && !m.log.isEmpty }, "cleanup finishes and is logged")
        expect(UITest.waitUntil { w.hasText("2 entries") }, "window shows 2 entries. \(w.dump())")
        expect(w.hasText("Chrome and Google caches"), "row for Chrome and Google caches. \(w.dump())")
        expect(w.hasText("Xcode build data"), "row for Xcode build data. \(w.dump())")
        expect(w.hasText("in the Trash"), "rows say the items are in the Trash. \(w.dump())")
        expect(!FileManager.default.fileExists(atPath: chrome), "Chrome fixture file was moved to the Trash")
        expect(!FileManager.default.fileExists(atPath: xcode), "Xcode DerivedData fixture was moved to the Trash")
        expect(ScanStore.loadLog().count == 2, "both cleanups are saved to the log")

        // Put back Chrome.
        expect(w.press("Put back Chrome and Google caches"), "Put back button for Chrome is found and pressed. \(w.dump())")
        expect(UITest.waitUntil { !w.hasText("Chrome and Google caches") }, "the Chrome row is gone. \(w.dump())")
        expect(FileManager.default.fileExists(atPath: chrome), "Chrome fixture file is back where it was")
        expect(w.hasText("1 entry ·"), "singular 1 entry is shown. \(w.dump())")
        expect(w.hasText("Xcode build data"), "the Xcode row is still listed. \(w.dump())")
        expect(m.message?.contains("Put back") == true, "the status line says Put back")
        expect(ScanStore.loadLog().count == 1, "the log on disk has one entry after Put Back")

        // Put back Xcode: back to the empty state.
        expect(w.press("Put back Xcode build data"), "Put back button for Xcode is found and pressed. \(w.dump())")
        expect(UITest.waitUntil { w.hasText("Nothing has been cleaned up yet.") }, "empty state returns. \(w.dump())")
        expect(FileManager.default.fileExists(atPath: xcode), "DerivedData fixture is back where it was")
        expect(ScanStore.loadLog().isEmpty, "the log on disk is empty again")

        // A command cleanup: nothing to put back, so it shows what ran.
        UITest.file("~/Library/Developer/CoreSimulator/Devices/dev1/data.bin", kb: 50)
        m.scan()
        expect(UITest.waitUntil { !m.scanning && !m.results.isEmpty }, "second scan finishes with results")
        m.selected = ["xcode.simulators"]
        m.cleanSelected()
        expect(UITest.waitUntil { !m.cleaning && !m.log.isEmpty }, "command cleanup finishes and is logged")
        expect(Shell.recorded.contains(["/usr/bin/xcrun", "simctl", "delete", "unavailable"]),
               "the simctl command was recorded")
        expect(UITest.waitUntil { w.hasText("Ran /usr/bin/xcrun simctl delete unavailable") },
               "the command row says what ran. \(w.dump())")
        expect(w.hasText("Unavailable simulators"), "the command row has its title. \(w.dump())")
        expect(!w.has("Put back"), "a command row has no Put Back control. \(w.dump())")
        expect(w.hasText("1 entry ·"), "one command entry is counted. \(w.dump())")

        // Conflict: something now sits where the trashed Chrome folder was.
        m.scan()
        expect(UITest.waitUntil { !m.scanning && !m.results.isEmpty }, "third scan finishes with results")
        m.selected = ["google.caches"]
        m.cleanSelected()
        expect(UITest.waitUntil { !m.cleaning && m.log.count == 2 }, "Chrome cleanup is logged again")
        let blocker = URL(fileURLWithPath: Env.expand("~/Library/Caches/Google/Chrome"))
        try? FileManager.default.createDirectory(at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: blocker.path, contents: Data("mine".utf8))
        expect(w.press("Put back Chrome and Google caches"), "Put back for Chrome is pressed during the conflict. \(w.dump())")
        UITest.wait()
        expect((try? String(contentsOf: blocker, encoding: .utf8)) == "mine", "the item in the way was not overwritten")
        expect(w.hasText("Chrome and Google caches"), "the Chrome row stays after a failed Put Back. \(w.dump())")
        expect(m.message?.contains("could not be moved") == true, "the status line says some could not be moved")

        // Remove the blocker and try again: this time it goes back.
        try? FileManager.default.removeItem(at: blocker)
        expect(w.press("Put back Chrome and Google caches"), "Put back for Chrome is pressed again. \(w.dump())")
        expect(UITest.waitUntil { !w.hasText("Chrome and Google caches") }, "the Chrome row goes after the retry. \(w.dump())")
        expect(FileManager.default.fileExists(atPath: chrome), "Chrome fixture file is back after the retry")
        expect(ScanStore.loadLog().count == 1, "only the command entry remains in the log")

        // Leave nothing of the test's in the Trash.
        for entry in m.log where !entry.items.isEmpty { m.putBack(entry) }
        expect(m.log.allSatisfy { $0.items.isEmpty }, "no entry with items is left for the Trash")
        expect(ScanStore.loadLog() == m.log, "the saved log matches the model at the end")
    }
}
