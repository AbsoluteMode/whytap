import SwiftUI

extension OnboardingGlobeSearch {
    /// Keep the match for Return and the arrow, but don't echo a complete
    /// language name below the field. Codes and country names still need a label.
    static func namesLanguage(_ language: AppLanguage, query: String) -> Bool {
        let text = fold(query)
        return text == fold(language.englishName) || text == fold(language.displayName)
    }
}

/// Typing and picking a country both aim the globe. The line below the
/// field offers completions, alternative languages and regional variants.
// WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
struct OnboardingLanguageStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = OnboardingGlobeMotion()
    @State private var query = ""
    /// Confirmation belongs to this visit. Back lets us choose again.
    @State private var confirmed = false
    /// The country the text points to, and the language when it named one.
    @State private var matched: OnboardingGlobeMatch?
    /// The country clicked on the globe.
    @State private var picked: Int?
    @State private var hovered: Int?
    /// The language under the pointer in a row of several.
    @State private var hoveredLanguage: String?
    /// The variant under the pointer ("en-GB"): the globe turns to it.
    @State private var hoveredVariant: String?
    @FocusState private var focused: Bool

    private static let mesh = OnboardingGlobeMesh.shared
    private static let fieldInset: CGFloat = 44

    /// `query` and `country` start the step typed or picked (offscreen renders).
    init(model: OnboardingJourneyModel, query: String = "", country: String? = nil) {
        self.model = model
        _matched = State(initialValue: OnboardingGlobeSearch.best(query))
        // Back to a chosen language: its country is lit again.
        let chosenCountry = OnboardingLanguageVariant.all.first { $0.tag == model.languageVariant }?.country
        let picked = country.flatMap(Self.mesh.index(of:))
            ?? (query.isEmpty ? chosenCountry.flatMap(Self.mesh.index(of:))
                ?? model.language.flatMap { OnboardingGlobeSearch.home(of: $0.code) } : nil)
        _picked = State(initialValue: picked)
        let fieldName = picked.flatMap { Self.singleLanguage(in: $0, supported: model.speechLanguages) }
        _query = State(initialValue: query.isEmpty ? fieldName?.englishName ?? "" : query)
    }

    private var active: Int? { picked ?? matched?.country }
    private var country: OnboardingGlobeCountry? { active.map { Self.mesh.countries[$0] } }
    private var supported: [AppLanguage] { model.speechLanguages }

    private static func languages(in index: Int, supported: [AppLanguage]) -> [AppLanguage] {
        mesh.countries[index].languages.compactMap { code in supported.first { $0.code == code } }
    }

    private static func singleLanguage(in index: Int, supported: [AppLanguage]) -> AppLanguage? {
        let options = languages(in: index, supported: supported)
        return options.count == 1 ? options.first : nil
    }

    /// The languages the line offers for the lit country.
    private var choices: [AppLanguage] {
        if let code = matched?.language, picked == nil {
            return supported.filter { $0.code == code }
        }
        return active.map { Self.languages(in: $0, supported: supported) } ?? []
    }

    /// The lit country's languages the speech route cannot take.
    private var unavailable: [AppLanguage] {
        if let code = matched?.language, picked == nil {
            return supported.contains { $0.code == code } ? [] : AppLanguage.find(code: code).map { [$0] } ?? []
        }
        guard let country, choices.isEmpty else { return [] }
        return country.languages.compactMap(AppLanguage.find(code:))
    }

    /// The lit language with variants (English, Portuguese, Spanish): the
    /// line names it and offers its variants, as the prototype does.
    private var variantLanguage: AppLanguage? {
        choices.first.flatMap { OnboardingLanguageVariant.variants(of: $0.code).isEmpty ? nil : $0 }
    }
    private var variants: [OnboardingLanguageVariant] {
        variantLanguage.map { OnboardingLanguageVariant.variants(of: $0.code) } ?? []
    }
    /// The variant Return takes: the one under the pointer, else the lit
    /// country's own.
    private var focusedVariant: OnboardingLanguageVariant? {
        guard let language = variantLanguage else { return nil }
        return variants.first { $0.tag == hoveredVariant }
            ?? OnboardingLanguageVariant.variant(of: language.code, in: picked == nil && matched?.language != nil ? nil : country?.code)
    }
    /// The country a variant under the pointer stands for.
    private var preview: Int? {
        hoveredVariant.flatMap { tag in variants.first { $0.tag == tag } }.flatMap { Self.mesh.index(of: $0.country) }
    }

    /// The language Return takes: the one under the pointer, else the first.
    private var preferred: AppLanguage? {
        choices.first { $0.code == hoveredLanguage } ?? choices.first
    }

    private var light: OnboardingGlobeLight {
        var siblings: [Int] = []
        if let code = matched?.language, picked == nil {
            siblings = Self.mesh.countries.indices.filter {
                $0 != active && Self.mesh.countries[$0].languages.first == code
            }
        }
        var lit = active
        if let preview, preview != active {
            // A variant under the pointer lights its country; the picked one stays softly lit.
            if let active { siblings.append(active) }
            lit = preview
        }
        return OnboardingGlobeLight(active: lit, siblings: siblings, hovered: hovered, confirmed: confirmed)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("What language do you speak?")
                .font(OnboardingTheme.serifItalic(31))
                .foregroundColor(OnboardingTheme.ink)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            ZStack(alignment: .bottom) {
                OnboardingGlobe(motion: motion, light: light, pick: pick, hover: { hovered = $0 })
                // The country under the pointer, a whisper under the globe.
                Text(hovered.flatMap { $0 == active ? nil : Self.mesh.countries[$0].name } ?? " ")
                    .font(OnboardingTheme.sans(11))
                    .foregroundColor(OnboardingTheme.faint)
                    .offset(y: 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(height: 152)
            field
                .padding(.horizontal, Self.fieldInset)
                .padding(.top, 6)
            line
                .frame(height: 52, alignment: .top)
                .padding(.horizontal, Self.fieldInset)
                .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            motion.aim(at: country)
            focused = true
        }
        .onChange(of: active) { _, _ in motion.aim(at: country) }
        .onChange(of: preview) { _, new in motion.aim(at: (new ?? active).map { Self.mesh.countries[$0] }) }
    }

    // MARK: The field

    private var placeholder: String {
        if let country, picked != nil { return "\(country.name) — or type another…" }
        return "Language or country"
    }

    // Only typing should clear the country. Filling the field from the
    // globe must preserve that country's regional variant.
    private var searchText: Binding<String> {
        Binding(get: { query }, set: { text in
            query = text
            confirmed = false
            picked = nil
            hoveredLanguage = nil
            hoveredVariant = nil
            matched = OnboardingGlobeSearch.best(text)
        })
    }

    private var canAutoDetect: Bool {
        active == nil && query.trimmingCharacters(in: .whitespaces).isEmpty && model.speechDetectsLanguage
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(OnboardingTheme.muted)
                .accessibilityHidden(true)
            TextField("", text: searchText, prompt: Text(placeholder).foregroundColor(OnboardingTheme.faint))
                .switchLayoutOnTyping()
                .textFieldStyle(.plain)
                .font(OnboardingTheme.sans(14))
                .foregroundColor(OnboardingTheme.ink)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("Language or country")
            let ready = preferred != nil || canAutoDetect
            Button(action: submit) {
                Image(systemName: confirmed ? "checkmark" : "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(confirmed ? OnboardingTheme.green : ready ? .black : OnboardingTheme.muted)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(confirmed ? OnboardingTheme.green.opacity(0.16)
                                              : ready ? OnboardingWireframeInk.roseColor : Color.white.opacity(0.08)))
            }
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .circle))
            .disabled(!ready || confirmed)
            .accessibilityLabel(confirmed ? "Language chosen" : preferred.map { "Use \($0.englishName)" } ?? "Choose")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(height: 50)
        .background(Capsule(style: .circular).fill(Color(red: 0.086, green: 0.086, blue: 0.098)))
        .overlay(Capsule(style: .circular).strokeBorder(confirmed ? OnboardingTheme.green.opacity(0.55)
                                        : Color.white.opacity(focused ? 0.16 : 0.10), lineWidth: 1))
        .shadow(color: .black.opacity(0.30), radius: 16, x: 0, y: 10)
        .animation(OnboardingMotion.resolve(OnboardingMotion.pressRelease, reduceMotion: reduceMotion), value: confirmed)
    }

    // MARK: The line under the field

    @ViewBuilder private var line: some View {
        if confirmed {
            EmptyView()
        } else if let language = variantLanguage {
            // The language, then its variants (the prototype's dialect row).
            VStack(spacing: 6) {
                if !OnboardingGlobeSearch.namesLanguage(language, query: query) {
                    names(language, strong: true)
                }
                HStack(spacing: 2) {
                    ForEach(Array(variants.enumerated()), id: \.element.tag) { index, variant in
                        if index > 0 {
                            Text("·").foregroundColor(OnboardingTheme.faint).accessibilityHidden(true)
                        }
                        let focused = variant == focusedVariant
                        Button { choose(language, variant: variant) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(variant.label)
                                    .font(OnboardingTheme.sans(14, weight: focused ? .medium : .regular))
                                    .foregroundColor(focused ? OnboardingTheme.ink : OnboardingTheme.muted)
                                Text(variant.code)
                                    .font(OnboardingTheme.sans(10.5, weight: .medium))
                                    .foregroundColor(OnboardingTheme.faint)
                            }
                            .fixedSize()
                            .padding(.bottom, 4)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(OnboardingTheme.ink.opacity(focused ? 0.55 : 0)).frame(height: 1)
                            }
                        }
                        .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
                        .onHover { inside in
                            if inside { hoveredVariant = variant.tag } else if hoveredVariant == variant.tag { hoveredVariant = nil }
                        }
                        .accessibilityLabel("\(language.englishName), \(variant.label)")
                    }
                }
            }
        } else if let first = choices.first, choices.count == 1,
                  !OnboardingGlobeSearch.namesLanguage(first, query: query) {
            Button { choose(first) } label: {
                HStack(spacing: 8) {
                    names(first, strong: true)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(OnboardingTheme.muted)
                }
            }
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
            .accessibilityLabel("Use \(first.englishName)")
        } else if choices.count > 1 {
            // A country of several languages: each one its own choice.
            HStack(spacing: 4) {
                ForEach(Array(choices.enumerated()), id: \.element.code) { index, language in
                    if index > 0 {
                        Text("·").foregroundColor(OnboardingTheme.faint).accessibilityHidden(true)
                    }
                    Button { choose(language) } label: {
                        short(language, strong: language == preferred)
                            .padding(.bottom, 4)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(OnboardingTheme.ink.opacity(language == preferred ? 0.55 : 0))
                                    .frame(height: 1)
                            }
                    }
                    .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
                    .onHover { inside in
                        if inside { hoveredLanguage = language.code } else if hoveredLanguage == language.code { hoveredLanguage = nil }
                    }
                    .accessibilityLabel("Use \(language.englishName)")
                }
            }
        } else if let language = unavailable.first {
            VStack(spacing: 5) {
                let name = OnboardingGlobeSearch.namesLanguage(language, query: query) ? "This language" : language.englishName
                Text("\(name) \(model.speechLanguageLimit)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .font(OnboardingTheme.sans(12.5))
                    .foregroundColor(OnboardingTheme.muted)
                autoDetect
            }
        } else if !query.trimmingCharacters(in: .whitespaces).isEmpty, active == nil {
            Text("No country or language called “\(query.trimmingCharacters(in: .whitespaces))”")
                .font(OnboardingTheme.sans(12.5))
                .foregroundColor(OnboardingTheme.faint)
                .lineLimit(1)
        } else if active == nil {
            autoDetect
        }
    }

    @ViewBuilder private var autoDetect: some View {
        if model.speechDetectsLanguage {
            Button { choose(nil) } label: {
                HStack(spacing: 6) {
                    Text("Auto-detect any language")
                    Image(systemName: "arrow.right").font(.system(size: 10.5, weight: .medium))
                }
                .font(OnboardingTheme.sans(13))
                .foregroundColor(OnboardingTheme.muted)
            }
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .text))
            .accessibilityLabel("Auto-detect any language")
        }
    }

    private func names(_ language: AppLanguage, strong: Bool) -> some View {
        HStack(spacing: 8) {
            Text(language.displayName)
                .font(OnboardingTheme.sans(15.5, weight: .semibold))
                .foregroundColor(strong ? OnboardingTheme.ink : OnboardingTheme.muted)
            if language.displayName != language.englishName {
                Text("·").foregroundColor(OnboardingTheme.faint)
                Text(language.englishName)
                    .font(OnboardingTheme.sans(15.5))
                    .foregroundColor(OnboardingTheme.muted)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// One of several: the native name and the language code, like the
    /// prototype's "Brasil BR · Portugal PT"; the English name on hover.
    private func short(_ language: AppLanguage, strong: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(language.displayName)
                .font(OnboardingTheme.sans(15, weight: strong ? .semibold : .regular))
                .foregroundColor(strong ? OnboardingTheme.ink : OnboardingTheme.muted)
            Text(language.code.uppercased())
                .font(OnboardingTheme.sans(10.5, weight: .medium))
                .foregroundColor(OnboardingTheme.faint)
        }
        .lineLimit(1)
        .fixedSize()
        .help(language.englishName)
    }

    // MARK: Actions

    private func pick(_ index: Int) {
        confirmed = false
        matched = nil
        hoveredLanguage = nil
        hoveredVariant = nil
        picked = index
        query = Self.singleLanguage(in: index, supported: supported)?.englishName ?? ""
        focused = true
    }

    private func submit() {
        guard !confirmed else { return }
        if let language = variantLanguage, let variant = focusedVariant { return choose(language, variant: variant) }
        if let preferred { return choose(preferred) }
        if canAutoDetect { choose(nil) }
    }

    private func choose(_ language: AppLanguage?, variant: OnboardingLanguageVariant? = nil) {
        if let variant, let index = Self.mesh.index(of: variant.country), !(country.map { variant.countries.contains($0.code) } ?? false) {
            // A variant of another country: the globe settles on its country.
            picked = index
        } else if let language, picked == nil, matched == nil, let home = OnboardingGlobeSearch.home(of: language.code) {
            picked = home
        }
        hoveredVariant = nil
        // A language with variants is always chosen with one.
        let tag = variant?.tag ?? language.flatMap { OnboardingLanguageVariant.variant(of: $0.code, in: country?.code)?.tag }
        query = language?.englishName ?? "Auto-detect"
        confirmed = true
        model.setLanguage(language, variant: tag)
    }
}
