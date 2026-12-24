import Foundation

/// Only a tier confirmed by the response can describe an actual charge.
enum LLMServiceTier: String, CaseIterable {
    case standard, priority

    init?(response: [String: Any]) {
        switch response["service_tier"] as? String {
        case "default", "standard": self = .standard
        case "priority", "fast": self = .priority
        default: return nil
        }
    }

    var title: String { self == .priority ? "Priority" : "Standard" }
    var eventPrefix: String { "llm:\(rawValue):" }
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
        let actual = (response["model"] as? String).flatMap { !$0.isEmpty && $0.count <= 512 ? $0 : nil }
        let model = actual ?? context.model
        let usage = response["usage"] as? [String: Any]
        let tier: LLMServiceTier?
        let amount: Double?
        let basis: AIUsageBasis
        if endpoint.sendsOpenRouterHeaders, context.account == .openRouter {
            tier = LLMServiceTier(response: response)
            // The reported charge already includes the service tier.
            amount = AIUsageNumber.nonnegative(usage?["cost"])
            basis = .reported
        } else if endpoint.textAPI == .openAI, context.account == .openAI {
            tier = LLMServiceTier(response: response)
            amount = OpenAITextPrices.cost(model: model, tier: tier, usage: usage)
            basis = .estimated
        } else {
            tier = nil
            amount = nil
            basis = .unavailable
        }
        return Self(id: (tier?.eventPrefix ?? "") + UUID().uuidString,
                    context: .init(feature: context.feature, account: context.account, model: model),
                    currency: .usd, amount: amount, basis: amount == nil ? .unavailable : basis)
    }
}

/// OpenAI Chat Completions, USD per million text tokens, checked 2026-12-24.
/// https://developers.openai.com/api/docs/pricing/ (Standard and Fast)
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

    static func cost(model: String, tier: LLMServiceTier?, usage: [String: Any]?) -> Double? {
        guard let price = prices[baseModel(model)], let tier, let usage,
              let input = tokens(usage["prompt_tokens"]), let output = tokens(usage["completion_tokens"]) else { return nil }
        guard let details = (usage["prompt_tokens_details"] ?? [:]) as? [String: Any],
              let cached = tokens(details["cached_tokens"] ?? 0),
              let written = tokens(details["cache_write_tokens"] ?? 0),
              cached + written <= input, written == 0 || price.cacheWrites else { return nil }

        let rates = tier == .priority ? price.priority : price.standard
        let long = price.longContext != .none && input > 272_000
        // No published long-context Fast rate for GPT-5.4 / GPT-5.5.
        guard !(long && tier == .priority && price.longContext == .standardOnly) else { return nil }
        // Chat Completions uses the default 30-minute cache lifetime. Reads
        // and writes are part of prompt_tokens, reasoning of completion_tokens.
        let prompt = (input - cached - written) * rates.input + cached * rates.cached + written * 1.25 * rates.input
        return (prompt * (long ? 2 : 1) + output * rates.output * (long ? 1.5 : 1)) / 1_000_000
    }

    private static func tokens(_ value: Any?) -> Double? {
        guard let number = AIUsageNumber.nonnegative(value), number < 1e12, number.rounded() == number else { return nil }
        return number
    }
}
