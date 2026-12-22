---
id: case-history-check
type: decision
title: Warn about a Case key in local AI history
summary: Case Protect checks supported local histories by default while Case is unlocked. Each matched key alerts once and its row stays highlighted in Case.
status: confirmed
tags: [case, secrets, codex, claude-code, history, privacy]
canonical_for: [case-history-check]
verified_at: 2026-12-21
sources:
  - type: user-confirmed
    reference: On 2026-12-21 the owner requested automatic coverage of Cursor, Antigravity, OpenCode and other popular coding clients without connecting them.
    confirmed_at: 2026-12-21
  - type: repository
    reference: Tests/SidekeyTests/Case/CaseHarnessTests.swift
    confirmed_at: 2026-12-21
  - type: user-confirmed
    reference: On 2026-12-19 the owner requested an automatic local warning when a saved Case value appears in AI history or command output, with no attempt to prevent an action.
    confirmed_at: 2026-12-19
  - type: user-confirmed
    reference: On 2026-12-19 the owner chose one default-on local Case Protect switch for all supported sources.
    confirmed_at: 2026-12-19
  - type: user-confirmed
    reference: On 2026-12-19 the owner asked for one warning per saved key and a subtle highlight across its entire row in Case until the value changes.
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

Case Protect applies to all supported clients on this Mac and defaults to on. The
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
Missing or unreadable timestamps are normally skipped to keep startup quiet.

Cursor also writes undated records. For an existing file, start at its
observed end and accept later appends in the same enabled period. A new
file can contain the very first message before the first poll, so use its
creation time for that case. Discard the baseline on restart or re-enable.
OpenCode can finish a tool by updating an existing SQLite row. Checking
only newly inserted rows would lose the output. Check recent rows on
changes to the database or its write-ahead log. Neither format requires
connecting the client to the vault.

Offsets handle ordinary appends. A bounded in-memory window coalesces
replays and mirrored outputs across passes. Distinct chats, agents and
launches can still contain the same key. Case Protect remembers only the
opaque ID of each detected key in a local preference, outside backup and
sync. One batch can add one Notify row per new key but at most one banner.
Clearing Notify leaves the mark intact. The number of rows is bounded by
the number of saved keys.

A rename, move or copy can also change the key's modification date. After
a successful edit, Case compares the previous and current value bytes in
memory and removes the mark only if they differ. Deletion or reset removes
the corresponding IDs. The scanner never writes the vault. No marks are
reconstructed from past chats. An external file replacement reusing an ID
outside Whytap cannot be distinguished without recording extra data.

See [coverage and stored metadata](../../docs/privacy.md#case-and-ai-assistants).
