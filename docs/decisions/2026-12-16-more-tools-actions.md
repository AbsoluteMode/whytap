---
id: whytap-more-tools-actions-2026-12-16
type: decision
title: Separate launch and pin actions in More tools
summary: Each More tools capsule launches its tool and has a separate plus button for adding it to Hover.
status: confirmed
tags: [hover, accessibility]
canonical_for: [hover-more-tools-actions]
verified_at: 2026-12-16
sources:
  - type: user-confirmed
    reference: On 2026-12-16 the user chose direct launch from More tools and a separate visible button to add a tool.
    confirmed_at: 2026-12-16
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandHoverMoreTools.swift
    confirmed_at: 2026-12-16
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/IslandHoverMoreToolsTests.swift
    confirmed_at: 2026-12-16
related: [2026-12-15-hover-set-hotkey.md]
---

# Two actions in More tools

## Context

The old capsule added its tool on any click. Hovering replaced the tool
symbol with a plus, hiding the symbol just when the user chose a tool.

## Alternatives

Keeping Add in a menu alone would hide a common action. Nesting the plus
inside a launch button could make a click activate both.

## Decision

Use adjacent native buttons with separate hit targets on the same row.
Clicking the icon or title takes the pinned tool's normal route. Clicking
the plus only pins the tool. Both keep Add to Hover in the context menu.

## Rationale

Launching a tool once should leave the saved layout intact. A press that
crosses the boundary cancels. In particular, starting a click on the plus
beside Quit and ending it over the title must never quit the application.

## Sources

The confirmation, source and tests are listed above.

## Comments and objections

The two controls share a narrow column. Reserve space for the plus first
and fit the symbol and title into the remaining width.

## Resolution

Keep the row height, scroll viewport, drawer hold and pinned tile gestures.
The same native button actions serve keyboard and accessibility activation.

## Consequences

The footer describes the action under the pointer. The plus leaves saved
shortcuts alone and inserts the tool immediately before Settings.

## Supersedes / superseded by

Replaces the single click action in the November 26 More tools decision.
