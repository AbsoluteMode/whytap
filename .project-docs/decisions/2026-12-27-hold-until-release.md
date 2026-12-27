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
    reference: On 2026-12-27 the user reported that a plain “привет” in a hold got an immediate “Привет!” and knocked the Agent out of the hold. They want it to work as a full agent under the held key and to treat key-up as the end of the command, after which it may ask or keep working. They may also go on talking for a long time.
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
lone “привет” became a finished request and was answered at once. Each
pause also switched the ring from recording to thinking. Releasing the key
after half a request showed an error instead of a question.

The model could not know better: nothing told it whether the key was down.

## Decision

While the key is held:

- Start clear tasks and answer complete questions, as before. The answer
  appears beside the recording, which goes on.
- Keep a greeting or a call for attention that opens the hold. Send it with
  the next phrase. Later in the same hold the word can be an answer or a
  text to type, so it is delivered at once.
- Do not show a question back before any work was done. Remember the words
  and ask after release. This can cost one more model request.
- Leave the ring in recording until there is something to show. Under a
  held key it keeps listening while a task runs. Mac control keeps its blue
  ring.

Key-up means that the user has said everything. Deliver whatever still
waited for more words. The Agent acts on it, answers or asks one short
question. If the key comes up while the model decides to wait, tell it so
in the same turn. If it still finds no request, say so once and stop.

A greeting that opens a new hold leaves a running task alone until the
request or key-up follows.

## How the model knows

The last line of a spoken message is `[Voice key: held]` or `[Voice key:
released]`. It is written into that message only. The system prompt, the
tools and the saved history stay the same, so the prompt cache survives.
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
