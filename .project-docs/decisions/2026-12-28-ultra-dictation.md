---
id: ultra-dictation-2026-12-28
type: decision
title: Apply Vocab on the final local pass and reduce repeated previews
summary: Keep spelling hints private to each take and retain every audio packet through pauses.
status: confirmed
tags: [local, drop, models, vocabulary]
canonical_for: [ultra-dictation-vocabulary]
verified_at: 2026-12-28
sources:
  - type: repository
    reference: Sources/Sidekey/Streaming/OnDevice/OnDeviceSpeechModelStore.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/Streaming/OnDevice/OnDeviceVocabularyTests.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/Streaming/OnDevice/OnDevicePreviewActivityTests.swift
    confirmed_at: 2026-12-28
related: [2026-12-24-parakeet-ultra.md]
---

## Spelling

FluidAudio stores custom vocabulary on the recognizer. Changing the shared
recognizer during an asynchronous decode could affect another recording.
Give each final pass with usable terms its own recognizer over the already
loaded model objects. Keep the same model lease through completion or error.
This also keeps previews and local meetings independent of dictation hints.

Take spellings from the start of live dictation. Batch recovery and Retry
read the list on each request, so editing Vocab before Retry takes effect.
Use FluidAudio's default bias and skip terms shorter than three non-space
characters. Bias can change nearby words. Avoid forced substitutions and
keep Latin words available in Russian speech.

## Pauses

Repeated recognition of an unchanged window costs a full encoder pass.
After two unchanged or empty results on steady audio, wait for 1.6 seconds
of new audio instead of 800 ms. A change in text or a roughly 3 dB change in
either direction across 20 ms frames resets this delay. Unusual packet
lengths also reset it. Quiet speech can have very little energy, so no
absolute level marks a packet as disposable. Stopping still decodes the
complete recording immediately after draining the tail and any active pass.
