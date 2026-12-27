import Foundation

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// Only reusable instructions and tool definitions get explicit write
/// markers. Neither a changing object revision nor a frame is a breakpoint.
/// The id is a random per-conversation UUID, never a path or a user string.
struct NativeAgentPromptCache {
    typealias Object = [String: Any]
    let provider: OpenCodeModelProvider
    let model: String
    let session: UUID
    let reuse: Bool
    let visual: Bool
    let instructions: String
    let references: String

    private var slug: String {
        String(model.lowercased().split(separator: ":", maxSplits: 1).first ?? "")
    }

    private var supportsOpenAIBreakpoints: Bool {
        let name: String
        if provider == .openAI { name = slug }
        else if provider == .openRouter, slug.hasPrefix("openai/") { name = String(slug.dropFirst(7)) }
        else { return false }
        // Keep unknown models on their provider's default. An unsupported
        // parameter can reject a whole request, including the tool results.
        let known: Set<String> = [
            "gpt-5.6", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna",
            "gpt-6", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-6.1-terra",
            "gpt-6.1-sol", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.3-astra"
        ]
        return known.contains(name.replacingOccurrences(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, with: "", options: .regularExpression))
    }

    private var routerEphemeral: Bool {
        // Other routes (including Gemini) can use provider-managed caching.
        slug.hasPrefix("anthropic/") || [
            "qwen/qwen3-max", "qwen/qwen-plus", "qwen/qwen3.6-plus",
            "qwen/qwen3-coder-plus", "qwen/qwen3-coder-flash", "deepseek/deepseek-v3.2"
        ].contains(slug)
    }

    private func blocks(_ type: String, openAI: Bool) -> [Object] {
        var first: Object = ["type": type, "text": instructions]
        if openAI {
            first["prompt_cache_breakpoint"] = ["mode": "explicit"]
        } else if reuse {
            first["cache_control"] = ["type": "ephemeral"]
        }
        return references.isEmpty ? [first] : [first, ["type": type, "text": references]]
    }

    func apply(to body: inout Object) {
        let id = session.uuidString.lowercased()
        if provider == .anthropic {
            body["system"] = blocks("text", openAI: false)
        } else if provider == .openAI {
            body["prompt_cache_key"] = id
            if supportsOpenAIBreakpoints, !instructions.isEmpty, let input = body["input"] as? [Object] {
                // On newer Responses models top-level instructions may be
                // appended after the prompt, outside the cacheable prefix.
                body.removeValue(forKey: "instructions")
                let first: Object = ["role": "developer", "content": blocks("input_text", openAI: true)]
                body["input"] = [first] + input
                if visual { body["prompt_cache_options"] = ["mode": "explicit"] }
            } else {
                body["instructions"] = instructions + references
            }
        } else if var messages = body["messages"] as? [Object], messages.first?["role"] as? String == "system" {
            // Compatible endpoints get canonical JSON and a stable prefix
            // without any optional OpenRouter or upstream-only parameters.
            messages[0]["content"] = instructions + references
            if provider == .openRouter {
                body["session_id"] = id
                if supportsOpenAIBreakpoints, !instructions.isEmpty {
                    messages[0]["content"] = blocks("text", openAI: true)
                    if visual { body["prompt_cache_options"] = ["mode": "explicit"] }
                } else if reuse, routerEphemeral, !instructions.isEmpty {
                    messages[0]["content"] = blocks("text", openAI: false)
                }
            }
            body["messages"] = messages
        }
    }
}
