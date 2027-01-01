---
id: no-computer-use-ring
type: decision
title: Show no blue ring for Computer Use
summary: The Orb keeps its own colors during Computer Use and the light rests as usual after the reply.
status: confirmed
tags: [agent, computer-use, edge]
canonical_for: [agent-computer-use-indicator]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user sent a picture of the blue resting ring, asked never to see it again and said an earlier request to remove it had left it in some places.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/VoiceOrbView.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanPanel.swift
    confirmed_at: 2026-12-29
related: [2026-12-26-live-mac.md, 2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md, 2026-12-30-release-ends-computer-use.md, 2026-12-30-edge-light-priorities.md]
---

# No blue ring for Computer Use

## Context

The ring was drawn in two ways. While the Agent controlled the Mac, its
usual strands were tinted blue. After the reply, a thick blue ring stayed for up
to 60 seconds while Computer Use waited for the next phrase.

## Decision and rationale

Remove both. The Orb keeps its usual colors. The later
[working light decision](2026-12-30-edge-light-priorities.md) uses blue
only on the strip during Computer Use. After the reply the light rests as usual.
Do not bring the ring back in another color or size.

The user finds the ring in the way. Work itself stays visible: the moving
Orb, the plan, the current step and the mark at each click.

## Consequences

The waiting the ring stood for is gone too:
[release ends Computer Use](2026-12-30-release-ends-computer-use.md) once the
task is done. While the voice input is open, the Orb shows it.

## Supersedes

Replaces the blue ring in [Live control of the Mac](2026-12-26-live-mac.md),
[Hold until release](2026-12-27-hold-until-release.md) and
[Follow-ups without re-entering Computer Use](2026-12-28-agent-live-speed.md).
