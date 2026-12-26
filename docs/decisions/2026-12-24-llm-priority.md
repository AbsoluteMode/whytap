# Speed for text features

The Agent has its own model selection under Features → Agent. A user can
choose the same provider and model for text features, yet pay for faster
processing on only one side. Keep the two opt-ins independent, even when
the provider key is shared.

Keys & models → Models → LLM shows Speed for eligible models. Its default
is Auto. Save an explicit Priority choice on this Mac for the selected
provider and model. All text features using that pair share the choice.
In Advanced, a different model can have its own choice. Changing Speed
makes no model request and preserves every saved route.

Use the [Agent's model support rules](../../.project-docs/decisions/2026-12-19-agent-reasoning-priority.md).
Reuse the free OpenRouter provider list in Settings. A previously verified
opt-in survives a restart until the next successful refresh. Pinned providers
take precedence. Direct Anthropic and custom servers keep their defaults.
The provider decides whether to honor a Priority request and what to charge.

[OpenAI Fast mode](https://developers.openai.com/api/docs/guides/fast-mode)
and [OpenRouter service tiers](https://openrouter.ai/docs/guides/features/service-tiers)
both accept `service_tier: "priority"` on Chat Completions.
