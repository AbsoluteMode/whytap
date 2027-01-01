---
id: live-task-continuity
type: decision
title: Keep Live work and its spoken decision together
summary: Finish verified local steps promptly and ask once for a bound submission.
status: observed
tags: [agent, computer-use, voice, approvals, latency]
canonical_for: [agent-live-task-continuity]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user chose continuous task context, local field recovery, one spoken send decision and a quieter Live surface.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacTask.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacReview.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-29
related: [2026-12-29-live-conversational-review.md, 2026-12-29-live-computer-feedback.md]
---

# Keep Live work and its spoken decision together

## Context and alternatives

A user could add a step while the previous step was finishing. A verified
edit could still be followed by a stale warning about navigation. A model
could also ask for permission in an ordinary reply. With no action bound,
the answer would start another round and another question.

## Decision and rationale

Retain new speech in the active job when possible. Carry the last computer
step within the share for the same app. Keep approval tickets and control
handles out of that summary. Only an explicit Computer Use launch can take
the local route into a new share. Check the app and the window first.

Resolve an editor inside a wrapper only at the original point. Require
one empty field, current focus and a verified write. A terminal draft
can finish locally. Earlier uncertain navigation in the same app can
yield to a verified edit. A submission retains its own observation gate.

For a misplaced spoken send question, give the model one chance to propose
the actual action. Prose grants nothing. Keep connector proposals within
the available source catalog, including any restrictions from prior reads.
Show the action, destination and draft when available. Accept an explicit
answer to the armed proposal.
Recheck the same window, editor and draft. Keep the decision scoped to
one operation even if the model inspects again or changes tools.

## Comments and objections

The user wanted fewer repeated questions and technical indicators.
Keep the Orb, transcript, requested plans, replies and actionable errors.
The next reply takes precedence over a temporary confirmation mark.

## Resolution and consequences

Tests count requests, questions and input events on a scripted display.
They cannot predict provider latency or establish delivery. An ambiguous
editor or changed target still needs a fresh observation.

## Sources

See the implementation and tests above.

## Supersedes

Extends the existing Live computer feedback and conversational review decisions.
