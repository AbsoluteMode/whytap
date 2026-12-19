---
id: case-history-check
type: decision
title: Warn about a Case key in local AI history
summary: While Case is unlocked it checks Codex and Claude Code automatically. Matches use a passive banner and a memory-only Notify entry.
status: confirmed
tags: [case, secrets, codex, claude-code, history, privacy]
canonical_for: [case-history-check]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the owner requested an automatic local warning when a saved Case value appears in AI history or command output, with no attempt to prevent an action.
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

A local match cannot establish who received a key. The banner names the
chat source from the file format and the project and key from Case. Two
projects can have keys with the same name. The active app, agent and key
name therefore never determine the source icon. A separate, click-through
panel leaves the island and keyboard focus in place.

Only a normal unlock in the drawer or Toolbox starts checking both sources.
A broker load cannot count as a user unlock. The worker cannot load a vault,
request authentication or extend either idle timer. It drops unfinished
results and checkpoints if cancelled.

Notify normally archives events and can expose actions on them. Case keeps
a separate in-memory list of references so the notification remains visible
after the five-second banner without writing names to disk. The last lock
removes the banner and named rows. An ordinary unlock resolves the names
again without replaying the banner.

Polling bounded file tails avoids watching unrelated file activity. Offsets
advance equally with and without a match, so a local checkpoint contains no
match signal. A restart can skip previously processed records without saving
findings, session names or fingerprints of keys. See [coverage and stored
metadata](../../docs/privacy.md#case-and-ai-assistants).
