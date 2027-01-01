import SwiftUI

/// Text translation and dictation output have different routes. Only
/// switching the segment changes the page. Neither route changes on visit.
@MainActor
struct TranslationSettings: View {
    let context: FeatureScreenContext
    @State private var language: AppLanguage?
    @State private var translation: TranslationSettingsModels?
    private var selection: SettingsWindowSelection { context.selection }
    private var page: SettingsPage { selection.detail ?? .feature(.translateSubtitles) }

    var body: some View {
        let checks = FeatureNeedsGroup(page: page, context: context)
        let actions = IslandToolActions.translation(open: context.environment.openTranslation)
        FeatureScreenScaffold {
            FeatureScreenHeader(page: page, selection: selection)
            if page != .subtitles {
                MacSegmented(items: [.init(value: false, label: "Text"),
                                     .init(value: true, label: "Output Language")],
                             selection: Binding(get: { page == .outputLanguage }, set: {
                                 selection.detail = $0 ? .outputLanguage : nil
                             }))
                    .frame(width: 286)
                    .accessibilityLabel("Translate")
            }
            FeatureEdgeAccess(page, context: context)
            checks
            switch page {
            case .outputLanguage:
                output
                checks.configuredModels
            case .subtitles:
                checks.configuredModels
                if let translation { SubtitleLanguageSettings(model: translation.subtitles) }
                if page.problems(in: context.snapshot).isEmpty {
                    IslandToolActions(rows: [actions.rows[1]])
                }
                SettingsSection(title: "How to hear the call") {
                    Text("Play the call or video on this Mac. When macOS asks, allow system audio recording. Subtitles use the sound from your Mac’s apps.")
                        .font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
            default:
                checks.configuredModels
                if let translation { TextLanguageSettings(model: translation.text) }
                if page.problems(in: context.snapshot).isEmpty {
                    IslandToolActions(rows: [actions.rows[0]])
                }
                SettingsSection(title: "How to translate a selection") {
                    Text("Copy the selected text. Open Translate from Edge or with its shortcut, then paste the text and choose a language.")
                        .font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
                MacCard {
                    SettingsLink(title: "Translate live audio", symbol: "captions.bubble",
                                 detail: "Subtitles for calls and videos") {
                        selection.follow(.subtitles)
                    }
                }
            }
        }
        .onAppear {
            readLanguage()
            if page != .outputLanguage { translation = context.environment.translationModels() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in readLanguage() }
    }

    private func readLanguage() {
        let saved = context.environment.targetLanguage()
        if language != saved { language = saved }
    }

    private var output: some View {
        let smart = context.snapshot.dropMode == .smart
        return MacCard {
            if !smart {
                MacRow(title: "Use Smart to translate dictation", subtitle: DropFeatureView.writesInSubtitle(mode: .fast)) {
                    MacButton(title: "Switch to Smart") { context.environment.setDropMode(.smart) }
                }
                MacRowSeparator()
            }
            MacRow(title: "Write dictation in",
                   subtitle: smart ? DropFeatureView.writesInSubtitle(mode: .smart) : nil) {
                MacPopup(
                    items: [.init(value: "", label: DropFeatureView.writesInOff)]
                        + AppLanguage.all.map { .init(value: $0.code, label: $0.displayName) },
                    selection: Binding(get: { language?.code ?? "" }, set: { code in
                        let chosen = AppLanguage.all.first { $0.code == code }
                        language = chosen
                        context.environment.setTargetLanguage(chosen)
                    })
                )
                .disabled(!smart)
                .opacity(smart ? 1 : 0.45)
                .accessibilityLabel("Output Language")
            }
        }
    }
}

/// Reuse the live editors, including their persistence. Just displaying
/// language options must not translate anything or start system audio.
struct TranslationSettingsModels {
    let text: TextTranslationModel
    let subtitles: LiveSubtitleModel

    static let languages: [MacPopup<String>.Item] = AppLanguage.all.sorted {
        $0.englishName < $1.englishName
    }.map { .init(value: $0.code, label: $0.displayName) }
}

@MainActor
private struct TextLanguageSettings: View {
    @ObservedObject var model: TextTranslationModel

    var body: some View {
        let busy = model.isTranslating || !model.input.isEmpty || !model.result.isEmpty
        if let sample = TranslationExample(target: model.target.code) {
            TranslationPractice(sample: sample, captions: false)
        }
        MacCard {
            MacRow(title: "Translate into", subtitle: busy ? "Change the language in your open translation." : nil) {
                MacPopup(items: TranslationSettingsModels.languages,
                         selection: Binding(get: { model.target.code }, set: {
                             if !busy { model.choose($0) }
                         }), showsFeedback: true)
                    .disabled(busy).opacity(busy ? 0.45 : 1)
                    .accessibilityLabel("Translate text into")
            }
        }
    }
}

@MainActor
private struct SubtitleLanguageSettings: View {
    @ObservedObject var model: LiveSubtitleModel

    var body: some View {
        let active = model.phase.isRunning
        if !active, let sample = TranslationExample(source: model.sourceCode, target: model.targetCode) {
            TranslationPractice(sample: sample, captions: true, showOriginal: model.showsOriginal)
        }
        MacCard {
            MacRow(title: "Spoken language", subtitle: active ? "Stop subtitles before changing languages." : nil) {
                MacPopup(items: [.init(value: "auto", label: "Auto-detect")] + TranslationSettingsModels.languages,
                         selection: $model.sourceCode, showsFeedback: true)
                    .disabled(active).opacity(active ? 0.45 : 1).accessibilityLabel("Spoken language")
            }
            MacRowSeparator()
            MacRow(title: "Translate into") {
                MacPopup(items: TranslationSettingsModels.languages, selection: $model.targetCode, showsFeedback: true)
                    .disabled(active).opacity(active ? 0.45 : 1).accessibilityLabel("Translate subtitles into")
            }
            MacRowSeparator()
            MacRow(title: "Show original text") {
                MacSwitch(isOn: $model.showsOriginal, size: .compact, label: "Show original text")
            }
        }
    }
}
