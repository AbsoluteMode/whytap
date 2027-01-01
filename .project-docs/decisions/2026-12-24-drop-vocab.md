---
id: drop-vocab-2026-12-24
type: decision
title: Share Vocab spellings with Drop Smart and Edit
summary: Both Drop text requests carry the current list as spelling hints in user content.
status: confirmed
tags: [smart, edit, vocab, privacy]
canonical_for: [drop-vocab]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: The maintainer asked for Smart and Edit to receive the saved Vocab words.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/DropVocabularyClient.swift
    confirmed_at: 2026-12-24
related: [2026-11-22-smart-no-window-context.md, 2026-11-23-vocabulary-route-budget.md]
---

# Vocab in Drop Smart and Edit

The speech recognizer may lose the spelling of an unfamiliar name. The
selected text model now receives the saved list with each Smart and Edit
request, including Edit in Fast. A different provider may handle each step.
Speech provider limits still apply to transcription. A long vocabulary
increases the text model's input and can exceed a small context window.

The Drop client reads the list at send time. It prefixes user content with
a JSON array and keeps the existing transcript or Edit payload intact.
The fixed instruction treats entries as spelling hints and preserves exact
quotations and words that Edit must copy. There is no local replacement.
An empty list preserves both messages. Ordinary Fast dictation still skips
the model. The change adds no screen context, calls or logging.

This updates the request contents in the November 22 decision. Its exclusion
of window text remains in force. DropVocabularyTests cover both modes,
correction requests, escaping, list changes, removal and the full saved list.
