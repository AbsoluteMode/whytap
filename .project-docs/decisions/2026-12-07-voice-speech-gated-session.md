---
id: voice-speech-gated-session-2026-12-07
type: decision
title: Voice keeps the Gemini connection open only while the user speaks
summary: A Silero speech detector on the Mac decides whether the user speaks (a level gate while it cannot tell). The first Gemini connection opens at once (a bad key fails first); after 30 s without speech, once no translated audio arrived for 3 s, it is closed and nothing is sent. The last 1.5 s of microphone audio is kept and sent first when speech opens a new connection, followed by what arrived while it opened. A reopen that fails for a network reason is retried on the next speech. Each connection is one Costs entry. This replaced the ten-minute idle stop.
status: proposed
tags: [audio, translation, voice, cost, privacy]
canonical_for: [voice-speech-gate]
verified_at: 2026-12-07
sources:
  - type: user-confirmed
    reference: On 2026-12-07 the maintainer asked that a user who speaks five minutes of an hour-long meeting not pay for sixty, with a fast VAD that raises the connection quickly and lets it go after about 30 seconds.
    confirmed_at: 2026-12-07
  - type: external
    reference: Gemini 4 Live Translate pricing footnote (aistudio.google.com/docs/pricing), as collected in the task's research-google.md on 2026-12-07; billing is per audio token at 25 tokens/s in each direction, with no session fee.
    confirmed_at: 2026-12-07
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/SpeechGatedSession.swift
    confirmed_at: 2026-12-07
  - type: repository
    reference: Tests/SidekeyTests/VoiceTranslation/SpeechGatedSessionTests.swift
    confirmed_at: 2026-12-07
related: [2026-12-01-voice-translation-gemini-session.md, 2026-12-07-voice-in-settings-and-island.md]
---

## Context

Google bills Gemini Live Translate per audio token, about 25 tokens a second
in each direction, and Translate streams output audio (silence too) for as
long as input audio flows. A session kept open for a one-hour meeting costs
about $2.2 even if the user speaks for five minutes. The ten-minute idle stop
did not help a meeting: it ended translation while the other side talked, and
until then every silent second was billed.

## Decision

- `SpeechGatedSession` wraps the provider session behind the same
  `SpeechToSpeechSession` protocol, so the model and the call coordinator
  keep one session per call.
- The first connection opens at Start, before the microphone, as before: a
  refused key fails at once and captures nothing.
- `SileroSpeechDetector` runs FluidAudio's Silero VAD on the 16 kHz
  microphone stream (256 ms chunks, its streaming hysteresis). Its model is
  the meeting detector's, downloaded once from Hugging Face and loaded in the
  background. Until it loads, if it cannot, or with a provider rate other
  than 16 kHz, a level gate decides (RMS above 0.01, about -40 dBFS): Voice
  never goes deaf, and a missing model never keeps a connection open for a
  whole meeting.
- After 30 s without speech, and once no translated audio has arrived for
  3 s (the last sentence has played out), the connection is closed and
  `.released` is sent. The mix, the microphone and the call's audio stay up.
- While released, the last 1.5 s of audio is kept (the detector reports
  speech a few hundred milliseconds after it starts). Speech opens a new
  connection (`.resuming`, then `.resumed`); the kept audio and whatever
  arrived while it opened (at most 20 s) go out first, in order.
- A released connection's late events are dropped, and one that closes
  while the held audio goes out is not kept as open. A reopen that fails
  for a network reason (connection lost, busy, provider) rests again and is
  tried on the next speech after 1 s, doubling; five failures in a row, or a
  refused key, no credit, an unsupported language or a missing model, end
  the session with that failure. A connection let go in the middle of
  Gemini's own reconnect also ends that reconnect for the model. Stop while
  released ends at once; Stop while a connection opens sends the held audio,
  then ends it.
- Costs records each connection's own open time (`.released` stops the
  clock, `.resumed` starts it).

## Cost

Five minutes of speech in one hour, in twenty bursts, comes to about
5 + 20 × 0.5 = 15 minutes of open connection, about $0.55 instead of $2.2;
fewer, longer turns cost less.

Measured on 2026-12-08 in a development copy: a 112 s call through Whytap
Microphone with two short phrases kept the connection open 76 s, in two
Costs entries (42.3 s and 33.9 s, $0.026 and $0.021). Speech in the room (a
second call on the speakers) kept it open for the whole call, as expected.

## Latency

The first sentence after a release starts about 1–2 s later than it would
on an open connection: the detector needs a few hundred milliseconds of
speech, and the reconnect took 0.87–0.93 s in the 2026-12-08 checks
(0.9–1.2 s on earlier reconnects). There, the call heard a phrase after a
release 3–4 s after the speech began, against about 2 s on an open
connection. Sentences inside a stretch of talk are unaffected. The log
records each release (`voice released after N s open`) and reconnect
(`voice resumed in N ms`), without any audio or text.

## Rejected

- **Keeping the socket open and sending nothing.** Undocumented for
  Translate; servers close idle sockets after about 60–120 s, and the
  usual keepalive is silent audio, which is billed.
- **Server-side VAD settings.** Translate ignored them in the 2026-12-03
  tests.
- **Ending input with `audioStreamEnd` on each pause.** It cut the last
  sentence's translation in 8 of 8 runs on 2026-12-03.
- **A level gate instead of Silero.** Keyboard and room noise open it; the
  detector is already in the app.

## Limits

- The far side's voice from speakers reaches the microphone and counts as
  speech; with headphones it does not.
- A new connection starts without the previous one's context (Gemini's
  session resumption needs the old connection to be gone first, and the
  gain for short turns is small).
