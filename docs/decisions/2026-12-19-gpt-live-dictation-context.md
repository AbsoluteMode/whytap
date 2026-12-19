---
id: whytap-gpt-live-dictation-context
type: decision
title: Try more speech context in Russian Fast dictation
summary: The hosted OpenAI live session for Fast with Russian input uses a short description of the speech and high delay.
status: observed
tags: [openai, dictation, streaming, context]
canonical_for: [gpt-live-dictation-context]
verified_at: 2026-12-19
sources:
  - type: repository
    reference: Sources/Sidekey/Streaming/BYOK/OpenAIRealtimeAdapter.swift
  - type: repository
    reference: Tests/SidekeyTests/Streaming/BYOK/OpenAIRealtimeAdapterTests.swift
  - type: url
    reference: https://developers.openai.com/api/docs/guides/realtime-transcription
related: []
---

# Context in Russian Fast dictation

English product names in a Russian sentence can sound like ordinary words.
The trial lets the recognizer hear more of the phrase before showing text
and describes the likely language mix and spoken corrections. Vocab still
supplies the literal spellings. The fixed description needs no text from
the screen, clipboard or earlier takes. Fast still makes no cleanup call.

The [Realtime transcription guide](https://developers.openai.com/api/docs/guides/realtime-transcription)
describes the latency tradeoff. Try `high` to leave room for more context
without requesting the longest delay. Compare the pasted spelling and time
to first text on ordinary takes. Neither improved accuracy nor removal of
false starts is guaranteed. Smart, automatic language detection and other
speech routes keep their previous settings.
