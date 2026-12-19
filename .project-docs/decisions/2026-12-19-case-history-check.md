---
id: case-history-check
type: decision
title: Warn about a Case key in local AI history
summary: Case Protect checks Codex and Claude Code by default while Case is unlocked. Matches use a passive banner and a memory-only Notify entry.
status: confirmed
tags: [case, secrets, codex, claude-code, history, privacy]
canonical_for: [case-history-check]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the owner requested an automatic local warning when a saved Case value appears in AI history or command output, with no attempt to prevent an action.
    confirmed_at: 2026-12-19
  - type: user-confirmed
    reference: On 2026-12-19 the owner chose one default-on local Case Protect switch for all supported sources.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Case/CaseProtectSettings.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Case/CaseHistoryCheck.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Case/CaseHistoryEvents.swift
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

Case Protect applies to both sources on this Mac and defaults to on. The
setting can change without loading the vault. Checks require a normal unlock
in the drawer or Toolbox. Switching off stops the worker and any banner
while leaving previous Notify entries under the usual lock and clear rules.
A broker load cannot count as a user unlock. The worker cannot load a vault,
request authentication or extend either idle timer. It drops unfinished
results and checkpoints if cancelled.

Notify normally archives events and can expose actions on them. Case keeps
a separate in-memory list of references so the notification remains visible
after the five-second banner without writing names to disk. The last lock
removes the banner and named rows. An ordinary unlock resolves the names
again without replaying the banner.

Opening an old project can update a file's modification time or replace
the file entirely. Only the event's timestamp can establish that it was
written during this run. The cutoff starts at process launch. Turning Case
Protect back on advances it to that instant, so a later unlock can catch
up on events from the current enabled period without replaying the pause.
Missing or unreadable timestamps are skipped to keep startup quiet.

Offsets handle ordinary appends. Replays and multiple representations of
the same tool call can cross polling boundaries. A bounded in-memory window
uses process-local hashes of event IDs or timestamped matches. Codex records
without a shared ID can also be paired across different formats when the
file, key, kind and normalized text agree within two seconds. A new call
ID or another message of the same form at a later time can warn again.

Alongside the switch, only file positions persist. Offsets advance equally
with and without a match. See [coverage and stored metadata](../../docs/privacy.md#case-and-ai-assistants).
