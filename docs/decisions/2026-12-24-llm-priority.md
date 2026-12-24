# Reasoning and Priority for text features

The same model can clean up dictation, edit a message, translate text and
summarize meetings. Users can choose a faster tier for time-sensitive work
and more reasoning for other tasks. The Agent retains its independent
settings in Features → Agent.

Keys & models → Models → LLM keeps the shared model picker. Each feature
also has its own provider and model picker, the available reasoning levels
and a Priority switch where supported. Advanced edits the same choices.
Save options locally per feature, provider account and model. A new combination
starts at Auto reasoning with Priority off. Returning to a previous combination
restores its choices. Changing an option makes no model request.

The original setting applied to every text feature using a provider and model.
Copy it once for the current routes that would have requested Priority.
Keep the old key for rollback and record even an empty migration so later
route changes cannot inherit a paid tier from a different feature.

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
