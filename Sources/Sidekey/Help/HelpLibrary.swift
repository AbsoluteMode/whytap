import Foundation

/// Help only navigates. Its links never invoke a tool, change a shortcut or
/// start a capture, even when the matching tool has an assigned shortcut.
enum HelpDestination: Equatable {
    case tab(SettingsWindowTab)
    case feature(AppFeature)
    case tool(HoverTool)

    var label: String {
        switch self {
        case .tab(let tab): return tab.title
        case .feature(.hover): return "Tool settings"
        case .feature(let feature): return FeatureCatalog.info(for: feature).name + " settings"
        case .tool: return "Open settings"
        }
    }

    @MainActor
    func open(in settings: SettingsWindowController) {
        switch self {
        case .tab(let tab): settings.show(tab: tab)
        case .feature(let feature):
            settings.show(tab: .features)
            settings.selection.open(feature)
        case .tool(let tool):
            settings.show(tab: .features)
            settings.selection.focus(tool)
        }
    }
}

enum HelpTopic: String, CaseIterable, Identifiable {
    case quick = "Quick help"
    case shortcuts = "All shortcuts"
    case dictation = "Dictation"
    case meetings = "Meetings"
    case history = "History"
    case screenshots = "Screenshots"
    case typing = "Typing"
    case agent = "Agent"
    case google = "Google search"
    case tools = "Tools"
    case access = "Approvals"
    case settings = "Settings"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .quick: return "questionmark.circle"
        case .shortcuts: return "keyboard"
        case .dictation: return AppFeature.drop.symbol
        case .meetings: return AppFeature.meetings.symbol
        case .history: return AppFeature.history.symbol
        case .screenshots: return AppFeature.screenshots.symbol
        case .typing: return AppFeature.layoutSwitch.symbol
        case .agent: return AppFeature.agent.symbol
        case .google: return AppFeature.googleSearch.symbol
        case .tools: return AppFeature.hover.symbol
        case .access: return "lock.shield"
        case .settings: return "gearshape"
        }
    }

    static func forTool(_ tool: HoverTool) -> HelpTopic {
        switch tool {
        case .dropMode, .inputLang, .outputLang, .vocab, .filler: return .dictation
        case .notes, .meetingRecord: return .meetings
        case .screenshot: return .screenshots
        case .clipboard: return .history
        case .layoutSwitch: return .typing
        case .caseVault: return .access
        case .help, .settings, .hotkeys: return .settings
        default: return .tools
        }
    }

    var keywords: String {
        switch self {
        case .dictation: return "drop dictate voice диктовка диктовки диктовку диктовать голос голосом текст"
        case .meetings: return "meeting notes record call запись записать встреча встречи встречу звонок созвон"
        case .history: return "clipboard буфер обмена история истории историю"
        case .screenshots: return "shot screenshot скрин скриншот снимок экрана"
        case .typing: return "keyboard layout typing corrections раскладка раскладку раскладки опечатки"
        case .agent: return "ask assistant агент агента помощник"
        case .google: return "гугл поиск искать"
        case .tools: return "tools tool инструменты инструмент"
        case .access: return "approval permission prompt подтвердить разрешить отказать доступ"
        case .settings: return "settings help настройки настройка помощь справка"
        case .quick, .shortcuts: return ""
        }
    }
}

extension HelpHotkeyRowSpec {
    private static let toolsByTitle = Dictionary(HoverTool.allCases.map {
        ("Tool — " + HoverToolRegistry.info(for: $0).title, $0)
    }, uniquingKeysWith: { first, _ in first })

    var tool: HoverTool? { Self.toolsByTitle[id] }

    var displayTitle: String {
        if let arrowAction { return "Shot — " + arrowAction.title }
        switch id {
        case "Drop — voice": return "Dictate text"
        case "Meeting record": return "Record a meeting"
        case "Meeting from a file": return "Transcribe a file"
        case "Agent — text": return "Type a request"
        case "Agent — voice": return "Speak to the Agent"
        case "Google — text": return "Type a Google search"
        case "Google — voice": return "Search Google by voice"
        case "Close": return "Close the Agent answer"
        case "History — left": return "Previous History tab"
        case "History — right": return "Next History tab"
        case "History — next entry": return "Preview an older entry"
        case "History — previous entry": return "Preview a newer entry"
        case "History — select": return "Select a History entry"
        case "History — paste": return "Paste from History"
        default: return title
        }
    }

    /// The existing catalog uses its stable titles as IDs. Keep the full
    /// original row (including user-defined keys) for every presentation.
    var topic: HelpTopic {
        if let tool { return HelpTopic.forTool(tool) }
        switch title.components(separatedBy: " — ").first {
        case "Drop", "Edit", "Adaptive Dictation": return .dictation
        case "Meeting record", "Meeting from a file": return .meetings
        case "History": return .history
        case "Screenshot": return .screenshots
        case "Switch", "Type Helper": return .typing
        case "Agent", "Agent close", "Close", "Useful Links": return .agent
        case "Google": return .google
        case "Case", "Connection": return .access
        case "Help", "Find a setting", "Search Help", "Close Help": return .settings
        default: return .tools
        }
    }
}

struct HelpAnswer: Identifiable {
    var id: String { title }
    let topic: HelpTopic
    let title: String
    let detail: String
    let destination: HelpDestination
    let keywords: String
    var quick = false

    /// An unbound tool is still discoverable. Only settings routes are offered.
    static func tool(_ tool: HoverTool) -> HelpAnswer? {
        guard !tool.isComingSoon else { return nil }
        let destination: HelpDestination
        switch tool {
        case .quit, .help: return nil
        case .settings: destination = .tab(.features)
        case .hotkeys: destination = .tab(.hotkeys)
        case .caseVault: destination = .feature(.caseVault)
        default: destination = .tool(tool)
        }
        let info = HoverToolRegistry.info(for: tool)
        return HelpAnswer(topic: .tools, title: info.title, detail: info.description,
                          destination: destination, keywords: "")
    }

    static let all: [HelpAnswer] = [
        HelpAnswer(topic: .history, title: "Where did my dictation go?",
                   detail: "Open History and choose Drop. If your text is there, click it to copy, then paste it back into your app.",
                   destination: .feature(.history),
                   keywords: "missing lost paste not inserted не вставляется вставился вставилось вставилась пропал пропала текст диктовка найти вернуть", quick: true),
        HelpAnswer(topic: .dictation, title: "Dictation won’t start",
                   detail: "In Drop, check Keyboard control, Microphone and the speech model. Dictate a sentence in the “Try it here” field.",
                   destination: .feature(.drop),
                   keywords: "not working doesn't work mic microphone audio permission permissions keyboard control enable setup не работает запускается слышит микрофон звук модель начать включить настроить", quick: true),
        HelpAnswer(topic: .settings, title: "A shortcut does nothing",
                   detail: "Try the shortcut outside a password field. If another app uses the same keys, choose a different combination.",
                   destination: .tab(.hotkeys),
                   keywords: "change edit shortcuts hotkeys conflict not working doesn't work не работает горячие клавиши сочетание изменить назначить поменять переназначить хоткей хоткеи", quick: true),
        HelpAnswer(topic: .meetings, title: "Where are my meeting notes?",
                   detail: "Open the meeting list and choose a recording to read its notes or transcript.",
                   destination: .tab(.notes),
                   keywords: "recording recordings transcripts past найти записи протокол заметки расшифровка"),
        HelpAnswer(topic: .meetings, title: "Only my voice is in the recording",
                   detail: "In System Settings → Privacy & Security → Screen & System Audio Recording, allow Whytap to record system audio. Try a new recording.",
                   destination: .tab(.permissions),
                   keywords: "no sound permission missing speakers system audio не слышно собеседника записался только мой голос нет звука доступ разрешения"),
        HelpAnswer(topic: .dictation, title: "How do I correct the last sentence?",
                   detail: "Enable Edit in Drop. Dictate again within 10 seconds, e.g. “Change Friday to Monday.” Both takes go to the edit model, even in Fast.",
                   destination: .feature(.drop),
                   keywords: "edit revise replace change исправить правка редактировать заменить слово"),
        HelpAnswer(topic: .dictation, title: "How do I translate while dictating?",
                   detail: "Select Smart in Drop and choose an output language. For example, speak Russian and choose English for the text. Smart needs a text model.",
                   destination: .feature(.drop),
                   keywords: "translate translation language перевод перевести язык диктовки"),
        HelpAnswer(topic: .screenshots, title: "How do I take a screenshot?",
                   detail: "Open Shot from the tools, then drag to select an area. Use Copy to put it on the clipboard or Download to save a PNG.",
                   destination: .feature(.screenshots),
                   keywords: "shot capture area save image сделать снять скрин скриншот сохранить область"),
        HelpAnswer(topic: .screenshots, title: "How do I copy text from a screenshot?",
                   detail: "Open Shot, select the area containing the text and choose Copy text. Check names and numbers before using the result.",
                   destination: .feature(.screenshots),
                   keywords: "ocr recognize extract скопировать копировать распознать текст с картинки изображения"),
        HelpAnswer(topic: .screenshots, title: "How do I reassign the arrow keys?",
                   detail: "In Shot, click an arrow in the toolbar and choose an action. The change saves immediately. Shot takes priority over the Agent while editing.",
                   destination: .feature(.screenshots),
                   keywords: "editor keyboard change remap arrows стрелки переназначить изменить действие"),
        HelpAnswer(topic: .history, title: "How do I paste several items at once?",
                   detail: "In History, hold Command and click each entry in the order you want. Press Return to paste the selection into the app you were using.",
                   destination: .feature(.history),
                   keywords: "clipboard multiple select mark вставить несколько сразу выделить буфер"),
        HelpAnswer(topic: .typing, title: "How do I fix a word typed in the wrong layout?",
                   detail: "Use the last-word shortcut to retype the word in the other layout. Check your keyboard languages if the word stays the same.",
                   destination: .feature(.layoutSwitch),
                   keywords: "switch type helper language заменить переключить исправить поменять слово язык"),
        HelpAnswer(topic: .agent, title: "How do I start using the Agent?",
                   detail: "Open Agent settings to connect and enable it. Then use your text shortcut to type a request or your voice shortcut to speak.",
                   destination: .feature(.agent),
                   keywords: "setup connect ask voice настроить включить подключить голос"),
        HelpAnswer(topic: .google, title: "How do I search by voice?",
                   detail: "Enable Google search, check its speech model and use the voice shortcut. Results open in your browser.",
                   destination: .feature(.googleSearch),
                   keywords: "voice web интернет голос голосом"),
        HelpAnswer(topic: .tools, title: "Where can I find an unpinned tool?",
                   detail: "Open tool search and type the tool’s name. To keep it visible, add it to the tools you see on hover.",
                   destination: .feature(.hover),
                   keywords: "hover edge missing find move тулбар найти панель край пропал инструмент"),
        HelpAnswer(topic: .tools, title: "How do I give a tool a shortcut?",
                   detail: "Find the tool in shortcut settings and record a combination. A tool can have a shortcut even when it isn’t pinned.",
                   destination: .tab(.hotkeys),
                   keywords: "assign hotkey pin edge unassigned добавить назначить сочетание хоткей закрепить"),
        HelpAnswer(topic: .access, title: "Does connecting an app give it my keys?",
                   detail: "App connections and Case key access are separate. Check the app and project on the request before deciding. A deletion request permanently removes the listed items.",
                   destination: .feature(.caseVault),
                   keywords: "case security access keys connection delete подключение ключи удаление"),
        HelpAnswer(topic: .settings, title: "Where do I choose a model or add a key?",
                   detail: "Add a provider key, then choose a speech model for dictation or a text model for Smart. On Apple silicon you can also download a speech model for offline dictation.",
                   destination: .tab(.apiAndModels),
                   keywords: "api provider models keys local on device offline провайдер ключ модели скачать локально офлайн")
    ]
}

struct HelpSection: Identifiable {
    let title: String
    let rows: [HelpHotkeyRowSpec]
    var id: String { title }
}

struct HelpResults {
    let sections: [HelpSection]
    let answers: [HelpAnswer]
    let tools: [HelpAnswer]
    let answersFirst: Bool
    var count: Int { sections.reduce(answers.count + tools.count) { $0 + $1.rows.count } }

    init(rows: [HelpHotkeyRowSpec], topic: HelpTopic, query: String) {
        let search = HelpSearch(query)
        if !search.isEmpty {
            let matches = search.shortcuts(in: rows)
            sections = matches.rows.isEmpty ? [] : [HelpSection(title: "Shortcuts", rows: matches.rows)]
            answers = search.answers(in: HelpAnswer.all)
            answersFirst = !matches.hasDirectMatch
            tools = search.toolMatches.compactMap(HelpAnswer.tool)
        } else if topic == .quick {
            let quick = ["Drop — voice", "Meeting record", "Agent — voice"]
            let matches = quick.compactMap { id in rows.first { $0.id == id } }
            sections = [HelpSection(title: "Everyday shortcuts", rows: matches)]
            answers = HelpAnswer.all.filter(\.quick)
            answersFirst = false
            tools = []
        } else {
            let grouped = Dictionary(grouping: rows, by: \.topic)
            sections = HelpTopic.allCases.compactMap { group in
                guard topic == .shortcuts || topic == group, let rows = grouped[group] else { return nil }
                return HelpSection(title: topic == .shortcuts ? group.rawValue : "Shortcuts", rows: rows)
            }
            answers = HelpAnswer.all.filter { $0.topic == topic }
            answersFirst = topic == .screenshots || topic == .tools
            tools = topic == .tools ? HoverTool.allCases.compactMap(HelpAnswer.tool) : []
        }
    }
}
