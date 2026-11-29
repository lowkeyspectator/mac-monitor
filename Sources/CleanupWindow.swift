import SwiftUI

/// The Cleanup window: storage, AI tools and the log of past cleanups, one at a time.
struct CleanupWindow: View {
    enum Tab: String, CaseIterable, Identifiable {
        case storage, aiTools, log
        var id: String { rawValue }
        var title: String { switch self { case .storage: "Storage"; case .aiTools: "AI Tools"; case .log: "Recent Cleanups" } }
    }

    @EnvironmentObject var model: CleanupModel
    @AppStorage("cleanup.tab") private var tabName = Tab.storage.rawValue
    /// Tests turn this off so opening the window doesn't start a scan they didn't ask for.
    var scansOnOpen = true

    private var tab: Tab { Tab(rawValue: tabName) ?? .storage }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Tab.allCases) { t in
                    ChoiceButton(title: t.title, selected: t == tab) { tabName = t.rawValue }
                        .accessibilityLabel("Tab \(t.title)")
                        .accessibilityAddTraits(t == tab ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
            Divider().padding(.top, 6)
            Group {
                switch tab {
                case .storage: CleanupView()
                case .aiTools: AIToolsView()
                case .log: CleanupLogView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 580)
        .frame(minHeight: 520)
        .onAppear {
            // Show fresh numbers when the window opens, unless a scan from this launch is already there.
            if scansOnOpen, model.results.isEmpty, !model.scanning, !model.cleaning { model.scan() }
        }
    }
}

/// The Storage card's last row: what the last scan found, and the way into the Cleanup window.
struct ReclaimableRow: View {
    @ObservedObject private var model = CleanupModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.lastScan == nil ? "Not scanned yet" : "\(fmtBytes(model.reclaimable)) safe to clean up")
                    .font(.system(size: 12))
                Text(model.status).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button("Clean Up…") {
                if Env.isTest { Shell.run("open-window", ["cleanup"]); return }
                NSApp.activate()
                openWindow(id: "cleanup")
            }
            .controlSize(.small).buttonStyle(.bordered).font(.system(size: 11))
            .accessibilityLabel("Open Cleanup")
        }
        .accessibilityElement(children: .contain)
    }
}

/// A button in a row of choices: filled when it is the current one.
struct ChoiceButton: View {
    let title: String, selected: Bool, action: () -> Void
    var body: some View {
        if selected {
            Button(title, action: action).buttonStyle(.borderedProminent)
        } else {
            Button(title, action: action).buttonStyle(.bordered)
        }
    }
}
