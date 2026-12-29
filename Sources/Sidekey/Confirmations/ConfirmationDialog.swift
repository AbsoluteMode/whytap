import SwiftUI

/// Local confirmations stay local to the window that asked. In particular,
/// neither Return nor a global Agent shortcut authorizes a destructive action.
struct ConfirmationActionButton: View {
    let title: String
    var destructive = false
    var isEnabled = true
    var stretch = false
    var forceFocus = false
    var hint: [KeycapContent] = []
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(verbatim: title).font(.system(size: 12.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !hint.isEmpty { HotkeyHintView.confirmation(hint) }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: stretch ? .infinity : nil, minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(ConfirmationButtonStyle(focused: focused || forceFocus, destructive: destructive))
        .focused($focused)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .accessibilityHint(hint.map(\.spokenName).joined(separator: " "))
    }
}

/// Long messages scroll independently of the decision targets. The action
/// row can turn into a column for longer titles or a third choice.
struct ConfirmationDialog<Details: View, Actions: View>: View {
    let title: String
    let message: String
    var symbol: String = "questionmark.circle"
    var width: CGFloat = 368
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .vertical) {
                    copy.fixedSize(horizontal: false, vertical: true)
                    ScrollView { copy }.frame(height: 242)
                }
                .frame(maxHeight: 242)
                .fixedSize(horizontal: false, vertical: true)
                details
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .confirmationSurface(radius: 20)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) { actions }
                VStack(spacing: 7) { actions }
            }
        }
        .frame(width: width)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).accessibilityHidden(true)
                Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if !message.isEmpty {
                Text(verbatim: message)
                    .font(.system(size: 13)).lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.86))
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RemovalQuestion: View {
    let title: String
    let message: String
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        ConfirmationDialog(title: title, message: message,
                           symbol: action == "Disconnect" ? "link" : "trash") {
            EmptyView()
        } actions: {
            ConfirmationActionButton(title: "Cancel", stretch: true,
                                     hint: [.symbol("return", accessibilityLabel: "Return")], action: cancel)
                .keyboardShortcut(.defaultAction)
            ConfirmationActionButton(title: action, destructive: true, stretch: true, action: confirm)
        }
        .padding(16)
        .onExitCommand(perform: cancel)
    }
}

extension View {
    func confirmRemoval(_ title: String, message: String, action: String,
                        isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        sheet(isPresented: isPresented) {
            RemovalQuestion(title: title, message: message, action: action, cancel: { isPresented.wrappedValue = false }) {
                guard isPresented.wrappedValue else { return }
                isPresented.wrappedValue = false
                perform()
            }
        }
    }

    /// Capture the actual item shown in the sheet. Do not read a possibly
    /// changed selection after a refresh of the underlying list.
    func confirmRemoval<Item: Identifiable>(_ title: String, message: String, action: String,
                                             item: Binding<Item?>, perform: @escaping (Item) -> Void) -> some View {
        sheet(item: item) { target in
            RemovalQuestion(title: title, message: message, action: action, cancel: { item.wrappedValue = nil }) {
                guard item.wrappedValue?.id == target.id else { return }
                item.wrappedValue = nil
                perform(target)
            }
        }
    }
}
