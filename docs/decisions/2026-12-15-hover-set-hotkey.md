---
id: whytap-hover-set-hotkey-2026-12-15
type: decision
title: Record and confirm a tool shortcut in its Hover capsule
summary: Releasing keys previews a shortcut and the checkmark applies it to the named tool.
status: confirmed
tags: [hotkeys, hover, accessibility]
canonical_for: [hover-shortcut-editor]
verified_at: 2026-12-16
sources:
  - type: user-confirmed
    reference: On 2026-12-15 the user chose Set Hotkey in the tile menu, in-place recording, explicit confirmation and a saved hint above the tool.
    confirmed_at: 2026-12-15
  - type: user-confirmed
    reference: On 2026-12-16 the user clarified that shortcuts appear only while hovering their tile.
    confirmed_at: 2026-12-16
  - type: user-confirmed
    reference: On 2026-12-16 the user requested Bind Hotkey inside the small More tools capsules.
    confirmed_at: 2026-12-16
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandHoverHotkeyEditor.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/Hotkeys/HotkeyRecordingCapture.swift
    confirmed_at: 2026-12-15
related: [2026-10-19-feature-hotkeys.md]
---

# Set Hotkey in Hover

## Context

A person looking at the tool already knows which shortcut to change.
The island is normally a nonactivating panel. Carbon dispatches registered
shortcuts before a local AppKit key monitor receives ordinary key events.

## Alternatives

Opening Settings would lose the selected tile. Saving on release would make
a mistaken chord active before the user could check it. A local monitor alone
could still launch an already bound tool.

## Decision

After the native menu closes, ask the island for keyboard focus. Only a
successful request starts capture. Share the Settings recorder, route Carbon
presses and releases to it, and let the existing hold, modifier and Switch
monitors stand aside. No additional global event tap is needed.

Show a draft in the same grid cell. The checkmark applies it through
`assignToolShortcut`. An outside click, loss of focus, drawer or layout
change, Escape or Cancel drops the draft. Show saved keycaps for the tool
under the pointer, above its pinned tile or in the description strip above
More tools. Clear them on exit, close or edit. Announce the
shortcut with the tile description for people using VoiceOver.

## Rationale

The review step protects typing keys and makes an existing assignment safe
to change. Rechecking on confirmation protects edits made through another
surface while a draft is open. Showing multiple assignments at rest made
them look locked. A single hint keeps the shortcut tied to the current tool.
In More tools a third permanent button would crowd the name and plus.
The menu opens the same recorder in the selected capsule. Long chords can
use a second column while the adjacent actions are disabled.

## Sources

The request and implementation are listed above. The named binding contract
is in [Feature hotkeys](2026-10-19-feature-hotkeys.md).

## Comments and objections

macOS or another application can own a shortcut. Whytap validates its own
conflicts and reports a registration failure separately in Settings.

## Resolution

Keep the existing tool ID, store, registration and Help rows. Record's extra
tool hotkey leaves the primary Meeting record shortcut intact.

## Consequences

The footer temporarily explains the selected tool or conflict. Ordinary tile
actions resume on exit. Draft events stay in memory and are never logged.

## Supersedes / superseded by

Extends the named shortcut workflow. Toolbox still saves on release.
