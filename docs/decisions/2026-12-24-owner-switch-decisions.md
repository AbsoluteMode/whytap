# Owner-local Switch decisions

A maintainer evaluating layout decisions needs to know which words survived
until submission. A replacement alone says nothing about acceptance.
This collection never changes Switch decisions or learns new rules.

The user opts in by creating a private local directory
`~/.whytap-owner-local/switch-decisions` with mode 0700 before a composed
production owner build. Only that build can set `WHYTAP_OWNER_SWITCH_JOURNAL`.
Runtime checks require local build metadata and the private directory.
The writer checks ownership, permissions and link safety on every append.
Move the directory away to stop writing and keep the data for later analysis.
There is no automatic expiration. The file is local plaintext, outside Whytap
backup, sync, History, model requests and system logs.

## Reading events.jsonl

Each UTF-8 line in the private file (0600) is one event with a UTC timestamp.

- `start` identifies the schema, build and run.
- `decision` records a UUID, run, rule trace, action, languages, local editor
  flag and word count. Decisions include keeping, waiting, automatic and
  manual changes, partial undo and full undo. No key codes or words are
  written at this stage. Return does not cause a layout decision.
- `submission` joins to a decision by `id`. It includes a random message
  group, app bundle ID, trigger, outcome and the matched final word or run.
  `asDecided`, `original` and `edited` compare the submitted spelling with
  the decision in memory. An ambiguous or deleted span has no final text.
  Numbers, links and non-word tokens can have an outcome without text.
  The original draft and alternate readings are never written. Multiple
  decisions in a run can refer to the same word. Frequent decisions can
  reveal much of a message, so keep this file private.

## Limits

Only one focused composer is tracked in memory. Switch checks the expected
word at the caret, tracks edits by matching word boundaries, and drops
ambiguous associations. The native Agent composer reports its submit action
directly. Google uses the same panel but does not qualify.

External apps must expose a recognizable chat editor and accessible text
ranges (up to 32,000 UTF-16 units). A Return gesture or recognizable Send
button must coincide with that editor clearing twice at least 80 ms apart.
An event can trail the first empty reading by at most 120 ms. A later
clear must begin and settle within 1.5 s of the gesture. An intervening
edit cancels the gesture. Secure fields, search fields and apps excluded
from Switch stay out of attribution. Focus loss discards the draft, except
that a send button may take focus while the original editor clears.

Submission is inferred in external apps. Delayed editor updates, unsupported
controls, switching chats or a composer that keeps its contents can leave
a decision unmatched. Treat absence of a match as unknown. Neither trigger
confirms delivery to a recipient.
