# Type Helper checks words at spaces and attaches punctuation immediately

Type Helper keeps Switch's stored identifiers, shortcuts and exceptions.
The master switch pauses and resumes the selected corrections. Picking
one while paused starts only that correction. **Turn on all** starts all
three. Turning off the last choice stops the keyboard listener.

When enabled, the layout decision comes first. A semicolon inside a word can
be a Russian letter, and a final comma can be either a letter or a mark.
An early spelling or spacing pass can destroy that evidence. For the
English and Russian pair, score the same rendering that would be inserted.
Keep paired quotes and stop stripping trailing marks at a known word.
Other keyboard pairs have different mappings for these keys.

The layout decision can wait for the next word. Apply writing rules from
left to right to every word that changed layout. Keep the original keys
for undo. Use the neighboring word to disambiguate a short form such as
«чт» in «чт делаешь» while leaving «в чт» alone.

Waiting for the space after a question mark misses the end of a message.
With punctuation enabled, remove a single observed space when the mark
arrives. Backspace restores that space and retains the mark. Keep the
physical key in the new word in case a comma turns out to be the first
letter of a Russian word. When that happens, restore the separator.

The word tables are finite. A rare inflected word can be just one letter
away from an unrelated common word. Outside specific common slips, require
an unseen character sequence, a frequent single-edit candidate, a clear
lead over alternatives and an improvement in the spelling score. Restoring
a missing letter adds a probability to the sum, so it gets a smaller
threshold. Limit the search to short words and reuse the bundled models.
The event tap cannot wait for a remote request or a spelling service.

One preceding plain word suffices for common comma constructions and a
few ambiguous spellings. A space gives no evidence that the sentence
has ended. Do not infer a terminal period or intercept Return. Focus
changes, shortcuts, extra separators, crossing the previous word with
Backspace and manual layout changes discard this context.

Keep the full before and after strings for undo and the local editor's
exact match. In an external editor, skip the unchanged prefix when fixing
text in place. This avoids retyping an entire preceding word to add a
comma. Taking back a phrase suppresses that exact change in the current
context. Offering to exclude its individual words would affect unrelated
sentences. A correction never selects an input source solely to fix text.
