# Return comments to the author of a task file

A task can outlive its creator, change hands and receive several versions
of a file. Each version carries its own optional return address. A content
digest includes that address. Under the Planner lock, Send checks the exact
file and draft before recording a batch. A late reply belongs to the original
batch. Removing a file also removes its review history.

Keep controls in the native window. The offline document can supply selected
text for a quote. Opening a link, adding a draft and approving a version
never contact another process. Only Send submits feedback. A lost receipt
leaves an uncertain result because another send could duplicate the work.

A client without a native adapter supplies a random private inbox UUID.
A content-free macOS notification hints that inboxes may have changed.
The durable queue lets a client recover on its next launch. A task link
never returns the inbox address, drafts or reply identifiers. This isolates
ordinary tool reads within the local account. It does not isolate processes
that already have filesystem access to the Planner archive.

Codex can queue a message for the exact chat and attempt to resume an idle
one. An active turn takes precedence. Claude Code requires a live signed
local process with an inbox. A socket write confirms neither processing nor
a reply. Both clients can explicitly answer using the task and batch UUIDs.
