# Owner-local Drop pairs

The maintainer needs examples for a later edit-detection script, including
unchanged dictations. This build collects examples without learning rules
or changing the text, prompts, model route or paste behavior.

Only a composed production build with EXODIA_LOCAL_INSTALL=1 and the owner's
private drop-pairs directory gets WHYTAP_OWNER_DROP_JOURNAL. The recorder also
checks local build metadata and the directory at runtime. The directory
must be local, owned by this user and private (0700). The file is
`~/.whytap-owner-local/drop-pairs/pairs.jsonl` (0600). It is outside
Whytap's data exports. There is no expiry. Remove the directory to end
collection and remove its contents.

Each line has schemaVersion 1, id, UTC at, app bundle ID, trigger (return or
sendButton), before, after and delta. The single replacement starts at
delta.startUTF16 and replaces delta.removed with delta.inserted. It spans
the first through last change, preserving grapheme boundaries and exact
Unicode. Unchanged rows have empty replacements. The full strings let a
later script split disjoint changes differently.

Start only after reading back the exact Drop and caret in the original
external editor. A verified voice revision becomes the baseline. Independent
takes appended to that same tracked span can share one baseline. Compare
unchanged neighbours by digest in memory. Do not retain neighbouring text
in the file. The editor must support Accessibility text ranges and report
at most 32,000 UTF-16 units. Secure fields and secure input are excluded.

The active observation follows one field. An Enter gesture (including
Command-Return, excluding Shift or Option) or an identifiable English or
Russian send button must coincide with the same editor clearing. Require a
second blank reading at least 80 ms later. Allow a 120 ms event-order race
and up to 1.5 s for the editor to clear. A button can take focus, in which
case only the original field's length is checked. Focus loss by itself,
unknown controls, changed neighbours and ambiguous cases yield no row.
This is inferred submission. A non-clearing composer can be missed, and
an app's delayed Accessibility updates can leave the last edit unseen.
No intermediate drafts, audio, raw key events or screenshots are stored.
