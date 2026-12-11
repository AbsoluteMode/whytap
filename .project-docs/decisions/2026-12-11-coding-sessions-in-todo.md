---
id: coding-sessions-in-todo-2026-12-11
type: decision
title: The user's coding sessions at the top of To-do, read from the tools' own records
summary: To-do shows the sessions the user started in Claude Code (desktop app) and Codex as rows above the tasks, with a name and a state (working, needs you, ready for review, finished); a finished turn is announced once in the island and a click opens exactly that session. The first slice only reads what the tools already keep on this Mac, installs no hooks and answers nothing.
status: confirmed
tags: [planner, todo, agents, sessions, claude-code, codex, notify, hover]
canonical_for: [coding-sessions]
verified_at: 2026-12-11
sources:
  - type: user-confirmed
    reference: On 2026-12-11 the owner asked Whytap to track his tasks across Antigravity, Codex and Claude Code - see every session with a name, know whether it needs an action or a confirmation from him, is done or waits for review, notify him, open that exact session on click, answer yes/no or a choice from Whytap, and leave out subagents a main session spawns. Asked whether sessions started by his orchestrator should be listed, he answered "Скрывать" (hide them).
    confirmed_at: 2026-12-11
  - type: user-confirmed
    reference: On 2026-11-30 the owner dropped a separate surface for agent events in favour of the existing To-do panel (see 2026-11-30-smart-todo.md).
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/CodingSessions/CodingSessionStore.swift
    confirmed_at: 2026-12-11
  - type: repository
    reference: Sources/Sidekey/CodingSessions/ClaudeDesktopSessions.swift
    confirmed_at: 2026-12-11
  - type: repository
    reference: Sources/Sidekey/CodingSessions/CodexSessions.swift
    confirmed_at: 2026-12-11
  - type: repository
    reference: Tests/SidekeyTests/CodingSessions/CodingSessionsTests.swift
    confirmed_at: 2026-12-11
related: [2026-11-30-smart-todo.md, 2026-11-30-todo-connectors.md, 2026-10-19-script-notifications.md]
---

# The user's coding sessions at the top of To-do

## Context

The owner runs many sessions at once in Claude Code, Codex and Antigravity and
loses track of which one waits for him. He asked for one place that names every
session, says what it waits for, notifies him, opens the exact session and lets
him answer a confirmation or a choice without switching.

## Decision

Slice 1 (this change), off by default behind Settings → Features → To-do →
Show my coding sessions:

- Rows above the tasks in the existing To-do panel: tool and folder, the
  session's own name, a state line. States: Working, Needs you, Ready for
  review, Finished. What waits for the user comes first.
- Sources are the tools' own local records, read every five seconds:
  Claude Desktop's `claude-code-sessions/…/local_<uuid>.json` (title, open
  turn, the one-line outcome of the last turn and its category, the question a
  turn ended with, when the session was last in front) and Codex's
  `state_<n>.sqlite` thread index plus the last turn boundary in the thread's
  event file (`task_started`, `task_complete`, `turn_aborted`).
- Only sessions the user started: Claude records with `spawnedFrom`
  (started by another session, which covers the owner's orchestrator), a
  `scheduledTaskId` or archived are skipped; Codex threads must be
  `thread_source = user` from the app or CLI, without a parent, an agent path
  or a programmatic originator (`codex exec`, Claude Code's Codex plugin,
  Harness Link). Subagents never reach the list in either tool.
- One island notice per finished turn, through the existing Notify hub, with
  the tool's logo and the link to that session (`claude://code/continue?session=local_…`,
  `codex://threads/<id>`). No notice on the first pass after launch, for a turn
  the tool already marks as read, or for the session that is in front right now.
- A click opens the session. A finished row then leaves the list until the
  session's next turn; an open question stays until it is answered there.
- Whytap stores nothing about sessions except which finished turns the user
  dismissed (session ID and turn mark in preferences). Nothing is logged.

## Why

- **Read, do not hook, first.** Both apps already write everything the list
  needs, including Claude Desktop's own classification of a finished turn
  (completed, review ready, blocked with the question). Reading it needs no
  change in the user's Claude Code or Codex configuration, cannot break a
  session and works for sessions started before the switch was turned on.
  Hooks are needed only to answer a prompt, which is the next slice.
- **To-do, not a new surface**, as decided on 2026-11-30. Sessions are not
  written into the task file: they change every few seconds, dozens appear
  per day, and a task's history holds 12 lines and https links only. The
  rows are a projection that lives in memory.
- **Hide what the user did not start.** The owner chose this for his
  orchestrator's sessions; the same rule removes scheduled runs and headless
  calls, which are most sessions on his Mac (101 of the last 150 Claude Code
  transcripts were programmatic).
- **A Codex turn that ended is "Ready for review".** Codex records no mark
  for "asks the user", and guessing from the last sentence would mislabel
  results. Claude Desktop does record it, so "Needs you" is shown only there.

## What was checked

- Hooks from `~/.claude/settings.json` do run in Claude Desktop's Code tab
  (a SessionStart hook fired in the session that built this). Kept for slice 2.
- On the owner's Mac one day of records gave 11 Claude and 6 Codex sessions;
  both scans together took under 0.2 s; states matched what the apps showed.
- The outcome of a Claude turn is written a few seconds after the turn ends.
  Without a grace period the first pass announced "Finished" and the next one
  "Needs you" for the same turn; a turn whose outcome is not written yet is
  therefore shown as working for up to 45 seconds.
- Antigravity records only running or idle per conversation, has no link to a
  conversation and no approval mark on disk. Not included in this slice.

## Rejected

- Writing sessions into the To-do file as tasks: too much churn, and the
  12-line history and https-only links do not fit.
- Hooks as the only source: needs configuration changes before anything is
  shown and misses sessions already running.
- A Whytap-owned `codex app-server` client: a second client does not receive
  another client's approval requests, and listing is cheaper from the index.
- Naming sessions with a model: the tools already name them.
- Showing sessions started by other sessions with a filter: the owner chose
  to hide them.

## Next slices (not built)

- Answering from Whytap for Claude Code: a permission prompt (yes/no) and a
  question with options, through Whytap's own hooks installed reversibly. A
  missing or late answer must fall through to the tool's own prompt and never
  allow anything by itself. Needs a live test of two prompts at once and of an
  answer given in the tool while the card is up.
- Antigravity: running or idle only, and opening the app.
- Terminal sessions of Claude Code and Codex: listed today only where the
  tool's index has them (Codex CLI); no way to focus a terminal tab.

2026-12-11 · branch `feature/session-tasks`
