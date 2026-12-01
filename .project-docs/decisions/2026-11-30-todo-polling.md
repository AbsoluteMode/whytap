---
id: todo-polling-2026-11-30
type: decision
title: To-do asks a service itself and calls a model only for new items
summary: For a service Whytap can reach the way the harness does, it reads the server's launch settings into memory, learns once (one harness turn) which read-only tool lists new items, then calls that tool directly at the connector's own pace and runs a model check only when an item is new or changed.
status: confirmed
tags: [planner, todo, connectors, mcp, polling, privacy, harness]
canonical_for: [todo-polling]
verified_at: 2026-11-30
sources:
  - type: user-confirmed
    reference: On 2026-11-30 the owner asked for "observability" - each connector has its own polling frequency and tools that report changes, and for most connectors events are pulled without an LLM by asking their MCP server whether anything changed. Told that this needs Whytap to read server commands and environment (possibly tokens) from the harness configuration, he answered "Yes, read".
    confirmed_at: 2026-11-30
  - type: experiment
    reference: 2026-11-30 on the owner's Mac - MCPDirectClient read tools/list from telegram (stdio, 3 read-only tools) and mvs-atlassian (streamable HTTP with headers, 58); with Claude Code one learning turn chose list_chats {limit 20, unread_only true} with id field id for telegram and jira_search with a JQL using {since_minutes} and id field key for mvs-atlassian, and the trial asks answered.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/MCPDirectClient.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoPolling.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoCheckRunner.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/SidekeyTests/Planner/TodoPollingTests.swift
    confirmed_at: 2026-11-30
related: [2026-11-30-todo-connectors.md, 2026-11-30-smart-todo.md, 2026-11-29-agent-harness-integrations.md]
---

# To-do asks a service itself

## Context

The check of the user's services ran a model turn every N minutes whether or
not anything had changed. The owner wants each connector polled at its own
frequency without an LLM where that is possible.

MCP has no general "what changed" call: every server has its own tools and
arguments. And some services cannot be called by Whytap at all: a claude.ai
connector is reached through Anthropic inside Claude Code, and a server the
harness signs in to (OAuth) has its token inside the harness.

## Decision

- `HarnessIntegration.launch` (`MCPLaunch`) holds how the harness starts or
  reaches a server: stdio command, arguments, environment and folder, or an
  https URL with the server's own headers. It is decoded from the same answers
  Whytap already reads (`mcp_status`, `codex mcp list --json`), lives in memory
  only and prints as hidden. Nil when only the harness can reach the server.
- A chosen service with a launch is settled once: Whytap reads `tools/list`
  itself, keeps tools marked `readOnlyHint` and not `destructiveHint`, and asks
  the harness in one turn (no tools) which of them lists new items, with which
  arguments and which field identifies an item. The answer is accepted only
  for one of those tools, and kept only if a trial ask answers.
- After that Whytap calls that one tool directly at the connector's own pace
  (1, 5, 15, 30 or 60 minutes; 5 by default). Items are told apart by the id
  field plus a hash of the item's content, so a chat with a new message or an
  issue that changed counts as new again. Without an id field the whole answer
  is one item.
- New items wait on the connector and go into the prompt of a model check that
  covers only the services that have something new. A service without a recipe
  keeps the user's "Check every" interval, with the reason shown in its row.
- A failed ask is retried at the pace and the next one reads from the last
  answered ask. After a failed check, found items wait ten minutes, so a
  signed-out harness is not called every minute.
- The row shows the tool used; its menu changes the pace and can learn again.

## Why

Asking is cheap and a model is not: with a recipe the model runs once to learn
and then only when there is something to judge. The recipe is written by the
harness because only a model can read a server's tool descriptions, but it
cannot make Whytap act: Whytap itself checks that the tool is read-only and
calls nothing else. The content hash was added after the live trial showed
that an unread Telegram chat keeps its id when a new message arrives.

Reading launch settings is the price: they are the user's own harness
configuration and can hold tokens. Keeping them in memory, never in defaults
or logs, and reading them only from answers the harness already gives, keeps
the "keys never reach logs or files" invariant.

## Tested

- `TodoPollingTests`: read-only tools from `tools/list`; a recipe is accepted
  only for such a tool; window placeholders; new and changed items; whole
  answer comparison and error answers; launch settings parsed for both
  harnesses and never printed; the direct client against a shell MCP server
  (environment passed, error answer, a server that cannot start); event-stream
  bodies; a whole look with fakes (learn once, ask at the pace, model only on
  new items and only for that service, harness-only service on the interval,
  failed ask, failed check with a wait, a service that cannot be asked, a
  recipe whose trial ask fails, state after a relaunch and old saved data).
- Live, see sources.

## Rejected

- A recipe typed by the user: nobody knows a server's tool arguments by heart.
- Calling the model on every poll with a smaller prompt: still a model per poll.
- Comparing ids only: misses a new message in a known chat.
- Parsing the harness's configuration files for launch settings: the harness
  already reports them, resolved.
- Asking claude.ai connectors directly: Whytap has no way to sign in to them.

## Not covered yet

- A whole look in the running app on the owner's Mac (the live trial ran from
  a test and wrote nothing to To-do).
- A service whose answer changes on every ask (a clock, a counter) would call
  the model every time; nothing detects that yet.
- Remote servers that need OAuth through the harness.

Date: 2026-11-30.
