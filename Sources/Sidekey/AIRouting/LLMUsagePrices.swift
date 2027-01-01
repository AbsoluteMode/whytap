import Foundation

/// Only a tier confirmed by the response can describe an actual charge.
enum LLMServiceTier: String, CaseIterable {
    case standard, priority

    init?(response: [String: Any]) {
        switch response["service_tier"] as? String {
        case "default", "standard": self = .standard
        case "priority", "fast", "fast-tier": self = .priority
        default: return nil
        }
    }

    var title: String { self == .priority ? "Priority" : "Standard" }
    var eventPrefix: String { "llm:\(rawValue):" }
}

extension AIUsageNumber {
    /// Compatible servers can charge in arbitrary units. Require explicit USD.
    static func serverUSD(_ usage: [String: Any]?) -> Double? {
        if let usd = usage?["cost_usd"] { return decimal(usd) }
        guard (usage?["currency"] as? String)?.uppercased() == "USD" else { return nil }
        return decimal(usage?["cost"])
    }
}

extension AIUsageEvent {
    // Like the speech and OpenCode namespaces, these local IDs survive journal
    // backup/restore without changing its schema or the provider's model ID.
    // WHY: docs/decisions/2026-12-24-llm-tier-costs.md
    var llmTier: LLMServiceTier? {
        guard id.hasPrefix("llm:") else { return nil }
        return LLMServiceTier.allCases.first { id.hasPrefix($0.eventPrefix) }
    }

    static func textCompletion(context: AIUsageContext, endpoint: OpenAICompatibleLLMEndpoint,
                               response: [String: Any]) -> Self {
        switch (endpoint.textAPI, endpoint.sendsOpenRouterHeaders, context.account) {
        case (.openAI, false, .openAI), (.anthropic, false, .anthropic),
             (.chatCompletions, true, .openRouter), (.chatCompletions, false, .server):
            return modelResponse(context: context, response: response)
        default:
            return Self(context: context, currency: .usd, amount: nil, basis: .unavailable)
        }
    }

    // One event per processed response, even when a single Agent turn has
    // several model calls. Only metadata and the resulting charge survive.
    // WHY: docs/decisions/2027-01-01-agent-provider-costs.md
    static func modelResponse(context: AIUsageContext, response: [String: Any]) -> Self {
        let usage = response["usage"] as? [String: Any]
        var served = context
        let tier: LLMServiceTier?
        let amount: Double?
        let basis: AIUsageBasis

        // Avoid recording file paths that a custom server may use as model IDs.
        if case .server = context.account {
            let usd = AIUsageNumber.serverUSD(usage)
            return Self(context: context, currency: .usd, amount: usd, basis: usd == nil ? .unavailable : .reported)
        }
        if let raw = response["model"] {
            if let model = raw as? String, !model.isEmpty, !model.contains("\0"),
               model.count <= maximumModelCharacters, model.utf8.count <= maximumModelBytes {
                served = context.replacingModel(model)
            } else if context.account != .openRouter {
                // A malformed model prevents a rate lookup, but cannot
                // invalidate an inclusive charge already reported in USD.
                return Self(context: context, currency: .usd, amount: nil, basis: .unavailable)
            }
        }
        switch context.account {
        case .openRouter:
            tier = LLMServiceTier(response: response)
            amount = AIUsageNumber.decimal(usage?["cost"])
            basis = .reported
        case .openAI:
            tier = LLMServiceTier(response: response)
            amount = OpenAITextPrices.cost(model: served.model, tier: tier, usage: usage, outputItems: response["output"])
            basis = .estimated
        case .anthropic:
            tier = nil
            amount = AnthropicUsagePrices.cost(model: served.model, usage: usage)
            basis = .estimated
        default:
            return Self(context: context, currency: .usd, amount: nil, basis: .unavailable)
        }
        return Self(id: (tier?.eventPrefix ?? "") + UUID().uuidString, context: served,
                    currency: .usd, amount: amount, basis: amount == nil ? .unavailable : basis)
    }
}

/// OpenAI Responses and Chat Completions, USD per million text tokens.
/// https://developers.openai.com/api/docs/pricing/ (Standard and Fast, 2027-01-01)
enum OpenAITextPrices {
    private struct Rates {
        let input, cached, output: Double
        init(_ input: Double, _ cached: Double, _ output: Double) {
            self.input = input
            self.cached = cached
            self.output = output
        }
    }

    private struct Price {
        let standard, priority: Rates
        enum LongContext { case none, standardOnly, both }
        var longContext: LongContext = .none
        var cacheWrites = false

        // GPT-5.6 and later have the same context and write rules.
        static func modern(_ input: Double, _ cached: Double, _ output: Double) -> Self {
            Self(standard: Rates(input, cached, output), priority: Rates(2 * input, 2 * cached, 2 * output),
                 longContext: .both, cacheWrites: true)
        }
    }

    private static let prices: [String: Price] = [
        "gpt-6.3-astra": .modern(8, 0.40, 40),
        "gpt-6.2-astra": .modern(8, 0.40, 40),
        "gpt-6-astra": .modern(10, 1, 50),
        "gpt-6.2-sol": .modern(2, 0.10, 10),
        "gpt-6.1-sol": .modern(2, 0.10, 10),
        "gpt-6-sol": .modern(2, 0.20, 10),
        "gpt-6.1-terra": .modern(1, 0.05, 5),
        "gpt-6-luna": .modern(0.10, 0.01, 0.50),
        "gpt-5.6-sol": .modern(5, 0.50, 30),
        "gpt-5.6-terra": .modern(2, 0.20, 12),
        "gpt-5.6-luna": .modern(0.20, 0.02, 1.20),
        "gpt-5.5": .init(standard: Rates(5, 0.50, 30), priority: Rates(12.50, 1.25, 75), longContext: .standardOnly),
        "gpt-5.4": .init(standard: Rates(2.50, 0.25, 15), priority: Rates(5, 0.50, 30), longContext: .standardOnly),
        "gpt-5.4-mini": .init(standard: Rates(0.75, 0.075, 4.50), priority: Rates(1.50, 0.15, 9)),
        "gpt-5.2": .init(standard: Rates(1.75, 0.175, 14), priority: Rates(3.50, 0.35, 28)),
        "gpt-5.1": .init(standard: Rates(1.25, 0.125, 10), priority: Rates(2.50, 0.25, 20)),
        "gpt-4.1": .init(standard: Rates(2, 0.50, 8), priority: Rates(3.50, 0.875, 14)),
        "gpt-4.1-mini": .init(standard: Rates(0.40, 0.10, 1.60), priority: Rates(0.70, 0.175, 2.80)),
        "gpt-4o": .init(standard: Rates(2.50, 1.25, 10), priority: Rates(4.25, 2.125, 17)),
        "gpt-4o-mini": .init(standard: Rates(0.15, 0.075, 0.60), priority: Rates(0.25, 0.125, 1))
    ]

    static func baseModel(_ id: String) -> String {
        id.lowercased().replacingOccurrences(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, with: "", options: .regularExpression)
    }

    static func supportsPriority(_ model: String) -> Bool { prices[baseModel(model)] != nil }

    static func cost(model: String, tier: LLMServiceTier?, usage: [String: Any]?, outputItems: Any? = nil) -> Double? {
        let family = baseModel(model)
        guard let price = prices[family], let tier, let usage,
              let searches = searchCount(outputItems) else { return nil }
        let responses = usage["input_tokens"] != nil
        let inputKey = responses ? "input_tokens" : "prompt_tokens"
        guard let input = tokens(usage[inputKey]),
              let output = tokens(usage[responses ? "output_tokens" : "completion_tokens"]),
              let details = (usage[inputKey + "_details"] ?? [:]) as? [String: Any],
              let cached = tokens(details["cached_tokens"] ?? 0),
              let written = tokens(details["cache_write_tokens"] ?? 0),
              cached + written <= input, written == 0 || price.cacheWrites else { return nil }

        // https://developers.openai.com/api/docs/guides/prompt-caching/
        // Whytap requests the default lifetime unless the API breaks it down.
        var longWrites = 0.0
        if let breakdown = details["cache_write_tokens_details"], !(breakdown is NSNull) {
            guard let breakdown = breakdown as? [String: Any],
                  let short = tokens(breakdown["ttl_30m_tokens"]),
                  let extended = tokens(breakdown["ttl_12h_tokens"]),
                  short + extended == written else { return nil }
            longWrites = extended
        }

        let rates = tier == .priority ? price.priority : price.standard
        let long = price.longContext != .none && input > 272_000
        // No published long-context Fast rate for GPT-5.4 / GPT-5.5.
        guard !(long && tier == .priority && price.longContext == .standardOnly) else { return nil }
        // Reads and writes partition input. Output already includes reasoning.
        let writes = (written - longWrites) * 1.25 + longWrites * 2.5
        let fixedSearchInput = family == "gpt-4o-mini" || family == "gpt-4.1-mini" ? 8_000 * searches : 0
        let prompt = (input - cached - written + writes + fixedSearchInput) * rates.input + cached * rates.cached
        let tokenCost = prompt * (long ? 2 : 1) + output * rates.output * (long ? 1.5 : 1)
        return tokenCost / 1_000_000 + searches * 0.01
    }

    // https://developers.openai.com/api/docs/guides/tools-web-search/
    // A search action is billed once, irrespective of queries or citations.
    // Only inspect new output, never the input replayed in a continuation.
    private static func searchCount(_ output: Any?) -> Double? {
        guard let output else { return 0 }
        guard let items = output as? [[String: Any]] else { return nil }
        var count = 0.0
        for item in items where item["type"] as? String == "web_search_call" {
            guard let action = item["action"] as? [String: Any] else { return nil }
            switch action["type"] as? String {
            case "search":
                if let status = item["status"], status as? String != "completed" { return nil }
                count += 1
            case "open_page", "find_in_page": continue
            default: return nil
            }
        }
        return count
    }

    private static func tokens(_ value: Any?) -> Double? {
        guard let number = AIUsageNumber.nonnegative(value), number < 1e12, number.rounded() == number else { return nil }
        return number
    }
}
