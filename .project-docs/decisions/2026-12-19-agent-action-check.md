---
id: agent-action-check-2026-12-19
type: decision
title: Quiet completion of verified Agent actions
summary: A request for an action alone can finish without opening the answer panel.
status: confirmed
tags: [agent, island, actions]
canonical_for: [agent-action-completion]
verified_at: 2026-12-31
sources:
  - type: user-confirmed
    reference: On 2026-12-31 the user requested an icon for the completed action and a single check. A vocabulary change should show the saved word.
    confirmed_at: 2026-12-31
  - type: repository
    reference: Sources/Sidekey/Agent/AgentActionDetail.swift
    confirmed_at: 2026-12-31
  - type: user-confirmed
    reference: On 2026-12-30 the user asked for the check to appear consistently when the Agent simply completed the requested task.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Agent/AgentController.swift
    confirmed_at: 2026-12-30
  - type: user-confirmed
    reference: On 2026-12-27 after testing Live, the user replaced the earlier standalone check with optional checklists. Only meaningful results should open a card.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user asked to restore the check mark after an action instead of a generic completion message.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentFileCreation.swift
    confirmed_at: 2026-12-21
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentTests.swift
    confirmed_at: 2026-12-21
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentActionReceipt.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Agent/AskResponseStore.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/IslandAgentFlowStoreTests.swift
    confirmed_at: 2026-12-19
related: [2026-10-22-native-agent.md, 2026-12-15-interactive-harness.md, 2026-12-26-agent-local-requests.md, 2026-12-26-agent-live.md]
---

# Quiet completion of verified Agent actions

When the clipboard or an opened item is the whole result, another panel
gets in the way. The model decides whether the user also asked for an
answer. Whytap checks the tool outcome independently. The receipt remains
in History. The checklist change on December 27 removed both requests
for the standalone check. A successful action could then leave Edge blank.

Show the check once after a verified action with no other result. If the
microphone is still open, start the timer after release. A new request or
cancellation clears the pending check. A previous reply keeps its close
button and the new check uses the passive readout beside it. A task with
a checklist already shows completion on its own rows.

The native route uses a dedicated empty finish_answer status. Interactive
CLI sessions require the full final signal and matching tool results in
the current turn. Command success comes from process status. Text such
as “Done”, a copy card, an approval or a missing reply proves nothing.
The receipt confirms tool completion. It cannot verify another app’s later
state or the accuracy of a conversion. Keep failures and requested details
visible and never retry actions just to obtain a completion signal.
A step that was [cancelled before it happened](2026-12-28-agent-live-speed.md)
is open until a later action succeeds. It is not a failure by itself.

Voice and text share the same completion event. When a verified action
has no other result, the native Agent also treats a bare English or Russian
“Done” or check mark as an acknowledgement. Keep any extra text, source, card,
draft or screenshot. An answer without an action still displays the original text.

For one verified app change, the saved value and its tool icon can carry
the entire result. Repeating that value above a second acknowledgement
made a simple vocabulary edit open a full reply. Show the icon and value
with the single completion check and keep the change in History. An exact
echo can use this path too. A request for details, mixed outcomes, another
action or an ambiguous result keeps the visible reply.

After [action approval](2026-12-13-agent-accept.md), the native shell can
check an empty file directly. A guard may skip a write and exit successfully.
For a recognized creation command, require both a clean exit and a change
from a missing path to an empty regular file. Check metadata only. The Agent
error card has no Retry button because it cannot replay the turn safely.

Opening a Case key form or a meeting has no saved change to describe.
Use the controller’s successful response for those two operations. Case
accepts the draft for presentation and retains its close button in the
wing. Only the user can save the key. A rejected or unavailable form
cannot confirm the action.
