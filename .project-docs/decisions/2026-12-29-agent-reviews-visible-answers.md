---
id: agent-reviews-visible-answers
type: decision
title: Let the Agent decide which earlier answers the user still needs
summary: With each spoken reply the Agent decides for every card on screen whether it stays. A shortened answer opens under the pointer, and the close control sits outside the card.
status: confirmed
tags: [agent, speech, edge]
canonical_for: [agent-visible-answer-review, agent-answer-hover, agent-answer-close-control]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user asked that the Agent take the answers on screen into account with each reply and decide whether the user still needs to see them or they can go.
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-29 the user asked for a nicer close control outside the card's frame, and for a previous but still current answer that is shortened to open on hover.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveAnswerCard.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/UI/LiveAnswerStack.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveAnswerCardTests.swift
    confirmed_at: 2026-12-29
related: [2026-12-26-agent-live.md, 2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md, 2026-12-30-edge-stays-beside-answer.md]
---

# Which earlier answer stays beside the new one

## Context and alternatives

A new answer always replaced plain text, and a Shot, a draft, links or an
opened card always stayed. The rule looked at the type of the content. It
removed a route the user wanted to compare and kept links from a finished task.

A second model request after each reply would judge just as well, but would add
cost and a visible delay before the old card goes. A timer cannot know what
the user is still working with.

## Decision and rationale

- The reply itself carries the review. The terminal tool call has
  `visible_cards`, one entry per card on screen with `still_needed`.
  It needs no extra request.
- If the Agent is unsure, the card stays. A wrong removal costs the user more
  than an extra card. History keeps both.
- Only cards that were offered in this request and seen by the user can be
  removed. Other IDs and malformed entries change nothing.
- Without a decision the earlier rule by content type applies.
- There is still room for two cards. The latest reply always has one of them.

## The shortened answer and the close control

Two answers share one fixed height. Resting the pointer on a shortened one
for 110 ms gives it the room it needs. The other answer shrinks by the
same amount, so nothing outside the pair moves. Crossing a card on the
way elsewhere does nothing. The split returns 240 ms after the pointer leaves.

The close control is a 24 pt circle in the card's own material, 6 pt outside
its frame at the top corner away from the light. The request and the answer
keep the full width. It appears on hover or keyboard focus and stays while the
pointer crosses the gap to it.

## Resolution and consequences

The review covers spoken replies. A typed turn shows a single answer.
Tests use a scripted model. They verify the contract and the result on
screen, not how well a particular model judges.

## Supersedes

Replaces the rule by content type in
[Follow-ups without re-entering Computer Use](2026-12-28-agent-live-speed.md)
wherever the Agent gives a decision.
