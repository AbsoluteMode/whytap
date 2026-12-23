import SwiftUI

/// The full language name disambiguates languages sharing a flag. Keep the
/// current choice near the top even when it isn't in the common set.
struct EdgeLanguagePicker: View {
    static let rowHeight: CGFloat = 32
    static let maxRows = 6
    static let fieldBand: CGFloat = 52
    static var height: CGFloat { fieldBand + CGFloat(maxRows) * rowHeight }
    let selected: AppLanguage?
    let leading: IslandLanguageOption
    let choose: (AppLanguage?) -> Void

    @State private var query = ""
    @State private var focused = false
    @State private var highlighted: Int?
    @Environment(\.islandHoverNavigation) private var navigation

    static func choices(selected: AppLanguage?, leading: IslandLanguageOption, query: String) -> [IslandLanguageOption] {
        var languages = AppLanguage.all
        if let selected, !languages.contains(where: { $0.code == selected.code }) { languages.append(selected) }
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !filter.isEmpty {
            var results = IslandLanguageControl.filteredOptions(query: filter, languages: languages, leading: leading)
            if let exact = results.firstIndex(where: { $0.id.caseInsensitiveCompare(filter) == .orderedSame }) {
                let match = results.remove(at: exact)
                results.insert(match, at: 0)
            }
            return results
        }
        languages.sort { $0.englishName.localizedStandardCompare($1.englishName) == .orderedAscending }
        if let index = languages.firstIndex(where: { $0.code == selected?.code }) {
            let current = languages.remove(at: index)
            languages.insert(current, at: 0)
        }
        return IslandLanguageControl.options(languages: languages, leading: leading)
    }

    private var options: [IslandLanguageOption] {
        Self.choices(selected: selected, leading: leading, query: query)
    }

    var body: some View {
        let options = self.options
        VStack(spacing: 6) {
            IslandHoverSearchField(text: $query, onFocusChange: { focused = $0 }, onCommand: handle,
                                   takeFocusRequest: { true }, placeholder: "Search languages")
                .switchLayoutOnTyping()
                .frame(height: IslandHoverToolSearch.fieldHeight)
                .modifier(IslandToolSearchSurface(focused: focused))
                .padding(.horizontal, 2)
            if options.isEmpty {
                Text("No matching languages")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                                row(option, at: index)
                                    .id(option.id)
                            }
                        }
                    }
                    .onChange(of: highlighted) { _, value in
                        if let value, options.indices.contains(value) {
                            reader.scrollTo(options[value].id)
                        }
                    }
                    .onChange(of: query) { _, _ in
                        if let first = options.first { reader.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onChange(of: query) { _, text in
            highlighted = text.isEmpty ? nil : 0
        }
    }

    private func row(_ option: IslandLanguageOption, at index: Int) -> some View {
        let current = selected?.code == option.language?.code
        let auto = leading.id == IslandLanguageControl.autoOptionID
        let title = option.language?.englishName ?? (auto ? "Detect automatically" : "Off · Keep original language")
        return Button { choose(option.language) } label: {
            HStack(spacing: 8) {
                Group {
                    if option.language != nil {
                        Text(option.flag).font(.system(size: 16))
                    } else {
                        Image(systemName: auto ? "waveform" : "character.bubble")
                            .font(.system(size: 13))
                    }
                }
                .frame(width: 22)
                .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 12, weight: current ? .semibold : .medium))
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let language = option.language, language.displayName != language.englishName {
                    Text(language.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                }
                if current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(highlighted == index ? 0.15 : current ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .modifier(EdgeButton(radius: 8))
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func handle(_ command: IslandHoverSearchCommand) {
        let items = options
        switch command {
        case .previous, .next:
            guard !items.isEmpty else { return }
            if let highlighted {
                self.highlighted = IslandHoverToolSearch.nextSelection(current: highlighted,
                    direction: command == .next ? 1 : -1, count: items.count)
            } else {
                highlighted = command == .next ? 0 : items.count - 1
            }
        case .activate:
            guard let highlighted, items.indices.contains(highlighted) else { return }
            choose(items[highlighted].language)
        case .cancel:
            if query.isEmpty { navigation?.bridge.dismissals.send(()) }
            else { query = "" }
        }
    }
}
