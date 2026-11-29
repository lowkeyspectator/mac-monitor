import AppKit
import Darwin

/// Carries out what the user chose for an Insights row. Nothing here runs without a click,
/// and anything that ends a process asks first.
enum WatchActions {
    /// Button title for an action, or nil when there is nothing to offer.
    static func label(for action: WatchAction) -> String? {
        switch action {
        case .quitApp: return "Quit"
        case .terminate: return "End"
        case .shutdownSimulators: return "Shut Down"
        case .none: return nil
        }
    }

    /// Performs the action (after confirmation where needed), then calls `refresh` about a second later.
    @MainActor static func perform(_ action: WatchAction, title: String, then refresh: @escaping @MainActor () -> Void) {
        switch action {
        case .quitApp(let pid):
            // A normal quit, so the app can ask about unsaved work itself. Never forceTerminate().
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular, pid != getpid() else { return }
            app.terminate()
            scheduleRefresh(refresh)

        case .terminate(let pids):
            let targets = allowed(pids)
            guard !targets.isEmpty else { return }
            let n = targets.count
            let processes = n == 1 ? "1 process" : "\(n) processes"
            guard confirm(message: "End \(title)?",
                          info: "This asks \(processes) to stop. Unsaved work in it may be lost.",
                          confirmButton: "End") else { return }
            // SIGTERM only. SIGKILL is deliberately never sent.
            // Checked again: a pid can exit and be reused while the alert is open.
            for pid in allowed(targets) { _ = kill(pid, SIGTERM) }
            scheduleRefresh(refresh)

        case .shutdownSimulators:
            guard confirm(message: "Shut down all iOS Simulators?",
                          info: "Apps running in the simulators will stop. Simulator data is kept.",
                          confirmButton: "Shut Down") else { return }
            DispatchQueue.global(qos: .utility).async {
                guard Shell.run("/usr/bin/xcrun", ["simctl", "shutdown", "all"]) >= 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    MainActor.assumeIsolated { refresh() }
                }
            }

        case .none:
            return
        }
    }

    /// The pids from `pids` that may be signalled: owned by the current user, not this app, not pid <= 1.
    static func allowed(_ pids: [Int32]) -> [Int32] {
        pids.filter { pid in
            guard pid > 1, pid != getpid() else { return false }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            return info.pbi_uid == getuid()
        }
    }

    /// Calls `refresh` on the main actor about 1.5 seconds from now.
    @MainActor private static func scheduleRefresh(_ refresh: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated { refresh() }
        }
    }

    @MainActor private static func confirm(message: String, info: String, confirmButton: String) -> Bool {
        Confirm.ask(message: message, info: info, button: confirmButton)
    }
}

extension SelfTest {
    static func actions() {
        expect(WatchActions.label(for: .quitApp(pid: 1)) == "Quit", "quitApp is labelled Quit")
        expect(WatchActions.label(for: .terminate(pids: [2])) == "End", "terminate is labelled End")
        expect(WatchActions.label(for: .shutdownSimulators) == "Shut Down", "shutdownSimulators is labelled Shut Down")
        expect(WatchActions.label(for: .none) == nil, "none has no label")
        expect(WatchActions.allowed([0, 1, getpid()]).isEmpty, "allowed rejects pid 0, pid 1 and this app")
        expect(WatchActions.allowed([-5]).isEmpty, "allowed rejects negative pids")
        expect(WatchActions.allowed([99_999_999]).isEmpty, "allowed rejects a pid that does not exist")
    }
}
