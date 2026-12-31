---
id: agent-panel-navigation-2026-12-26
type: decision
title: Show Whytap panels from explicit interactive requests
summary: A standalone command can show an existing panel locally and report its presentation without giving a model or plugin access to the panel.
status: observed
tags: [agent, edge, navigation, case, settings]
canonical_for: [agent-panel-navigation]
verified_at: 2026-12-30
sources:
  - type: repository
    reference: Sources/Sidekey/Agent/AgentPanelRequest.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandPanel.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentPanelNavigationTests.swift
    confirmed_at: 2026-12-26
related: []
---

# Show Whytap panels from explicit interactive requests

## Context

A request to open Edge should keep an existing search open. A tool shortcut
may close a panel, and activating some tools can change data immediately.

## Alternatives

A model operation would let retrieved content influence navigation. Public
links deliberately stop short of the Case unlock screen.

## Decision

The local candidate accepts a complete typed or transcribed command before
adding selection, task or source context. The native Agent uses its action
policy and the existing panel presenters. Neither the model nor external
clients receive the local navigation request. The existing interactive
whytap_show operation keeps its own authorization. When it targets one of
the same drawers or Settings destinations, it awaits the same presentation
checks and validates its working turn again before reporting success.
Live speech continues through its own session and job.

## Rationale

The owner of each panel handles presentation and access. The Agent receives
only a presentation result.

## Sources

The parser, panel host and tests above cover the request and feedback paths.

## Comments and objections

Requesting a drawer does not guarantee it appeared. Another editor or an
approval can own Edge. The Case panel may still require authentication.

## Resolution

Check the live destination and window. Preserve the existing approval or
editor when busy. An unconfirmed result ends the turn without a retry.

## Consequences

A check confirms only that Whytap showed the requested panel. It grants
no access to the data displayed there. A busy, declined, unavailable or
unconfirmed request keeps its explanation.

## Supersedes

None.
