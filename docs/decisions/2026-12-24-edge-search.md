---
id: edge-search-2026-12-24
type: decision
title: Focus tool search when Edge opens
summary: A local search field temporarily replaces saved Edge commands with matching tools.
status: confirmed
tags: [edge, fan, search, keyboard]
canonical_for: [edge-fan-search]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: On 2026-12-24 the owner chose the top loupe with results in the fan, then asked for a shortcut and immediate keyboard focus for both opening methods.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanSearch.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgeFanSearchTests.swift
    confirmed_at: 2026-12-24
related: []
---

# Search inside the Edge fan

## Context

The fan shows a small set of commands. An occasional tool can be useful
without a permanent place on it. Clicking the idle ring opens Settings.

## Alternatives

A compact loupe alone requires a click before typing. A shared search
and add control with a separate results list would need a wider surface.

## Decision

Focus search as soon as the fan opens on hover or through Open Edge.
The shortcut starts unassigned and works only in Edge. Render matches
in the existing fan. Leave the Notch drawer and the saved list alone.

## Rationale

A transparent search line can intersect text in the window underneath,
even when both apps use the same appearance. Give the field its own dark
command surface so the loupe, placeholder and insertion point stay legible
without reading screen contents.
Reusing the catalog and command router keeps aliases and actions consistent.
Give each opening a fresh editor identity so rapid reopening can take
focus again without resetting the editor on each keystroke.

## Sources

See [Edge interaction](../DESIGN.md) and [keyboard behavior](../hotkey.md).

## Comments and objections

The owner confirmed that hovering should take focus even when another
app has a text field. Moving away after a passing hover gives it back.

## Resolution

The keyboard shortcut, typing, arrow navigation and a field click all
keep search open away from the pointer. After opening Edge with the
shortcut, press it again to dismiss the entire fan without running a
selection. Holding the key counts as one press. Escape clears the query before
closing the field. A visible Agent answer keeps its contents while search
owns Escape and the arrow keys.

## Consequences

Results use the same five positions and scroll behavior as saved commands.
The fan remembers the prior offset and keeps Stop accessible during meetings.
It never uses a result drag to change saved positions.

## Supersedes / superseded by

Extends [Edge commands](2026-12-23-edge-commands.md).
