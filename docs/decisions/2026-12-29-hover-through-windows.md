---
id: whytap-hover-through-windows
type: decision
title: Prevent duplicate hover beneath interactive Whytap windows
summary: Filter the active application's duplicate mouse move only when macOS identifies a Whytap window as the receiver.
status: confirmed
tags: [appkit, hover, accessibility, edge]
canonical_for: [whytap-window-hover-routing]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the owner approved checking a scoped movement filter and asked for it across Whytap.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/WhytapHoverRouting.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/WhytapHoverRoutingTests.swift
    confirmed_at: 2026-12-29
related: [../architecture.md, ../privacy.md, ../SPEC.md]
---

# Prevent duplicate hover beneath Whytap

## Context

In a two-application check, macOS identified the meeting panel as the
receiver, yet the active browser received both moves as well. The browser
opened a shortcut preview under Skip. An opaque panel and a regular opaque
window reproduced the same effect. A test that only sends events to a
Whytap window cannot observe this second delivery.

## Decision

While an interactive Whytap window is visible and another application
is active, attach one mouse-moved tap to that process. Use the receiver
window number in each event to decide whether to drop its copy. Keep the
window list on the main thread and share only a set of numbers with the tap.
Update the set when an Edge panel changes whether it accepts mouse events.
Drop the tap on application changes, when the set empties or at shutdown.

## Alternatives

Consuming the event in Whytap, changing window levels and changing the glass
could not prevent the second delivery. A screen rectangle alone would cover
transparent holes and windows stacked above Whytap. Changing focus or
moving the real pointer would interrupt the active app.

## Consequences

Without existing permission or if macOS denies the tap, input continues
normally. No click, drag, scroll, keyboard or synthetic exit event is
needed. A preview already triggered on the exposed part of a browser tile
can remain until the pointer leaves that tile. The filter cannot cancel
another application's timer.

## Verification

Test direct entry on a covered browser shortcut, then repeat with a
click-through panel and with no overlay. Verify that Whytap still highlights
its choice and that the shortcut preview appears only in the two controls.
Repeat while switching apps and when the last window closes.
