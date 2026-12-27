---
id: hold-until-release
type: decision
title: Key-up ends the spoken request
summary: While the voice key is held the Agent listens and works on what is clear. A pause or a greeting is not the end. Release means the user has said everything, and the Agent answers, asks or continues.
status: observed
tags: [agent, speech, hotkeys, macos]
canonical_for: [agent-hold-turn-taking]
verified_at: 2026-12-27
sources:
  - type: user-confirmed
    reference: On 2026-12-27 the user clarified that the Orb must keep moving with speech and show transcription throughout a hold. The Agent works from arriving context without taking the interface. At release it finishes outstanding work and ends the session.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandAgentFlowStore.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/VoiceOrbView.swift
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user reported that a greeting during a hold got an immediate reply and knocked the Agent out of the hold. They want it to work as a full agent under the held key and to treat key-up as the end of the command, after which it may ask or keep working. They may also go on talking for a long time.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveSpeech.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveDirectionTests.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-27
related: [2026-12-26-agent-live.md, 2026-12-27-dictate-during-reply.md, 2026-12-27-live-computer-use-reliability.md]
---

# Key-up ends the spoken request

## Context

A pause of 420 ms ends a phrase, so an early command can start while the
user keeps talking. The app also took that pause for the end of a turn. A
lone “hello” became a finished request and was answered at once. Each
pause also switched the ring from recording to thinking. Releasing the key
after half a request showed an error instead of a question.

Even with key state in the request, the first response or plan opened
the answer panel. The Orb also read the ordinary dictation meter while
Live used its own microphone. The user reported losing the interface
as soon as the Agent replied.

## Decision

While the key is held:

- Start clear tasks and process complete questions in the background.
  Keep the recording surface through partial results, plans and replies.
  An unanswered permission stays pending and cannot receive a shortcut.
- Keep a greeting or a call for attention that opens the hold. Send it with
  the next phrase. Later in the same hold the word can be an answer or a
  text to type, so it is delivered at once.
- Do not show a question back before any work was done. Remember the words
  and ask after release. This can cost one more model request.
- Drive the Orb from the Live mic. Computer Use keeps its blue tint.
  The visible transcript joins the end of confirmed speech and the latest
  hypotheses in microphone order. It never serves as an instruction.

Key-up means that the user has said everything. Deliver whatever still
waited for more words. The Agent acts on it, answers or asks one short
question. If the key comes up while the model decides to wait, tell it so
in the same turn. No additional request is needed for completed work.
Show answers, errors and pending approvals after release. A verified
action with no other result gets the usual completion check.

A greeting that opens a new hold leaves a running task alone until the
request or key-up follows.

## How the model knows

The last line of a spoken message is `[Voice key: held]` or `[Voice key:
released]`. After the last phrase drains, the next ordinary model step
updates this line in place. Provider continuations stay intact. The state
never enters saved history or the visible query.
A conversation without a key has no such line and keeps the earlier rules.

## Alternatives

Waiting for key-up before doing anything would be simpler. It would also
take away work during a long hold, which the user asked to keep. A longer
pause only moves the problem and slows every command.

## Checks

Tests drive the session, the controller and the provider loop with a
stubbed network: a greeting alone, with more words, in a new hold beside a
running task and without a key, half a request, a question back, and key-up
during the decision. They also check that the ring never leaves recording
in these cases. A real microphone and paid models need an interactive check.
