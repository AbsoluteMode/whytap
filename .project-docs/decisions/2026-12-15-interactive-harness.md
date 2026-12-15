---
id: interactive-harness-2026-12-15
type: decision
title: Reuse the interactive Agent conversation
summary: Warm the selected local CLI on a gesture, keep one compatible conversation, and never retry a dispatched action.
status: confirmed
tags: [agent, performance, permissions]
canonical_for: [interactive-harness-lifetime]
verified_at: 2026-12-15
sources:
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/InteractiveHarness.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/InteractiveHarnessTests.swift
    confirmed_at: 2026-12-15
related: [2026-11-27-agent-harness-cli.md, 2026-12-13-agent-accept.md]
---

# Reuse the interactive Agent conversation

Resuming a transcript in a new process still pays the cost of CLI setup.
Right Command can overlap startup with composing or dictation. It sends no
prompt until submission. A matching follow-up uses the same local child and
thread. Switching the model, workspace, integrations or action policy requires
a new child before sending. The conversation still expires after 15 minutes.
Cancellation discards the child so a late reply cannot reach another request.

Codex uses app-server over stdin and stdout. Whytap checks the returned
sandbox and approval settings before sending input. If startup fails before
turn/start the existing CLI path can run the request once, in Bypass mode or
with actions off; a turn that asks reports the error, because that path cannot ask. After dispatch,
a missing response could mean an action ran, so automatic replay is unsafe.
Claude Code accepts consecutive stream-json inputs and ends each turn at
result. Unattended checks keep separate processes.

A turn that asks before actions (the default, see
[2026-12-13-agent-accept.md](2026-12-13-agent-accept.md)) uses this same warm
process. Codex then runs with reviewer `user`, its questions become cards and
the stall deadline waits for the answer. A question outside a submitted turn
is declined.

Previews are provisional. A tool step replaces the preview, and only the
completed answer provides actionable cards and history. Shortcuts expand
only on explicit commands. An instruction saved by the user has the same
permissions as an ordinary request. Never treat a previous action as consent
to repeat it.

## Codex memory

Whytap disables Codex memory injection and generation on interactive turns.
Older thread IDs are ineligible because the previous transcript may already
contain the personal summary. Retain the existing CLI home for authentication.
Global Codex AGENTS.md can still load. This is context selection, not a
filesystem sandbox.

## Default plugin and screen questions

A compact command index comes from the same plugin catalog that powers
`whytap mcp`, so both harnesses know what Whytap can do.

`/screen` asks for one frame through the screen tool of the conversation.

## Removed with Accept mode

The first version also had an isolated draft (Accept mode) with its own fast
path: no integration inventory for direct answers, a separate answer-only call
with the frame attached (an image block for Claude, a private FIFO for Codex).
Accept mode was removed on 2026-12-15 in favor of asking inside the normal
conversation, where the Agent already has its integrations and the screen tool.
