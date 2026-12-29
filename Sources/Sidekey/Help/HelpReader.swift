import SwiftUI

struct HelpReader: View {
    @ObservedObject var navigation: HelpNavigation
    let openSettings: (HelpDestination) -> Void
    let rows: [HelpHotkeyRowSpec]

    var body: some View {
        let results = HelpResults(rows: rows, topic: navigation.topic, query: navigation.query)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(navigation.isSearching ? "Search results" : navigation.topic.rawValue)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(MacSettingsTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if navigation.isSearching {
                        Text(results.count == 1 ? "1 match" : "\(results.count) matches")
                            .font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                if results.count == 0 {
                    noMatches
                } else {
                    if results.answersFirst { questions(results.answers) }
                    ForEach(results.sections) { section in
                        group(section.title) {
                            ForEach(section.rows) { row in
                                if row.id != section.rows.first?.id { MacRowSeparator() }
                                HelpShortcutRow(row: row)
                            }
                        }
                    }
                    if !results.answersFirst { questions(results.answers) }
                    if !results.tools.isEmpty { questions(results.tools, title: "Tool settings") }
                }
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 24)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // A new list must start at its first match even after a long scroll.
        .id(navigation.isSearching ? navigation.query : navigation.topic.rawValue)
    }

    @ViewBuilder
    private func questions(_ answers: [HelpAnswer], title: String? = nil) -> some View {
        if !answers.isEmpty {
            group(title ?? (navigation.isSearching ? "Answers" : "Common questions")) {
                ForEach(answers) { answer in
                    if answer.id != answers.first?.id { MacRowSeparator() }
                    HelpAnswerRow(answer: answer, open: openSettings)
                }
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.text2)
                .accessibilityAddTraits(.isHeader)
            MacCard { content() }
        }
    }

    private var noMatches: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .medium)).accessibilityHidden(true)
            Text("No matches").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MacSettingsTheme.text)
            Text("Try a tool name like “Shot”, an action like “paste”, or a key like “Space”.")
                .font(.system(size: 13)).multilineTextAlignment(.center)
                .frame(maxWidth: 310).fixedSize(horizontal: false, vertical: true)
            MacButton(title: "Clear search") { navigation.cancel() }
                .padding(.top, 4)
        }
        .foregroundStyle(MacSettingsTheme.text2)
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}

private struct HelpShortcutRow: View {
    let row: HelpHotkeyRowSpec

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.iconName).font(.system(size: 15))
                .frame(width: 20, height: 22)
                .foregroundStyle(MacSettingsTheme.text2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(row.displayTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    // The shared hint's built-in label is white for the floating overlay.
                    if let gesture = row.prefix {
                        Text(gesture)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .fixedSize()
                    }
                    HotkeyHintView(contents: row.contents, style: .keycaps, size: .regular)
                        .fixedSize()
                }
                if row.arrowAction == nil {
                    Text(row.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityHint(row.arrowAction == nil ? "" : row.detail)
    }
}

private struct HelpAnswerRow: View {
    let answer: HelpAnswer
    let open: (HelpDestination) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button { open(answer.destination) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(answer.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Text(answer.destination.label)
                        Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.accent)
                    .fixedSize()
                }
                Text(answer.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(MacSettingsTheme.text2)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MacButtonInteractionStyle(outline: MacSettingsTheme.accent, focused: focused, cornerRadius: 10))
        .focused($focused)
        .padding(4)
        .accessibilityLabel("\(answer.title). \(answer.detail)")
        .accessibilityHint("Opens settings for this topic")
        .accessibilityValue(answer.destination.label)
    }
}
