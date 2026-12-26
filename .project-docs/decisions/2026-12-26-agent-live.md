---
id: agent-live
type: decision
title: Let the user interrupt an open native Agent conversation
summary: Use the selected Agent voice route per utterance, stop playback on speech onset and bind each Mac control action to an inspected window.
status: observed
tags: [agent, speech, accessibility, approvals, macos]
canonical_for: [native-agent-live]
verified_at: 2026-12-26
sources:
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveAudio.swift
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
related: [2026-12-26-agent-objects.md, 2026-12-19-agent-action-check.md]
---

# Let the user interrupt an open native Agent conversation

## Context

A correction can arrive while a reply is playing, an action is awaiting
approval or a transcription is still finishing. Waiting for the end of the
next request to stop the old one leaves time for the wrong effect.

## Decision

Offer Live in the empty native Agent composer. Preserve the current shortcuts
and provider choices. Keep one duplex microphone during an explicitly opened
session. Detect speech locally in 20 ms frames and finish after 720 ms
of silence. Keep up to 280 ms at the start. During playback the stricter
onset threshold can miss a soft first syllable. Look back up to 640 ms for
that signal, including up to 40 ms before it. Quiet starts still use the
ordinary lead-in. This changes neither the trigger nor the end of a turn.
The selected speech route gets segments.
The native Agent sees a completed utterance. System speech reads short replies.
Live does not continuously capture video or system audio. This path allows
local recognition without adding a separate realtime model account.

A socket can close between “send the email” and “wait, don't send it”.
Drop may recover the earlier words. Live requires both the local end of
speech and provider evidence that the final audio was processed. Observe
[ElevenLabs' committed transcript](https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime)
after manual commit, [Deepgram's final metadata](https://developers.deepgram.com/docs/close-stream)
after CloseStream, Soniox finalization or the OpenAI adapter's final turn
boundary. A failed audio write invalidates that utterance. The usage meter
forwards the same evidence. On failure Live closes the microphone and offers
a new attempt. This cannot detect words misheard by a speech model.

Speech onset stops playback and withdraws the preceding job, even while a
permission card is up. Bind authorization separately to a session and job.
Treat an interrupted request as quoted context for the next correction.
Completed effects cannot be undone by cancelling a task. Mute closes input.
Stop cancels pending work. A locked or sleeping Mac must not resume listening.
An active session counts as activity for replacement and backup gates.

Use the native Whytap operation or a configured connector when possible.
Opening an app uses its exact installed name. To manipulate a control use
an inspected front window and one-use reference. Check the application,
window, element and relevant state again at execution. Always show a card
for a control action, including the replacement value where applicable.
Discard the snapshot after use. Avoid coordinates, simulated typing, secret
fields and changing privacy settings. A successful press only establishes
that the control accepted the action.

## Checks

Drive the real audio converter and provider session with generated buffers
and a fake upstream. Interrupt a live draft before approval, change the front
app or control while waiting, and deliver a late reply after Stop. Exercise
the unshown panels with local events. Physical microphone quality, acoustic
echo cancellation, real applications and delivery still require an interactive
check with the owner.
