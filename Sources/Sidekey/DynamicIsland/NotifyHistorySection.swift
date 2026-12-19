import SwiftUI

struct NotifyHistoryGroup: Identifiable {
    let id: String
    let name: String
    private(set) var events: [LocalNotificationEvent]

    /// The archive is newest first. Keep that order for both sources and events,
    /// even across a rename, identical display names or tied timestamps.
    static func grouped(_ history: [LocalNotificationEvent]) -> [Self] {
        var groups: [Self] = []
        var indices: [String: Int] = [:]
        for event in history {
            if let index = indices[event.source] {
                groups[index].events.append(event)
            } else {
                indices[event.source] = groups.count
                groups.append(Self(id: event.source, name: event.sourceName, events: [event]))
            }
        }
        return groups
    }
}

/// The newest row keeps its own action. Only the heading reveals older rows.
struct NotifyHistorySection<Item: Identifiable, Row: View>: View {
    let name: String
    let items: [Item]
    let row: (Item) -> Row
    let onClear: () -> Void
    private enum Control { case disclosure, clear }
    @State private var expanded = false
    @FocusState private var focused: Control?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        LazyVStack(spacing: 4) {
            HStack(spacing: 8) {
                heading
                Button(action: onClear) {
                    Text("Clear")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 44, height: 22)
                }
                .buttonStyle(NotifyHeadingButtonStyle(restingOpacity: 0.83, focused: focused == .clear))
                .focused($focused, equals: .clear)
                .accessibilityLabel("Clear notifications from \(name)")
            }
            .opacity(enabled ? 1 : 0.42)
            ForEach(items.prefix(expanded ? items.count : 1), content: row)
        }
    }

    @ViewBuilder private var heading: some View {
        if items.count > 1 {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    title
                    Text(items.count, format: .number)
                        .monospacedDigit().fixedSize()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 22)
            }
            .buttonStyle(NotifyHeadingButtonStyle(restingOpacity: 0.86, focused: focused == .disclosure))
            .focused($focused, equals: .disclosure)
            .accessibilityLabel("\(name), \(items.count) notifications")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Show the latest only" : "Show older notifications")
        } else {
            title.padding(.horizontal, 6).frame(height: 22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var title: some View {
        Text(verbatim: name)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1).truncationMode(.middle)
            .help(name)
    }
}

/// Keep the entire hit area active while drawing feedback only on the label.
private struct NotifyHeadingButtonStyle: ButtonStyle {
    let restingOpacity: Double
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let opacity = enabled && hovered ? 1 : restingOpacity
        configuration.label
            .underline(enabled && focused)
            .opacity(enabled && configuration.isPressed ? 0.69 : opacity)
            .shadow(color: scheme == .dark ? .black.opacity(0.60) : .clear, radius: 0.6, y: 0.45)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}
