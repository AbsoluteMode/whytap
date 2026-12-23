---
id: agent-connectors-2026-12-23
type: decision
title: Let coding clients prepare connectors for Whytap Agent
summary: Claude Code and Codex can propose a local folder or MCP server. The user reviews it in Whytap. The native Agent can combine independent reads in one answer.
status: confirmed
tags: [agent, connectors, mcp, privacy, settings]
canonical_for: [agent-connector-setup, agent-connector-batch-reads]
verified_at: 2026-12-23
sources:
  - type: user-confirmed
    reference: On 2026-12-23 the maintainer requested connector setup through Claude Code or Codex, visible status and answers from connected services during calls.
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/WhytapCaseKit/AppControlMCPServer.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/Settings/Features/AgentSourcesSettings.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/Assistant/Connections/SourcesController.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentSources.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-23
related: [2026-11-26-agent-sources.md, 2026-11-27-agent-sources-gated.md, 2026-12-23-native-only-agent.md]
---

# Let coding clients prepare connectors for Whytap Agent

## Context

A person on a call can ask whether a fix worked. The release time might be in
a team chat and the numbers in a reporting database. Each service needs its
own access, and the user wants to configure it in their usual coding client.

## Decision

Enable the existing MCP client and folder reader in **Settings → Features →
Agent → Connectors**. Claude Code or Codex can submit a proposal. Whytap
holds it in memory until the user accepts or declines it or quits the app.
The user checks the command, address or folder before Whytap starts it,
enters credentials locally and approves read tools on custom servers.
Approved coding clients can inspect status through the plugin. These setup
operations are excluded from the native Agent's tool list.

Whytap Agent uses its selected provider directly. It plans independent reads
before receiving any connector content. After one connector returns content,
further reads may use only that connector. After several return content,
only the answer remains. The next question starts with fresh context.

## Rationale

Starting a local MCP server runs code with the user's permissions. Reviewing
its tools after launch would be too late to decide whether to run it.
Keeping setup separate also lets the coding client close after configuration.
An independent query per service lets the model compare results without
giving one service's response control over what another receives.

## Consequences

The user must scope each service's account or server to the intended data.
The selected model receives read results. A connector requiring credentials
available only within a coding client needs separate access for Whytap.
To-do checks and Case grants remain independent.

## Supersedes

This replaces the [disabled state](2026-11-27-agent-sources-gated.md) and
extends the [single-source rule](2026-11-26-agent-sources.md) to reads
planned together.
