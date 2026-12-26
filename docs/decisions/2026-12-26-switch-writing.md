# Type Helper checks words at spaces and attaches punctuation immediately

Type Helper keeps Switch's stored identifiers, shortcuts and exceptions.
The master switch pauses and resumes the selected corrections. Picking
one while paused starts only that correction. **Turn on all** starts all
three. Turning off the last choice stops the keyboard listener.

Keep the physical keys until the layout decision. A semicolon inside a
word can be a Russian letter. A final comma or period can be a letter
or a mark. Preserve paired quotes and stop stripping trailing marks at
a known word. For English and Russian, preview a spelling repair when
neither reading is a known word and the displayed one looks unlikely
or the alternative contains a familiar slip. This lets «ghdtn» become
«привет» on the first space even after a manual switch. Punctuation
alone cannot trigger this decision. Undo restores the actual keys.

The layout decision can wait for the next word. Apply writing rules from
left to right to every word that changed layout. Keep the original keys
for undo. Use the neighboring word to disambiguate a short form such as
«чт» in «чт делаешь» while leaving «в чт» alone.
On the first word after focus, macOS may have switched layouts before
the first key and reported it late. Keep those keys unless a poll already
confirmed their source or a Globe or Caps Lock event preceded the new
layout. Only an actual input source change starts a fresh word. The tap
passes modifiers through without counting them or reading characters. Local
editors check the input source on every key. A silent change without
either signal can still resemble a late focus notification.

Waiting for the space after a question mark misses the end of a message.
With punctuation enabled, remove a single observed space when the mark
arrives. Backspace restores that space and retains the mark. Keep the
physical key in the new word in case a comma turns out to be the first
letter of a Russian word. When that happens, restore the separator.

The frequency tables miss many Russian inflections. Some typos also contain
only familiar four-letter sequences. Keep a separate local word graph for
Russian spelling so a rare real word can be protected without increasing
its likelihood in the layout model. Build the graph from OpenCorpora
as described in [the tool guide](../../tools/layout-switcher/README.md).
Validate it off the keyboard thread. If it is absent or unreadable, retain
the original frequency search. The tap must never wait for a spelling
service or remote request.

Look for a single edit inside a word of at most 16 letters. Follow its
prefix in the graph, try an edit, then require an exact suffix. A familiar
name can still win on strong frequency evidence. A name or abbreviation
found only in the new index can protect the input, never supply a guess.
For less common forms, weigh adjacent keys, similar sounds, transpositions,
doubled letters and the improvement in letter sequences. Removing a letter
naturally shortens the sum of log probabilities, so require more evidence
for deletion than insertion. Require a clear lead over alternatives. Avoid
picking an ending in «сказла» where either «сказал» or «сказала» fits.
Changing the initial needs a grammatical cue or a recognized spelling
pattern. Check regular soft-sign errors only when the input itself is
absent from the dictionary. Both «учится» and «учиться» are valid.

Treat a missing space as one typo. Prefer a confident split that keeps
every letter to an obscure spelling candidate. Consider only splits of an unknown
token into two known words. The best pair must be at least ten times
as likely as the next pair by word frequency. To avoid splitting names
and compounds, compare each word's independent use with its use as the
beginning or end of longer words. Count those occurrences once when the
model loads. Case changes inside a token and long repeated letters skip
this search. A comma between the two words still requires punctuation
correction to be on.

For a comma the person already typed between two Russian words, fix the
spellings independently of the punctuation setting. Add the space only
with punctuation enabled. A frequent word on one side can corroborate a
less common dictionary form on the other. Keep the stricter frequency
checks for other separators that can be part of code or a path.

One preceding word suffices for common comma constructions and a few
ambiguous spellings. Keep the literal pair «что то» for one more word to
distinguish «что-то случилось» from «что то, что». A space gives no
evidence that the sentence has ended. Do not infer a terminal period
or intercept Return. Focus
changes, shortcuts, extra separators, crossing the previous word with
Backspace and manual layout changes discard this context.

Keep the full before and after strings for undo and the local editor's
exact match. In an external editor, skip the unchanged prefix when fixing
text in place. This avoids retyping an entire preceding word to add a
comma. Taking back a phrase suppresses that exact change in the current
context. Offering to exclude its individual words would affect unrelated
sentences. A correction never selects an input source solely to fix text.

Several rules can apply at one boundary. Carry their categories through
the edit, including delayed layout changes. The island shows a language
code only when the keyboard changes, Aa✓ for spelling, !? for punctuation
and an arrow for undo. These marks do not need the typed text. Ending an
undo window early removes only the Backspace hint from the last action.
