---
id: agent-connectors-2026-12-23
type: decision
title: Let coding clients prepare connectors for Whytap Agent
summary: Claude Code and Codex can propose a folder or MCP server. The user reviews it and chooses access per connector. Telegram sends require one-time confirmation.
status: confirmed
tags: [agent, connectors, mcp, privacy, settings]
canonical_for: [agent-connector-setup, agent-connector-batch-reads]
verified_at: 2026-12-23
sources:
  - type: user-confirmed
    reference: On 2026-12-23 the maintainer requested connector setup through Claude Code or Codex, visible status and answers from connected services during calls.
    confirmed_at: 2026-12-23
  - type: user-confirmed
    reference: The maintainer chose access per connector, automatic read access on connection and explicit confirmation for each Telegram send.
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
related: [2026-11-26-agent-sources.md, 2026-11-27-agent-sources-gated.md, 2026-12-23-native-only-agent.md, 2026-12-27-personal-connectors.md, 2026-12-29-agent-bypass-review.md, 2026-12-30-agent-connector-continuity.md]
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
The user reviews the requested data and the command, address or folder
before connecting, then enters any required credentials in Whytap.
Approved coding clients can inspect status through the plugin. These setup
operations are excluded from the native Agent's tool list.

The connector row owns the access decision. New connections and previously
enabled connectors start in **Read only**. Disabled connectors stay **Off**.
Whytap evaluates each new tool list under the current access mode.

Compatible Telegram servers also offer **Ask before sending**. Chat lookup,
search, reading and `download_media` run without prompting in this mode.
By default, `send_message` and `send_file` require one decision on the
recipient and payload. [Bypass](2026-12-29-agent-bypass-review.md) skips
this step. Turning off **Allow file edits and commands** limits enabled
connectors to reads.

For a spoken name, use the same connector’s available list_chats read.
Compare the full name after folding case, Cyrillic yo, spaces and dashes.
A unique match supplies the actual title and chat ID for review. Pin that
ID to the reviewed send. Keep previews out of the model context. Missing,
ambiguous or truncated results stop before delivery. Explicit IDs and
handles already identify the destination. A connector without chat lookup
keeps its ordinary send contract.

The [connector continuity decision](2026-12-30-agent-connector-continuity.md) supersedes the following limits on tools and follow-ups.

Whytap Agent uses its selected provider directly. It plans independent reads
before receiving any connector content. After one connector returns content,
further reads may use only that connector. If that connector is Telegram,
the user may confirm a send through the same connection when its mode allows.
After several connectors return content, only the answer remains. The next
question starts with fresh context.

## Rationale

Starting a local MCP server runs code with the user's permissions, so
the setup review precedes launch. A single access choice covers changes
in the server's tools. Each send still needs a decision because the
recipient and content are known only at that point.
Keeping setup separate also lets the coding client close after configuration.
An independent query per service lets the model compare results without
giving one service's response control over what another receives.

## Consequences

The user must scope each service's account or server to the intended data.
The selected model receives read results. A connector requiring credentials
available only within a coding client needs separate access for Whytap.
To-do checks and Case grants remain independent.

## Supersedes

This replaces the [disabled state](2026-11-27-agent-sources-gated.md)
and the [per-tool approvals](2026-11-26-agent-sources.md). It extends
the single-source rule to independent reads planned together.
