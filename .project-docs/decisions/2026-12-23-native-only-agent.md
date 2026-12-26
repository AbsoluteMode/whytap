---
id: native-only-agent-2026-12-23
type: decision
title: Use only Whytap Agent for interactive requests
summary: Right Command uses a provider API key and a dedicated Agent model. Previous CLI choices require explicit setup.
status: confirmed
tags: [agent, settings, provider, migration]
canonical_for: [interactive-agent-provider]
verified_at: 2026-12-23
sources:
  - type: user-confirmed
    reference: On 2026-12-23 the maintainer chose Whytap Agent with a provider API key and removed Claude Code, Codex and the harness selector from the interactive Agent.
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/AppDelegate.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-23
related: [../project.md, 2026-12-23-agent-connectors.md]
---

# Use only Whytap Agent for interactive requests

## Context

Right Command previously offered three ways to answer text and voice requests.

## Alternatives

Keeping the selector would retain the two coding clients. Automatically
using an older saved model could charge a different account.

## Decision

Use Whytap Agent directly with the user's OpenAI, Anthropic or OpenRouter key.
Show the same Agent model controls in Features and Keys & models.

## Rationale

The model and provider determine where the request goes and who bills it.

## Sources

The maintainer's decision and the dispatch and provider implementations
are listed above.

## Comments and objections

A saved key alone does not establish consent to use it for an Agent request.

## Resolution

Keep existing Whytap Agent settings. If Claude Code or Codex was selected,
wait for explicit Agent model setup before sending a request.

## Consequences

The Agent uses its built-in tools and [connectors](2026-12-23-agent-connectors.md)
the user approves. Voice input keeps its speech route.
To-do connectors, Case registrations and external Whytap plugin connections
remain independent.

## Supersedes

This replaces the [interactive harness choice](2026-12-19-whytap-harness.md).
