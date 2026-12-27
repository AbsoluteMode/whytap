---
id: dictate-during-reply
type: decision
title: Keep the Agent working while the user dictates into a field
summary: A Drop take borrows the microphone from Live. The running task, finished requests and answers continue. Mac actions wait until the dictated text is in place.
status: observed
tags: [agent, speech, drop, computer-use, macos]
canonical_for: [drop-during-live]
verified_at: 2026-12-27
sources:
  - type: user-confirmed
    reference: On 2026-12-27 the user asked that the Agent's replies do not interrupt the interaction and that they can keep dictating while it answers.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveTimeLimit.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveDictationTests.swift
    confirmed_at: 2026-12-27
related: [2026-12-26-agent-live.md, 2026-12-26-live-mac.md, 2026-12-27-hold-until-release.md, 2026-12-27-live-computer-use-reliability.md]
---

# Keep the Agent working while the user dictates into a field

## Context

Speech inside the Agent hold already continued through a reply. Drop did
not. The start of any Drop take stopped the whole Live session, cancelled
the running job and discarded a phrase that was still being recognized.
Asking a question and then dictating a message lost the answer.

The rule existed so that one utterance could never run both a dictation
and an Agent action. Closing the microphone is enough for that.

## Decision

When Drop starts recording, Live closes its own microphone and discards
only the phrase still being spoken into it. Requests that the user already
finished, a queued follow-up, the running task, its approval card and its
answer continue. The words of the take never reach the Agent. A session
with nothing left to do ends as before. While Drop records, a new Agent
hold does not open a second microphone.

A take ends by pasting into the field the user chose. Until the Drop phase
returns to idle, do not click, type, scroll, open an app or send a new
screen to the model. Then check the front app, the view and the target
again. If the user moved to another app, the existing check refuses the
action. A failed delivery that waits for Retry does not hold the Agent.

A take can last ten minutes and an Agent turn three. The time a task spends
waiting for a take does not count towards its limit. Work that needs no
screen keeps running and stays under the ordinary limit.

Locking, sleep, changing the provider and saying “stop” still end the
session. An instruction inside the Agent hold withdraws an open approval.
A standalone decision can answer a Computer Use card.

## Checks

Unit tests drive the phases of a take against a running job, an open
phrase, a phrase in recognition and a pending Mac edit. One test runs the
real controller and provider loop with a stubbed network: two replies
arrive during a take. Physical microphones, a real paste beside Computer
Use and provider latency need an interactive check.
