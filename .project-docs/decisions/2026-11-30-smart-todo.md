---
id: smart-todo-2026-11-30
type: decision
title: To-do tasks from the user's services, opened in place and handed to the Agent
summary: Instead of a new surface for agent events, a To-do task can carry where it came from (source, sender, link, ref, summary) and a history of at most 12 lines; the list shows top-level tasks as one line each, a click opens a task in place with its subtasks, and only local test builds offer Ask agent for the next request.
status: confirmed
tags: [planner, todo, agents, connectors, hover, agent]
canonical_for: [smart-todo]
verified_at: 2026-12-15
sources:
  - type: user-confirmed
    reference: The owner asked to remove the unfinished Ask agent action from public To-do builds.
    confirmed_at: 2026-12-15
  - type: repository
    reference: scripts/build-dmg.sh
    confirmed_at: 2026-12-15
  - type: user-confirmed
    reference: On 2026-11-30 the owner dropped a separate event-card surface for the Agent ("no new functionality, take the existing To-do") and described the task - the completion circle stays; a click on the task opens its details and the thread of what was done and what it waits for; subtasks leave the list and live in the details; a button puts the task with all its inputs into the context of the next Agent request. After a native mock in the real To-do panel he approved it and added that he would not keep very long chains, because those are already other tasks.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/WhytapCaseKit/PlannerTodoTree.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoHoverView.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoAgentContext.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/WhytapCaseKitTests/TodoDetailsTests.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/SidekeyTests/Planner/SmartTodoHoverTests.swift
    confirmed_at: 2026-11-30
related: [2026-11-03-todo-tree.md, 2026-11-03-todo-helper.md, 2026-10-20-todo-hover.md, 2026-10-19-script-notifications.md, 2026-11-30-todo-connectors.md, 2026-11-30-todo-polling.md]
---

# To-do tasks from the user's services

## Context

The Agent runs on the user's Claude Code or Codex and reaches their mail,
messengers and trackers through that harness. What it finds needs a place the
user already looks at. A separate stack of event cards under the notch was
mocked first (messenger-like chat, artifact beside the card); every new
integration and every attachment case made that surface heavier, and the owner
stopped it: the existing To-do should carry these items.

## Decision

On 2026-12-15 the owner asked to withdraw Ask agent from public builds while
it is unfinished. After 2.2.35, only local installs marked by build-dmg.sh
offer the row button and menu action. Tasks, their details and service checks
remain available in public builds.

- A task has optional `details`: `source`, `from`, `link` (https, no
  credentials), `ref`, `summary` and `log`, a history of at most 12 one-line
  entries (time, text, optional source and sender). Plain tasks have no
  `details` key, so their file shape is unchanged.
- `todo add --json` and `whytap_todo_add` accept these fields and `note` (the
  first history line). A task with the same source and ref is the same task:
  it is not added again under another title and not after the user closed it.
- `todo log` and `whytap_todo_log` append one history line. A full history
  refuses the line with `log_full`. What a task waits for stays in `status`.
- Hover lists top-level tasks only. The source's mark and the sender sit on a
  line above the title; the status and "N steps" below it (the owner asked for
  this order and for a count that says what it counts, 2026-11-30). A click on the title opens the task
  in place (one at a time; closed again when the panel reopens): summary,
  history, Open in <source>, Add a step, then its subtasks as indented rows.
  The circle alone completes a task. The folder chevron is gone.
- In local test builds, Ask agent on a hovered top-level row marks the task for the Agent and opens
  the Agent's text field at once; the orb takes the Agent colours and shows the
  count of marked tasks, the field's hint says "Ask + 1 task…" (the owner asked
  for a plain button and a visible attachment on the orb, 2026-11-30). The
  button is an overlay, so it takes no width from the title. The next Agent request carries the marked open tasks as text
  (title, id, status, source, link, summary, history, steps with ids), labelled
  as evidence rather than instructions, and the marks are cleared. Marks live in
  memory, at most five.
- A mark lives only for the question being asked (owner, 2026-11-30: a count
  left on the orb after an accidental click, or after an agent closed the task,
  would be forgotten there). It is dropped when the Agent goes idle without a
  request (the field was closed), a Drop starts, the task is closed by the
  user or an agent, the Agent's field does not open, or 120 seconds pass.

## Why

One list keeps one archive, one lock, one backup section and the agent API
that already exists; a second surface would need its own storage, dismissal
rules and a way to turn an event into a task anyway. Opening in place keeps
today's panel, size and glass, which the owner asked for after seeing a
redrawn one. The history limit is the owner's rule that a long chain is
another task; refusing the thirteenth line makes an agent start that task
instead of silently losing the oldest lines. Matching by source and ref lets
a periodic check run again without duplicates when the model words the title
differently, and keeps a closed thread closed. The Agent gets the task as
prompt text, not as a tool call, so it works the same on Claude Code and
Codex and nothing runs until the user sends a request.

## What was tested

Add from JSON with every field and the first history line; plain steps without
a details key; the same source and ref retitled, after closing and in another
source; log by id prefix with source and sender, twelve lines then `log_full`
with nothing changed; log on a plain task; an unknown id leaving the file
byte-identical; refused links (http, credentials, file), over-long fields,
wrong types and unknown keys without creating the file; empty fields meaning
no details and the flat `titles` form kept for an older running app; an
unrelated offline edit keeping the stored history; the archive validator on
empty details, http links, multi-line fields and thirteen lines; in the app,
one line per top-level task, opening and closing, a subtask not opening on its
own, a history line arriving while the task is open, a fresh launch reading
the same details; marks toggling, a closed task left out, the prompt's
content, one-time use, the five-task limit and marks for deleted tasks; a mark
dropped by closing the field, by a Drop, by an agent closing the task, by time
and when the field does not open, and kept through a sent request;
source mark names; offscreen renders of the list and an opened task at 322 pt.
Not tested: the installed app, real pointer input, a real Agent turn with a
marked task, brand glyphs from the app bundle (the test bundle has none, so
renders show letters).

## Rejected

- A stack of event cards with a chat and an artifact pane: a new surface with
  its own rules for every integration; stopped by the owner.
- A separate details screen replacing the list: the owner asked to keep the
  To-do panel as it is and change what is inside the rows.
- Dropping the oldest history lines when full: loses the start of the thread
  without telling the agent to open a new task.
- Matching connector tasks by title only: a model rewords titles between
  checks.
- Persisting the Agent marks: a mark left from yesterday would ride along
  with an unrelated request.

Not in this change: connectors in Settings, their rules, the periodic check
with its own harness and model. Rollback: an older build loads archives with
`details` (it ignores the field) but drops it when it saves.
