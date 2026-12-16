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
