---
id: eye-keeps-brightness-keys-2026-11-29
type: decision
title: The island's eye no longer releases the brightness keys; their strip shows as a glance
summary: With "Hide Hover and Music" on, Brightness keys stay with Whytap (when switched on) and each press shows the Display strip as a 2 s glance without keyboard focus. A key press is an explicit request, like a tool's hotkey; the eye hides only the drawer appearing under the mouse.
status: confirmed
tags: [island, hover, eye, brightness, hotkeys]
canonical_for: [eye-brightness-keys]
verified_at: 2026-11-29
sources:
  - type: user-confirmed
    reference: On 2026-11-29 the owner reported "with the eye closed our Brightness does not work" against release 2.2.28, which already opened explicit panels with the eye on (2026-11-28 decision) but still handed the brightness keys to macOS while the eye was on.
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/Brightness/BrightnessKeys.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandView.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/IslandEyeExplicitPanelTests.swift
    confirmed_at: 2026-11-29
related: [2026-11-28-eye-hides-hover-not-explicit-panels.md]
---

# The eye keeps the brightness keys

## Context

Since the Brightness tool (2026-10-18) the brightness keys went back to macOS
while hover widgets were hidden: at the time the eye hid every drawer, so a
key would have changed the level with no feedback. The 2026-11-28 decision
let explicit requests open their panel with the eye on but kept that
exception and treated a key's glance as hover. So with the eye on and
Brightness keys switched on, the keys did only what macOS does: no strip, no
Extra from two presses at the top, and with Hold brightness on Whytap
restored its target over the macOS change, so the keys seemed to do nothing.
The Settings description ("Shown in the island instead of macOS") did not
mention the eye.

## Decision

- `BrightnessKeys` no longer reads the eye. The keys stay with macOS only
  while the setting is off, the tap is refused, the island display is not
  adjustable, or another modifier combination is held.
- With the eye on the pointer may rest on the pill while no drawer is shown.
  A key pressed then is still a glance (`brightnessKeyShowsGlance`): the strip
  opens "as from its tile", with the keyboard, only over a drawer the pointer
  already holds open. Found by the batch review of 2026-11-29: the first
  version tested the pointer alone, so that key took the keyboard from the
  user's app and the strip did not close after 2 s.
- A brightness key's glance with the eye on sets `explicitlyOpened` like any
  other request: the strip shows for its usual 2 s without keyboard focus, a
  pointer reaching it holds it, and it closes on its own. The glance's other
  rules (never over another panel under the pointer or a focused search) are
  unchanged.
- Explicit Brightness entry points (its hotkey, Settings -> Features ->
  Display -> Open Display, a whytap link) already opened the strip with the
  eye on in 2.2.28; tests now pin the strip's live controls, keyboard focus,
  staying open past the programmatic window, and closing.

## Why

A key press is an explicit request, not the mouse passing over the notch,
which is all the eye hides (2026-11-28). Leaving the keys to macOS made the
eye silently switch off a separate setting and fight Hold brightness.

## What we tested

- In an offscreen island with the eye on: the Brightness hotkey request
  opens the strip, its Hold control is a live hit target inside the drawer,
  keyboard focus goes to it, it stays past 4 s and closes through the
  island's dismissal; a brightness-key glance shows the strip without
  focus and closes after its 2 s; an expired glance leaves no explicit
  state behind. The glance tests fail without the IslandView change.
- The language pickers' hotkeys were added to the explicit-panel test; the
  other inline panels were already covered.
- Changing the level itself is covered by `BrightnessKeysTests` with a fake
  display; island tests do not move the real display's brightness.

## Rejected

- Intercepting the keys with the eye on but showing nothing: the macOS
  indicator is suppressed too, so a press would have no feedback.
- Keeping the keys with macOS and documenting it: the eye would still turn
  off Extra-from-keys and fight Hold without the user touching either.

2026-11-29 · PR: see the branch `fix/brightness-eye-hidden`
