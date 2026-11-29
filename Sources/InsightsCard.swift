import SwiftUI
import AppKit

/// The "Insights" card under the metric cards: what Process Watch found, and listening ports.
struct InsightsCard: View {
    @EnvironmentObject var watch: ProcessWatch
    @AppStorage private var expanded: Bool

    @StateObject private var hover: Box<Bool>

    init(prefix: String) {
        _expanded = AppStorage(wrappedValue: false, "\(prefix).insights")
        _hover = StateObject(wrappedValue: Box(false))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(motion(.snappy(duration: 0.25))) { expanded.toggle() }
            } label: { header }
            .buttonStyle(.plain)
            .accessibilityLabel("Insights, \(watch.summary). \(expanded ? "Collapse" : "Expand") details")

            if expanded {
                detail
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    // Process Watch samples faster only while these details are actually on screen.
                    .background {
                        // (Snapshot mode turns collection on itself, and can't render AppKit views.)
                        if !Snapshot.isActive {
                            VisibilityReporter { [weak watch] visible in watch?.setVisible(visible) }
                        }
                    }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(hover.value ? 0.8 : 0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hover.value = $0 }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "lightbulb.max", tint: .yellow)
            VStack(alignment: .leading, spacing: 1) {
                Text("Insights").font(.system(size: 13, weight: .semibold))
                Text(watch.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if watch.flaggedMemory > 0 {
                Text(fmtBytes(watch.flaggedMemory))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .contentShape(Rectangle())
    }

    // MARK: detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if watch.flags.isEmpty {
                Text(watch.hasRun ? "No long-running, orphaned or growing processes." : "Checking…")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(watch.flags) { flag in
                    flagRow(flag)
                }
            }

            if !watch.agents.isEmpty {
                Divider()
                Text("AI tools running")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(watch.agents) { row in
                    HStack(spacing: 6) {
                        Text(row.tool).lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(row.count) · \(fmtBytes(row.memory))").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.tool): \(row.count) process\(row.count == 1 ? "" : "es"), \(fmtBytes(row.memory))")
                }
            }

            Divider()

            Text("Listening ports")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if watch.ports.isEmpty {
                Text("None")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(watch.ports.prefix(8)) { port in
                    portRow(port)
                }
                if watch.ports.count > 8 {
                    Text("and \(watch.ports.count - 8) more")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func flagRow(_ flag: ProcessFlag) -> some View {
        HStack(spacing: 8) {
            Image(systemName: Self.symbol(for: flag.kind))
                .frame(width: 16)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(flag.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(flag.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let label = WatchActions.label(for: flag.action) {
                Button(label) {
                    WatchActions.perform(flag.action, title: flag.title) { watch.refresh() }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .font(.system(size: 11))
                .accessibilityLabel("\(label) \(flag.title)")
            }
        }
        .help(flag.detail)
        // Not combined: the action button must stay reachable on its own for VoiceOver.
        .accessibilityElement(children: .contain)
    }

    private func portRow(_ port: PortEntry) -> some View {
        HStack(spacing: 6) {
            AppIcon(pid: port.pid)
            Text(port.name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(verbatim: ":\(port.port)")       // verbatim: no thousands separator
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        .help("\(port.name) (PID \(String(port.pid))) on \(port.address):\(String(port.port))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(port.name), port \(String(port.port))")
        .contextMenu { ProcessActions(pid: port.pid, name: port.name) }
    }

    private static func symbol(for kind: FlagKind) -> String {
        switch kind {
        case .longRunning: return "clock"
        case .orphan: return "person.fill.questionmark"
        case .growing: return "chart.line.uptrend.xyaxis"
        case .duplicates: return "square.on.square"
        case .simulators: return "iphone"
        case .container: return "shippingbox"
        }
    }
}
