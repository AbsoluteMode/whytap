import Foundation

/// In Auto the built-in Agent asks its model for the least reasoning the model
/// accepts and turns thinking off where the model allows that, so a simple
/// question is answered without long thinking. The per-model tables are the
/// ones Drop Smart uses (`SmartDirectReasoning`, `OpenRouterReasoningPolicy`).
/// A model outside them gets no field (its own default), and a turn's first
/// request that the provider refuses for these fields goes again with OpenAI
/// `low` or without them (`NativeAgentModel`).
// WHY: .project-docs/decisions/2026-11-24-agent-minimal-reasoning.md
enum NativeAgentEffort {
    // WHY: .project-docs/decisions/2026-12-19-agent-reasoning-priority.md
    private static let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// OpenAI's Models API lists IDs only. Match documented models and their
    /// dated snapshots exactly, so a different variant never inherits a paid tier.
    private static func base(_ id: String) -> String {
        id.lowercased().replacingOccurrences(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, with: "", options: .regularExpression)
    }

    static func openAIPriority(_ model: String) -> Bool {
        // https://developers.openai.com/api/docs/pricing.md (Fast)
        let supported: Set<String> = [
            "gpt-6.3-astra", "gpt-6.2-astra", "gpt-6-astra", "gpt-6.2-sol", "gpt-6.1-sol",
            "gpt-6-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra",
            "gpt-5.6-luna", "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.2", "gpt-5.1",
            "gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini"
        ]
        return supported.contains(base(model))
    }

    static func choices(provider: OpenCodeModelProvider, model: String, entry: CatalogModel?,
                        forText: Bool = false) -> [String] {
        let common = ["low", "medium", "high"]
        let extra = common + ["xhigh"]
        let all = extra + ["max"]
        switch provider {
        case .server: return []
        case .openAI:
            switch base(model) {
            case "gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-astra": return all
            case "gpt-6.1-terra", "gpt-6-sol", "gpt-6-luna",
                 "gpt-5.6-luna", "gpt-5.6-sol", "gpt-5.6-terra": return ["none"] + all
            case "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano", "gpt-5.2": return ["none"] + extra
            case "gpt-5.1": return ["none"] + common
            case "gpt-5", "gpt-5-mini", "gpt-5-nano":
                // Minimal cannot accompany the Agent's web search tool.
                return forText || entry?.supportsWebSearch == false ? ["minimal"] + common : common
            case "o1", "o3", "o3-mini", "o4-mini", "gpt-5-codex", "gpt-5.1-codex": return common
            case "gpt-5.1-codex-max", "gpt-5.2-codex", "gpt-5.3-codex": return extra
            default: return []
            }
        case .anthropic:
            if let levels = entry?.effortLevels { return all.filter(levels.contains) }
            guard entry?.supportsLowEffort != false, anthropicSupports(model) else { return [] }
            let name = model.lowercased()
            if name.hasPrefix("claude-opus-4-5") { return common }
            if name.hasPrefix("claude-opus-4-6") || name.hasPrefix("claude-sonnet-4-6")
                || name.hasPrefix("claude-mythos-preview") { return common + ["max"] }
            return all
        case .openRouter:
            guard let caps = entry?.reasoning else { return [] }
            let supported = caps.supportedEfforts ?? []
            return order.filter { level in
                if level == "none" { return caps.mandatory == false || (caps.mandatory == nil && supported.contains(level)) }
                if !forText, level == "minimal", supported.contains("low"), entry?.supportsWebSearch != false { return false }
                return supported.contains(level)
            }
        }
    }

    /// What one request asks for: the body fields and their diagnostic names.
    struct Request {
        let fields: [String: Any]
        let effort: NativeAgentDiagnostics.Effort?
        let thinking: NativeAgentDiagnostics.Thinking?
    }

    /// The request fields to add, or `nil` to send none.
    /// - Anthropic: `output_config.effort: low` (the Models API flag
    ///   `capabilities.effort.low.supported` wins when the catalog states it;
    ///   otherwise the families of the effort page) and `thinking.type` from
    ///   the shared table: `disabled` on Claude Haiku 5.5 and Claude Sonnet 5,
    ///   `between_tools` on Claude Sonnet 5.5.
    /// - OpenAI Responses: `reasoning.effort` from the shared table (`none`,
    ///   `minimal` or `low`).
    /// - OpenRouter: `reasoning` from its catalog entry: off where reasoning
    ///   is optional, else the lowest level the entry lists.
    ///
    /// `providerSearch`: the turn uses the provider's own web search. Two
    /// settings do not work with it and step up one level: OpenAI refuses
    /// `minimal` beside its search tool (`low` is sent), and Claude Sonnet 5.5
    /// with `between_tools` repeats `finish_answer` after a search (no
    /// `thinking` field is sent, low effort stays).
    ///
    /// `refused`: the provider refused these fields for this model before.
    /// Direct OpenAI then gets `low`, which every reasoning model takes (the
    /// Agent's level before 2026-11-24), when the level that would be sent is
    /// lower; otherwise nothing is sent.
    static func request(provider: OpenCodeModelProvider, model: String, catalogFlag: Bool?,
                        openRouter: OpenRouterReasoningCapabilities? = nil, providerSearch: Bool = false,
                        refused: Bool = false) -> Request? {
        guard refused else {
            return least(provider: provider, model: model, catalogFlag: catalogFlag, openRouter: openRouter,
                         providerSearch: providerSearch)
        }
        let sent = least(provider: provider, model: model, catalogFlag: catalogFlag, openRouter: openRouter,
                         providerSearch: providerSearch)
        guard provider == .openAI, sent?.effort == .noReasoning || sent?.effort == .minimal else { return nil }
        return Request(fields: ["reasoning": ["effort": "low"]], effort: .low, thinking: nil)
    }

    /// Settings already validated the choice against this model. Never silently
    /// replace an explicit choice after a refusal or reuse an Auto refusal.
    static func explicit(_ level: String, provider: OpenCodeModelProvider) -> Request? {
        guard order.contains(level), let effort = NativeAgentDiagnostics.Effort(rawValue: level) else { return nil }
        switch provider {
        case .server: return nil
        case .anthropic:
            return Request(fields: ["output_config": ["effort": level]], effort: effort, thinking: nil)
        case .openRouter where level == "none":
            return Request(fields: ["reasoning": ["enabled": false]], effort: .off, thinking: nil)
        case .openRouter, .openAI:
            return Request(fields: ["reasoning": ["effort": level]], effort: effort, thinking: nil)
        }
    }

    /// The least reasoning the tables give this model.
    private static func least(provider: OpenCodeModelProvider, model: String, catalogFlag: Bool?,
                              openRouter: OpenRouterReasoningCapabilities?, providerSearch: Bool) -> Request? {
        typealias Effort = NativeAgentDiagnostics.Effort
        switch provider {
        case .server: return nil
        case .anthropic:
            // The Models API saying the model takes no effort setting: nothing
            // is sent, the thinking field included.
            guard catalogFlag != false else { return nil }
            let effort = catalogFlag ?? anthropicSupports(model) ? "low" : nil
            let thinking = SmartDirectReasoning.anthropic(model: model)?.thinking
            var fields: [String: Any] = [:]
            if let effort { fields["output_config"] = ["effort": effort] }
            if let thinking { fields["thinking"] = ["type": thinking] }
            guard !fields.isEmpty else { return nil }
            return Request(fields: fields, effort: effort.flatMap(Effort.init(rawValue:)),
                           thinking: thinking.flatMap(NativeAgentDiagnostics.Thinking.init(rawValue:)))
        case .openAI:
            guard var effort = SmartDirectReasoning.openAIEffort(model: model) else { return nil }
            if providerSearch, effort == "minimal" { effort = "low" }
            return Request(fields: ["reasoning": ["effort": effort]], effort: Effort(rawValue: effort), thinking: nil)
        case .openRouter:
            guard let setting = openRouter?.dictationSetting else { return nil }
            if setting.enabled == false {
                return Request(fields: ["reasoning": ["enabled": false]], effort: .off, thinking: nil)
            }
            guard var effort = setting.effort else { return nil }
            if providerSearch, effort == "minimal", openRouter?.supportedEfforts?.contains("low") == true { effort = "low" }
            return Request(fields: ["reasoning": ["effort": effort]], effort: Effort(rawValue: effort), thinking: nil)
        }
    }

    /// Whether a failed request may go again with the `refused` fields. Any
    /// HTTP 400, as in Drop Smart: the error text is not read, because no
    /// reading of free provider text told a refused setting from another
    /// error reliably (four builder reviews). An unrelated 400 therefore goes
    /// once more and fails the same way: a 400 is not billed and runs no
    /// tool, and the caller allows it only on the turn's first request, once.
    /// Also OpenRouter's 404 "no endpoints ... requested parameters". Not a
    /// refusal of the provider's own web search, which has its own fallback.
    static func refused(_ error: Error, provider: OpenCodeModelProvider) -> Bool {
        guard case NativeAgentError.service(_, let status, let shape) = error, shape.rejectsWebSearch != true else { return false }
        if status == 400 { return true }
        return provider == .openRouter && status == 404 && shape.noEndpointForParameters == true
    }

    /// Models whose provider refused the Agent's reasoning fields and then
    /// answered the same request without them, while this app runs.
    static let refusals = SmartReasoningRefusals()

    /// The name a refusal is remembered under: the model, and on OpenRouter
    /// also the endpoint it is pinned to (or Auto), because another endpoint
    /// of the same model may take the setting.
    static func refusalKey(model: String, provider: OpenCodeModelProvider, openRouterPin: String?) -> String {
        provider == .openRouter ? model + "@" + (openRouterPin ?? "auto") : model
    }

    static func refusalAPI(_ provider: OpenCodeModelProvider) -> OpenAICompatibleLLMEndpoint.TextAPI {
        switch provider {
        case .anthropic: return .anthropic
        case .openAI: return .openAI
        case .openRouter, .server: return .chatCompletions
        }
    }

    /// Families on Anthropic's effort page (checked 2026-11-23): Fable 5.x,
    /// Mythos 5.x and Preview, Opus 5.x and 4.5–4.8, Sonnet 5.x and 4.6,
    /// Haiku 5.5. Aliases and dated IDs share the prefix.
    static func anthropicSupports(_ model: String) -> Bool {
        let id = model.lowercased()
        let families = ["claude-fable-5", "claude-mythos-5", "claude-mythos-preview", "claude-opus-5",
                        "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-4-5",
                        "claude-sonnet-5", "claude-sonnet-4-6", "claude-haiku-5-5"]
        return families.contains { id == $0 || id.hasPrefix($0 + "-") }
    }

    /// OpenAI reasoning models take `reasoning.effort`; current ones accept
    /// `low` (some refuse only `none` or `minimal`). Pro models may take only
    /// `high`, so they get no parameter. A fine-tuned `ft:` ID is judged by
    /// its base model.
    static func openAIReasoning(_ model: String) -> Bool {
        var id = model.lowercased()
        if id.hasPrefix("ft:") { id = String(id.dropFirst(3).split(separator: ":").first ?? "") }
        let family = ["gpt-5", "gpt-6", "o1", "o3", "o4"].contains { id == $0 || id.hasPrefix($0 + "-") || id.hasPrefix($0 + ".") }
        let excluded = ["-chat", "-pro", "o1-mini", "o1-preview"].contains { id.contains($0) }
        return family && !excluded
    }
}
