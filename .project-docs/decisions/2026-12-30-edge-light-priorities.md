---
id: edge-light-priorities
type: decision
title: One Edge light shows a meeting and the Agent at once
summary: The Agent's ring stays while the voice key is held and folds into the Edge light on release. A meeting never leaves the light. The Agent's work, or a question, takes the second half beside it.
status: confirmed
tags: [agent, edge, meetings, ux]
canonical_for: [edge-light-priorities, released-task-indicator]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user asked for blue on the Edge strip while the Agent uses Computer Use.
    confirmed_at: 2026-12-30
  - type: user-confirmed
    reference: On 2026-12-30 the user asked for the orb to keep spinning while the key is held and the Agent thinks, and for the light alone to move once the key is released. They asked how several lights should live in one Edge and suggested a priority or halves. The screenshot showed a meeting recording.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/EdgeFanPanel.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandView.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/ActiveToolAccessTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-27-hold-until-release.md, 2026-12-29-no-computer-use-ring.md, 2026-12-30-edge-stays-beside-answer.md, 2026-12-30-release-ends-computer-use.md]
---

# One Edge light shows a meeting and the Agent at once

## Context

After the key went up, the 48 pt ring stayed beside the display edge until
the answer. It looked as if the Agent still needed the user. During a meeting
the resting light is red the whole time, so the Agent's colors had no place
on it.

## Decision

Key down means the user is talking to the Agent. The ring stays, also while
the Agent works. Key up means the task is handed over. The ring folds into
the light. Blue travels along it while Computer Use is active. Other work
keeps violet and pink. The preference alone never changes the color.
The light returns to rest on answer, error or stop. A typed task looks
the same from the moment it is sent.

What the light shows depends on how long each thing lasts:

1. **Speech, the text field and an open tool** last for moments and need the
   user. They take the whole place as a ring. Afterwards the light returns
   with whatever is still going on. The ring of an open tool shows the
   Agent's colors while a task runs.
2. **A meeting** lasts for an hour, and the user must always see that it is
   being recorded. Its red, or amber on pause, never leaves the light.
3. **A question** for the user goes before the Agent's work, which often
   waits for that answer.
4. **The Agent's work.**
5. **Rest.**

With a meeting the light splits into two halves. The meeting keeps the top
half, or the left one on a horizontal edge. The question or the Agent's work
has the other. The halves take the 4 × 30 pt of the single light, with a 2 pt
gap, so the target, click and drag stay the same. Without a meeting one state
has the whole light. There are never three parts.

The pause mark lies across the light, so it appears only when the meeting has
the light to itself. The timer still shows the pause.

The × of an earlier answer returns beside the light after release. It closes
that answer and leaves the task running. Escape stops the task, so its key is
not shown under that ×.

## Why halves and not a priority alone

Hiding the recording would be a privacy problem. Hiding the Agent would leave
no sign of a task the user is waiting for. Alternating colors would show the
wrong one at any given glance, and a fixed order can be learned.

## Limits

Google Search keeps its ring for the moment between speech and the browser.
With Reduce Motion the colors stay still. The light does not show progress.
