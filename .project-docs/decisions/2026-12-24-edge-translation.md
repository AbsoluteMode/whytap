---
id: edge-translation-panels-2026-12-24
type: decision
title: Keep live subtitles visible while translating text
summary: Separate panels share the Edge ring. Closing one leaves the other running.
status: confirmed
tags: [translation, subtitles, edge, panels, hotkeys]
canonical_for: [concurrent-translation-panels]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: The user reported that opening Translate displaced live subtitles and requested both tools in Edge.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Translation/TranslationWindowController.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Translation/EdgeTranslationPanels.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/Translation/EdgeTranslationTests.swift
    confirmed_at: 2026-12-24
related: [2026-10-20-translation-tools.md]
---

# Keep live subtitles visible while translating text

## Context

The shared window hid the captions while audio continued to stream.
Closing the editor then cancelled both jobs.

## Alternatives

Returning to captions on editor close would still hide new speech while typing.
Putting both in one drawer would tie the width of the captions to the editor.

## Decision

Give the text editor and captions separate windows and keep one model per tool.
The editor takes keyboard focus. Showing captions leaves focus where it was.
Only Start begins listening. Each shortcut toggles its own window.

## Rationale

The reader needs a steady caption position through edits, requests and retries.
Edge fits the second panel into the free space. The ring closes Translate first
so a click to finish editing does not end an audio session.

## Sources

The controller, layout and tests listed above cover both opening orders,
screen edges and session ownership.

## Comments and objections

The reported interruption involved a text translation during live speech.
The user left the visual treatment to the implementation.

## Resolution

The Edge ring shows the tool it can close. The subtitle close button still
works independently. App sleep and quit cancel both jobs.

## Consequences

Toolbox releases only the model its pane used, unless that tool still has
a visible window. The two floating panels share neither mouse targets nor
cancellation. Very large user-sized panels may exhaust the available space.

## Supersedes / superseded by

Replaces the single window and mode switching in
[Translation tools](2026-10-20-translation-tools.md). Provider settings and
the explicit Start action are unchanged.
