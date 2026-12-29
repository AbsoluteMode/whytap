---
id: live-computer-feedback
type: decision
title: Show the Agent's click and check the target locally
summary: Computer Use checks a control, fills an empty field in one call and changes tactics after a missed target.
status: observed
tags: [agent, computer-use, accessibility, cursor, typing]
canonical_for: [agent-click-marker, agent-local-control-feedback, agent-fill-field]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user requested a separate Agent cursor, local verification, fewer model steps and an alternative when the current route stalls.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacFeedback.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveMacFeedbackTests.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-29
related: [2026-12-28-agent-initiative.md, 2026-12-29-live-task-continuity.md]
---

# Show the Agent's click and check the target locally

## Context and alternatives

In a 1920 by 1080 test frame a small checkbox went unnoticed by the
thumbnail comparison. A distant animation passed it. More frequent uploads
would still leave the same blind spot. A separate model decision for focus,
typing and verification adds a network round trip at each step.

## Decision and rationale

Keep the original frames for input checks and Shot. A click-through panel
shows the user where a click landed. Mark only a copy of the next view
sent to the model. Use the same coordinates on displays with different
origins and scales. Keep the system cursor in manual screen shares.

Read focus, menu and toggle state on the bound control when available.
Use the original pixels around the point to decide whether the model can
inspect a visible change. Keep delivery unverified. Check a reviewed
submission before another final action in that app.

For an empty field, bind the editor under the point. Confirm focus and
check the live request again before writing. Read back the expected value.
This step has no Return option and cannot replace an existing draft.

An offscreen WebKit form accepted a selected-text write to a blank
textarea without changing its contents. A value write on a fresh empty
textarea succeeded. Choose the value path before dispatch when it is
available. Never reconstruct a nonempty rich editor as plain text or
send a second write after an ambiguous result.

## Comments and objections

The user reported repeated attempts at a single step and having to ask
again when the first route failed. Choosing another control by proximity
could act on the wrong item.

## Resolution and consequences

When a child redraws, the same named navigation button can still accept
one press. A definite miss can supply fresh named controls. The model
chooses another route. Block a repeat at an unchanged point and never
replay an uncertain write. A visual change alone cannot prove what an
external service did. Availability of native controls depends on the app.

## Sources

The tests above use local frames, windows and scripted responses. They
check the requests made and the input dispatched without contacting a
live recipient or a model provider.

## Supersedes

This updates click observation and the pointer in Computer Use. The voice
confirmation rules in [Agent initiative](2026-12-28-agent-initiative.md)
still apply.
