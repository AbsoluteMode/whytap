# Keep typing at the end of a verified Drop

With a toggle shortcut, Space can be ordinary typing during a recording.
The old caret then points inside the draft. Asking the user to move it back
would leave the length mismatch in place.

Before the first request, allow a short addition only when the original
Drop ended the field, its UTF-16 contents still match at the original offset
and the caret is at the new end without a selection. Check the same focused
field and its window when available. Bound the new local read to 32 UTF-16
units beyond the Drop. Require stable readings for at least 150 ms so a
temporary Space from hold recognition can disappear.

Keep Edit and its hint available across whitespace. Send only the previous
dictated words and the new speech. Insert a continuation after the separator.
An edit preserves the separator at the end. A combined change uses the
exact separator between its two parts in one replacement. When a manually
formatted boundary differs from the ordinary joined result, start the next
offer with the new dictated part.

Other typed characters start a new ordinary Drop at the verified insertion
point. A temporary digest binds the unchanged Drop and addition through the
last paste check and any partial Unicode delivery. Typed words stay outside
the replacement range and the request. Discard the digest on confirmation.

A changed draft during inference or Retry cannot change the operation.
Keep the existing prepared response and stop on a mismatch. A write that
might have reached the field cannot be replayed. A length mismatch reports
a changed draft. Only a displaced caret or selection in a field of the
expected length can ask the user to move the cursor back.
