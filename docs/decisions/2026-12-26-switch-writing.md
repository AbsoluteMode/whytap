# Type Helper checks words before a space or Return

Type Helper keeps Switch's stored identifiers, shortcuts and exceptions.
The master switch pauses and resumes the selected corrections. Picking
one while paused starts only that correction. **Turn on all** starts all
three. Turning off the last choice stops the keyboard listener.
An existing Switch preference without any correction keys means layout
only. Preserve it even when paused. Save the three choices on the first
enable so a new selection cannot be mistaken for a legacy preference.

Keep the physical keys until the layout decision. A semicolon inside a
word can be a Russian letter. A final comma or period can be a letter
or a mark. Preserve paired quotes and stop stripping trailing marks at
a known word. For English and Russian, preview a spelling repair when
neither reading is a known word and the displayed one looks unlikely
or the alternative contains a familiar slip. This lets «ghdtn» become
«привет» on the first space even after a manual switch. A comma on
the Б key can also complete two recognized words. Undo restores the
actual keys and their original spacing.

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

Remove a single observed space immediately before `?`, `!` or `…`.
Backspace restores that space and retains the mark. A comma or period can
start a Russian word, a period can start a filename and a colon or semicolon
can start a face. Keep the space until a boundary distinguishes these
cases. This preserves `great :)`, `check .gitignore` and the space before
`,s` when the following word confirms that it means «бы».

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
An extra list of contemporary terms and their forms protects input only.
It cannot suggest a replacement or alter a layout probability. For four
letters, require an unseen sequence and a common result with a clear
lead. Compare an interior repair with missing initial and final letters
so a common «движение» can outweigh «видение» for «вижение».

If those rules abstain, check another local dictionary for the language
and counts of adjacent words. The form indexes and word-pair counts
remain separate from each other and from the layout scorer. The English
index covers US and UK variants. Russian candidates must be eligible in
both OpenCorpora and RusSpell. Some RusSpell paradigms include typos
such as «интерсная», so presence in that index alone cannot veto an
existing high-confidence repair. For short fragments a common missing
letter can now win even if all four-letter sequences occur elsewhere.

Compare alternatives using a previous word when available. A following
word can resolve an earlier ambiguity, as in `I thnk` versus `thnk you`.
Only revisit an earlier word for an observed pair, keeping the whole
span for verification and undo. A correct word such as «нудно» stays
unchanged on its own. Reconsider it only after a malformed verb with
one uniquely supported infinitive and before a matching preposition.
Never let a new Russian swap guess an inflection without pair evidence.
Allow an initial а/о or adjacent final key in a previously unknown word
when one clear candidate survives. On Return this exception requires
the same correction without a neighbour and agreement of both indexes.

An interior typo can make a final Ю look like a period. Accept a less
frequent six-letter form such as «статью» after an adjacent key slip
only if it removes an unseen sequence and clearly improves the spelling.
If repairing the stem still leaves a dictionary word with its final Б
or Ю, keep the final letter. An ambiguous «скмью» stays as typed.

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

Prefer a recognized particle with a hyphen to a missing space. Keep
«что то» for one more word to distinguish «что-то случилось» from
«что то, что». Keep the preceding verb only if we added a comma there
that the resulting pronoun would invalidate. Preserve user punctuation.
Focus changes, shortcuts, extra separators, crossing the previous word
with Backspace and manual layout changes discard this context.

An ordinary Return can send the message. Check an obvious final word
without inserting a space, carrying earlier layout guesses along or
inferring a terminal period. For inflections missing from the frequency
table, require a long word, a unique repair, strong letter sequences
and an unchanged ending. This covers «исправлеяет» without guessing at
short names. Explicit punctuation and a pending particle
can still resolve a phrase. Pass the real key through exactly once and
clear undo. Modified and repeated Returns never trigger a correction.

In external editors, compare the full expected text before the caret
through Accessibility. A short retry allows an editor to consume a queued
letter. A mismatch or selection cancels the edit. If range access is
unavailable, skip corrections that reach into earlier words and every
edit on Return. Build all tagged key events before deleting anything.
Copy the triggering event to retain its destination, and use its tap
proxy to put the whole edit ahead of later keystrokes. Independently
posted events with per-character delays allowed a fast typist's next
letter to land inside a replacement.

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
