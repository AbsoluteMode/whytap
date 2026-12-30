---
id: edge-commands-2026-12-23
type: decision
title: Keep Edge commands reachable and retire playback tracking
summary: Edge shows five commands with scrolling and a separate add control. History owns its full height. Both placements drop the media player.
status: confirmed
tags: [edge, history, shortcuts, playback]
canonical_for: [edge-command-window, playback-removal]
verified_at: 2026-12-25
sources:
  - type: user-confirmed
    reference: On 2026-12-25 the owner asked to scroll through a long Edge list in one drag by holding a command near its top or bottom.
    confirmed_at: 2026-12-25
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgeDragScrollTests.swift
    confirmed_at: 2026-12-25
  - type: user-confirmed
    reference: On 2026-12-24 the owner requested insertion with neighbours sliding up or down and reported a dragged card cut off below the add button.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgeToolInteractionTests.swift
    confirmed_at: 2026-12-24
  - type: user-confirmed
    reference: On 2026-12-23 the owner chose the light, five commands with scrolling, drag to swap, a secondary menu and removal of the player throughout Whytap. The owner then requested vertical swapping as well.
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanWindow.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Sources/Sidekey/History/HistoryHoverView.swift
    confirmed_at: 2026-12-23
  - type: repository
    reference: Tests/SidekeyTests/PackagingRebrandTests.swift
    confirmed_at: 2026-12-23
related: [2026-12-24-edge-panel-motion.md]
---

# Edge commands and playback

## Context

The old Edit presentation left a large gap for the center of the island.
Near the menu bar, History could overlap the player and extend past its
background. Long command lists took up more screen space as they grew.

## Alternatives

Keeping the first five Toolbox items alone would hide the remaining choices.
Hiding the player in Edge alone would leave the shared playback observer running.

## Decision

Use a sliding window over the saved list. Leave the plus outside that window
so editing is always reachable. Reserve a place for Stop during recording.
On all four edges, hold or drag to lift a command. As of 2026-12-24,
insertion replaces the original swap. Shift intervening commands one
position toward the vacancy and save only on a valid release.
On either vertical edge, allow one drag to span the whole list.
Advance one command per step while the pointer rests near either
end. A brief dwell separates a quick drop from a request to scroll.
Use the same hint, key recorder and command actions across placements.
Remove the player and its metadata sources across the app.

## Rationale

Stable panel bounds let a stationary pointer scroll from a long command to
a shorter one. Using the pointer for insertion and constraining only the
card keeps it visible past the final row while preserving cancellation.
Only the actual buttons take clicks. Holding a command and
dragging the light remain distinct gestures. Measuring the History tabs,
rows and hints as one surface keeps the visible controls and hit area aligned.

## Sources

See [Edge interaction](../DESIGN.md) and [shortcut editing](../hotkey.md).

## Comments and objections

The owner wanted a smaller Edit indication and smoother feedback on repeated
Fast and Smart changes. The owner confirmed removal of the player everywhere.

## Resolution

Keep the resting light and place the verified edit hint next to it.
Reuse the mode panel during rapid key presses. Keep volume ducking independent.

## Consequences

No current track, artwork, playback controls or player helper remain. The
existing choice of Notch or Edge, dictation and meeting audio remain available.

## Supersedes / superseded by

Retires [adapter shutdown](../../.project-docs/decisions/2026-10-19-nowplaying-adapter-shutdown.md)
and [artwork recovery](../../.project-docs/decisions/2026-10-19-nowplaying-artwork-recovery.md).
