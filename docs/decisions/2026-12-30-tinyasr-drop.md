# TinyASR for Drop on the owner's Mac

The owner wants to try Telegram TinyASR in normal dictation and keep the
other recognizers selectable. The individual Drop Fast and Drop Smart
pickers can use the local route `thisMac/tinyasr-en-ru-uk`. Shared Speech,
Meetings, Voice search and Agent voice keep their existing choices.
Parakeet package upgrades and removal do not change this route.

The owner build links the arm64 TinyASR C API 10 archive at build time.
This avoids a local HTTP service and changes to TLS trust. Both the
library and its headers must match the SHA-256 pins in `scripts/build-dmg.sh`.
Only a composed local production build with the opt-in directory can
link these files. The checkout, distribution builds and backups contain
neither an archive nor weights.

Local inputs for this trial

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
TinyLID over English, Russian and Ukrainian. No custom vocabulary is
sent to this decoder. Empty results on speech-level audio offer Retry.
Retry uses the same local model. Smart cleanup and Edit keep their own
text routes. Enabling TinyASR never adds an ElevenLabs request to the
comparison, whose collector only accepts original ElevenLabs takes.
