import Combine
import Foundation

/// Persist language choices only, never the submitted text or subtitle content.
@MainActor
struct TranslationPreferences {
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func bind(text: TextTranslationModel, subtitles: LiveSubtitleModel) -> Set<AnyCancellable> {
        // The last chosen target is restored. "auto" of older builds is no
        // language: the first chip is chosen instead.
        // WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
        text.restore(languages: defaults.stringArray(forKey: key("textLanguages")) ?? [],
                     chosen: defaults.string(forKey: key("textTarget")),
                     previous: defaults.string(forKey: key("textPreviousTarget")))
        subtitles.targetCode = code("subtitleTarget", fallback: "ru")
        subtitles.sourceCode = code("source", fallback: "auto", allowsAuto: true)
        if let original = defaults.object(forKey: key("original")) as? Bool { subtitles.showsOriginal = original }
        return [
            text.$target.dropFirst().sink { defaults.set($0.code, forKey: key("textTarget")) },
            text.$previousCode.dropFirst().sink { defaults.set($0, forKey: key("textPreviousTarget")) },
            text.$languages.dropFirst().sink { defaults.set($0, forKey: key("textLanguages")) },
            subtitles.$targetCode.dropFirst().sink { defaults.set($0, forKey: key("subtitleTarget")) },
            subtitles.$sourceCode.dropFirst().sink { defaults.set($0, forKey: key("source")) },
            subtitles.$showsOriginal.dropFirst().sink { defaults.set($0, forKey: key("original")) }
        ]
    }

    private func code(_ suffix: String, fallback: String, allowsAuto: Bool = false) -> String {
        guard let value = defaults.string(forKey: key(suffix)),
              (allowsAuto && value == "auto") || AppLanguage.all.contains(where: { $0.code == value }) else { return fallback }
        return value
    }
    private func key(_ suffix: String) -> String { "sidekey.translation." + suffix }
}
