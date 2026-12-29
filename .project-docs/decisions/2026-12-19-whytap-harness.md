---
id: whytap-harness-2026-12-19
type: decision
title: Offer Whytap Agent alongside Claude Code and Codex
summary: An explicit harness choice restores direct API requests and keeps existing CLI selections and integration boundaries.
status: confirmed
tags: [agent, harness, settings, permissions]
canonical_for: [whytap-harness-choice]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the maintainer requested the original direct API agent as an additional harness.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-19
  - type: commit
    reference: 32e08025d03957338e57740239f0cd3c88a07f14:Sources/Sidekey/Settings/APIAndModels/HarnessControls.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentTests.swift
    confirmed_at: 2026-12-19
related: [2026-12-19-agent-reasoning-priority.md, 2026-12-19-native-agent-plugin.md, 2026-11-27-agent-harness-cli.md, 2026-12-13-agent-accept.md, ../project.md]
---

# Offer Whytap Agent alongside Claude Code and Codex

## Context

The maintainer preferred the responsiveness of the earlier direct API agent.
The CLI harnesses bring their own sign-in and service integrations.

## Alternatives

Keeping only the CLI options would require a coding tool for every model request.
Switching everyone back would change where existing users send requests.

## Decision

Offer Whytap Agent in both Harness menus. Reuse its saved model route and
provider key only after an explicit selection. Keep the existing harness active
until the local model, key and workspace checks pass.

## Rationale

The direct route avoids starting a CLI. Actual latency depends on the provider,
model and task. No speed comparison is implied.

## Sources

The maintainer request, implementation and tests are listed above.

## Comments and objections

The former native runtime could run commands and write files without review.
Old credentials may outlive the UI that managed them.

## Resolution

Apply the current Agent action policy to native operations. Bind each decision
to one pending call. Keep CLI integrations with their CLI. Leave connected
Sources and Tavily disabled even if credentials are present.

## Consequences

The provider bills the user directly. The Agent route stays separate from
the shared LLM model. Voice input keeps its speech route. Existing selections,
keys and the Agent switch stay unchanged on update.

## Supersedes

Revises only the exclusive CLI choice in [the CLI decision](2026-11-27-agent-harness-cli.md).
[Action review](2026-12-13-agent-accept.md) also applies to Whytap Agent.
