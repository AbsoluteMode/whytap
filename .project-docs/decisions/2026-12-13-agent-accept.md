---
id: agent-accept-2026-12-13
type: decision
title: Review a single integration call in the island
summary: Accept mode separates drafting from execution and binds a single ⌥Y or ⌥N to the displayed request.
status: confirmed
tags: [agent, integrations, permissions, telegram]
canonical_for: [agent-accept-mode]
verified_at: 2026-12-13
sources:
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AcceptTurn.swift
    confirmed_at: 2026-12-13
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AcceptTurnTests.swift
    confirmed_at: 2026-12-13
related: [2026-11-29-agent-harness-integrations.md, 2026-11-27-agent-harness-cli.md]
---

# Accept mode

The owner asked to see the recipient and text before sending a Telegram message,
with ⌥Y and ⌥N in Whytap. A prompt asking a normally configured agent to wait
cannot enforce this. A harness may already have permission to send.

Accept mode uses a fresh proposal with the chosen harness and model. The CLI
runs without its normal MCP setup or shell. Whytap takes enabled, directly
reachable transports from the harness inventory, retains them in memory and
checks the requested tool against the server catalog. A hosted connector that
requires the harness's private login is unavailable. The regular Agent session
and the background To-do check keep their existing routes.

A read-only Telegram chat lookup resolves a name or recent handle to one ID
before review. The service search matches part of a name, so since 2026-12-15 an
exact name wins over longer ones: otherwise a group without a handle whose name
is part of another could never be addressed. Two equal names still stop the
request. The ID stays internal. The model never receives chat previews
or the contents of the approved read. The card shows a name, optional handle
and either literal text, a server file with optional caption or a read count.
Other operations show their tool
and complete arguments. Only the matching request can release the frozen call.
Cancellation consumes it. An uncertain reply is never retried automatically.

The first version handles one operation per request. A follow-up must include
the whole request because a regular session could carry different permissions.
A confirmed operation can still finish after its card closes.
