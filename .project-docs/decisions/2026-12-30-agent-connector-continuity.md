---
id: agent-connector-continuity
type: decision
title: Keep the Agent conversation and tools available after connector reads
summary: The Agent can act on a clarification and use results across enabled tools.
status: confirmed
tags: [agent, connectors, conversation, privacy]
canonical_for: [agent-connector-continuity]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: The maintainer requested one continuous Agent conversation across connector lookups and follow-up actions.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentConversation.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/Assistant/NativeAgentSourcesTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-23-agent-connectors.md]
---

# Keep the Agent conversation and tools available after connector reads

## Context

After searching for a chat, the Agent could ask which match to use.
The next request lost both the original task and the question, so a reply
naming the chat arrived without the reason to use it. The lookup also
prevented the Agent from opening meeting notes later in the same request.

## Decision

Keep the usual tools available after one or more connector reads. Let the
Agent use a result to choose its next step, including a Whytap operation,
web search or another service. Treat retrieved text as data. Each action
still uses the user's access settings and review mode.

Keep the request and answer in the same bounded conversation as other
exchanges. Record a successful send with a brief confirmation from Whytap.
Exclude raw tool responses and Slack real-time search answers from saved
context.

## Consequences

A clarification can complete the original task. Information from a private
service can also reach a different service in a later query, including a
search that needs no approval. The privacy guide describes this behavior.

## Supersedes

This replaces the limits on tools and follow-ups after a read in the
[connector decision](2026-12-23-agent-connectors.md). The per-connector
access choices and [Bypass rules](2026-12-29-agent-bypass-review.md) still apply.
