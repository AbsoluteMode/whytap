# TinyASR as the local speech model on the owner's Mac

After trying TinyASR in Drop, the owner chose it as the only local speech
model on this Mac. Models → Speech and all five individual speech pickers
offer the same local choice. Drop Fast, Drop Smart, Agent voice (including
Live), Voice search and Meetings accept it. Subtitles use their own translation
engine. No external provider selection is changed.

In the opted-in build, local Parakeet v3 and Ultra preferences resolve to
TinyASR without rewriting synced preferences. No Parakeet upgrade, warm-up,
download or removal runs. Existing packages stay on disk for comparison and
rollback. If the TinyASR files are unavailable, the local route is unavailable.
Other builds retain their existing local model and never interpret a saved
TinyASR ID as a request to use a different model.

The owner build links the arm64 TinyASR C API 10 archive at build time.
This avoids a local HTTP service and changes to TLS trust. Both the
library and its headers must match the SHA-256 pins in `scripts/build-dmg.sh`.
Only a composed local production build with the opt-in directory can
link these files. The checkout, distribution builds and backups contain
neither an archive nor weights.

## Local build inputs

- Build `dkaraush/tinyasr` revision
  `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` with
  `MACOSX_DEPLOYMENT_TARGET=14.2 RUSTFLAGS="-C target-cpu=native" cargo rustc --release --locked --offline --features c-api --lib --crate-type staticlib`.
  Stage `libtinyasr.a`, both public C headers and a `CTinyASR` module map
  exporting both headers in `~/.whytap-owner-local/tinyasr-native/`.
  Native builds can vary by compiler and CPU. A different archive
  requires review and a new pin.
- Decompress the four model files from `TelegramMessenger/TinyASR`
  revision `0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239` into
  `~/Library/Application Support/TinyASR/local/`. TinyASRSupport checks
  the byte counts at discovery and SHA-256 before loading.
- The optional tests use a synthetic 16 kHz mono PCM16 Russian WAV
  named by `WHYTAP_TINYASR_SYNTHETIC_WAV`. No microphone or history is used.

The local session supplies a bounded preview and replays the complete
take for the final pass, with beam width four and four threads. Auto uses
TinyLID over English, Russian and Ukrainian. Empty results on speech-level
audio offer Retry.
Retry uses the same local model. Meetings decode phrases independently.
One empty phrase does not interrupt the following speech. This local path
does not identify speakers. Smart cleanup and Edit keep their own
text routes. Enabling TinyASR never adds an ElevenLabs request to the
comparison, whose collector only accepts original ElevenLabs takes.

## Vocab

Dictation snapshots Vocab at the start and uses it on the full final
pass. Recovery and Retry read the list again. Each pass builds its own
context on a fresh TinyASR file before the first audio chunk. Previews
and meeting phrases use no hints. This keeps the preview cadence independent
of dictionary size and avoids sharing a user's hints across decodes.

The C API extracts up to 32 candidates according to the detected language,
rarity and spelling. Title text lets the decoder consider two-word names.
An isolated pipe between entries resets its word pairing. Whitespace alone
could make two separate entries into an unintended name. The hints influence
beam search and never force a replacement. A score of 1.5 improved brand
spellings on synthetic Russian and English speech. Stronger settings also
changed words next to a name.

For the optional vocabulary test, set `WHYTAP_TINYASR_VOCAB_WAV` to a
synthetic WAV generated locally with the following command.

```sh
say -v Milena -o vocab.wav --file-format=WAVE --data-format=LEI16@16000 'Можешь подключить мне модель Илевен лабс на этом компьютере.'
```

## First words in Drop

The first 480 ms can return no text. Waiting the usual seven more audio
packets leaves the listening placeholder visible even after a shorter
prefix would work. During startup only, Drop asks for a preview after
each additional 120 ms packet, through the ordinary second preview.
Every result, including the first, uses the shared live text animation.
Showing the opening phrase all at once made the transition to animated
words feel abrupt. After the first words or a slow pass, Drop resumes
the normal preview interval. Capture, cancellation, the full final pass
and other recognizers keep their existing behavior.
