import SwiftUI

/// One scan result in the Cleanup window: a tick box (or a Show button for look-only rules),
/// its size, how careful to be, the rule's note, and the largest items on request.
/// Shared by the storage list and the AI Tools list.
struct CleanupRow: View {
    @EnvironmentObject var model: CleanupModel
    let result: ScanResult
    @State private var showItems = false

    private var rule: ScanRule { result.rule }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if rule.method == .reveal {
                    Text(rule.title).font(.system(size: 13))
                } else {
                    Toggle(rule.title, isOn: Binding(get: { model.isSelected(result.id) },
                                                     set: { _ in model.toggle(result.id) }))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 13))
                        .disabled(model.cleaning || model.scanning)
                        .accessibilityLabel("Select \(rule.title)")
                }
                RiskBadge(risk: rule.risk)
                Spacer(minLength: 8)
                Text(fmtBytes(result.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .accessibilityLabel("\(rule.title) size \(fmtBytes(result.bytes))")
            }
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(showItems ? "Hide items" : "\(result.items.count) item\(result.items.count == 1 ? "" : "s")") {
                    showItems.toggle()
                }
                .accessibilityLabel(showItems ? "Hide items of \(rule.title)" : "Show items of \(rule.title)")
                if let first = result.items.first {
                    Button("Show in Finder") { model.reveal(first.url) }
                        .accessibilityLabel("Show \(rule.title) in Finder")
                }
            }
            .buttonStyle(.link).font(.system(size: 11))
            if showItems {
                ForEach(result.items.prefix(10)) { item in
                    HStack {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(fmtBytes(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11))
                    .help(item.url.path)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Item \(item.url.lastPathComponent), \(fmtBytes(item.bytes))")
                }
                if result.items.count > 10 {
                    Text("and \(result.items.count - 10) more").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// The rule's note, plus how it is removed when that is not simply the Trash.
    private var note: String {
        switch rule.method {
        case .trash: rule.note
        case .command(let tool, let args): "\(rule.note) Runs `\(([tool] + args).joined(separator: " "))`."
        case .reveal: "\(rule.note) Not removed by Mac Monitor."
        }
    }
}

struct RiskBadge: View {
    let risk: Risk
    var body: some View {
        Text(risk.label)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("Risk: \(risk.label)")
    }
    private var color: Color { switch risk { case .safe: .green; case .review: .orange; case .userData: .red } }
}
