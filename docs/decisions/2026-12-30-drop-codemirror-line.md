# Verify a Drop on a blank CodeMirror line

A synthetic CodeMirror editor on macOS reproduced two failures in the
first Drop and its repeat. Both Fast and Smart use the same field checks.

When two blank paragraphs end the document, Chromium already counts the
first break in the caret position. Moving the insertion point forward
again puts both the predicted caret and the field length one UTF-16 unit
past the actual result. Keep the caret between the two breaks. Let the
existing [empty line check](2026-12-29-drop-empty-line.md) verify whether
the last placeholder disappears. Never slide a range after a short paste.
Even an exact match one position earlier could include a typed character.

After a filled paragraph, CodeMirror can expose different marker and
character offsets. Capture the collapsed marker in the empty group before
paste. Pin its index, the group count and both offsets. The resulting
line must be a single text node. Its length must explain both totals and
the entire dictated text must match in the original focused field.

Numeric selection alone can include the following line break even when
the reported range length matches. Select the exact text node by its
markers. Check both endpoints before posting. Restore its end caret
only from the same verified selection. A different selection cannot
stand in for a missing Accessibility response during Escape handling.
Other shared paragraph endpoints retain the
[existing restrictions](2026-12-26-drop-edit-scroll.md).
