# Follow the window that has the keyboard, not the app in front

The owner reported that Type Helper does nothing in some windows, such as
Raycast, and works only now and then in others.

Raycast opens as a nonactivating panel. It gets the keys while macOS keeps
naming the app under it as frontmost. Type Helper used the frontmost app twice:
to decide whether to work at all, and to read the text before the cursor.

- Over Telegram, Dia or Codex it read their message field, saw other text and
  dropped every edit.
- Over Finder, Claude, Discord or Spotify there was no field to read. A
  single word was corrected without a check; pairs of words were not.
- Over a terminal or a code editor it was paused.

A dropped edit left no trace, so the local journal could not show it.

## Decision

- Ask the system-wide Accessibility element which application has the
  keyboard. Dictation already does this for the same reason.
- Accept another process only when a text cursor stands in it. For a moment
  macOS can name the Dock or the menu bar.
- Without an answer in time keep the last known window and ask again at the
  next key. An edit in a panel needs the exact text before its cursor, and a
  rejected one drops the panel, so a closed panel cannot hold on.
- Apply the list of quiet apps to the panel. A terminal in front no longer
  silences Raycast over it, and a terminal's hotkey window over a chat is
  left alone.
- Never correct on Return in a panel. A launcher runs the selected result at
  once, and the results for the corrected text are not there yet.
- Forget the typed words and the undo when the panel changes.
- Count dropped edits by reason, without text.

## Asked rarely, and never for long

The event tap holds every key of the system while it waits. The question goes
out before the first key after a shortcut, a click, Escape, Return, Tab, an
arrow or a second of rest, and once more before an edit. The limit is 30 ms. It
is a wait on another queue, because a messaging timeout on the system-wide
element applies to the whole process.

## Measured on the owner's Mac, 2026-12-29

A test window of the same kind as Raycast's (nonactivating panel, web text
field) was opened over Codex with the text of a mistyped word in it. macOS kept
naming Codex as frontmost and sent no activation notice. The old check read
Codex and gave `changed`. The new lookup named the window and the check gave
`matches`.

One lookup with Codex in front, 400 times, while other builds kept the load
average near 40: median 3.9 ms, 99th percentile 27 ms, 3 answers too late.

A command-line tool cannot repeat this. macOS answers the question
(`cannotComplete` otherwise) only to a process with an `NSApplication`.

## Not covered

Raycast itself was not open during the work. Quick windows of Electron apps
were not tried.
