---
id: voice-always-on-microphone-2026-12-04
type: decision
title: Whytap Microphone carries the user's own voice whenever something reads it; translation is turned on for the call and ends with it
summary: While any process records from Whytap Microphone and no Voice session is speaking into it, Whytap relays the physical microphone into the Feed at full level (no provider, nothing leaves the Mac), so a call app can keep Whytap Microphone selected for good. Translate my voice (the island's Voice tool or Voice's Settings screen) translates the call that reads the device, or waits for the next one, and turns itself off 5 s after that call stops reading. Apple's voice processing is not used against the call's own sound leaking into the microphone.
status: proposed
tags: [audio, translation, calls, voice, virtual-device, ux, privacy]
canonical_for: [voice-relay, voice-call-translation-switch]
verified_at: 2026-12-07
sources:
  - type: user-confirmed
    reference: After the first live call through Whytap Microphone on 2026-12-03, the contributor found switching the call app's microphone between Whytap Microphone and the real one too much work and asked for Whytap Microphone to be always selected with a button that turns translation on and off; on 2026-12-04 they chose a pill under the island over a control inside the island or a hotkey. The relay is option B of the task's spec (2026-11-30). Open for the maintainer's review.
    confirmed_at: 2026-12-04
  - type: user-confirmed
    reference: On 2026-12-07 the maintainer reviewed the pill and asked for Voice to live in Settings with an indicator in the island instead; the contributor chose the island's Voice tool as the switch and that the switch lasts until the call ends. See 2026-12-07-voice-in-settings-and-island.md.
    confirmed_at: 2026-12-07
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/VoiceRelay.swift
    confirmed_at: 2026-12-04
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/VoiceCallCoordinator.swift
    confirmed_at: 2026-12-04
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/WhytapMicrophoneMonitor.swift
    confirmed_at: 2026-12-04
  - type: repository
    reference: Tests/SidekeyTests/VoiceTranslation/VoiceCallCoordinatorTests.swift
    confirmed_at: 2026-12-04
related: [2026-12-01-whytap-microphone-driver.md, 2026-12-01-voice-translation-gemini-session.md]
---

## Context

Until now Whytap Microphone carried sound only while a Voice session ran.
A user who picked it in Telegram, Meet or Zoom was silent in every call
without translation, so they had to switch the call app's microphone before
and after each translated call. In the first live call (2026-12-03) that was
the main friction, along with finding the Start button in a window opened
from the Translate palette's context menu.

## Decision

- **Relay.** `WhytapMicrophoneMonitor` watches, off the main thread, whether
  any process records from Whytap Microphone (`IsRunningSomewhere`) and
  whether a process other than Whytap does (`kAudioProcessPropertyDevices`
  with `IsRunningInput`, polled every 2 s while only Whytap reads it). While
  something reads it, no session is live, reconnecting or finishing, and
  microphone access is granted, `VoiceRelay` runs the same `VoiceAudioIO`
  as a session with the original at 0 dB and no provider. During Connecting
  the relay keeps running, so the call never goes silent; once the session's
  own audio is up the relay stops. A start that fails (no microphone yet,
  the HAL still moving devices) is retried every second up to five times;
  more than five device-change rebuilds a minute are ignored, so a flapping
  device cannot chop the voice all call long.
- **Translate my voice.** The island's Voice tool and Voice's Settings
  screen set `VoiceCallState.armed` (2026-12-07; until then a pill under the
  island did). While it is on and another app (a call) reads Whytap
  Microphone, `VoiceCallCoordinator` starts the call's session; turned on
  with no call, it waits for one. Whytap's own reading (Drop, when Whytap
  Microphone is the system input) is not a call. A session that failed
  starts again only when the user turns translation on again, so a refused
  key never loops.
- **The call ends it.** 5 s after nothing reads Whytap Microphone any more
  (call apps reopen the device when switching speakers), the session stops
  and Translate my voice turns off: the next call starts untranslated.
- **Microphone access when the call needs it.** If access was never
  decided, Whytap asks once when a call first reads Whytap Microphone; if
  it was denied, the relay stays off and Voice's screen says why.
- **No update restart during a call.** While a call reads Whytap Microphone
  (`AppState.voiceCallActive`), an app-initiated update restart waits: a
  quit would cut the user's voice even without translation.

## Why

- The call app keeps one microphone; the user flips one switch.
- The relay sends nothing anywhere: the invariant that only the provider
  the user chose receives audio, and only while translating, holds.
- Detection and relay start run off the main thread: the HAL stalls exactly
  when a call brings its devices up.

## Rejected

- **Making Whytap Microphone the system default at Start** (the spec's
  option A): it changes a system setting behind the user's back and every
  failure path has to restore it.
- **A pill under the island** (2026-12-04 to 2026-12-07): a second surface
  next to the island, rejected at the maintainer's review in favour of the
  island's own tool and indicator.
- **Apple voice processing (`kAudioUnitSubType_VoiceProcessingIO`) against
  the far side leaking into the microphone.** In a test on 2026-12-04 the
  AVAudioEngine variant failed to initialize (-10875) with explicit and with
  default devices; the raw unit ran, but while it was on, other apps' audio
  played noticeably quieter even with ducking at its minimum, so the user
  would hear the other side worse. Whether it cancelled another app's sound
  could not be measured reliably. With an English-speaking other side the
  leak mostly shows only in the window's text: Gemini does not speak
  English back into English (`echoTargetLanguage: false`).

## Limits

- If Whytap is not running, a call app set to Whytap Microphone records
  silence. Whytap normally runs all the time; the Voice guide says so.
- While a call reads Whytap Microphone, Whytap keeps the physical
  microphone open (the orange dot), as the call app would.
- With Whytap Microphone as the system input, Drop and Meeting Notes record
  through the relay; during a translated session they would hear the mix.
- A call joining while only Whytap reads the device is noticed within 2 s.
