import SwiftUI

/// Editing uses Edge's existing models and notifications. The example uses
/// the same local filter as dictation and never starts a recording.
@MainActor
struct DictationWordsSettings: View {
    @StateObject private var vocabulary: IslandVocabularyViewModel
    @StateObject private var filler: IslandFillerViewModel

    private let environment: FeaturesEnvironment

    init(environment: FeaturesEnvironment) {
        self.environment = environment
        _vocabulary = StateObject(wrappedValue: IslandVocabularyViewModel(vocabulary: environment.vocabulary))
        _filler = StateObject(wrappedValue: IslandFillerViewModel(store: environment.filler))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            AdaptiveWordsSettings(environment: environment)
            TermEditor(title: "Vocabulary", example: "Whytap", help: "Names, products and terms for speech recognition.",
                       text: $vocabulary.query, terms: vocabulary.visibleTerms, count: vocabulary.terms.count,
                       error: vocabulary.rejectionMessage,
                       add: { Task { await vocabulary.submitCurrentQuery() } },
                       remove: { term in Task { await vocabulary.removeTerm(term) } })
            let pauseOnly = Set(environment.filler.betweenPauses())
            TermEditor(title: "Filler words", example: "um", help: "Remove these words before inserting text.",
                       pauseOnly: pauseOnly,
                       text: $filler.query, terms: filler.visibleTerms, count: filler.terms.count,
                       error: filler.rejectionMessage, add: filler.submitCurrentQuery, remove: filler.removeTerm)
            let sample = Self.example(name: vocabulary.terms.last, filler: filler.terms.last,
                                      betweenPauses: filler.terms.last.map(pauseOnly.contains) ?? false)
            VStack(alignment: .leading, spacing: 0) {
                MacGroupTitle(title: "Example")
                MacCard {
                    HStack(spacing: 14) {
                        exampleColumn("You say", sample.spoken)
                        Image(systemName: "arrow.right").foregroundStyle(MacSettingsTheme.text3)
                        exampleColumn("Cleaned up", sample.result)
                    }
                    .padding(14)
                }
            }
            // Even the maximum number of rules leaves both editors near the top.
            SavedReplacements(store: environment.replacements)
        }
        .task { await vocabulary.loadIfNeeded() }
    }

    static func example(name: String?, filler: String?, betweenPauses: Bool = false) -> (spoken: String, result: String) {
        let extra = filler ?? "um"
        let spoken = "\(extra), I use \(name ?? "Whytap")."
        let words = DropWords(fillers: betweenPauses ? [] : [extra], betweenPauses: betweenPauses ? [extra] : [])
        var fired = DropWords.Fired()
        return (spoken, words.apply(spoken, fired: &fired))
    }

    private func exampleColumn(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
            Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(MacSettingsTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// WHY: .project-docs/decisions/2026-12-28-adaptive-dictation.md
@MainActor
struct AdaptiveWordsSettings: View {
    private let adaptive: AdaptiveDictation
    @State private var enabled: Bool

    init(environment: FeaturesEnvironment) {
        adaptive = environment.adaptive
        _enabled = State(initialValue: adaptive.isEnabled)
    }

    var body: some View {
        MacCard {
            MacRow(title: "Adaptive Dictation", subtitle: "Whytap checks repeated edits in the field you dictated into. "
                   + "It works on this Mac and asks before saving words, replacements or fillers.") {
                MacSwitch(isOn: Binding(get: { enabled }, set: {
                    enabled = $0
                    adaptive.setEnabled($0)
                }), size: .compact, label: "Adaptive Dictation")
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in reload() }
    }

    private func reload() {
        if enabled != adaptive.isEnabled { enabled = adaptive.isEnabled }
    }
}

struct SavedReplacements: View {
    let store: DropReplacementStore
    @State private var replacements: [DropReplacement]

    init(store: DropReplacementStore) {
        self.store = store
        _replacements = State(initialValue: store.replacements())
    }

    var body: some View {
        VStack(spacing: 0) {
            if !replacements.isEmpty {
                SettingsSection(title: "Saved replacements", detail: "\(replacements.count)") {
                    MacCard {
                        LazyVStack(spacing: 0) {
                            ForEach(replacements.reversed(), id: \.heard) { rule in
                                MacRow(title: "\(rule.heard) → \(rule.wanted)") {
                                    MacButton(title: "Remove") {
                                        store.remove(heard: rule.heard)
                                        reload()
                                    }
                                    .fixedSize()
                                    .accessibilityLabel("Stop replacing \(rule.heard) with \(rule.wanted)")
                                }
                                .padding(.vertical, 2)
                                .overlay(alignment: .top) {
                                    if rule != replacements.last { MacRowSeparator().offset(y: -2) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in reload() }
    }

    private func reload() {
        let rules = store.replacements()
        if rules != replacements { replacements = rules }
    }
}

private struct TermEditor: View {
    let title: String
    let example: String
    let help: String
    var pauseOnly: Set<String> = []
    @Binding var text: String
    let terms: [String]
    let count: Int
    let error: String?
    let add: () -> Void
    let remove: (String) -> Void
    @FocusState private var removeFocus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: title, trailing: count > 0 ? "\(count)" : nil)
            MacCard {
                HStack {
                    SettingsTextInput(placeholder: count == 0 ? "e.g. \(example)" : "Find or add a word",
                                      text: $text, submit: add)
                        .accessibilityLabel(title)
                    MacButton(title: "Add", isEnabled: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              action: add)
                        .accessibilityLabel("Add to \(title)")
                }
                .padding(12)
                if !terms.isEmpty {
                    MacRowSeparator()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 6) {
                        ForEach(terms, id: \.self) { term in
                            HStack(spacing: 4) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(term).lineLimit(1).truncationMode(.middle)
                                        .help(term).foregroundStyle(MacSettingsTheme.text)
                                    if pauseOnly.contains(term) {
                                        Text("Between pauses").font(.system(size: 11))
                                            .foregroundStyle(MacSettingsTheme.text2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Button { remove(term) } label: {
                                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                        .frame(width: 23, height: 23).foregroundStyle(MacSettingsTheme.text2)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(MacButtonInteractionStyle(focused: removeFocus == term))
                                .focused($removeFocus, equals: term)
                                .accessibilityLabel("Remove \(term)")
                                .help("Remove \(term)")
                            }
                            .font(.system(size: 13)).padding(.leading, 8).padding(.trailing, 3).padding(.vertical, 3)
                            .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(12)
                }
            }
            Text(error ?? (text.isEmpty && terms.count < count ? "Showing \(terms.count) of \(count). Type to find an entry." : help))
                .font(.system(size: 12)).foregroundStyle(error == nil ? MacSettingsTheme.text2 : MacSettingsTheme.red)
                .padding(.top, 5).padding(.leading, 3)
        }
    }
}

struct SettingsTextInput: View {
    let placeholder: String
    @Binding var text: String
    let submit: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain).focused($focused).onSubmit(submit)
            .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 34)
            .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? MacSettingsTheme.accent : hovered ? MacSettingsTheme.text3 : MacSettingsTheme.sep,
                                  lineWidth: focused ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
    }
}
