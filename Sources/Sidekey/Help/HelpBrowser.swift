import AppKit
import SwiftUI

struct HelpSidebar: View {
    @ObservedObject var navigation: HelpNavigation
    let openLink: (URL) -> Void
    @FocusState private var focused: HelpTopic?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(HelpTopic.allCases) { topic in
                        if topic == .dictation {
                            Text("Topics")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MacSettingsTheme.text2)
                                .padding(.leading, 10).padding(.top, 15).padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        topicButton(topic)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 14)
            }
            Divider().padding(.horizontal, 14)
            VStack(spacing: 2) {
                if let url = navigation.unopenedURL {
                    Text("Couldn’t open the page. You can copy the link below.")
                        .font(.system(size: 12))
                        .foregroundStyle(MacSettingsTheme.text)
                    Text(url.absoluteString)
                        .font(.system(size: 12))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                }
                HelpExternalLink(title: "Guide & FAQ", symbol: "book", url: HelpWindowContent.learningCenterURL, open: openLink)
                HelpExternalLink(title: "Ask a question", symbol: "bubble.left", url: HelpWindowContent.helpCenterURL, open: openLink)
            }
            .padding(10)
        }
        .frame(width: 184)
        .background(MacSettingsTheme.bgSidebar)
    }

    private func topicButton(_ topic: HelpTopic) -> some View {
        let selected = navigation.topic == topic && !navigation.isSearching
        return Button {
            navigation.select(topic)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: topic.symbol)
                    .frame(width: 17).foregroundStyle(selected ? MacSettingsTheme.accent : MacSettingsTheme.text2)
                    .accessibilityHidden(true)
                Text(topic.rawValue)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(MacSettingsTheme.text)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        }
        .buttonStyle(MacButtonInteractionStyle(background: selected ? MacSettingsTheme.bgCard : .clear,
                                               focused: focused == topic, cornerRadius: 8))
        .focused($focused, equals: topic)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct HelpExternalLink: View {
    let title: String
    let symbol: String
    let url: URL
    let open: (URL) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button { open(url) } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 17)
                Text(title)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 11))
            }
            .font(.system(size: 13))
            .foregroundStyle(MacSettingsTheme.text)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focused, cornerRadius: 8))
        .focused($focused)
        .help(url.absoluteString)
        .accessibilityLabel(title)
        .accessibilityHint("Opens \(url.host ?? "the website") in your browser")
    }
}

struct HelpToolbar: View {
    let navigation: HelpNavigation
    let openSettings: (HelpDestination) -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 14) {
            HelpSearchField(navigation: navigation)
                .frame(maxWidth: .infinity, minHeight: 32)
                .fixedSize(horizontal: false, vertical: true)
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(MacSettingsTheme.text2.opacity(hovered ? 0.8 : 0), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .onHover { hovered = $0 }
            Button { openSettings(.tab(.hotkeys)) } label: {
                HStack(spacing: 6) {
                    Text("Edit shortcuts").font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .frame(height: 32)
                .foregroundStyle(MacSettingsTheme.accent)
            }
            .buttonStyle(MacButtonInteractionStyle(outline: MacSettingsTheme.accent, focused: focused))
            .focused($focused)
            .fixedSize()
            .accessibilityHint("Open shortcut settings")
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }
}

/// A native field keeps composition, paste, selection and the clear button
/// in the same responder chain as the rest of Whytap.
private struct HelpSearchField: NSViewRepresentable {
    @ObservedObject var navigation: HelpNavigation

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.placeholderString = "Search tasks or shortcuts"
        field.setAccessibilityLabel("Search all Help topics")
        field.setAccessibilityHelp("Press Command F to search. Escape clears the search or closes Help.")
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        navigation.searchField = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != navigation.query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = navigation.query
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(navigation) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let navigation: HelpNavigation
        init(_ navigation: HelpNavigation) { self.navigation = navigation }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            navigation.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText(), command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            navigation.cancel()
            return true
        }
    }
}
