---
id: local-text-2026-12-15
type: decision
title: Run short text tasks and single-turn Agent requests on Apple Silicon
summary: An explicit local mode combines Parakeet with a memory-selected Qwen model. Saved provider settings survive and local failures have no network fallback.
status: confirmed
tags: [local, models, agent, privacy, drop, translation]
canonical_for: [local-text-mode]
verified_at: 2026-12-15
sources:
  - type: user-confirmed
    reference: On 2026-12-15 the maintainer requested a working in-app local mode, automatic model choice and minimal impact on the Mac.
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/LocalText/LocalTextEngine.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/LocalText/LocalTextModel.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Tests/SidekeyTests/LocalTextTests.swift
    confirmed_at: 2026-12-15
related: [../project.md, 2026-11-21-on-device-everywhere.md]
---

# Local text processing

## Context and decision

The original local models were retired in October. Speech returned in November.
The owner wants quick edits and Agent answers without external accounts or
manual model selection. A separate local server would add setup and another
process. An always-loaded model would compete for unified memory.

Local mode is off by default. A machine-only switch overrides Drop and Agent
speech, Smart cleanup, text translation and the interactive Agent. The user can
disable it to resume the same saved providers. Other routes, including meeting
notes, subtitles and scheduled checks, remain independent. This extends the
speech and [harness](2026-11-27-agent-harness-cli.md) decisions only in the covered mode.

## Rationale and limits

A pinned llama.cpp build runs pinned Qwen3.5 GGUF weights in process.
Use 2B below 16 GiB, otherwise 4B. This threshold is an initial policy.
Both models were exercised on a 24 GiB Apple Silicon Mac. Lower memory
hardware still needs testing. Avoid preloading, reject excessive inputs, drop
the session on pressure and release it after 8 seconds for 2B or Low Power Mode,
45 seconds otherwise. Setup and a new session verify the file digest.
Failures never authorize a provider request.

Dictation can paste directly. Keep words and numbers intact for ordinary
cleanup. Rewriting happens in a visible Agent answer. The local Agent receives
one request, can use a selection and has no tools or CLI session. Long requests,
tool use and conversation continuity remain outside this mode.

## Verification and replacement

Use `WHYTAP_TEST_GGUF=/path/to/model.gguf swift test --filter LocalTextTests`.
For the compact fixture also set `WHYTAP_TEST_COMPACT=1`. No test downloads
weights. A replacement needs trusted file metadata, compatible chat formatting,
an engine check, real-weight tests and hardware measurements before adoption.
