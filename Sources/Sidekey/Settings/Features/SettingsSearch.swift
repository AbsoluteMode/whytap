import SwiftUI

struct SettingsSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(MacSettingsTheme.text2)
            TextField("Find a setting", text: $query)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(submit)
                .onExitCommand {
                    if query.isEmpty { focused.wrappedValue = false } else { query = "" }
                }
                .accessibilityHint("Press Return to open the first result.")
            Button {
                if !query.isEmpty { query = "" }
                focused.wrappedValue = true
            } label: {
                Group {
                    if query.isEmpty {
                        HotkeyHintView(keys: [HotkeyGlyph.command, "F"], style: .bare, size: .compact)
                    } else {
                        Image(systemName: "xmark.circle.fill").frame(width: 23, height: 24)
                    }
                }
                .foregroundStyle(MacSettingsTheme.text2)
                .padding(.horizontal, 2)
                .frame(minHeight: 24)
            }
            .buttonStyle(MacButtonInteractionStyle())
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(query.isEmpty ? "Find a setting" : "Clear search")
        }
        .font(.system(size: 13))
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 35)
        .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused.wrappedValue ? MacSettingsTheme.accent :
                                hovered ? MacSettingsTheme.text2 : MacSettingsTheme.sep,
                              lineWidth: focused.wrappedValue ? 2 : 1)
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
    }
}

struct SettingsSearchResults: View {
    let query: String
    let open: (SettingsPage) -> Void
    @FocusState private var focus: SettingsPage?

    var body: some View {
        let results = SettingsPage.results(query)
        if results.isEmpty {
            Text("No matching settings")
                .font(.system(size: 13))
                .foregroundStyle(MacSettingsTheme.text2)
                .padding(.horizontal, 8)
        }
        ForEach(results, id: \.self) { item in
            Button { open(item) } label: {
                HStack(spacing: 9) {
                    Image(systemName: item.symbol).frame(width: 17).accessibilityHidden(true)
                    Text(item.title).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13, weight: .medium))
                .multilineTextAlignment(.leading)
                .foregroundStyle(MacSettingsTheme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsSidebarButtonStyle(focused: focus == item))
            .focused($focus, equals: item)
            .accessibilityHint("Open settings")
        }
    }
}

/// A settings link, not a command launcher. In particular, searching for
/// Record, Case or Screenshot must never start an action.
struct SettingsLink: View {
    let title: String
    var symbol: String?
    var detail: String?
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).frame(width: 19)
                        .foregroundStyle(MacSettingsTheme.text2).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium))
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 12))
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text3).accessibilityHidden(true)
            }
            .foregroundStyle(MacSettingsTheme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focused, cornerRadius: 8))
        .focused($focused)
    }
}

struct SettingsHelp: View {
    @FocusState private var guideFocused: Bool
    @ObservedObject var selection: SettingsWindowSelection
    let snapshot: FeatureSetupSnapshot

    var body: some View {
        let issues = OverviewSection.pages.filter { $0.overviewIssue(in: snapshot) != nil }
        FeatureScreenScaffold {
            Text("Help").font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(MacSettingsTheme.text).accessibilityAddTraits(.isHeader)
            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    MacGroupTitle(title: "Needs attention")
                    MacCard {
                        ForEach(issues, id: \.self) { item in
                            if item != issues.first { MacRowSeparator() }
                            SettingsLink(title: item.title, symbol: item.symbol,
                                         detail: item.problems(in: snapshot).first?.reason) {
                                selection.follow(item)
                            }
                        }
                    }
                }
            }
            MacCard {
                SettingsLink(title: "I can’t dictate", symbol: "mic", detail: "Check the speech model, microphone and shortcut.") {
                    selection.follow(.feature(.drop))
                }
                MacRowSeparator()
                SettingsLink(title: "Find or move an Edge tool", symbol: "square.grid.2x2") {
                    selection.follow(.feature(.hover))
                }
                MacRowSeparator()
                SettingsLink(title: "I can’t record a meeting", symbol: "record.circle") {
                    selection.follow(.feature(.meetings))
                }
                MacRowSeparator()
                SettingsLink(title: "Choose a provider", symbol: "key.horizontal") {
                    selection.follow(.models(.hints))
                }
            }
            Link(destination: BuildConfig.helpCenterURL) {
                Label("Online help", systemImage: "arrow.up.right.square")
                    .padding(.horizontal, 8)
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MacButtonInteractionStyle(focused: guideFocused))
            .focused($guideFocused)
            .help(BuildConfig.helpCenterURL.absoluteString)
            .accessibilityHint("Opens the Whytap help center in your browser")
        }
    }
}
