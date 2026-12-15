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
turn/start the existing CLI path can run the request once. After dispatch,
a missing response could mean an action ran, so automatic replay is unsafe.
Claude Code accepts consecutive stream-json inputs and ends each turn at
result. Approval proposals and unattended checks keep separate processes.

Previews are provisional. A tool step replaces the preview, and only the
completed answer provides actionable cards and history. Shortcuts expand
only on explicit commands. An instruction saved by the user has the same
permissions as an ordinary request. Never treat a previous action as consent
to repeat it.

## Fast answers in Accept mode

Listing integrations before each draft delayed even self-contained answers
and made them depend on connector health. Ask for a direct answer, service
hint or discovery request first. Resolve actions against live, enabled
transports and the tool catalog. Never store credentials or permissions
in a cross-turn cache. Keep one review for one exact operation.

Run the proposal in a fresh CLI with short Whytap instructions. Claude uses
restricted mode, no skills and no auto-memory for this call. Codex ignores
project docs for the draft. Whytap disables Codex memory injection and
generation on interactive turns too. Older thread IDs are ineligible because
the previous transcript may already contain the personal summary. Retain the
existing CLI home for authentication. Global Codex AGENTS.md can still load.
This is context selection, not a filesystem sandbox.

Local timings distinguish a Codex thread start or Claude text delta, first
complete proposal, live inventory and card readiness. Total completion can
include human review time. Do not log prompts, credentials or server details.

## Default plugin and screen questions

The isolated draft could neither discover Whytap nor see the requested
display. Keep the isolation. Derive a compact command index from the same
plugin catalog that powers `whytap mcp`. Load detailed instructions and
schemas when selected. The packaged helper runs only for an approved call.
This prevents replacing the app through a same-named external integration.

For explicit screen questions, send a single fresh frame without other
context to a new answer-only call. This keeps pixels out of action proposals.
Claude accepts image blocks. Codex requires a path while stdin carries text,
so a private, bounded FIFO supplies bytes without storing a screenshot.
