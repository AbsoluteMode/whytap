---
id: agent-reasoning-priority-2026-12-19
type: decision
title: Choose reasoning and Priority for Whytap Agent
summary: Each native Agent model can use its supported reasoning levels and request Priority where the provider offers it.
status: confirmed
tags: [agent, settings, reasoning, priority]
canonical_for: [native-agent-reasoning-priority]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the maintainer requested selectable reasoning and Priority where supported.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentEffort.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentSettingsStore.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentMinimalReasoningTests.swift
    confirmed_at: 2026-12-19
related: [2026-11-24-agent-minimal-reasoning.md, 2026-12-19-whytap-harness.md]
---

# Choose reasoning and Priority for Whytap Agent

## Context

The restored Agent always asked for the least reasoning available. Users
can prefer more deliberation or choose a paid faster service for one model.

## Alternatives

One global choice would carry a paid setting to a newly selected model.
Checking service tiers on every turn would delay the first model request.

## Decision

Both Harness menus use the same local choices keyed by provider and model.
Auto keeps the existing behavior. Advertise effort levels from Anthropic
and OpenRouter catalogs and documented IDs for OpenAI. Fall back to known
Claude families for older snapshots. Preserve an explicit effort through
all tool calls. Surface a refusal of that choice to the user.

## Rationale

The provider menu already fetches OpenRouter endpoints. Reuse this result
for Priority and remember an explicit opt-in across launches. A provider
pin takes precedence. OpenAI publishes eligible model names separately.

## Sources

See [OpenAI reasoning](https://developers.openai.com/api/docs/guides/reasoning/),
[Fast mode](https://developers.openai.com/api/docs/guides/fast-mode),
[pricing](https://developers.openai.com/api/docs/pricing),
[Claude effort](https://platform.claude.com/docs/en/build-with-claude/effort),
[Claude service tiers](https://platform.claude.com/docs/en/api/service-tiers)
and [OpenRouter routing](https://openrouter.ai/docs/cookbook/coding-agents/claude-code-integration).

## Comments and objections

Priority can cost more. Account eligibility and capacity affect fulfillment.
Direct Anthropic applies its own contract automatically.

## Resolution

Keep Speed on Auto until the user chooses Priority. Identify the higher cost
in the picker. Send `service_tier` only for an eligible explicit choice.

## Consequences

Changing the model restores its own choices. New OpenAI families may need
a capability update. Neither picker makes a model request.

## Supersedes

Extends [minimum reasoning](2026-11-24-agent-minimal-reasoning.md) with a
manual override in the [native harness](2026-12-19-whytap-harness.md).
