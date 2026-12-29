# Continue a verified Drop on an empty line

In a Chromium editor, a new empty paragraph after `Foo` reports four
characters. The end of the first line and the start of the second both
report caret offset three. A synthetic editor reproduced both positions.
Use the end of the field only when the collapsed text marker belongs to
the final one-character paragraph at index zero and its text is a line
feed. Recheck this evidence on every read through delivery.

An inline break can instead expose two line feeds, with the caret
between them. Keep the first one in the local separator. The last one
stays outside the replacement and may disappear when the editor inserts
the first word. Require the same original text and check the trailing
break again before posting.

After an append, the next offer can read the exact last paragraph by
its measured length. Selecting across an ambiguous endpoint still fails
closed. The [manual continuation checks](2026-12-22-drop-manual-continuation.md)
and the [paragraph mapping](2026-12-26-drop-edit-scroll.md) still apply.
