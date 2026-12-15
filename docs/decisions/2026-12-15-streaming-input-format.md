---
id: whytap-streaming-input-format
type: decision
title: Follow the microphone hardware format when restarting dictation
summary: Each streaming input tap uses the current hardware rate and channel count and handles another device change during installation.
status: confirmed
tags: [dictation, streaming, microphone, AVAudioEngine]
canonical_for: [streaming-input-format]
verified_at: 2026-12-15
sources:
  - type: repository
    reference: Sources/Sidekey/Streaming/StreamingAudioEngine.swift
  - type: repository
    reference: Sources/WhytapAudioTap/WhytapAudioTap.m
  - type: repository
    reference: Tests/SidekeyTests/Streaming/StreamingAudioRouteTests.swift
related: []
---

# Streaming input after a device change

After an audio configuration change, an input node can retain its previous
output format even though its hardware rate has changed. A positive sample
rate on that output is insufficient. The input node cannot resample the
device for a tap. Each attempt reads and validates the hardware input, then
uses that format for both the tap and its converter. An in-flight callback
keeps its own converter across a restart.

The route can change again during installation. AVFAudio may raise an
Objective-C exception before Swift reaches the throwing engine start.
`WhytapInstallInputTap` confines that call to Objective-C and reports an
AVFAudio rejection as a failed attempt. Other exceptions propagate. A final
format check covers a change during startup while notifications are disarmed.
The existing retry limit, cancellation checks and failure stream apply.
