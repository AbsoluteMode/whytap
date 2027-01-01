---
id: live-conversational-review
type: decision
title: Ask about the proposed message in the same Computer Use step
summary: Bind an empty editor to the proposal and interpret an explicit spoken answer locally.
status: observed
tags: [agent, computer-use, voice, approvals, latency]
canonical_for: [agent-spoken-message-question]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user asked for the Agent to phrase the send question naturally and to reduce redundant Computer Use steps.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacReview.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/AgentReviewCard.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacAccess.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-29
related: [2026-12-27-live-mac-review.md, 2026-12-29-live-task-continuity.md, 2026-12-29-agent-bypass-review.md]
---

# Ask once about the actual message

## Context and alternatives

Separate model turns for finding a visible editor, focusing it and proposing
text added latency. Treating a polite confirmation as a new instruction
cancelled the pending action. Asking in a separate text reply also lost
the connection to the action.

## Decision and rationale

Let the model phrase its question alongside a proposed send or publication.
Use the app, target and draft from the actual request. A short local
question covers missing wording, a narrow card and connector previews.
The wording has no authority. Keep the [single-use decision](2026-12-27-live-mac-review.md)
and consume an explicit final answer in the same job. A longer correction
is a new instruction. Never extract an approval from part of that speech.

For a visible empty editor the model can supply the point and message
together. Bind that editor first. A failed binding cannot redirect input
to the old caret. After approval, verify the same editor, write once and
check the result and the user's request before Return. A draft-only fill
still has no submit option.

After Return, check the same editor and window locally. A cleared field,
matching visible text outside it and changed pixels there in a fresh
frame let the model examine the result in its next step. Send only the
observation flag with that step. Do not expose the surrounding text.
Otherwise require the normal inspection. Neither path proves network
delivery. The local check never unlocks a second submission.

## Comments and objections

A redrawn child can make a chat row appear to have changed. Press its
parent only with the original accessible object, name, identifier, frame
and point intact. A nearby row with the same name is insufficient.
If an inspection already listed the intended control and it supports
press, prefer its current one-use ID. A visual click on changing pixels
can otherwise force another lookup. The app never guesses which listed
control to use after a mismatch.

## Resolution and consequences

An explicit request to open a named chat in the front chat app can include
the message without adding a routing turn. The scripted display test goes
from that list to a question in two model calls. A real model may need
more evidence. Verify the result after submission and never retry to check.

## Sources

See the source and test paths above.

## Supersedes

Extends the existing voice review decision.
