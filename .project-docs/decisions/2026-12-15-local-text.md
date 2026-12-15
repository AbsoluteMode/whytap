---
id: local-text-2026-12-15
type: decision
title: Run short text tasks and single-turn Agent requests on Apple Silicon
summary: Download the recommended Qwen model from API keys → On this Mac without changing any provider. Text features and the Agent opt in independently through the LLM and Harness menus.
status: confirmed
tags: [local, models, agent, privacy, drop, translation]
canonical_for: [local-text-mode]
verified_at: 2026-12-15
sources:
  - type: user-confirmed
    reference: On 2026-12-15 the maintainer requested automatic sizing, a download card below Parakeet in API keys and a separate choice in Models.
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/Settings/APIAndModels/LocalTextModelCard.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/LocalText/LocalNameCorrection.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Tests/SidekeyTests/LocalSmartEditTests.swift
    confirmed_at: 2026-12-15
  - type: repository
    reference: Sources/Sidekey/LocalText/LocalSmartEdit.swift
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
The owner wants quick edits and Agent answers without external accounts.
A global switch in the initial build hid the effective providers behind the
saved choices. The owner asked for an ordinary model selection.

Under API keys → On this Mac, Qwen has a download card below Parakeet.
Both cards share progress and time estimates. After file verification, Qwen
appears in Models → LLM. Downloading leaves all saved choices unchanged. The shared LLM and Advanced menus
use the usual per-feature planner for Smart, meeting notes and translation.
Long transcripts are condensed in parts before the final notes request.
Speech stays separate, including removal and setup. The [harness](2026-11-27-agent-harness-cli.md)
menu has its own On this Mac choice. Only that choice routes Agent requests
to Qwen. Voice input still follows the chosen speech provider.

## Rationale and limits

A pinned llama.cpp build runs pinned Qwen3.5 GGUF weights in process.
Use 2B below 16 GiB, otherwise 4B. This threshold is an initial policy.
Both models were exercised on a 24 GiB Apple Silicon Mac. Lower memory
hardware still needs testing. A local Smart take starts file verification and
Metal preparation during recording, without the transcript. Fast, remote
cleanup and launch do not trigger it. Reject excessive inputs, drop the session
on pressure and release it after 8 idle seconds for 2B or Low Power Mode,
45 seconds otherwise. Setup and a new session verify the file digest.
Failures never authorize a provider request.

The first version limited Smart to punctuation and rejected every word
deletion. That kept stumbles in the pasted text. Local Smart now follows
the [ready text decision](2026-11-20-smart-ready-text.md) for disfluencies.
A strict word-order check used to reject even an explicit name correction,
while a filler could allow deletion of an unrelated follow-up question.
Local Smart now resolves a narrow Russian name correction before inference.
It requires two adjacent capitalized names separated by a correction cue.
The replacement comes from the speaker. Ambiguous clauses, lists and
unmarked changes stay outside this rule. A filler alone cannot authorize
removal of a question.

Qwen edits the resulting transcript once. Before paste, Smart checks word
order, omitted spans, questions, numbers, negations and line breaks. If
the proposal fails, Smart keeps the transcript with any verified name
correction. This can leave repetitions intact. Local diagnostics record only
a fixed outcome (unchanged, edited, rejected or repairOnly) for the editor.
An empty speech result never reaches this step. Free rewriting still belongs
in a visible Agent answer. The local Agent receives
one request, can use a selection and has no tools or CLI session. Long requests,
tool use and conversation continuity remain outside the local Agent.

## Verification and replacement

Use `WHYTAP_TEST_GGUF=/path/to/model.gguf swift test --filter LocalTextTests`.
For the compact fixture also set `WHYTAP_TEST_COMPACT=1`. No test downloads
weights. A replacement needs trusted file metadata, compatible chat formatting,
an engine check, real-weight tests and hardware measurements before adoption.
