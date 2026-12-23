---
id: edge-search-2026-12-24
type: decision
title: Search the tool catalog from a loupe above the Edge fan
summary: A local search field temporarily replaces saved Edge commands with matching tools.
status: confirmed
tags: [edge, fan, search, keyboard]
canonical_for: [edge-fan-search]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: On 2026-12-24 the owner chose the top loupe with results in the fan.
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

A permanent field would take up space on every hover. A shared search
and add control with a separate results list would need a wider surface.

## Decision

Click the loupe to expand the field above the commands. Render matches
in the existing fan. Leave the Notch drawer and the saved list alone.

## Rationale

The loupe balances the plus without placing another icon inside the ring.
Reusing the catalog and command router keeps aliases and actions consistent.
Give each opening a fresh editor identity so rapid reopening can take
focus again without resetting the editor on each keystroke.

## Sources

See [Edge interaction](../DESIGN.md) and [keyboard behavior](../hotkey.md).

## Comments and objections

The owner asked for the search control at the top and selected the
compact option after comparing three designs.

## Resolution

Only a click requests focus. Escape clears the query before closing the
field. A visible Agent answer keeps its contents while search owns Escape.

## Consequences

Results use the same five positions and scroll behavior as saved commands.
The fan remembers the prior offset and keeps Stop accessible during meetings.
It never uses a result drag to change saved positions.

## Supersedes / superseded by

Extends [Edge commands](2026-12-23-edge-commands.md).
