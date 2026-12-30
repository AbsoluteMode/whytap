# A bounded, local comparison of Drop recognizers

Text history alone cannot replay a dictation. For a single private benchmark,
keep the microphone samples already buffered by Drop together with the
original ElevenLabs result. A local decoder can then transcribe the same
speech without sending another request. Differences measure disagreement.
An accuracy score requires an independently checked reference.

The owner opts in separately from all other journals. Only a composed
production local install with a nonempty private budget at build time
compiles the collector. At runtime the app requires the local arm64 marker,
build composition, a user-owned local directory
`~/.whytap-owner-local/drop-audio` (0700), and a private regular file
`remaining` (0600) with one byte per available recording, initially 100.
The app never creates these or refills the budget. Removing the marker
disables collection. A new build after exhaustion omits the collector.

Only a current, stopped Fast or Smart Drop in an external app with an
accessible, nonsecure target and a complete ElevenLabs stream qualifies.
A repeat records just that utterance. Cancelled, failed, degraded, empty and
truncated takes, agent audio, voice search, meetings and retries are excluded.
An asynchronous serial writer reserves a slot before writing any content.
A crash or disk error can lose a slot. Deleting a sample cannot add one.
Each numbered binary property list (0600) contains mono 16 kHz PCM16 WAV,
the provider transcript, input language and model ID. It excludes editor
context, keys and prompts. The files remain local, outside Whytap sync and
backups, until the owner deletes them. They are independent of History.
