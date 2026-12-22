# Keep the original Drop microphone when the connection fails to open

The microphone starts before the provider connection. Starting a new
recorder on a connection error loses the words captured during setup
and introduces a gap while the input changes hands.

Drop drains the original microphone stream locally until Stop flushes
the last chunk, even when release comes before the connection error.
The engine already retains those bytes. The local drain needs no second
copy and has no network progress to monitor. The usual recording cap and
stop watchdog still apply. Escape cancels delivery. A fatal microphone
failure still ends the take. Agent voice and voice search keep their
existing failure handling.

If streaming capture itself cannot start, the fallback recorder supplies
a WAV. Once its temporary file is gone, the in-memory WAV is the only
copy. It follows the same [audio Retry rules](2026-12-18-drop-audio-retry.md)
as the streaming engine's PCM, including the original provider and target.
