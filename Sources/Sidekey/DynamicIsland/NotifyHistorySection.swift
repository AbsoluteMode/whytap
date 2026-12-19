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
    @State private var expanded = false
    @FocusState private var focused: Bool

    var body: some View {
        LazyVStack(spacing: 4) {
            if items.count > 1 {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        title
                        Text(items.count, format: .number)
                            .monospacedDigit()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                }
                .buttonStyle(MacButtonInteractionStyle(highlight: IslandInk.color, focused: focused))
                .focused($focused)
                .accessibilityLabel("\(name), \(items.count) notifications")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Show the latest only" : "Show older notifications")
            } else {
                title.padding(.horizontal, 6).frame(height: 22)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(items.prefix(expanded ? items.count : 1), content: row)
        }
    }

    private var title: some View {
        Text(verbatim: name)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(name)
    }
}
