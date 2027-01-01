---
id: agent-bypass-review
type: decision
title: Apply the Agent Bypass setting to every Agent confirmation
summary: Skip review in Bypass while retaining target checks and connector access.
status: confirmed
tags: [agent, computer-use, connectors, approvals, edge]
canonical_for: [agent-bypass-review]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: The user requested that the existing Agent Bypass mode skip Agent confirmations, including form submission, and that the close control above a question follow Edge.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/Assistant/NativeAgentSourcesTests.swift
    confirmed_at: 2026-12-29
related: [2026-12-13-agent-accept.md, 2026-12-23-agent-connectors.md, 2026-12-27-personal-connectors.md, 2026-12-28-agent-live-speed.md, 2026-12-29-live-conversational-review.md]
---

# Apply the existing Bypass setting across the Agent

## Context and alternatives

Computer Use and connectors had exceptions to the Agent setting. A form
could still wait for a spoken decision. A service could ask twice for one
action. Hiding the card alone would leave the operation waiting.

## Decision and rationale

Decide whether to ask before creating a permission request. In Bypass
the model leaves the question empty. A misplaced question can return to
the model once to get a concrete action. The question grants no authority.
Preparing a draft or filling fields alone does not request submission.

Keep the same target checks, submission history and outcome checks. Apply a
spoken correction received while resolving the recipient before sending.
Only a connector already enabled for sending can act. Its access choice
reads **Read and send** in Bypass and retains its stored value. A validated
Google continuation is for the pending operation alone.

## Comments and objections

Bypass allows irreversible actions without an extra decision. State this in
Settings. Keep Bypass off by default and preserve the user's saved choice.
Read-only runs, source restrictions, macOS permissions, authentication
and the separate Case broker retain their existing policies.

## Resolution and consequences

With Bypass off, place the review close control above the question on the
Edge side and move its click target with it. An ordinary reply keeps its
own close control. Only an explicit click on selectable reply text gives
that field keyboard focus, even while the recording row is visible.

## Sources

See the user decision and repository paths above.

## Supersedes

Replaces the mandatory Bypass reviews for Mac submissions and outgoing
connector operations in the earlier decisions linked above.
