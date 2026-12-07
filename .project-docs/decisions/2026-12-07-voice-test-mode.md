---
id: voice-test-mode-2026-12-07
type: decision
title: Voice Test plays a real session to the user's own headphones, exactly as the call would hear it
summary: The Voice window's Test button runs the same Gemini session as Start, but the mix (the original at the user's level plus the translation at 0 dB) plays on the default output device, never Whytap Microphone. It needs no driver, costs the same as a session, is recorded in Costs, and leaves a running call to the relay.
status: proposed
tags: [audio, translation, voice, ux]
canonical_for: [voice-test-mode]
verified_at: 2026-12-07
sources:
  - type: user-confirmed
    reference: On 2026-12-07 the maintainer asked for a check mode in which the user hears themselves. The contributor chose what the user hears (the call's mix, not the translation alone), where the button sits (the Voice window, beside Start) and that Test works without Whytap Microphone. Open for the maintainer's review.
    confirmed_at: 2026-12-07
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/VoiceTranslationModel.swift
    confirmed_at: 2026-12-07
  - type: repository
    reference: Tests/SidekeyTests/VoiceTranslation/VoiceTranslationModelTests.swift
    confirmed_at: 2026-12-07
related: [2026-12-01-voice-translation-gemini-session.md, 2026-12-04-voice-always-on-microphone.md]
---

## Context

Before a call, a user cannot tell what the other side will hear: how the
translation sounds, how late it comes, or whether their own voice underneath
is too loud. The maintainer asked for a mode in which the user hears
themselves.

## Decision

- **Test** sits beside Start in the Voice window. It starts the same session
  as Start (same key check, microphone prompt, Gemini model, target language
  and voice) and sets `VoiceTranslationModel.isTesting`.
- The output is `VoiceAudioDevices.listeningDevice()`, the default output
  device (headphones or speakers), never Whytap's own feed. The mix is the
  call's mix: the original at the user's level, the translation at 0 dB.
- Whytap Microphone is not needed, so a user can try Voice before installing
  the driver.
- The window shows Testing and asks for headphones: from speakers the mix
  reaches the microphone again.
- For a call that reads Whytap Microphone a Test is as if no session ran:
  the relay keeps carrying the user's voice, the pill does not show it as
  translation, and hanging up does not stop it. Closing the window ends it.
- The session is billed like any other, so its open time is recorded in Costs.

## Rejected

- **The translation alone.** It is quieter to listen to, but it cannot check
  the level of the user's own voice, which is half of what the call hears.
- **A Test switch on the pill.** Testing in the middle of a call would take
  the translation away from the other side.
