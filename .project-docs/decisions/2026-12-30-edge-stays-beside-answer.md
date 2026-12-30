---
id: edge-stays-beside-answer
type: decision
title: Edge stays visible beside a finished answer
summary: The × and Esc key of a finished answer have their own chip between the Edge light and the card. The light keeps its look, click and drag, and shows the Agent's colors until a released task is done.
status: confirmed
tags: [agent, edge, ux]
canonical_for: [answer-close-placement, edge-visible-during-answer, released-task-indicator]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user described giving the Agent a task, releasing the key and waiting while Edge glows in the Agent's colors until the result appears. They pointed out that the finished state covers Edge with the Esc chip and asked to move Esc aside and leave Edge in place.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanPanel.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanLayout.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/ActiveToolAccessTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-27-hold-until-release.md, 2026-12-29-agent-reviews-visible-answers.md, 2026-12-30-release-ends-computer-use.md]
---

# Edge stays visible beside a finished answer

## Context

A finished answer turned the Edge ring into its × with the Esc key. As long
as an answer was open there was no Edge: a click closed the answer, and
nothing showed where to open tools or whether the Agent was free.

The user gives the Agent a task, releases the key and carries on. Edge is
the only sign of that work, so it has to be in the same place before, during
and after the answer.

## Decision

- The light rests at the display edge while an answer is open. Hover opens
  the tools, a click opens Settings and a drag moves Edge, as without an answer.
- The × has a 38 × 44 pt chip between the light and the card, with the Esc
  key under it while Escape can close the answer. It never opens the tools
  and cannot be dragged.
- The chip stands where the voice ring opens. It gives way to the ring, to
  open tools and to a drag, and returns afterwards.
- The card keeps one distance from the edge, 68 pt, with the ring and with
  the ×. Finishing a task does not move it sideways.
- A question from Whytap makes the light passive. The answer can still close.
- A released task keeps the Agent's colors on the ring until its answer. A
  dictation or an open tool shows its own state and the colors come back.
- A typed task keeps the × beside an open answer, because it stops that task.
  The same colors travel along the light until it ends. Reduce Motion leaves
  them still.

## Limits

One Agent task runs at a time. Words spoken in a new hold join the running
task. A single task stops after three minutes, not counting dictation and
visible confirmations. A separate request during a running task would need
its own run, card and stop control, and is not part of this decision.
