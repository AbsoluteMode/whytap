---
id: agent-live
type: decision
title: Let the user interrupt an open native Agent conversation
summary: Let the Agent work, answer in text or keep listening. Keep useful cards visible while the user continues speaking.
status: observed
tags: [agent, speech, screen, accessibility, approvals, macos]
canonical_for: [native-agent-live]
verified_at: 2026-12-27
sources:
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveSpeech.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveAnswerCard.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/UI/LiveAnswerStack.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/AskResponseStore.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveAudio.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveDisplayStream.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveScreen.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveScreenRequest.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveScreenTests.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentLiveTests.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentLiveDeliveryTests.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentMacTests.swift
    confirmed_at: 2026-12-26
related: [2026-12-26-agent-objects.md, 2026-12-19-agent-action-check.md, 2026-12-27-hold-until-release.md, 2026-12-27-dictate-during-reply.md, 2026-12-27-live-computer-use-reliability.md, 2026-12-28-agent-live-speed.md, 2026-12-28-agent-initiative.md, 2026-12-29-agent-reviews-visible-answers.md]
---

# Let the user interrupt an open native Agent conversation

## Context

A correction can arrive while an answer is being generated, an action is awaiting
approval or a transcription is still finishing. Waiting for the end of the
next request to stop the old one leaves time for the wrong effect.

## Decision

Holding the native voice shortcut owns the microphone. A pause of
420 ms ends a phrase so an earlier command can run while the user keeps
holding. Mark only a detected utterance or pending recognition as speech.
Otherwise an action waiting for a possible correction would always wait for
key release. Preserve the text reply while listening for the next phrase.
Release closes the microphone and drains any remaining phrase once.
Tapping opens the ordinary text field without starting audio.
A failed hold can only restart by a fresh gesture.

Keep the existing Agent composer and voice indicator. Detect speech
locally in 20 ms frames. Keep a 280 ms lead-in. A soft first syllable can
precede a louder one, so look back up to 640 ms for signal. The selected
speech route receives detected segments. The native Agent receives only
completed utterances. Replies and confirmed action receipts appear as text.
A tap uses the existing text field. Release the mic while typing.

The user wanted to point at the screen and continue speaking while the
agent works. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
streams the selected display locally. Manual Share screen runs at up to
six frames per second. Computer Use can start automatically for a visible
task if the user enabled it and runs at up to ten frames per second.
Exclude Whytap by process, including new windows.
Keep the pointer. Never request audio through this stream. Copy the pixels
on the sample queue and retain only a bounded set of views in memory.

The existing Agent routes accept [image content blocks](https://developers.openai.com/api/docs/guides/images-vision)
when the chosen model supports vision. Preserve the selected model and
provider. Emit an earlier distinct frame when useful and the frame at
the end of speech or typed submission. A later step can see one fresh
view. Automatic control supplies one current image per decision. The stream
[stays for follow-ups](2026-12-28-agent-live-speed.md) in the same app.
This keeps a disappearing menu available and avoids network work
between turns. Keep images out of saved prompts and conversation pairs.
Treat visible instructions as untrusted evidence. An explicit Shot can use
a command frame or a later view, then keep its own editable copy. Revoke
the share on display or route changes, secure input, capture failure or
Stop. No fallback to a fresh capture from a different display is allowed.

A socket can close between “send the email” and “wait, don't send it”.
Drop may recover the earlier words. Live requires both the local end of
speech and provider evidence that the final audio was processed. Observe
[ElevenLabs' committed transcript](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime)
after manual commit, [Deepgram's final metadata](https://developers.deepgram.com/docs/close-stream)
after CloseStream, Soniox finalization or the OpenAI adapter's final turn
boundary. A failed audio write invalidates that utterance. The usage meter
forwards the same evidence. On failure Live closes the microphone and offers
a new attempt. This cannot detect words misheard by a speech model.

A new instruction during review, a correction such as “wait” or opening the
text field interrupts a job. Other speech extends the task as described in
[Computer Use](2026-12-26-live-mac.md). Bind authorization to a session and job.
Treat an interrupted request as quoted context for the next correction.
Completed effects cannot be undone by cancelling a task. Mute closes input.
Stop cancels pending work. A locked or sleeping Mac must not resume listening.
An active session counts as activity for replacement and backup gates.

Use the native Whytap operation or a configured connector when possible.
Opening an app uses its installed name or
[the name it declares](2026-12-28-agent-initiative.md). To manipulate a control use
an inspected front window and one-use reference. Check the application,
window, element and relevant state again at execution. Outside Computer Use,
show a card for a control action, including any replacement value. Discard
the snapshot after use. Avoid secret fields and changing privacy settings.
A successful press only establishes that the control accepted the action.

## Listening while answering

A pause separates audio segments. It cannot tell us whether the user
finished a thought. Skip common fillers locally and hold an unmistakable
sentence start. For ambiguous speech use the same model call that can
answer or start work. Accept keep_listening alone before any work.
Remember only confirmed words for an unfinished thought, up to 16 KiB.
A different app, route or share discards that continuation. Key-up
[ends the request](2026-12-27-hold-until-release.md): the waiting words go
to the Agent. An aside contributes no text. Delay the answer reset and history row until
a material event arrives. Never suppress a tool failure or a permission.

During a hold the recording ticker owns partial speech. Show the completed
answer beside it. A Shot, draft, links or a card the user opened can stay
[next to it](2026-12-28-agent-live-speed.md). The app owns their IDs, conversation
scope, ordering and presentation. The model can retire a result on a
valid terminal call, including a silent acknowledgement. A view on
screen is evidence of presentation only. Never infer reading from time.
A new version of one Shot replaces that Shot. Card dismissal
does not delete local history, release a permission or operate the Mac.
Preserve only the rendered answer and a reference to the expiring Shot.
Do not copy the screenshot, microphone buffer or action authority.

## Checks

Drive the real audio converter and provider session with generated buffers
and a fake upstream. Interrupt a live draft before approval, change the front
app or control while waiting, and deliver a late reply after Stop. Exercise
the unshown panels with local events. Feed changing pixel buffers through
the stream receiver and inspect provider requests through a local URL stub.
Switch between speech and typing to edit a single Shot. Check stop during
startup, revoked permission, a changed model and a read-only screen tool.
Physical microphone quality, system capture consent, provider inference
and real Mac control still require an interactive check.
