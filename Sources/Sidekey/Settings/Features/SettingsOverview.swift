import SwiftUI

// WHY: .project-docs/decisions/2026-12-28-settings-overview.md
// Keep the serialized feature ids stable. One catalog feature can have more
// than one way in, with different prerequisites and Edge commands.
enum SettingsPage: Hashable {
    case feature(AppFeature)
    case outputLanguage, subtitles, words, edgeShortcuts, help
    case tab(SettingsWindowTab), models(APIAndModelsSection), integration(IntegrationSection)

    var feature: AppFeature? {
        switch self {
        case .feature(let feature): return feature
        case .outputLanguage, .subtitles: return .translateSubtitles
        case .words: return .drop
        case .edgeShortcuts: return .hover
        case .help, .tab, .models, .integration: return nil
        }
    }

    var title: String {
        switch self {
        case .feature(let item):
            switch item {
            case .drop: return "Dictate text"
            case .agent: return "Ask Whytap"
            case .meetings: return "Meeting notes"
            case .googleSearch: return "Search Google"
            case .layoutSwitch: return "Typing corrections"
            case .translateSubtitles: return "Translate"
            case .screenshots: return "Screenshots"
            case .history: return "Clipboard history"
            case .display: return "Brightness"
            case .todo: return "To Do"
            case .calendar: return "Calendar"
            case .caseVault: return "Case"
            case .hover: return "Edge tools"
            case .notify: return "Notifications"
            case .monitor: return "Dashboards"
            }
        case .outputLanguage: return "Output Language"
        case .subtitles: return "Live subtitles"
        case .words: return "Vocabulary & filler words"
        case .edgeShortcuts: return "Edge shortcuts"
        case .help: return "Help"
        case .tab(let tab): return tab.title
        case .models(let section): return section.rawValue
        case .integration(let section): return section.searchTitle
        }
    }

    var symbol: String {
        switch self {
        case .subtitles: return "captions.bubble"
        case .outputLanguage: return "character.textbox"
        case .words: return "book"
        case .edgeShortcuts: return "square.grid.2x2"
        case .help: return "questionmark.circle"
        case .tab(let tab): return tab.fallbackSystemImageName
        case .models: return "key.horizontal"
        case .integration(let section): return section.symbol
        case .feature(.hover): return "rectangle.rightthird.inset.filled"
        case .feature(let item): return item.symbol
        }
    }

    var detail: String? {
        switch self {
        case .feature(.translateSubtitles): return "Text & Output Language"
        case .feature(.caseVault): return "Keys for connected tools"
        default: return nil
        }
    }

    var tools: [HoverTool] {
        switch self {
        case .feature(.drop): return [.dropMode, .inputLang]
        case .feature(.meetings): return [.notes, .meetingRecord]
        case .feature(.layoutSwitch): return [.layoutSwitch]
        case .feature(let feature): return feature.islandTool.map { [$0] } ?? []
        case .words: return [.vocab, .filler]
        case .outputLanguage: return [.outputLang]
        case .subtitles: return [.subtitles]
        default: return []
        }
    }

    /// Navigation is deliberately distinct from running the corresponding tool.
    static func destination(for tool: HoverTool) -> SettingsPage? {
        switch tool {
        case .hotkeys: return .tab(.hotkeys)
        case .settings: return .tab(.other)
        case .help: return .help
        case .quit: return nil
        default: return (OverviewSection.pages + [.words, .outputLanguage]).first { $0.tools.contains(tool) }
        }
    }

    private var aliases: String {
        switch self {
        case .feature(.drop): return "drop voice dictation fast smart edit auto stop speech диктовка голос распознавание"
        case .feature(.agent): return "agent computer use chat answer shortcuts помощник агент ответы"
        case .feature(.googleSearch): return "voice search web гугл поиск"
        case .feature(.meetings): return "recording shortcut transcript summary call протокол запись встреча встречи"
        case .feature(.translateSubtitles): return "translate text перевод переводчик"
        case .outputLanguage: return "dictation smart translation output lang язык перевода вывода диктовки"
        case .subtitles: return "captions audio translate субтитры"
        case .feature(.calendar): return "events schedule calendars календарь"
        case .feature(.todo): return "tasks to-do checklist задачи"
        case .feature(.screenshots): return "shot screen capture scroll ocr скриншот"
        case .feature(.history): return "copy paste clipboard вставить история буфер обмена"
        case .feature(.display): return "display extra hdr яркость монитор"
        case .feature(.layoutSwitch): return "type helper layout switch punctuation typos languages shortcuts word exceptions исключения автозамена раскладка ошибки опечатки"
        case .feature(.caseVault): return "vault secrets keys case protect ключи секреты"
        case .feature(.notify): return "notify sound alert mute silence звуки звук уведомления"
        case .feature(.monitor): return "dash monitor metrics server метрики дашборд"
        case .feature(.hover): return "hover display position move drag edge light dim панель край положение"
        case .edgeShortcuts: return "show in edge toolbox pin reorder tools порядок скрыть закрепить"
        case .words: return "vocab filler words dictionary adaptive dictation replace saved replacements замены словарь паразиты замена адаптивная"
        case .tab(.hotkeys): return "hotkeys keyboard сочетания клавиши хоткеи"
        case .tab(.other): return "screen screenshot protection privacy sharing защита общие"
        case .tab(.apiAndModels): return "provider download local on device models by feature advanced модели провайдеры"
        case .tab(.permissions): return "accessibility screen recording keyboard microphone input monitoring system audio access доступ микрофон разрешения"
        case .tab(.backup): return "backup sync restore резервная копия"
        case .tab(.integrations): return "connected apps integrations подключения интеграции"
        case .integration(let section): return section.aliases
        case .tab(.notes): return "past meetings transcripts записи встреч"
        case .models(.keys): return "provider api servers add key ключи"
        case .models(.costs): return "usage billing spend расходы"
        case .models(.hints): return "choosing a provider help"
        case .help: return "troubleshooting ask support help center помощь справка вопрос"
        default: return ""
        }
    }

    static let searchable = OverviewSection.pages + [
        .outputLanguage, .words, .edgeShortcuts, .tab(.notes),
        .tab(.hotkeys), .tab(.other), .tab(.permissions), .tab(.apiAndModels),
        .models(.keys), .models(.hints), .models(.costs), .tab(.integrations), .tab(.backup), .help
    ] + IntegrationSection.available.map(SettingsPage.integration)

    static func results(_ text: String) -> [Self] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let matches = searchable.filter { page in
            let haystack = [page.title, page.aliases, page.detail ?? ""].joined(separator: " ")
            return words.allSatisfy { haystack.localizedStandardContains($0) }
        }
        return matches.sorted { first, second in
            first.title.localizedStandardContains(text) && !second.title.localizedStandardContains(text)
        }
    }
}

enum OverviewSection: String, CaseIterable {
    case voice = "Voice Control"
    case planning = "Meetings & Planning"
    case mac = "Mac Tools"
    case workspace = "Workspace"

    var items: [SettingsPage] {
        switch self {
        case .voice: return [.feature(.drop), .feature(.translateSubtitles), .feature(.agent), .feature(.googleSearch)]
        case .planning: return [.feature(.meetings), .subtitles, .feature(.calendar), .feature(.todo)]
        case .mac: return [.feature(.layoutSwitch), .feature(.history), .feature(.screenshots), .feature(.display)]
        case .workspace: return [.feature(.caseVault), .feature(.notify), .feature(.monitor), .feature(.hover)]
        }
    }

    static var pages: [SettingsPage] { allCases.flatMap(\.items) }

    var tint: Color {
        switch self {
        case .voice: return MacSettingsTheme.accent
        case .planning: return MacSettingsTheme.orange
        case .mac: return MacSettingsTheme.green
        case .workspace: return Color(nsColor: .systemIndigo)
        }
    }
}

struct SettingsOverview: View {
    let snapshot: FeatureSetupSnapshot
    let configuration: HotkeyConfiguration
    let open: (SettingsPage) -> Void

    var body: some View {
        GeometryReader { size in
            let compact = size.size.height < 590
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 12 : 18) {
                    Text("Overview")
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .foregroundStyle(MacSettingsTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    Grid(horizontalSpacing: 20, verticalSpacing: compact ? 15 : 22) {
                        GridRow { section(.voice, compact); section(.planning, compact) }
                        GridRow { section(.mac, compact); section(.workspace, compact) }
                    }
                }
                .frame(maxWidth: SettingsFeaturesView.contentWidth, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.vertical, compact ? 14 : 22)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func section(_ group: OverviewSection, _ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            Text(group.rawValue)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(MacSettingsTheme.text)
                .padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
            MacCard {
                ForEach(group.items, id: \.self) { item in
                    if item != group.items.first { MacRowSeparator().padding(.leading, 32) }
                    FeatureListRow(page: item, snapshot: snapshot, shortcut: hint(for: item), tint: group.tint, compact: compact) {
                        open(item)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func hint(for page: SettingsPage) -> HotkeyShortcut? {
        guard let feature = page.feature, FeatureCatalog.isOn(feature, snapshot: snapshot) else { return nil }
        switch feature {
        case .drop: return configuration.dropVoiceShortcut
        case .agent: return configuration.agentTextShortcut
        case .meetings: return configuration.meetingRecordShortcut
        case .googleSearch: return configuration.googleSearchTextShortcut
        default: return nil
        }
    }
}

struct FeatureListRow: View {
    let page: SettingsPage
    let snapshot: FeatureSetupSnapshot
    let shortcut: HotkeyShortcut?
    let tint: Color
    let compact: Bool
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let issue = page.overviewIssue(in: snapshot)
        Button(action: action) {
            HStack(spacing: 10) {
                SettingsIconView(icon: page.settingsIcon, size: 22, fallback: page.symbol)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).font(.system(size: 14, weight: .medium))
                    if let detail = page.detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                .multilineTextAlignment(.leading)
                .layoutPriority(1)
                Spacer(minLength: 0)
                if let issue {
                    Text(issue)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(issue == "Set up" ? MacSettingsTheme.accent : MacSettingsTheme.red)
                } else if let shortcut {
                    ViewThatFits(in: .horizontal) {
                        HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .compact)
                            .fixedSize()
                        EmptyView()
                    }
                }
                Image(systemName: "chevron.forward")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text3).accessibilityHidden(true)
            }
            .foregroundStyle(MacSettingsTheme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, compact ? 3 : 5)
            .frame(maxWidth: .infinity, minHeight: compact ? 43 : 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focused, cornerRadius: 8))
        .focused($focused)
        .accessibilityLabel(page.title)
        .accessibilityValue(Self.accessibilityValue(page: page, issue: issue))
        .accessibilityHint("Open settings")
    }

    static func accessibilityValue(page: SettingsPage, issue: String?) -> String {
        let description: String?
        switch page {
        case .subtitles: description = "Show subtitles for a call or video."
        case .outputLanguage: description = "Choose the language for dictated text."
        case .feature(let feature): description = page.detail ?? FeatureCatalog.info(for: feature).line
        default: description = page.detail
        }
        return [issue, description].compactMap { $0 }.joined(separator: ". ")
    }
}
