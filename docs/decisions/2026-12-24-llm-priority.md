# Reasoning and Priority for text features

The same model can clean up dictation, edit a message, translate text and
summarize meetings. Users can choose a faster tier for time-sensitive work
and more reasoning for other tasks. The Agent requires a model that supports
tools. Advanced → Agent LLM and Features → Agent share its independent
settings. Opening Advanced leaves the saved connection untouched.

Keys & models → Models → LLM shows one shared provider and model picker
with supported reasoning levels and Priority. Advanced lets a feature
choose another provider and model, or override either option. Shared follows
future changes. Auto and Priority off are explicit choices. An override on
one model never opts another model into Priority. The option controls make
no model request.

Remember the selected default with a snapshot of routed accounts and
models so changing most features in Advanced cannot move the default.
If routes change outside this screen, derive the default from the new
routes. Only the routing store directs requests.

When all text features already use the same route, promote each unanimous
option to the shared value. Keep individual choices otherwise. Older
per-model Priority settings apply only to routes previously eligible.
Keep old keys for rollback and record even an empty migration.

Use the same reasoning capabilities as the Agent, including minimal effort
when only web search would rule it out. Use cached provider metadata.
Auto keeps each feature's existing request profile. An explicit choice takes
precedence over Auto's refusal cache. If rejected, surface the provider error
without retrying at a different level.

Use the [Agent's model support rules](../../.project-docs/decisions/2026-12-19-agent-reasoning-priority.md).
Reuse the free OpenRouter provider list in Settings. A previously verified
opt-in survives a restart until the next successful refresh. Pinned providers
take precedence. Direct Anthropic and custom servers have no Priority switch.
The provider decides whether to honor a Priority request and what to charge.

[OpenAI Fast mode](https://developers.openai.com/api/docs/guides/fast-mode)
and [OpenRouter service tiers](https://openrouter.ai/docs/guides/features/service-tiers)
both accept `service_tier: "priority"` on Chat Completions.
