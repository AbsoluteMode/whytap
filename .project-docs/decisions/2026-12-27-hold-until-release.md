---
id: hold-until-release
type: decision
title: Voice input and text replies run together
summary: The Agent answers and works while the user continues speaking. Stopping voice input leaves only outstanding work.
status: observed
tags: [agent, speech, hotkeys, macos]
canonical_for: [agent-hold-turn-taking]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the user clarified that releasing the voice shortcut should leave the Agent working and the Orb moving until the task finishes.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Agent/AgentController.swift
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-27 the user reported that a later spoken reply seemed blocked by two earlier cards and that the Orb gave little feedback during work.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user clarified that the way they start and stop voice input should have no effect on when the Agent acts or answers.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user asked for a live conversation with voice input and text output. They expect a presence check to get a visible reply while the key is still down.
    confirmed_at: 2026-12-27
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
related: [2026-12-26-agent-live.md, 2026-12-27-dictate-during-reply.md, 2026-12-27-live-computer-use-reliability.md, 2026-12-27-live-mac-review.md, 2026-12-28-agent-live-speed.md, 2026-12-29-agent-reviews-visible-answers.md, 2026-12-29-no-computer-use-ring.md, 2026-12-30-release-ends-computer-use.md, 2026-12-30-agent-hears-the-user-out.md, 2026-12-30-edge-light-priorities.md, 2026-12-30-edge-stays-beside-answer.md]
---

# Voice input and text replies run together

## Context

A pause of about 420 ms lets the recognizer finish a phrase while the
user continues holding the key. Originally an answer replaced the Orb
and transcript. Keeping the entire answer hidden until release then made
even a direct presence check look unanswered.

## Decision

- Use one voice session for Hold, Toggle and explicit start and stop.
  A gesture only sets the input boundaries. Sending the first command
  on the second tap left a complete transcript on screen with no answer.
  Toggle reads the microphone state even during a running action.
- Give confirmed phrases to the Agent, including an opening greeting.
  Questions, replies, plans and errors can appear while the user speaks.
  A ready answer first [lets a started phrase finish](2026-12-30-agent-hears-the-user-out.md).
  The model can wait for an incomplete thought or ignore an aside.
  Opening a display for the task counts as preparation. In a reproduced
  failure, new speech interrupted a proposed scroll before it ran. The
  model asked to wait for the end of the sentence. The app rejected that
  decision because the model had requested the display. The same choice
  already worked when Whytap opened the display directly.
  Keep confirmed words across this temporary view in the same input, app
  and route. Bind actions to the actual grant and discard old proposals
  and pixels with it. A manual share remains part of the speech context.
  Work already attempted, a failed grant, a plan or a search still needs
  a visible outcome or a verified completion.
- Keep the recording strip and Orb visible beside the reply. Only the
  recording owns the shortcut during a hold. The [approval card](2026-12-27-live-mac-review.md)
  accepts a decision while answer shortcuts wait for release. Releasing
  cannot approve anything.
- Keep the Orb moving through the rest of a spoken task, even beside a
  checklist or an earlier reply. A modifier used in a new chord can send
  a cancellation without opening another microphone. Ignore that event
  after release. Closing earlier replies leaves the active task intact.
  Escape still stops work while the answer owns it.
- Give each completed card its own close button on hover. Recheck the local
  card ID on release so the first click cannot affect a replacement or a
  review. Keep the same microphone and any pending task.
- An explicit local launch into Computer Use can finish before the Orb
  has visibly moved. Show one checklist step once the window is verified.
  Retire that receipt on the next completed action so it cannot resurface
  after a review. Leave other checklists and saved replies alone.
  With the key already up, the launch is the whole task and
  [the screen closes](2026-12-30-release-ends-computer-use.md).
- Drive the Orb from the Live mic, in the Agent's own colors.
  The visible transcript shows [the current phrase](2026-12-28-agent-live-speed.md).
  It never serves as an instruction.

Release or the second tap closes the microphone and drains pending speech once.
If the model was waiting for an unfinished request, it can now finish
or ask for clarification. Completed work needs no extra model request.
A verified action with no other result finishes quietly. The previous cards
remain available until dismissed or displaced by a real result. A new
answer or checklist immediately takes the lower slot while speech continues.
The Orb uses the strongest 20 ms frame in each audio packet so silence at
the end of a packet does not erase a short syllable.

## How the model knows

The last line of a spoken message is `[Voice key: held]` or `[Voice key:
released]`. A line above it can mark
[words that began before the last reply](2026-12-28-agent-live-speed.md). These markers describe the input in either shortcut mode.
After the last phrase drains, the next ordinary model step
updates this line in place. Provider continuations stay intact. The state
never enters saved history or the visible query.
A conversation without a key has no such line and keeps the earlier rules.

## Alternatives

Waiting for key-up before doing anything would be simpler. It would also
take away work during a long hold, which the user asked to keep. A longer
pause only moves the problem and slows every command.

## Checks

Tests use a simulated microphone and a stubbed model. The first answer
arrives during a next phrase that outlasts the wait. Both the answer and the partial transcript
are visible, the microphone opens once and the answer shortcuts remain
inactive. Other tests cover an unfinished phrase, an approval, a clarification,
a correction and release during a model call. Delay a follow-up before
and after a tool call. Check the Orb, dismissal of the old reply, an
abandoned modifier gesture, explicit cancellation and a single execution.
