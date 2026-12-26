---
id: agent-objects
type: decision
title: Keep a working copy for follow-up requests
summary: An interactive native Agent turn can revise the same Shot or draft while the app checks the revision and original destination.
status: observed
tags: [agent, screenshots, clipboard, privacy, history]
canonical_for: [native-agent-objects]
verified_at: 2026-12-26
sources:
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentWorkspace.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentWorkCatalog.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentShotRecognition.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/AgentWorkspaceTests.swift
    confirmed_at: 2026-12-26
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-26
related: [2026-12-19-native-agent-plugin.md, 2026-11-28-shot-ocr-warmup.md, 2026-12-26-agent-live.md]
---

# Keep a working copy for follow-up requests

## Context

A popup may have vanished by the time the user asks about it. A later correction
to an annotation must use the frame that the user saw. Simply repeating the
capture or asking for the same shortcut can produce a different result.

## Decision

The native interactive tool catalog distinguishes a new screen capture,
a current clipboard read and a saved History entry. Bind a clipboard read
to the pasteboard change count before approval. Refuse a changed, concealed
or transient item. Keep working copies in the application and expose handles
only within the current conversation, model route and working directory.
Do not advertise these operations on the external MCP server or in background
checks. Keep the existing action switch and Case approvals.

AgentVersions advances a revision even on undo. Recheck it at commit,
including after asynchronous OCR. For a phrase, use Vision's text and word
boxes to resolve the requested words. Unclear or unavailable bounds call
for clarification. Preserve the source across edits. Redaction and crop
also filter subsequent OCR results. Flatten the current pixels on export.
A preview belongs only to the current turn. The original pixels never
enter the Agent conversation file.

An accurate Vision request can fail in a process after an earlier success.
The signed helper repeats the same recognition on the same pixels in a
fresh process with bounded standard streams and a deadline. Preparing it
uses generated text. It has no app startup, key store or model API client.
This recovery can add cold-start latency.

Meeting edits use a draft linked to its original meeting and check for
concurrent edits before saving. Local calendar edits similarly recheck the
current event. Expose actual available operations per feature, including
navigation where no direct operation is available. Leave macOS consent,
secret entry and Quit to the user.

## Checks

Use synthetic Russian and English text, two turns and a changed display.
Verify the capture count, edited geometry, single-mark replacement, undo,
redo, exported pixels, ambiguous matches and rejected stale revisions.
Change clipboard contents between approval and read. Change the target note
or calendar event between read and save. Confirm a refused operation leaves
the destination untouched.
