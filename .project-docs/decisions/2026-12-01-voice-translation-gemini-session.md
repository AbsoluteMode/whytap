---
id: voice-translation-gemini-session-2026-12-01
type: decision
title: Voice translation speaks the user's words into calls through Gemini Live Translate
summary: Voice sends the physical microphone to Gemini 4 Live Translate (gemini-4-live-translate since 2026-12-03; 3.5 before) and writes a mix of the quiet original (−24 dB by default, adjustable, Off) and the translated speech (0 dB) into Whytap Microphone's hidden feed. The session asks for context-window compression (audio sessions otherwise end at 15 minutes), resumes with the latest handle on GoAway or a drop, opens the new connection before closing the old one and lets the old one drain for 5 s, drops digital-silence chunks, and ends after endInput once only silence arrives. The key travels only in the x-goog-api-key header. Nothing is saved. Since 2026-12-07 the connection is open only while the user speaks (see 2026-12-07-voice-speech-gated-session.md), which replaced the ten-minute idle stop.
status: proposed
tags: [translation, voice, gemini, realtime, audio, privacy, costs]
canonical_for: [voice-translation-session]
verified_at: 2026-12-04
sources:
  - type: user-confirmed
    reference: The maintainer asked for real-time translation of the user's own speech into calls (the other side hears the original very quietly and the translation at normal volume, any detected meeting). After a prototype comparison on recorded speech on 2026-11-30 the contributor chose Gemini over OpenAI gpt-realtime-translate, which added or changed content in 5 of 8 recordings.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Streaming/BYOK/GeminiLiveTranslateAdapter.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/VoiceTranslationModel.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Tests/SidekeyTests/Translation/GeminiLiveTranslateSessionTests.swift
    confirmed_at: 2026-12-01
related: [2026-11-28-subtitle-engine-choice.md, 2026-11-21-subtitle-speech-translation.md, 2026-12-01-gemini-provider-key.md, 2026-12-01-whytap-microphone-driver.md]
---

# Voice translation speaks the user's words into calls through Gemini Live Translate

## Context

Subtitles translate what the Mac plays (system audio) into text. The
maintainer asked for the other direction: the user speaks their own
language, and the people in the call hear them in another language, with
the original voice still faintly audible. That needs speech out, not text,
and a microphone the call app can choose (Whytap Microphone, a separate
decision).

A Python prototype streamed nine of the contributor's own recordings and an
18-minute session into both candidates in real time (2026-11-30):

- Gemini `gemini-3.5-live-translate-preview` and OpenAI
  `gpt-realtime-translate` both start speaking while the user still talks
  and finish about 3.5 s after the user stops.
- OpenAI was faster on short phrases but added or changed content (a wrong
  date, an inverted meaning, an invented "my name is"); Gemini did not.
- Google bills about 25 audio tokens a second in each direction for as
  long as the session is open, silence included: about $2.2 per hour.
- A connection lasts about 9 minutes and ends with GoAway (50 s left);
  without context-window compression an audio session ends at 15 minutes.
  With compression and resumption the 18-minute run held, but closing the
  old connection at once lost about one word per reconnect.
- The server streams digital silence faster than real time (about 40 s of
  it per 45 s session) and never closes the stream after `audioStreamEnd`.
- A bad key is refused after the WebSocket upgrade, with close code 1007.

## Decision

- **Engine.** Gemini Live Translate over `BidiGenerateContent` (v1beta), key
  in the `x-goog-api-key` header only. Setup: `responseModalities: AUDIO`,
  `translationConfig.targetLanguageCode`, `echoTargetLanguage: false` (speech
  already in the target language stays silent), both transcriptions,
  `sessionResumption`, `contextWindowCompression.slidingWindow`.
- **Model: `gemini-4-live-translate` (since 2026-12-03).** Google released it
  on 2026-12-02 with the same protocol and price and recommends it over the
  `gemini-3.5-live-translate-preview` preview. Both ran the same day on the
  contributor's eight recordings:
  - Gemini 4 started speaking sooner: median first translated audio 2.2 s
    against 3.0 s (Russian to English) and 1.7 s against 3.4 s (English to
    Russian).
  - It translated a monologue alongside the speech instead of in blocks: p90
    phrase-end to translation-done was 8.3 s against 14.4 s.
  - It spoke about 0.6 s longer after the user stopped (median tail 4.1 s
    against 3.4 s).
  - Accuracy was about even, each model making one or two meaning errors in
    eight recordings. Gemini 4 kept technical terms better, but inserted a
    name once and misread a first word as Romanian.
  - A 10-minute session held one connection without GoAway.
  - Gemini 4 speaks in a replica of the speaker's voice unless a preset voice
    is set (`speechConfig`). See "Latency after the last sentence" for the
    voice Voice uses.
- **Reconnects are make-before-break.** On GoAway or a drop the session opens
  a new connection with the newest resumption handle from the current
  connection, holds microphone audio meanwhile (up to 5 s), moves input
  over, then sends `audioStreamEnd` to the old connection and closes it
  after 5 s so its last translation still plays. The held audio goes out
  before any audio that arrives later (new audio joins the backlog until it
  is sent). A refused key or credit stops at once; other failures retry
  three times; Stop or Cancel during a reconnect opens no further
  connection. A connection that closes between `setupComplete` and taking
  the input is replaced. Close code 1007 ("invalid argument") is a refused
  key unless its reason names a language (an unsupported target) or
  something else (a provider error).
- **Ending.** After the user stops, the sender drains, `audioStreamEnd`
  goes out, and the session ends once nothing but silence arrived for 3 s,
  or after 10 s. Gemini starts the last sentence's translation up to 2 s
  after the user stops (see below), so 2 s could cut it.
- **Mix.** The original is captured from the physical default input by
  device ID (never Whytap's own device), kept at most 150 ms behind, and
  played at the user's level (default −24 dB, Off allowed). Translated
  speech is queued at 0 dB. While reconnecting the original plays at 0 dB so
  the call still hears the user.
- **Cost guard.** Until 2026-12-07, ten minutes without heard speech
  stopped the session. That ended translation in the middle of a call while
  the other side talked; the speech-gated connection
  ([2026-12-07](2026-12-07-voice-speech-gated-session.md)) replaced it.
- **Order at Start.** Whytap Microphone and a physical input, then the key,
  then microphone access, then the provider: a missing key never triggers
  the microphone prompt, and a refused key never opens the microphone.
- **Microphone capture.** The microphone is read by a Core Audio IOProc on
  its device (its first input stream), not by an AVAudioEngine input node.
  On 2026-12-03 (macOS 26, MacBook Air built-in microphone) an AVAudioEngine
  whose input node was bound to a device ID with
  `kAudioOutputUnitProperty_CurrentDevice` delivered no buffers at all and
  posted `AVAudioEngineConfigurationChange` about 50 ms after every start,
  so every session rebuilt its audio five times and stopped with "The audio
  devices kept changing". The same engine on the default input worked, but
  Voice must pick the device itself (never Whytap's own). The output stays
  an AVAudioEngine bound to Whytap Microphone's feed: it renders and posts
  no such change.
- **Devices change under a session.** The output engine's configuration
  change (a call app switching Whytap Microphone to 44.1 kHz), or the
  microphone going away, changing its rate or format, or the default input
  moving to another physical device (a headset connected), rebuilds the
  audio on the same Gemini session; more than five rebuilds a minute end it
  with a message. If Whytap Microphone is the default input, the built-in
  microphone (or another input) is captured instead.
- **Entry points.** The Translate palette's context menu opens the Voice
  window. When Voice is ready (a Gemini key and Whytap Microphone), the
  meeting nudge offers Take notes / Translate my voice / Skip, drawn like its
  reconnect variant; Return still takes notes, so nothing changes for users
  without Voice.
- **Nothing is kept.** No audio, no transcript history; the window shows the
  last 600 characters of each text while the session runs.
- **Latency after the last sentence (2026-12-04).** The first call through
  Whytap Microphone worked, but the other side waited too long after each
  turn. Measurements on the same recordings (4 runs each, prototype and
  Whytap's Swift session):
  - Whytap adds about 0.1-0.15 s (capture, framing, mixer, driver); the
    rest is the model.
  - While the user keeps talking, each sentence is translated about 1.5 s
    after it ends. After the last sentence Gemini starts speaking 1.3-2 s
    after the user stops, then speaks for as long as the sentence takes:
    the other side has heard it all 3.2-7.1 s after the user stopped.
  - Server activity detection (`endOfSpeechSensitivity`,
    `silenceDurationMs`) changed nothing; Live Translate appears to ignore
    it. `audioStreamEnd` at a pause with input stopped cut the last words of
    the final sentence in all 8 runs; with input continuing it changed
    nothing. Room noise instead of digital silence after speech changed
    nothing.
  - A prebuilt voice (Charon) started 0.15 s sooner and finished 0.2-0.4 s
    sooner than the replica. Voice therefore offers Male (Charon, default),
    Female (Kore) and Like mine (the replica); the default is open for the
    maintainer.
  - Gemini sends speech at about the pace it is spoken: the playback queue
    stayed at 0.2-0.5 s. Playing faster than that would break the speech
    into gaps, so only a backlog over 0.3 s is shortened, 1.15x, with WSOLA
    (no pitch change); it saves at most a few tenths of a second.
  - The window says while the call still hears the translation, so the user
    waits for it instead of talking over it.
- **Separate protocol.** `SpeechToSpeechSession` is new; Subtitles keep
  `SpeechTranslationSession` unchanged.

## Verified

On 2026-12-01 the Swift session ran live against Gemini from a recording
paced like a microphone: a bad key fails as `refusedKey` in 1.75 s (close
code 1007); the same recording gives the same first-audio time as the Python
prototype (3.34 s); a 10-minute session reconnected once on GoAway in 1.0 s
and kept the word the prototype had lost at that point; $0.37 for 10 minutes.

## Consequences

- Voice is the first feature that sends the microphone to a translation
  provider; docs/privacy.md says so.
- An app-initiated update restart waits while Voice runs
  (`AppState.voiceTranslationActive`).
- OpenAI can become a second engine behind the same protocol later; it
  already streams `session.output_audio.delta`.
