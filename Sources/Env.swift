import AppKit

/// Where the app looks for things. Tests point these at a temporary folder so nothing they do
/// touches the real home folder, and so results are the same on every Mac.
enum Env {
    private static let vars = ProcessInfo.processInfo.environment
    private static func dir(_ key: String, _ fallback: URL) -> URL {
        vars[key].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? fallback
    }

    /// True in the headless test modes: side-effecting commands are recorded instead of run,
    /// and confirmation alerts are answered automatically.
    nonisolated(unsafe) static var isTest = vars["MM_TEST"] == "1"
        || !Set(CommandLine.arguments).isDisjoint(with: ["--selftest", "--uitest", "--stress"])
    nonisolated(unsafe) static var home = dir("MM_HOME", FileManager.default.homeDirectoryForCurrentUser)
    nonisolated(unsafe) static var tmp = dir("MM_TMP", URL(fileURLWithPath: "/private/tmp", isDirectory: true))
    nonisolated(unsafe) static var support = dir("MM_SUPPORT",
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacMonitor", isDirectory: true))

    /// Turns a rule pattern into a real path: "~/x" is under `home`, "/private/tmp/x" is under `tmp`.
    static func expand(_ pattern: String) -> String {
        if pattern == "~" { return home.path }
        if pattern.hasPrefix("~/") { return home.path + "/" + pattern.dropFirst(2) }
        if pattern.hasPrefix("/private/tmp/") { return tmp.path + "/" + pattern.dropFirst("/private/tmp/".count) }
        return pattern
    }
}

/// Runs commands that change something (shut down simulators, a tool's own cleanup command).
/// In test mode nothing runs: the call is recorded so tests can check what would have happened.
enum Shell {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var calls: [[String]] = []

    /// Every command asked for in test mode, as [path, arg, arg…].
    static var recorded: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
    static func resetRecorded() { lock.lock(); calls = []; lock.unlock() }

    /// Returns the exit status, or -1 if the command could not be started. Blocks until it exits.
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> Int32 {
        if Env.isTest {
            lock.lock(); calls.append([path] + args); lock.unlock()
            return 0
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.runHelper() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

/// Every "are you sure?" goes through here, so tests can answer without a window on screen.
@MainActor
enum Confirm {
    /// In test mode: the answer to give. Tests set this before pressing a button.
    static var autoAnswer = true
    /// In test mode: the message of every question asked, oldest first.
    static var asked: [String] = []

    static func ask(message: String, info: String, button: String) -> Bool {
        if Env.isTest { asked.append(message); return autoAnswer }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
