# Compare Russian and English spelling in short phrases

An omitted letter can have several equally plausible completions.
After «я теб», both «тебе» and «тебя» fit. The next word in «я теб люблю»
settles the choice. The most frequent pair alone can also be misleading.
`like the` is common in the middle of a sentence. `like this` is much
more likely at the end.

Keep the [existing writing rules](2026-12-26-switch-writing.md) and
check local phrase evidence before choosing an inferred spelling. Use
the last two words of uninterrupted input and the word being completed.
The oldest word is evidence only. The spelling pass can revise the
immediately preceding word together with the current one. Respect the
user's exceptions, recent undo, case and punctuation choices. Discard
the additional word whenever the previous-word context resets.

## Choosing an edit

- Try one keyboard edit against the spelling dictionaries. For very
  short fragments, constrain expansions to common words and require
  stronger evidence. English negative contractions must retain the
  negative letters. Never infer a negative from a single letter.
- Preserve common, protected and mixed-case words. A rare lowercase
  dictionary form requires a missing letter supported on both sides.
  A name-only English entry must additionally be missing a repeated
  letter. Capitalized names retain their dictionary protection.
- Rank candidates using the edit, the frequency of each word and its
  observed neighbors. When all alternatives for the middle word have
  a measured prefix and triple, compare how frequently each prefix
  continues with the word just typed. A close tie leaves the input
  alone. A missing or incompatible index leaves the older passes available.
- Count comma boundaries separately. Apply a comma only under the
  existing punctuation rules. Weight line endings at terminal punctuation
  and unmodified Return or keypad Enter. On submission require stronger
  evidence and the normal exact suffix check. Forward the real key once.

## Data and delivery

The [offline compiler](../../tools/layout-switcher/README.md#phrase-context)
binds numerical word IDs to the ordered vocabulary. A peak line count
keeps overlapping sources from adding votes. Separate flags mark repeated
observations in other corpora. Synthetic dialogues may corroborate a
human example but cannot supply a new phrase or change its counts.
Russian е and ё share context evidence where both spellings exist.
The user's spelling and the form dictionaries retain the distinction.
The bundled tables contain no posts, user IDs or per-person history.

Load and validate the tables alongside the dictionaries. A key press
uses only local lookups. A layout change still uses the original
layout model. The existing editor, suffix guard, indicators and undo
handle the resulting edit together.
