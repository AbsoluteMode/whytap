import SwiftUI

/// Entire title row is one button. A collapsed section has no active editors.
struct SettingsDisclosure<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: () -> Content
    @State private var expanded = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Text(title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text)
                    Spacer(minLength: 0)
                    if let detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(MacSettingsTheme.text2)
                }
                .padding(.horizontal, 8).frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(MacButtonInteractionStyle(focused: focused))
            .focused($focused)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded { content() }
        }
    }
}
