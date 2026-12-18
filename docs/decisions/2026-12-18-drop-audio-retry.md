# Keep the dictation for Retry after a failed batch

A live transcript can contain only the first words of a recording.
When the stream breaks and batch transcription fails, pasting those words
can silently discard minutes of captured speech. Retrying the whole take
after pasting the fragment could also duplicate it.

Fast and Smart now keep the original PCM in memory on a batch error or
timeout. Both use the existing Retry and Close controls. A second failure
keeps the same recording. For a route that supports batch transcription,
temporary loss of access leaves the recording available for Retry.

The server UUID can survive an address change. Drop remembers the original
base URL in memory and checks it on every attempt. It reads a fresh key
and sends nothing while the address differs. A refusal received after a
key change must not mark the replacement key as rejected.

A take owns one pending step, including its target. Sleep keeps a parked
Retry visible but invalidates outstanding callbacks. A new take clears that
step even when starting from idle. The same generation guards provider
selection, delivery, diagnostics and the final cleanup of a manual retry.
The user can retry, close the error or start a new take. A successful batch
enters the original mode's delivery path once.

The 600-second recording limit and 20 MiB buffer stay unchanged. A route
without batch support can still use live text, as can a successful empty response.
The [silence rule](2026-07-26-empty-batch-is-silence-not-offline.md) and
[Retry lifecycle](2026-06-24-deliveryfailed-escapable-and-retry-robust.md)
still apply.
