---
id: agent-harness-integrations-2026-11-29
type: decision
title: The Agent's screen holds its harness, the harness's integrations and a way to write one
summary: Settings -> Features -> Agent now does everything that can be done with the Agent. It shows the harness controls (Claude Code or Codex, model, reasoning, Codex speed) that Keys & models -> Models -> Harness also shows, lists the MCP servers the chosen harness already has (plugins, claude.ai connectors, servers the user added) with a switch that keeps one away from the Agent's turns only, and gives a prompt for a coding agent to write a new integration. Whytap reads names and states from the CLI and never a server's configuration; it adds, removes or signs in to nothing. Codex's Fast switch becomes a Speed menu with every tier the model lists (Fast, Ultrafast).
status: confirmed
tags: [agent, harness, claude-code, codex, mcp, integrations, settings, privacy]
canonical_for: [agent-integrations, agent-screen, codex-speed]
verified_at: 2026-11-29
sources:
  - type: user-confirmed
    reference: On 2026-11-29 the maintainer asked that the Agent's menu show the official tools the harness has (MCP servers and plugins) so the Agent can use them, that the harness, its model, reasoning and Codex's Fast and Ultrafast modes be selectable in the Agent's settings, and then stated the rule "the feature's card must let you do everything that can be done with the feature; for the Agent: choose the harness and its model, choose the integrations available to that harness, write an integration yourself". Proactive behaviour was explicitly left out.
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/HarnessIntegrations.swift
    confirmed_at: 2026-11-29
  - type: commit
    reference: 2ff296416b55bad7596f1fa45ba9cef0cff2a049:Sources/Sidekey/Settings/Features/AgentIntegrations.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentHarnessFlags.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Tests/SidekeyTests/Settings/HarnessIntegrationsTests.swift
    confirmed_at: 2026-11-29
related: [2026-11-27-agent-harness-cli.md, 2026-11-30-todo-connectors.md, 2026-11-30-todo-polling.md, 2026-12-13-agent-accept.md]
---

# The Agent's screen holds its harness, the harness's integrations and a way to write one

## Context

Since 2026-11-27 Right Command runs on the user's own Claude Code or Codex,
with that tool's MCP servers, plugins and connectors. Nothing in Whytap showed
which of them the Agent has, and the harness could be chosen only under Keys &
models. The maintainer asked for integrations in the Agent's own settings and
stated a rule for feature screens: everything that can be done with a feature
is done on its screen.

## Decision

1. **Features -> Agent has four parts**: Harness, Integrations, Write your own
   integration, and the existing "Allow file edits and commands".
2. **Harness** is the same view as Keys & models -> Models -> Harness
   (`HarnessControls`), so the two places cannot disagree. Keys & models keeps
   its row (2026-11-27 decision); the Agent's screen is the second door.
3. **Integrations are the harness's own MCP servers.** Whytap asks the CLI:
   Claude Code through `mcp_status` control requests on the stream-json
   protocol (no user message, so no model request), repeated until no server
   is still starting or 12 seconds pass; Codex through `codex mcp list --json`.
   Only the name, state, origin and tool count are decoded. A server's
   configuration (command, arguments, environment, URL) is never decoded,
   stored or logged.
4. **Everything is on by default**, as in the user's terminal (2026-11-27,
   point 7). The switch stores the server's name in
   `agent.claude.disabledIntegrations` or `agent.codex.disabledIntegrations`
   and changes only the Agent's turns: Claude Code gets
   `--disallowedTools mcp__<server>`, Codex gets
   `-c mcp_servers.<name>.enabled=false`. The harness's own setup is not
   written. Whytap's own server is not listed and never denied. The same
   holds for an older separate Case entry (a server that calls itself
   `whytap-case`, or an entry named `case` that did not connect): Case key
   names are part of the `whytap` server since 2026-11-21, so the maintainer
   asked on 2026-11-29 that Case not appear as an integration of its own.
5. **A Codex plugin's server has no switch.** An override for a server that is
   not a `[mcp_servers.<name>]` table in the user's `config.toml` leaves Codex
   with a server without a transport and it refuses to start, so such servers
   are shown as always on, and a turn re-reads `config.toml` before it adds an
   override.
6. **Whytap does not add, remove or sign in to an integration.** The footnote
   sends the user to the harness for that. "Write your own integration" is a
   prompt (`CodingAgentPrompt.integration`) the user pastes into a coding
   agent, which writes an MCP server and registers it under its own permission
   prompts; the prompt forbids secrets in code, arguments and chat.
7. **With "Allow file edits and commands" off the Agent uses no integration**
   (the Off allow-list is reading, web and Whytap's own tools). The footnote
   says so.
9. **The section is closed until the user opens it, and shows working
   servers.** After the first build the maintainer said the full list of
   every plugin's server is not something he wants to see each time
   (2026-11-29). Closed, the card is one line ("3 on · 1 off for the Agent")
   and starts nothing: the harness is asked only when the section opens.
   Open, it lists servers that are connected, ready or still starting;
   those that need sign-in, did not connect (for example a plugin's server
   without an address) or are off in the harness stay behind "Show".
8. **Codex speed is a menu**: Standard plus every tier the selected model
   lists (Fast, Ultrafast), instead of one Fast switch. The stored value and
   the `service_tier` override are unchanged.

## Why

- The harness already owns installation, sign-in and tokens of its servers.
  A second copy in Whytap would duplicate credentials and drift; listing and
  denying needs neither.
- Denying per turn instead of editing the harness's configuration keeps the
  user's terminal sessions exactly as they are and is undone by one switch.
- Reading through the CLI instead of its files covers plugins and claude.ai
  connectors, which are in no file Whytap could parse, and never touches a
  token.

## What was tested

Live on 2026-11-29 with Claude Code 2.1.325 and codex-cli 0.171.0:

- `mcp_status` answers without a user message; all 27 servers left "pending"
  within 3.5 seconds; claude.ai connectors appear with scope `claudeai`.
- A turn with `--disallowedTools mcp__case,mcp__plugin_codex-claude-link_claude-codex-link`
  lost exactly those servers' tools in its `init` tool list; tool prefixes
  follow "characters outside letters, digits, `_`, `-` become `_`".
- `codex -c mcp_servers.skills-library.enabled=false mcp list --json` reports
  that server disabled; the same override for a plugin's server
  (`session-recall`, `post-room`) fails with "invalid transport".
- `gpt-6.2-sol` lists the tiers `priority` (Fast) and `ultrafast`.

Unit tests: `HarnessIntegrationsTests`.

Not tested: an Agent turn from the island with a server switched off; the
flags are the ones verified above.

## Rejected

- **Whytap's own MCP client and connected Sources (2026-11-26)** as the
  integration layer: a second place for tokens, and it is removed with the
  built-in agent.
- **Writing the harness's configuration** (`claude mcp remove`, editing
  `config.toml`) to switch a server off: changes the user's terminal sessions.
- **`--strict-mcp-config` with a list built by Whytap**: drops plugins and
  claude.ai connectors, which cannot be expressed in that list.
- **Off by default, the user opts each server in**: the Agent would start with
  less than the same tool has in the terminal, against point 7 of 2026-11-27.
- **A per-action confirmation in the island** for integrations that send or
  post: needed for outward actions, but it belongs to the answer window
  rework, not to this screen.

2026-11-29 · PR pending.
