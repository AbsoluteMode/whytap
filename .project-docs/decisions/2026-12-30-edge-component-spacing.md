---
id: edge-component-spacing
type: decision
title: Keep components close to Edge and their close buttons on the left
summary: Measure from the visible light or ring. Keep failed dictation next to it even with an answer open.
status: confirmed
tags: [edge, ux, dictation]
canonical_for: [edge-component-spacing]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user reported a large gap beside Smart failed and Retry and requested small gaps and left-side close buttons throughout Edge.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanLayout.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgeComponentPlacementTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-30-edge-stays-beside-answer.md]
---

# Keep components close to Edge

## Context

A failed dictation reserved an invisible ring, leaving 58 pt between
the light and the error. Some close controls changed sides with Edge.

## Alternatives

A fixed inset kept controls still during speech but left empty space
after the ring collapsed. Mirroring buttons made a familiar target move.

## Decision

Reuse the 12 pt input gap. Measure from the visible light, ring or
standalone answer chip. Put a component’s own × on the left. Keep
Retry beside the light with earlier replies open, below them at the
bottom of the screen.

## Rationale

The light reaches 6 pt into the display. An inset of 18 pt clears its
17 pt trigger. A command ring reaches 48 pt and a voice ring reaches 56 pt.

## Sources

The user report and the placement code and tests are listed above.

## Comments and objections

The user called out Smart failed and requested the same check across Edge.

## Resolution

The visible row, its close button and native hit regions move together.
A pinned Case editor retains room for speech to avoid moving under a press.

## Consequences

Allow extra room for an external close button, an open tool or a collision.
Keep the independent answer chip beside the light and preserve manual
window positions. Retry and dismissal retain their existing actions.

## Supersedes

Replaces only the fixed 68 pt card inset in the
[answer chip decision](2026-12-30-edge-stays-beside-answer.md).
