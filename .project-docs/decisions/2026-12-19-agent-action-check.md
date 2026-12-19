---
id: agent-action-check-2026-12-19
type: decision
title: A compact check for completed Agent actions
summary: A request for an action alone can finish without opening the answer panel.
status: confirmed
tags: [agent, island, actions]
canonical_for: [agent-action-completion]
verified_at: 2026-12-19
sources:
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentActionReceipt.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Agent/AskResponseStore.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/IslandAgentFlowStoreTests.swift
    confirmed_at: 2026-12-19
related: [2026-10-22-native-agent.md, 2026-12-13-agent-accept.md, 2026-12-15-interactive-harness.md]
---

# A compact check for completed Agent actions

When the clipboard or an opened item is the whole result, another panel
gets in the way. The model decides whether the user also asked for an
answer. Whytap checks the tool outcome independently before showing ✓.

The native route uses a dedicated empty finish_answer status. Interactive
CLI sessions require the full final signal and matching tool results in
the current turn. Command success comes from process status. Text such
as “Done”, a copy card, an approval or a missing reply proves nothing.
The check confirms tool completion. It cannot verify another app’s later
state or the accuracy of a conversion. Keep failures and requested details
visible and never retry actions just to obtain a completion signal.

Opening a Case key form or a meeting has no saved change to describe.
Use the controller’s successful response for those two operations. Case
accepts the draft for presentation and retains its close button in the
wing. Only the user can save the key. A rejected or unavailable form
cannot confirm the action.
