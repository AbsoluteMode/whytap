# Keep the dictation for Retry after a failed batch

A live transcript can contain only the first words of a recording.
When the stream breaks and batch transcription fails, pasting those words
can silently discard minutes of captured speech. Retrying the whole take
after pasting the fragment could also duplicate it.

Fast and Smart now keep the original PCM in memory on a batch error or
timeout. Both use the existing Retry and Close controls. A second failure
keeps the same recording. OpenAI supports recorded audio, but its key is
read again before each attempt. If that lookup fails, Drop keeps the audio
for Retry without sending it anywhere.
The user can retry, close the error or start a new take. A successful batch
enters the original mode's delivery path once.

The 600-second recording limit and 20 MiB buffer stay unchanged. A route
without batch support can still use live text, as can a successful empty response.
The [silence rule](2026-07-26-empty-batch-is-silence-not-offline.md) and
[Retry lifecycle](2026-06-24-deliveryfailed-escapable-and-retry-robust.md)
still apply.
