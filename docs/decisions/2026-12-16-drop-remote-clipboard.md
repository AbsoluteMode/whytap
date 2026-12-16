# Drop leaves Universal Clipboard available for manual paste

The history watcher already ignores copies marked `com.apple.is-remote-clipboard`.
Drop used a separate path. Its snapshot asked for every representation so
it could restore the clipboard after Cmd+V. A single read can start a transfer
from another device and block the main thread. The same risk exists when
Drop checks whether it still owns a changed clipboard during restore.

Drop checks advertised types on the board and across all items before
requesting bytes. A remote copy cannot be represented by an empty snapshot,
since restoring that snapshot would clear the user's copy. Drop leaves the
board alone, checks the original recipient and uses Accessibility to set
the focused field's selected text. Rich composers get their plain text
representation. The app keeps the take for Retry if the editor refuses
or focus moves. Once the remote copy expires, Retry can use normal paste.
A changed generation during capture cancels the paste. A remote replacement
during an outstanding claim belongs to the user.

The marker is a macOS convention. Tests use a named pasteboard with a lazy
provider and a substitute editor. Real cross-device transfers and editor
compatibility need a manual check.
