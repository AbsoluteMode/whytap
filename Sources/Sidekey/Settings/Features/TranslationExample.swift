import SwiftUI

/// These are fixed examples, never a request to a translation service.
/// If either language has no example, show the real controls on their own.
struct TranslationExample: Equatable {
    private static let phrases = [
        "en": ["See you tomorrow!", "Can we meet on Friday?"],
        "ru": ["До завтра!", "Можем встретиться в пятницу?"],
        "es": ["¡Hasta mañana!", "¿Podemos vernos el viernes?"],
        "fr": ["À demain !", "On peut se voir vendredi ?"],
        "de": ["Bis morgen!", "Können wir uns am Freitag treffen?"],
        "pt": ["Até amanhã!", "Podemos nos encontrar na sexta-feira?"],
        "it": ["A domani!", "Possiamo vederci venerdì?"],
        "uk": ["До завтра!", "Можемо зустрітися в п’ятницю?"]
    ]

    let source: String
    let target: String
    let lines: [String]
    let translations: [String]

    init?(source: String = "auto", target: String) {
        let original = source == "auto" ? (target == "en" ? "ru" : "en") : source
        guard original != target, let lines = Self.phrases[original], let translations = Self.phrases[target],
              let from = AppLanguage.find(code: original), let to = AppLanguage.find(code: target) else { return nil }
        self.source = from.englishName
        self.target = to.englishName
        self.lines = lines
        self.translations = translations
    }
}

struct TranslationPractice: View {
    let sample: TranslationExample
    let captions: Bool
    var showOriginal = true
    @State private var next = false

    var body: some View {
        let index = next ? 1 : 0
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(captions ? "Sample call" : "Example")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if captions {
                    MacButton(title: next ? "First line" : "Next line", style: .ghost) { next.toggle() }
                } else {
                    MacSegmented(items: [.init(value: false, label: "Goodbye"),
                                         .init(value: true, label: "Invitation")], selection: $next)
                        .frame(width: 204)
                        .accessibilityLabel("Translation example")
                }
            }
            if captions {
                VStack(alignment: .leading, spacing: 6) {
                    if showOriginal {
                        Text(sample.lines[index]).font(.system(size: 14)).foregroundStyle(.white.opacity(0.82))
                    }
                    Text(sample.translations[index]).font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                .background(LinearGradient(colors: [Color(hexCSS: "#142743"), Color(hexCSS: "#304D7B")],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: MacSettingsTheme.radiusCard))
            } else {
                MacCard {
                    HStack(spacing: 20) {
                        phrase(sample.source, sample.lines[index], tint: MacSettingsTheme.text)
                        Image(systemName: "arrow.right").foregroundStyle(MacSettingsTheme.text2).accessibilityHidden(true)
                        phrase(sample.target, sample.translations[index], tint: MacSettingsTheme.accent)
                    }.padding(16)
                }
            }
        }
    }

    private func phrase(_ language: String, _ text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(language).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
            Text(text).font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
