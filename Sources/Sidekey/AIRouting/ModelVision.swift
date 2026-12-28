import Foundation

/// Whether a model accepts pictures, which Computer Use needs: every step
/// sends the current display. `nil` means nobody says; the model may still be
/// used, it is only left out of the Computer Use list.
// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
enum ModelVision {
    static let hint = "can’t see the screen"
    static let unavailable = "The selected model can’t see the screen. Choose a Computer Use model in Settings → Features → Agent."

    /// The provider's own statement first, then the same model in OpenRouter's
    /// catalog (OpenAI's list has IDs only), then the documented families.
    static func support(model: String, account: ProviderAccount,
                        entry: CatalogModel?, listing: CatalogModel?) -> Bool? {
        entry?.supportsImages ?? listing?.supportsImages ?? documented(model, account: account)
    }

    /// From the providers' model pages; used when no catalog is loaded.
    static func documented(_ model: String, account: ProviderAccount) -> Bool? {
        var id = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch account {
        case .openAI:
            // A fine-tuned model is named after its base: ft:gpt-4.1:org::id.
            if id.hasPrefix("ft:") { id = String(id.dropFirst(3).split(separator: ":").first ?? "") }
            let textOnly = ["gpt-3.5", "gpt-oss", "gpt-audio", "gpt-realtime", "o1-mini", "o1-preview", "o3-mini"]
            if textOnly.contains(where: id.hasPrefix) || id.contains("-cyber") { return false }
            let visual = ["gpt-4o", "gpt-4.1", "gpt-4-turbo", "gpt-5", "gpt-6", "o1", "o3", "o4-mini"]
            return visual.contains(where: id.hasPrefix) ? true : nil
        case .anthropic:
            if ["claude-2", "claude-instant"].contains(where: id.hasPrefix) { return false }
            return id.hasPrefix("claude-") ? true : nil
        case .openRouter, .soniox, .deepgram, .elevenLabs, .server, .thisMac:
            return nil
        }
    }

    /// The Agent's picker narrowed to models Computer Use can work with. The
    /// current model stays, so the list always shows what is in use; a section
    /// with a key problem stays to say so. The user added each model of their
    /// own server by hand and no catalog describes it, so those stay too.
    static func computerUse(_ sections: [PickerSection]) -> [PickerSection] {
        sections.compactMap { section in
            let own = if case .server = section.account { true } else { false }
            let options = section.options.filter { $0.seesImages ?? own || $0.isSelected }
            guard !options.isEmpty || section.keyProblem != nil || section.refreshFailed else { return nil }
            return PickerSection(account: section.account, title: section.title, options: options,
                                 refreshFailed: section.refreshFailed, keyProblem: section.keyProblem)
        }
    }
}
