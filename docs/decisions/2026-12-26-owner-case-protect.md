# Timing a Case Protect banner in an owner build

A banner can follow a copy even if the matching message predates it. Case
can catch up on unlock, a vault write restarts the reader, and the island
can defer presentation. The check still uses local history. It cannot tell
whether a model received anything.

## Enable or stop

Only a composed, local production build with a private directory at
`~/.whytap-owner-local/case-protect` can enable `WHYTAP_OWNER_CASE_JOURNAL`.
The running app checks the local arm64 build metadata. The directory must
belong to the current user on local storage with mode 0700. The writer
rechecks it for each append and requires a single regular file, mode 0600.
It refuses links. Moving the directory away stops writes and preserves
the existing file. The app never creates the directory. Normal builds do
not include the writer.

## Reading events.jsonl

Each line is JSON. Times are UTC with milliseconds. The file is private
plaintext outside Whytap backups, sync, Notify, system logs and model
requests. It remains there until removed.

- `start` records the build number when the live checker initializes.
- `detected` describes the one finding selected for a banner. `origin.at`
  is the timestamp of the first accepted record in scan order for that
  key and client. `origin.clock` distinguishes a dated record, a database
  timestamp and the file modification time used for undated Cursor text.
  `origin.field` distinguishes user text, assistant text, tool output and
  text of unknown role. `source` identifies the client.
- `scanAt` is the beginning of that pass and `at` is the detection time.
  The first pass carries the trigger that started the worker. Later passes
  are marked `poll`. Vault actions are inferred from the committed change.
  For a copy, `copiedSameKey` compares the two key IDs in memory.
  `newKeys` counts new marks across the pass. `sameValueKeys` counts saved
  entries sharing the displayed value, including the selected entry.
- `shown` records when the panel was presented and whether it waited for
  free space. Join it to `detected` by the random notification ID in
  `notice`. A pending banner can be cancelled before presentation.

No key or project names, key IDs, values, value digests, paths, message
identifiers or content enter the file. Empty polls and Notify-only
findings have no journal entries. Missing entries alone prove nothing.
Timing, client names and counts can reveal activity. Keep the file private.
