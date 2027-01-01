---
id: edge-panel-motion-2026-12-24
type: decision
title: Anchor detached Whytap panels to the selected edge
summary: Meeting choices and other panels keep their targets and deadlines throughout an Edge transition.
status: confirmed
tags: [edge, meetings, notifications, accessibility]
canonical_for: [edge-panel-motion]
verified_at: 2026-12-25
sources:
  - type: user-confirmed
    reference: On 2026-12-25 the owner wanted Case and other panels centered on Edge when space permits.
    confirmed_at: 2026-12-25
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgePopupTests.swift
    confirmed_at: 2026-12-25
  - type: repository
    reference: Sources/Sidekey/Meetings/EdgeMeetingPrompt.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgePanelMotion.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgeSurfaceTests.swift
    confirmed_at: 2026-12-24
related: [2026-12-23-edge-commands.md]
---

# Motion for detached Edge panels

## Context

The Notch meeting strip grows from the camera and divides its width
between choices on hover. At a side edge the strip appears detached and
a choice can disappear as the pointer crosses the card. Starting speech
also needs space near the light while the person is making a decision.

## Alternatives

Moving a whole window during entry would move its input region with it.
One tall layout on every side would put a top or bottom prompt beyond
the reserved speech strip, leaving a large gap before dictation starts.

## Decision

The initial layout reserved the transcript even at rest, pushing Case
above the light. Since 2026-12-25, center panels on the Edge indicator.
Reserve the transcript only during input, at its full width so arriving
words leave click targets still. Use two rows for meeting choices on the
sides and a single row at the top or bottom.
Animate inside the final frame. Drive the countdown from the existing
deadline and check the suggestion identity again after the exit. A late
click belongs only to the meeting that offered the choice.

For native windows, animate only the presentation layer on opening.
A drag, an editor resize and a tick of the clock leave the surface still.
Reduce Motion goes directly to the final state. The recorder, provider
selection and microphone policy stay with their existing controllers.
