---
id: whytap-gpt-live-dictation-context
type: decision
title: Use medium delay across GPT Live and keep the Russian Fast prompt separate
summary: All hosted GPT Live sessions use medium delay, while only Russian Fast dictation receives a fixed context prompt.
status: confirmed
tags: [openai, dictation, streaming, context]
canonical_for: [gpt-live-dictation-context]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: The maintainer noticed lag with high and requested medium for everyone using this model.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Streaming/BYOK/OpenAIRealtimeAdapter.swift
  - type: repository
    reference: Tests/SidekeyTests/Streaming/BYOK/OpenAIRealtimeAdapterTests.swift
  - type: url
    reference: https://developers.openai.com/api/docs/guides/realtime-transcription
related: []
---

# GPT Live delay and dictation context

The first trial used `high` in Russian Fast dictation. The lag was noticeable.
Use `medium` for all hosted GPT Live sessions, including automatic language
detection. The [Realtime transcription guide](https://developers.openai.com/api/docs/guides/realtime-transcription)
recommends this setting to balance latency and accuracy. Exact timing varies.
Self-hosted servers keep their existing request format.

English product names in a Russian sentence can sound like ordinary words.
Only Fast with Russian explicitly selected describes the likely language
mix and spoken corrections in the prompt. Vocab still
supplies the literal spellings. The fixed description needs no text from
the screen, clipboard or earlier takes. Fast still makes no cleanup call.
