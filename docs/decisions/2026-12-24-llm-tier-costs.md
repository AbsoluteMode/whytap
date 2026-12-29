# Text model costs by service tier

The provider can choose a different tier from the one requested. A project's
default can also be Priority. Use the Chat Completions response for each
request, including each live edit. A rejected reasoning option followed by
a successful retry produces one charge. A billed but unusable answer still
counts. Model checks stay outside Costs.

OpenAI returns token counts. Estimate USD at the published Standard or Fast
rate for the returned model and tier. Count cached reads, 30-minute cache writes
and ordinary input separately. Completion tokens already include reasoning.
Long-context pricing applies to the whole request above 272,000 input tokens
where published. An unknown tier, model or unusable token count leaves the
estimate unavailable. OpenRouter returns the inclusive charge in `usage.cost`.

The local event ID uses a fixed tier prefix followed by a random UUID. This
preserves the provider model ID, the journal and backup formats, and the same
identity through a restore. Older entries without tier information stay
unlabelled. The journal stores neither response bodies nor token counts.

Verified 2026-12-24 against [OpenAI Fast mode](https://developers.openai.com/api/docs/guides/fast-mode/),
[prices](https://developers.openai.com/api/docs/pricing/),
[prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching/),
[OpenRouter service tiers](https://openrouter.ai/docs/guides/features/service-tiers)
and [usage accounting](https://openrouter.ai/docs/guides/guides/usage-accounting).
