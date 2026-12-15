---
id: clipboard-remote-copies-2026-12-10
type: decision
title: Clipboard history does not fetch copies made on another Mac and reads the clipboard off the main thread
summary: ClipboardWatcher treats macOS's com.apple.is-remote-clipboard type as an exclusion marker, so a Universal Clipboard copy is never downloaded by the history poller, and it reads every other copy's content on a background queue, so a clipboard owner that answers late cannot freeze the app.
status: confirmed
tags: [clipboard, history, universal-clipboard, hang, macos]
canonical_for: [clipboard-history-remote-copies]
verified_at: 2026-12-10
sources:
  - type: trace
    reference: On 2026-12-10 Whytap 2.2.34 (1881) stopped responding. Two `sample` runs a minute apart showed the main thread in ClipboardWatcher.poll -> readSnapshot -> NSPasteboard data(forType:) -> CFPasteboardRequestDataFromDaemon. The unified log of useractivityd (category pasteboard-server) showed a data fetch requested by pboard at 15:12:40, the stream in streamWaitingResponse until "Pasteboard Fetch Cancelled" at 15:18:24, then "Timout waiting for item lock sememphore". The app answered again after the cancel.
    confirmed_at: 2026-12-10
  - type: user-confirmed
    reference: On 2026-12-10 the maintainer reported that copying on one MacBook started an endless loading on the other, and approved skipping copies that came from another Mac.
    confirmed_at: 2026-12-10
  - type: repository
    reference: Sources/Sidekey/History/ClipboardWatcher.swift
    confirmed_at: 2026-12-10
  - type: repository
    reference: Tests/SidekeyTests/History/ClipboardWatcherTests.swift
    confirmed_at: 2026-12-10
related: [2026-10-21-clipboard-privacy-markers.md]
---

# Clipboard history and copies from another Mac

## Context

With Universal Clipboard a copy made on one Mac is announced to the other
with its types only. macOS downloads the content when something asks for it,
normally the user's paste. `ClipboardWatcher` polls the general pasteboard
every 500 ms and read the text, PNG and TIFF of every change, on the main
thread. So every copy on the other Mac started a download on this one, without
a paste, and the app waited for it inside a timer callback. On 2026-12-10 one
such transfer got no answer for almost six minutes: the app did not draw or
take keys for that long, and the other Mac showed an endless loading.

## Decision

- `ExclusionMarker` gains `remoteClipboard` (`com.apple.is-remote-clipboard`,
  the type macOS puts on a Universal Clipboard pasteboard). It goes through the
  existing marker path: no payload read, change count advanced, only the marker
  name logged, nothing stored. `exclusionMarkers(in:)` recognises it from the
  pasteboard's own types and returns before it touches the items.
- `poll` reads the content on a serial background queue and handles the result
  back on the main thread. One read at a time; while one is in flight later
  ticks do nothing, and a read longer than 5 s is logged once as
  `clipboard_watcher_read_stalled`.
- A change that Whytap itself wrote (held suppression flag, or a generation at
  or below the skip-through threshold) is still decided on the tick that sees
  it, synchronously and without a read, so moving the read did not open a gap
  in which a released hold lets Whytap's own write into history.
- The pasteboard is untouched: the user pastes a copy from the other Mac as
  before, and macOS downloads it then.

## Why

The watcher asked for content nobody wanted yet. Skipping the remote marker
removes the unwanted transfer itself, which is what the user saw as the endless
loading; reading off the main thread removes the freeze for every other slow
owner (an app that promised data and hangs), which the marker alone would not
cover. The cost is accepted: a copy made on another Mac is not in this Mac's
clipboard history. It is in the history of the Mac where it was made.

## What we tested

- A pasteboard whose item hands out data through a lazy provider and carries
  the remote type: `readSnapshot` and `poll` do not call the provider and store
  nothing; a direct read of the same pasteboard does call it, so the provider
  is a real probe; the next local copy is recorded.
- A reader blocked on a semaphore: three `poll` calls return at once, exactly
  one read runs, off the main thread, and the copy is recorded after release.
- A copy that replaces the clipboard during a read: the first read is dropped
  whole and the next tick records the newer copy.
- A held suppression flag released right after the tick, and a covered
  generation: no read, nothing stored, the user's next copy recorded.
- Not tested: a real transfer between two Macs. The marker's name is taken
  from macOS behaviour and other clipboard managers, not from a public header.

## Rejected

- Only move the read off the main thread: the app stays alive, but every copy
  on the other Mac still starts a transfer the user did not ask for.
- Only skip the remote marker: one hung local app that promised data would
  still freeze Whytap.
- Read the remote copy with a timeout: `NSPasteboard` has no cancellable read;
  the transfer keeps running after the caller gives up.
- Record the remote copy after the user pastes it: not built; whether macOS
  gives the watcher an event at that moment was not checked.

2026-12-10 · branch `fix/clipboard-skip-remote-copies`
