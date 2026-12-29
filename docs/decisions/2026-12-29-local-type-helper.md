# Apply the small writing model at a word boundary

The text preview has a complete sentence. While typing, a person can
change fields or submit the message before a background suggestion arrives.
Only the existing Type Helper session can authorize a change.

This describes the short predictor. The optional
[comma window](2026-12-29-type-helper-comma-window.md) extends the evidence
for punctuation and shares this predictor's deadline.

## Data and execution

The optional model runs on Apple Silicon. The app reads the 17 fixed files
listed in `Sources/WhytapWriting/ModelAssets.swift` from the
`Sidekey/TypeHelperModels/v1/` subfolder of the user's Application Support
directory. The folder contains data only. Whytap neither downloads these files nor executes
a helper. The weights and dictionaries are separate from the source and
the app bundle. Keep the existing physical layout scorer and its bundled
language tables for every keyboard.

Check file types, lengths and SHA-256 digests before interpreting the
contents. Load and warm the model on a serial queue. The model uses
Accelerate for inference. A shared embedding table supports a spelling
candidate ranker, a short-word classifier and a comma classifier. Each
prediction clears temporary token and dictionary caches. Only availability
is logged. There is no training or keyboard history in this component.

At most one prediction may be outstanding. The keyboard path waits up to
10 ms. If the worker is busy or times out, the small rule for Russian
conjunctions can still propose a comma alongside the bundled rules. A late
result has no delivery callback and cannot edit the next word. Disabling writing stops predictions and releases the model.

## Editing contract

- The last three completed words and the current word can provide context.
  A word is reconsidered at most once with its first right neighbour. An
  earlier layout change may provide context for a comma after a name. It
  cannot cause a spelling change to that name.
- The model respects the independent spelling and punctuation controls.
  It can suggest a word, a split or a comma in the last two gaps. It has
  no API to change input sources, inspect editor contents or post events.
  A recognized command prefix protects the rest of the line from writing
  corrections. A second space, cursor move or focus change clears the
  context. Exceptions and an undone phrase take priority.
- On ordinary Return, the only additional allowed change is a comma before
  a Russian conjunction followed by a completed word. Existing suffix
  verification still applies. Return passes through once. No undo crosses
  submission. Backspace immediately after a space correction restores the
  original suffix through the existing Type Helper undo path.

## Checks

Run `swift test --filter 'Switch|LocalWriting'`. To include the separate
model, set `WHYTAP_TEST_MODEL` to its data directory for the test command.
Without the fixture the model replay is skipped. The other tests use an
in-memory substitute and temporary files. They never post keys.
