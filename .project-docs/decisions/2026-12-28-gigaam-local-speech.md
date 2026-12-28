---
id: gigaam-local-speech-2026-12-28
type: decision
title: Select GigaAM v4 RNN-T or Parakeet for local speech
summary: The Russian and English rows have independent packages and one explicit, Mac-local choice shared by speech features assigned to On this Mac.
status: confirmed
tags: [local, speech, gigaam, parakeet, coreml]
canonical_for: [gigaam-local-speech]
verified_at: 2026-12-28
sources:
  - type: user-confirmed
    reference: On 2026-12-28 the maintainer requested GigaAM v4 RNN-T, RU and EN model selection and inference optimized for Apple M chips.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Streaming/OnDevice/GigaAMRecognizer.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/Streaming/OnDevice/GigaAMSelectionTests.swift
    confirmed_at: 2026-12-28
related: [2026-12-24-parakeet-ultra.md]
---

## Selection

The RU row offers the formatted head of [GigaAM v4 RNN-T](https://huggingface.co/ai-sage/GigaAM-v4/tree/rnnt).
The EN row retains the multilingual Parakeet package. Both can stay installed.
The input language never switches the selected model. Use verifies the candidate
before changing this Mac's preference. Each stream keeps its original store.
Downloads, cancellation and removal of the inactive package leave the active
model and saved feature routes alone. The previous v3 to Ultra upgrade belongs
to the Parakeet row.

## Apple Silicon

The [Core ML export by Sergey Makarov](https://huggingface.co/smkrv/gigaam-v4-e2e-rnnt-coreml/tree/bf15fb5fa968c9ebcb02f443707ae8e4209868b6)
uses Core ML specification 9, so Whytap offers this row from macOS 15.
The downloader checks the pinned manifest, byte counts and SHA-256 values,
including the MIT license. Compilation is local and cached by revision.
The speech path uses the existing preview and whole-take final scheduling.
It needs no additional runtime, Python process, or server.

Accelerate computes the 64 log-mel bands using a reused 320-point real DFT
and matrix multiplication. Each encoder pass gets its actual frame count.
For takes over 30 seconds the decoder searches the last four seconds for a
quiet cut and preserves the next sample for the following window. Continuous
speech without a pause can still split a word. The FP16 encoder uses CPU
and Neural Engine. The FP32 predictor runs on CPU only when a symbol is
emitted. Blank frames reuse its output. The joint network also runs on CPU.

## Local measurements

On one M4 Pro, a 5.55 s synthetic Russian phrase took 66 ms with CPU and
Neural Engine, 135 ms with CPU only and 114 ms with CPU and GPU. These are
medians of five warm optimized Swift runs per configuration including feature
extraction and decoding. Each configuration returned the same text on this
example. First preparation took about 12 seconds. This small sample cannot
measure real-world word error rates or predict timing on other Macs.

For the opt-in session replay, set `WHYTAP_GIGAAM_REPLAY=1` and
`WHYTAP_ASR_REPLAY` to a scratch folder with 16 kHz mono PCM16 WAV files
and the package in `models/gigaam-v4-e2e-rnnt-coreml`. Run
`swift test --filter OnDeviceComparisonTests.test_local_replay`.
For a fresh download and removal in a disposable folder, use
`WHYTAP_GIGAAM_E2E=1` and `WHYTAP_ON_DEVICE_E2E` with
`OnDeviceSpeechEndToEndTests`.
