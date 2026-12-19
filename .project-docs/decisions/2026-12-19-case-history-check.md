---
id: case-history-check
type: decision
title: Warn about a Case key in local AI history
summary: Each selected source is checked only while a person has Case unlocked. A match produces a passive island hint and names-only details inside Case.
status: confirmed
tags: [case, secrets, codex, claude-code, history, privacy]
canonical_for: [case-history-check]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the owner requested an optional local warning when a saved Case value appears in AI history or command output, with no attempt to prevent an action.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Case/CaseHistoryCheck.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/Case/CaseHistoryTests.swift
    confirmed_at: 2026-12-19
related: []
---

# Warn about a Case key in local AI history

A text match in a local file cannot establish who received it. The island
reports only that a key appeared in AI history. The shield inside unlocked
Case shows the project, key name and source. No prompt, sound or automatic
navigation competes with the user's work.

The broker can serve authorized commands even after the Case UI locks.
Checking history is a separate choice for each source and needs an active
UI unlock. Only the drawer and Toolbox contribute unlocks. A worker cannot
load a vault, request authentication or extend either idle timer. It drops
unfinished results and checkpoints if cancelled.

Polling bounded file tails avoids watching unrelated file activity. Offsets
advance equally with and without a match, so a local checkpoint contains no
match signal. A restart can skip previously processed records without saving
findings, session names or fingerprints of keys. See [coverage and stored
metadata](../../docs/privacy.md#case-and-ai-assistants).
