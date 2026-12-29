---
id: agent-accept-2026-12-13
type: decision
title: The Agent asks in the island before it acts
summary: Asking is the default for every action that sends, changes, deletes or runs something; reading never asks; Bypass mode removes the cards.
status: confirmed
tags: [agent, integrations, permissions, telegram]
canonical_for: [agent-accept-mode, agent-bypass-mode]
verified_at: 2026-12-17
sources:
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentActionPolicy.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/CodexApprovals.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/ClaudeActionGate.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentAskingTurnTests.swift
    confirmed_at: 2026-12-15
related: [2026-12-19-whytap-harness.md, 2026-12-15-interactive-harness.md, 2026-11-29-agent-harness-integrations.md, 2026-11-27-agent-harness-cli.md, 2026-12-29-agent-bypass-review.md]
---

# The Agent asks before it acts

## Context

The owner asked to see the recipient and text before a Telegram message is
sent, with ⌥Y and ⌥N in Whytap. The first version (2026-12-13) was a separate
Accept mode: a fresh draft without tools, memory, screen, files or web, one
action per request, executed by Whytap itself. On 2026-12-15 the owner decided:

1. Asking is how the Agent works by default, not a mode to turn on.
2. The Agent keeps everything it can do: memory of the conversation, screen,
   files, web, integrations, several actions per request.
3. The exception is **Bypass mode**, off by default, with a warning that it will
   not ask about anything.
4. Reading never asks; only writing does. The cards must not pester people.

## Decision

The harness itself stops before an action, and Whytap shows the question.

- **Claude Code**: `--permission-mode manual --permission-prompt-tool stdio`. The
  question comes as `can_use_tool` on stdout, the answer goes to stdin.
  `--permission-prompts host` without the stdio tool refuses instead of asking.
- **Codex**: `codex app-server` instead of `codex exec`, which cannot ask.
  Approval policy `on-request`, reviewer `user`, sandbox `workspace-write` limited
  to the Agent's folder without network. MCP servers get
  `default_tools_approval_mode="writes"`. Threads are shared with `exec`, so
  switching modes keeps the conversation. Both harnesses ask from the one warm
  process of the conversation (`InteractiveHarness`).
- **What asks** (`AgentActionPolicy`). Reading is allowed: the server marks the
  tool as read-only, or an unmarked tool's name starts with a reading verb and
  holds no changing word. `curl` with one https address and harmless options and
  listing `gh` commands are allowed, alone or piped into a text filter; any
  redirect, substitution or second command asks. Ordinary drafts and AGENTS.md
  are allowed. A request to change a harness control file, link or rename
  destination outside that exception asks even inside the workspace.
  Whytap's own tools are free except the ones that set something. Everything
  unknown asks.
- **The card** shows every argument. A recipient given as an id is named from the
  integration's earlier answers (`AgentNameIndex`). Telegram uses only explicit
  chat listings from the same connection. Message and sender ids can overlap
  chat ids. Missing or conflicting records leave the literal target visible.
- **No pestering**: the prompt tells the Agent not to ask in words as well, to use
  one call instead of several, and to stop after a refusal.
- **⌥Y and ⌥N** are registered for the time a card is shown and work from any app.
  The card used to take keyboard focus, which by default would interrupt typing
  elsewhere, and stopped hearing the keys after a click in another window. A Yes
  in the first half second is ignored.
- **Waiting is not a stall**: the 120-second watchdog is held while a card waits.
- **Bypass mode** is the earlier behavior: Claude Code `auto`, Codex `auto_review`.
  Not the CLIs' full bypass, which the owner rejected on 2026-11-27.

A refused action is returned to the Agent as refused and the turn goes on.
Closing the answer refuses what waits and stops the turn.

## Why

A prompt asking the Agent to wait cannot enforce anything, so the stop has to be
in the harness. Both harnesses have a protocol for it, which keeps all of their
abilities; the separate draft had to remove them to be safe.

## What was tested

Live with Claude Code 2.1.347 and codex-cli 0.177.4 and a made-up mail service
(`AgentHarnessIntegrationTests`): reading passes without a card, sending stops,
the card waits past the watchdog, a refusal sends nothing, a Yes sends once, the
conversation resumes, files outside the Agent's folder stop.

Claude Code's command sandbox (`sandbox.enabled`) would make local commands
silent as in Codex. It did not start in the test environment
(`sandbox_apply: Operation not permitted`), so it is not used, and Claude Code asks
about more commands than Codex.

## Workspace trust (2026-12-17)

Drafts can outlive a session. Loading their directory as a trusted project
would let a previous write change which questions reach Whytap. All Claude
Code turns and discovery in that directory use `--setting-sources user`.
Codex gets a per-process `projects` override marking the canonical directory
untrusted, including on resume and exec fallback. User integrations and the
chosen approval mode stay in place. The file policy covers requests received
from the harness. It cannot intercept sandbox writes the harness handles
internally.

Retired commands are classified before selection, history and dispatch,
including punctuation and underscore spellings. Only a neutral title and
local reply survive.

## Known limits

- Rules the user allowed in their own Claude Code or Codex settings do not ask.
- A server that marks a changing tool as read-only is believed.
- A GET request can carry data in its address; the same was already true of the
  harnesses' own web tools.
- A Codex plugin's server takes no override and keeps Codex's default, which
  asks about tools without a read-only mark.

## Rejected

- The separate draft of 2026-12-13: safe, but without memory, screen, files and web.
- Asking only in words through the prompt: not enforceable.
- A blocking MCP tool of Whytap's own that the Agent must call first: the Agent could
  act without calling it.
- Asking about every tool: the owner refused cards for reading.
