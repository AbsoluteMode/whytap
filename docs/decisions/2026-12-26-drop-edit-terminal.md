# Verify dictated text across Terminal rows

Terminal.app exposes a screen through Accessibility. A prompt can redraw
one input on several rows, add a left margin and push a status line into
an empty row. Each new row can consume a blank line. A 74-unit dictation
can move the caret 77 UTF-16 positions while the screen grows by 76.

Keep the insertion position captured before Drop. Check the interval from
there to the collapsed caret in the same focused field. Accept a line feed and its
margin only at a row boundary confirmed by Terminal. Match every dictated
UTF-16 unit in order, including spaces. Require the screen growth to agree
with the rendered span and the number of rows consumed. Pin that exact
representation for all later checks. A cursor move, selection, changed
letter or unaccounted change in screen length invalidates the match.

The display maps the original dictation to the corresponding cells. Keep
the existing ten-second offer and repeat request. A preceding manual paste
stays outside the fragment. No clipboard listener is needed.

## Replacing words in the Antigravity CLI composer

Selecting a range in Terminal selects output for copying. Pasting after
that selection duplicates the original. Undo in the chat can remove a
preceding manual paste as well. Deleting characters before inserting the
correction can lose text if focus changes.

For an in-place correction require the agy command in the Terminal window
title and the prompt between matching horizontal rules. Check only the
row markers and rules around the input. Keep the common prefix intact.
Send fixed Shift-Left sequences to that process for the changed suffix.
The native modified arrow can arrive as an ordinary Left. No model text
is used as a key sequence. Reject control characters and line breaks in
the correction.

Track the collapsed AX caret in screen coordinates, accounting for the
gutter when it crosses a wrap. Check progress at most 40 characters
apart. Recheck focus, the original cells and the final position before
the single paste. A changed clipboard or uncertain selection stops the
write. After shortening, pin any verified cleared spaces at the end of
the row separately. Require the whole corrected dictation to match before
offering the next repeat. Never send Return, Undo or a series of deletions.
