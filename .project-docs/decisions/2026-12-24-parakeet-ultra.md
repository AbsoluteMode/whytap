---
id: parakeet-ultra-2026-12-24
type: decision
title: Upgrade local speech to Parakeet Ultra and bound live previews
summary: Keep existing local dictation available offline and let preview inference fall behind without delaying capture. Decode the complete recording after release.
status: confirmed
tags: [local, drop, models, reliability]
canonical_for: [parakeet-ultra]
verified_at: 2026-12-24
sources:
  - type: repository
    reference: Sources/Sidekey/Streaming/OnDevice/OnDeviceTranscriptionSession.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/Streaming/OnDevice/OnDeviceComparisonTests.swift
    confirmed_at: 2026-12-24
related: [2026-11-19-on-device-dictation.md, 2026-11-28-on-device-model-preparation.md, 2026-12-28-gigaam-local-speech.md]
---

## Model choice

[Moondream's Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra)
retains the 25 languages of NVIDIA Parakeet TDT v3. In the
[FluidAudio comparison][fluidaudio-comparison]
mean word error rate fell from 14.81% to 11.67% on 100 FLEURS examples
per language across 24 languages. The [Core ML package](https://huggingface.co/FluidInference/parakeet-ultra-coreml)
takes about 630 MB. The speech and VAD paths use FluidAudio 0.18.8 without
the optional speech synthesis, diarization or NeMo binaries.

[fluidaudio-comparison]: https://github.com/FluidInference/FluidAudio/blob/7e73ea3099706a21cf06e478c4440d1e9cdd0830/Documentation/ASR/ParakeetUltra.md

## Transition for existing installations

The first install on Apple Silicon still requires a user action. With v3
already installed, Whytap automatically downloads Ultra from Hugging Face
after its launch preparations. It uses revision
[95eaa59](https://huggingface.co/FluidInference/parakeet-ultra-coreml/tree/95eaa59a39d4394f047a4dc5cce480388a60d1b6)
for both new and upgraded installations, with file sizes checked against
that revision. Detection and download operate on local model files only.
No audio or transcript goes to the download host.

Both IDs refer to a single local speech slot. A synced route resolves to
this Mac's installed package. The stored choice and all provider routes
stay intact. The background download uses a private staging directory so
readiness checks continue to see the working v3. A marker moves with the
candidate into its final directory before Core ML opens it. An interruption
there leaves v3 active. At the next launch Whytap retries the candidate
locally or retries the download after a failed transfer.

Whytap switches only after Ultra loads and existing local streams and
decodes finish. A stream pins v3 between preview passes and between
meeting phrases. Removing the marker commits the upgrade across restarts.
The v3 files remain for rollback. Remove in Settings cancels any upgrade
and deletes both packages so v3 cannot reappear after a restart. Preparation
times belong to each package separately. The synchronous Core ML load
runs on a dispatch queue through `loadLocal`, so a long first
compilation leaves the store free to handle cancellation and deadlines.

## What the real-time path can skip

Each preview runs a fixed-shape encoder. The moving last 14 seconds fit
one pass. A batch cache for identical windows cannot reuse this moving
tail. The audio consumer appends every chunk to the take while a separate
task runs at most one preview. When busy it coalesces pending requests.
The first pass starts after four 120 ms packets. Subsequent passes need
800 ms of new audio, doubled for one interval if inference took more than
half that budget. Exact digital silence can skip preview work. A nonzero
sample is enough to resume. No speech threshold discards quiet consonants.

Release ends preview scheduling and lets the microphone drain concurrently
with any outstanding Core ML call. The final pass starts with fresh state
over the entire take. Escape suppresses late results. For remote dictation,
the capture stream signals when the recovery buffer has its last bytes,
independently of a blocked network write. Repeated stops cannot close the
stream before the last incomplete packet is saved.

Ordinary Drop skips the 80 ms activation wait only when the live target
was already frontmost on both checks. The independent clipboard publication
wait, ownership checks and event spacing stay in place.

## Local verification

The opt-in `OnDeviceComparisonTests` replays synthetic mono 16 kHz PCM16
WAVs from `WHYTAP_ASR_REPLAY`. Put the two local packages in its `models/`
subdirectory. Each replay checks the complete byte count and exact equality
with an independent offline pass. The test reports counts and timings only.

On one M4 Pro with warm models, four synthetic clips (English, Russian,
mixed speech and a 20.88 s take) produced the first Ultra callback in
521–541 ms. The short finals took 45–53 ms, the long one 180 ms. The
corresponding v3 numbers on the same scheduling code were 521–524 ms,
48–53 ms and 184 ms. These timings exclude the real microphone's release
tail, display, cleanup and paste. The earlier preview is a scheduling gain.
This sample cannot establish accuracy on natural speech or performance on
an 8 GB M1. A separate mixed-language check with two vocabulary terms
left the transliteration of “pull request” unchanged on Ultra. Keep the
default decoder until a broader comparison supports a change.
