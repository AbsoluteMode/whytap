---
id: release-ends-computer-use
type: decision
title: Releasing the voice key lets the task finish and ends Computer Use
summary: While voice input is open the Agent listens and keeps the screen for follow-ups. After release it finishes the task, then the screen closes.
status: confirmed
tags: [agent, speech, computer-use]
canonical_for: [agent-computer-use-lifetime]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user restated the agreement. Releasing the key leaves Agent mode, and the Agent finishes its task. A wait after that was never part of it.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveSpeedTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md, 2026-12-29-no-computer-use-ring.md, 2026-12-28-agent-initiative.md, 2026-12-30-agent-hears-the-user-out.md, 2026-12-30-edge-light-priorities.md, 2026-12-30-edge-stays-beside-answer.md]
---

# Release ends Computer Use

## Context

On 2026-12-27 the user defined release as the end of the command: the Agent
finishes outstanding work and the session ends. A day later Computer Use was
kept open for 60 seconds after the reply to save time on follow-ups. That also
applied after release, so a mode the user had left was still on.

## Decision and rationale

- Voice input open: the Agent listens the whole time, also after a reply, and
  the screen stays available for the next phrase in the same app.
- Release during a task: the microphone closes, the task continues to its end
  with the screen it needs, including an approval.
- Task done and voice input closed: the screen closes at once.
- The same applies to a typed task, which has no open voice input.
- In Toggle the second press is the release. While voice input stays open, "stop",
  another front app, the text field and 60 seconds of silence still close
  the screen.

## Consequences

The next hold starts without the screen. Opening the display takes about
0.3 seconds in the local log of 2026-12-29. If the Agent first has to ask
for it, that is one more model step of about 1.7 seconds. A direct
instruction such as "scroll down" opens it without that step.

Any faster start must be tied to the voice key. Do not keep the screen open
after release.

## Supersedes

Replaces the 60 seconds after release in
[Follow-ups without re-entering Computer Use](2026-12-28-agent-live-speed.md).
