---
id: agent-local-requests-2026-12-26
type: decision
title: Resolve standalone Whytap commands in the app
summary: Short unambiguous requests use the existing registered plugin and skip model calls. Case alone owns key entry and saving.
status: confirmed
tags: [agent, case, permissions, hotkeys, tasks]
canonical_for: [native-agent-local-requests]
verified_at: 2026-12-26
sources:
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentQuickRequest.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/Case/IslandCaseVaultPanelLayoutTests.swift
    confirmed_at: 2026-12-26
related: [2026-12-19-native-agent-plugin.md, 2026-12-19-agent-action-check.md]
---

# Resolve standalone Whytap commands in the app

## Context

A request to add several keys to a named project could prompt a question
about tasks. A model round trip was required even with all inputs specified.
The renderer also added an English heading to every clarification.

## Alternatives

Prompt guidance alone leaves routing and latency to the model. Sending a
batch of drafts could interrupt a partially entered value.

## Decision

Match a complete standalone request in Russian or English. Skip the copy
fallback for this narrow grammar. Existing selected text and attached tasks
keep the regular model route. Never look for commands in that evidence.
Check the current plugin catalog and action policy. Pass typed inputs to the
same handler as other Agent turns. A failure ends the request.

Local commands use the current conversation and its single turn identifier.
A task lookup can update the task reference while keeping the current draft
or screenshot selected. A Live correction still uses the interrupted context
on the regular route. A revoked Live job cannot dispatch a local operation.
The cached plugin schema is separate from the two interactive catalogs for
read-only and action-enabled work.

Case resolves the project and registration. Open one form. Only the user
enters and saves the value. The pinned project already has a row for adding
another key. A request for several keys grants no standing authority for
later drafts. For listings use only names from the authorized result. A task
list uses active titles and project names. Shortcuts come from live settings.

## Rationale

Delegating to the plugin preserves its checks without repeating reads or
relying on a model to infer success. A clarification status is useful for
validation. The question alone is enough for display.

## Sources

The native turn tests exercise the live plugin on temporary stores. The
panel test pins a synthetic General project and confirms two entries.

## Comments and objections

An accepted form alone gives no evidence that a value was saved. The first
project row can be shorter than the initial form, which can put Add Key
outside the mouse area.

## Resolution

Give instructions for entering the fields in Case. Ignore the project
row measurement until the requested editor is mounted.

## Consequences

Only a limited set of requests bypasses the model. Provider credentials
still come from their issuer. A later model turn can receive local answers
through the existing conversation.

## Supersedes / superseded by

None.
