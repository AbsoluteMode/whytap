# Drop leaves Universal Clipboard available for manual paste

The history watcher already ignores copies marked `com.apple.is-remote-clipboard`.
Drop used a separate path. Its snapshot asked for every representation so
it could restore the clipboard after Cmd+V. A single read can start a transfer
from another device and block the main thread. The same risk exists when
Drop checks whether it still owns a changed clipboard during restore.

Drop checks advertised types on the board and across all items before
requesting bytes. A remote copy cannot be represented by an empty snapshot,
since restoring that snapshot would clear the user's copy. Drop leaves the
board alone and checks the original recipient. By default it uses
Accessibility to set the focused field's selected text. Rich composers
get their plain text representation. The app keeps the take for Retry if
the editor reports failure or focus moves. Once the remote copy expires,
Retry can use normal paste.
A changed generation during capture cancels the paste. A remote replacement
during an outstanding claim belongs to the user.

The ChatGPT desktop composer (com.openai.codex) can acknowledge a write
to AXSelectedText while leaving the field empty. Drop chooses PID-targeted
Unicode input for this app before attempting any write. Trying both methods
could duplicate a take. Prepare the full text in chunks of at most 32 UTF-16
units, keeping graphemes intact and line breaks with the preceding text.
An Electron test editor dropped events starting with a line break. Never
send a Return key. Stop on cancellation, a change of frontmost process or
held modifiers. Posting an event does not confirm that an editor displayed
it. A partial delivery is never replayed automatically.

The marker is a macOS convention. Tests use a named pasteboard with a lazy
provider and a substitute editor. Real cross-device transfers and editor
compatibility need a manual check.

## 2026-12-22 · Dia

A local contenteditable page in Dia 1.62.2 acknowledged an AXSelectedText
write but both the DOM and Accessibility reported an empty field. Two
PID-targeted Unicode events inserted all 46 test characters. The Edit hint
requires the actual text and caret, so the empty result also lost the hint.

Use the existing Unicode path for Dia by exact bundle ID, including Edit.
A browser can change tabs without changing its PID. For ordinary Drop,
bind the focused text element before the settle and recheck it before
every event. An Edit already has a verified selection and prefix checks.
Keep the single-event limit for replacements. Never follow a possible
write with a second method. Record verification separately from dispatch
using a turn ID and fixed status labels only.

## 2026-12-25 · Short corrections in long drafts

The one-event replacement limit applies to the change being sent.
When the revised draft exceeds 32 UTF-16 units, trim exact shared
graphemes at both ends. Include a verified left neighbour for an
insertion, deletion or leading newline. Refuse before selection if
the change still cannot replace a nonempty span in one safe event.

Before posting, verify both the new selection and the entire original
draft in the bound field. A correction inside the draft may leave
the caret after the changed word. Only after reading the exact
revised draft and expected caret can Edit put it back at the end of
the dictated range. Verify the complete draft there again. If focus
or the caret moves, stop. Never replay a possible write.
