---
id: todo-connectors-2026-11-30
type: decision
title: To-do checks the user's services on a timer, reading only
summary: Connectors live in To-do's settings - the user picks a harness (Claude Code or Codex) and a model apart from the Agent's, switches on its integrations, writes a rule for each and picks the interval; one turn checks them all and can only read the chosen services and write To-do.
status: confirmed
tags: [planner, todo, agents, connectors, harness, privacy, settings]
canonical_for: [todo-connectors]
verified_at: 2026-11-30
sources:
  - type: user-confirmed
    reference: On 2026-11-30 the owner asked that all connectors sit in To-do's settings, that a user with Claude Code or Codex can write custom ones and rules, that the model and harness for To-do are chosen separately, that the user picks the check frequency and that the agent polls efficiently. He approved a settings mock with a connectors list, a rule field per connector, a "write your own" prompt and a Checking group.
    confirmed_at: 2026-11-30
  - type: trace
    reference: Claude Code 2.1.x, 2026-11-30 - with --permission-mode dontAsk, --allowedTools mcp__claude_ai_Gmail__list_labels and the built-in tools in --disallowedTools, list_labels reached the service, list_drafts (read-only but not listed) was denied by permissions, and Bash and WebFetch were absent from the session. mcp_status reports every tool with annotations (readOnly, destructive, openWorld).
    confirmed_at: 2026-11-30
  - type: user-confirmed
    reference: Asked on 2026-11-30 whether the check stays on Claude Code only, the owner answered that Codex is needed too.
    confirmed_at: 2026-11-30
  - type: trace
    reference: codex-cli 0.171.0, 2026-11-30 - with approval_policy never, a write tool of the whytap server reached the server by default; with mcp_servers.whytap.default_tools_approval_mode writes it failed with 'MCP tool call requires approval, but approval policy is never' while a read-only tool worked; tools.<name>.approval_mode approve let one named write tool through; enabled_tools hid the rest; with features.plugins, apps, shell_tool, unified_exec and agents.enabled false and web_search disabled the model had no shell, web search or plugin servers, a server with enabled false was absent and a chosen server could be read.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoConnectors.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoCheckRunner.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Settings/Features/TodoConnectorsSection.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/SidekeyTests/Planner/TodoConnectorsTests.swift
    confirmed_at: 2026-11-30
related: [2026-11-30-smart-todo.md, 2026-11-29-agent-harness-integrations.md, 2026-11-27-agent-harness-cli.md, 2026-10-19-script-notifications.md, 2026-11-30-todo-polling.md, 2026-12-11-coding-sessions-in-todo.md]
---

# To-do checks the user's services on a timer

## Context

Tasks from services (the smart To-do) appeared only when the user asked an
agent to add them. The owner wants To-do to walk the connected services itself
every N minutes, with the connectors, their rules, the frequency and the model
set in To-do's own settings.

A check runs with nobody watching and reads text written by other people
(mail, messages, issues). The Agent's two permission modes do not fit: with
"Allow file edits and commands" off Claude Code refuses every integration, and
with it on the turn may send, answer and delete on the strength of what a
message says.

## Decision

- Settings → Features → To-do gets Connectors (one switch, off by default; the
  integrations of the user's Claude Code with a switch and a rule field each),
  an "Add your own" prompt card and Checking (interval 5/15/30/60 minutes,
  model, last result, Check now).
- A service is read only after the user switches it on in this list. The
  Agent's list works the other way (everything on unless switched off); a
  background reader must not pick up a server just because it was installed.
- One Claude Code turn checks all chosen services. It may call exactly the
  tools those services mark `readOnly` and the four `whytap_todo_*` tools
  (`AgentRunOptions.onlyTools` → `--permission-mode dontAsk` with an exact
  `--allowedTools`). Built-in file, shell, web and subagent tools are denied by
  name too. A service with no read-only tools cannot be chosen.
- The prompt carries the rules, the window since the last check that worked
  (24 hours at first, never more than 72), and the open tasks that came from
  services with their refs, so an item that already has a task gets a history
  line instead of a second task. The store's own source+ref rule still stops a
  duplicate if the model ignores this.
- The check never closes a task and its result line is counted from To-do
  (tasks added, tasks whose details or status changed), not from the model's
  answer.
- It runs on its own provider instance, skips (does not queue) while the screen
  is locked, a meeting is recorded, the Agent or a Drop is busy or Low Power
  Mode is on, never overlaps itself, is stopped after 240 seconds and moves its
  window only after success. Claude Code's integration list is re-read at most
  every 30 minutes, and on Check now.
- The harness is chosen in the same place, apart from the Agent's: Claude Code
  or Codex (the owner asked for Codex, 2026-11-30). Each keeps its own
  services and model.
- Codex has no per-turn tool allow-list by name across servers, so the same
  boundary is set by server (`AgentRunOptions.codexReadOnly`): a chosen server
  gets `default_tools_approval_mode = "writes"` with approvals off, so Codex
  itself refuses every tool the server does not mark read-only; every other
  configured server is disabled for the turn; Whytap's server is cut to the
  four To-do tools with the writing ones approved by name; plugins, apps,
  shell, browser and computer use, image generation, subagents and web search
  are switched off. Only servers written in the user's Codex configuration can
  be chosen (a plugin's server cannot be overridden without breaking Codex,
  so plugins are off for the run). A configured server that can be neither
  limited nor switched off stops the check.

## Why

Reading untrusted text and being able to act are safe only apart. An exact
allow-list taken from the servers' own read-only marks removes the acting half
without a prompt rule the model could be talked out of; denying web and file
tools removes the ways to carry data out. What is left to an injected message
is writing a wrong task into a local list, which the user sees and deletes.

One turn for all services with a moving window keeps the cost of a check near
the cost of one small request, and the model choice lets the user put it on a
cheap model without touching the Agent.

Codex does not report tool annotations to Whytap, so the list cannot show how
many tools a server reads with; the boundary still holds because Codex applies
the servers' read-only marks itself at the call. A server whose tools carry no
marks is simply not readable in a check.

## Tested

- Live: the flag set above with Claude Code (see sources). A listed read-only
  tool reached the service, an unlisted one was denied, Bash and WebFetch were
  not in the session.
- `TodoConnectorsTests`: read-only marks parsed from `mcp_status`; the plan
  takes only chosen, connected services with read-only tools and names what it
  left out; window rules; prompt contents; a check end to end with a fake turn
  (options, status line, window after success and after failure, nothing
  started when no service can be read, due/interval, busy skip, cached list);
  stored choices survive a relaunch and nothing is on by itself.

## Rejected

- Running the check as an ordinary Agent turn with actions allowed: it could
  send or delete because a message asked it to.
- A prompt-only rule "do not send anything": not a boundary.
- Checking every integration the harness has unless switched off: a newly
  installed server would be read without the user choosing it.
- One turn per service: several times the cost for the same result.
- A new script runner for custom connectors: a user script can already run on
  its own schedule and call `whytap todo add --json`; the prompt card says so.
- Codex with whole-server switches alone: not read-only, a chosen server's
  writing tools would stay callable.
- Keeping Codex plugins on during a check: their servers cannot be limited.

## Not covered yet

- A real unattended check against a signed-in service on the owner's Mac.
- A real unattended check on Codex against one of the owner's services.
- Showing check failures anywhere but the settings line.

Date: 2026-11-30.
