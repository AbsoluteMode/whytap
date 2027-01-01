import Foundation

/// The Anthropic API reports tokens, never a charge. Estimate USD from the
/// response's `usage` with the published per-token prices. An unknown model,
/// unsupported tier or missing usage stays unavailable.
/// Prices verified 2027-01-01: https://platform.claude.com/docs/en/about-claude/pricing
/// WHY: .project-docs/decisions/2026-10-27-anthropic-token-costs.md
enum AnthropicUsagePrices {
    /// USD per million tokens.
    struct Rates: Equatable {
        let input, write5m, write1h, read, output: Double
    }

    private static func rates(_ input: Double, _ read: Double, _ output: Double) -> Rates {
        Rates(input: input, write5m: input * 1.25, write1h: input * 2, read: read, output: output)
    }

    /// Exact model IDs. A dated snapshot (`claude-sonnet-4-5-20250929`) or
    /// `-latest` alias resolves to its family; any other variant is unknown.
    private static let table: [String: Rates] = [
        "claude-fable-5-2": rates(8, 0.20, 40), "claude-mythos-5-2": rates(8, 0.20, 40),
        "claude-fable-5-1": rates(10, 0.25, 50), "claude-mythos-5-1": rates(10, 0.25, 50),
        "claude-fable-5": rates(10, 1, 50), "claude-mythos-5": rates(10, 1, 50),
        "claude-opus-5-6": rates(4, 0.20, 20),
        "claude-opus-5-5": rates(4, 0.20, 20), "claude-opus-5": rates(5, 0.50, 25),
        "claude-opus-4-8": rates(5, 0.50, 25), "claude-opus-4-7": rates(5, 0.50, 25),
        "claude-opus-4-6": rates(5, 0.50, 25), "claude-opus-4-5": rates(5, 0.50, 25),
        "claude-opus-4-1": rates(15, 1.50, 75), "claude-opus-4": rates(15, 1.50, 75),
        "claude-sonnet-5-6": rates(2, 0.10, 10),
        "claude-sonnet-5-5": rates(2, 0.10, 10), "claude-sonnet-5": rates(2, 0.20, 10),
        "claude-sonnet-4-6": rates(3, 0.30, 15), "claude-sonnet-4-5": rates(3, 0.30, 15),
        "claude-sonnet-4": rates(3, 0.30, 15),
        "claude-haiku-5-5": rates(0.10, 0.01, 0.50), "claude-haiku-4-5": rates(1, 0.10, 5),
        "claude-3-5-haiku": rates(0.80, 0.08, 4),
    ]
    /// USD per web search: $10 per 1,000 searches, verified 2027-01-01 at
    /// https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool
    static let webSearchFee = 0.01
    /// Claude Haiku 5.5 prompts over 100,000 tokens (cache reads/writes included).
    private static let haiku55LongPrompt = rates(0.50, 0.05, 2.50)

    static func rates(model: String, promptTokens: Int) -> Rates? {
        let id = model.lowercased()
        guard let family = table.keys.first(where: { family in
            guard id.hasPrefix(family) else { return false }
            let suffix = id.dropFirst(family.count)
            return suffix.isEmpty || suffix == "-latest"
                || (suffix.count == 9 && suffix.first == "-" && suffix.dropFirst().allSatisfy { ("0"..."9").contains($0) })
        }) else { return nil }
        if family == "claude-haiku-5-5", promptTokens > 100_000 { return haiku55LongPrompt }
        return table[family]
    }

    static func cost(model: String, usage: [String: Any]?) -> Double? {
        guard let usage else { return nil }
        do {
            let input = try tokens(usage["input_tokens"], required: true)
            let output = try tokens(usage["output_tokens"], required: true)
            // Only standard synchronous Messages calls use this table.
            if let speed = present(usage["speed"]) { guard speed as? String == "standard" else { return nil } }
            if let tier = present(usage["service_tier"]) { guard tier as? String == "standard" else { return nil } }
            let read = try tokens(usage["cache_read_input_tokens"])
            let written = try tokens(usage["cache_creation_input_tokens"])
            var write1h = 0
            if let breakdown = present(usage["cache_creation"]) {
                // The TTL breakdown must account for exactly the reported writes.
                guard let breakdown = breakdown as? [String: Any] else { return nil }
                write1h = try tokens(breakdown["ephemeral_1h_input_tokens"])
                guard try tokens(breakdown["ephemeral_5m_input_tokens"]) + write1h == written else { return nil }
            }
            let write5m = written - write1h
            guard let rates = rates(model: model, promptTokens: input + read + written) else { return nil }
            let micro = Double(input) * rates.input + Double(write5m) * rates.write5m
                + Double(write1h) * rates.write1h + Double(read) * rates.read + Double(output) * rates.output
            // US-only inference costs 1.1x on every token category.
            var geo = 1.0
            if let region = present(usage["inference_geo"]) {
                guard let region = region as? String, region == "global" || region == "us" else { return nil }
                if region == "us" { geo = 1.1 }
            }
            // Built-in web search: a flat fee per search on top of tokens
            // (result content is already counted as input tokens). Other
            // server tools have no per-use price here; their tokens are counted.
            var searches = 0
            if let server = present(usage["server_tool_use"]) {
                guard let server = server as? [String: Any] else { return nil }
                searches = try tokens(server["web_search_requests"])
            }
            return micro / 1_000_000 * geo + Double(searches) * webSearchFee
        } catch { return nil }
    }

    private struct MalformedUsage: Error {}

    /// JSON null reads as not reported.
    private static func present(_ value: Any?) -> Any? { value is NSNull ? nil : value }

    /// An absent optional count is zero; a present one must be a whole,
    /// nonnegative number, otherwise the whole estimate is unavailable.
    private static func tokens(_ value: Any?, required: Bool = false) throws -> Int {
        guard let value = present(value) else {
            if required { throw MalformedUsage() }
            return 0
        }
        guard let number = AIUsageNumber.nonnegative(value), number < 1e12, number.rounded(.towardZero) == number else {
            throw MalformedUsage()
        }
        return Int(number)
    }
}
