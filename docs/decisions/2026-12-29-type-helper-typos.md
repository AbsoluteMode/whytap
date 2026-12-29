# Recover a broken word after choosing the keyboard

A space can be a typing error. Correcting each fragment in isolation can
turn `tom orrow` into `tom borrow`. A one-edit search can also miss a
familiar word with two transpositions, such as `comupetr`.

## When to edit

Run this pass at a space with **Fix typos** enabled, after the existing
layout decision. Keep Return on its stricter path. The optional
[local predictor](2026-12-29-local-type-helper.md) and the bundled
[spelling ranker](2026-12-27-type-helper-measured-rules.md) keep their
own inputs and weights.

- Join only two adjacent, unmodified fragments that give a dictionary
  word without changing any letter. Require a frequent word or a long
  Russian form in both dictionaries with well-attested letter sequences
  across the break (`колл ективами`). Keep the space if both
  fragments are recognized or the pair has evidence in the phrase tables.
  Check the previous physical keys against the stored text. A join may
  replace a proposed repair of the right fragment alone. It cannot
  override a layout change, punctuation change or larger phrase edit.
  Preserve a complete first word if a one-key repair of the second
  gives two more frequent words, as in `specific ations`.
- Otherwise consider a longer, unresolved word. Protect dictionary
  spellings, mixed case, names and technical terms. A rare frequency
  entry can still be a common transposition or a missed double letter.
  Require stronger evidence when a spelling appears in the frequency
  table. A capitalized word needs two slips that preserve all its letters
  and its initial.
- Give a swap or repeated letter the lowest cost, followed by an
  adjacent key, an extra key near a neighbor and a missing letter.
  Treat a distant substitution as a competing reading. Only the wider
  English ambiguity check can combine it with another slip. Such a pair
  can only rule out a guess. A single viable edit also blocks a two-edit
  guess. Leave shortening to the existing one-edit rules.
- Retain protected readings during the search. A known name reachable
  in one edit or two transpositions can block a two-edit replacement,
  even when the spelling dictionary cannot suggest that name. Otherwise
  `kkpling` can become `killing` before the predictor can see `kipling`.
- A single substitution can identify a specific adjacent key on the
  staggered ЙЦУКЕН or QWERTY rows. In `дикровка`, the Р key is next
  to Т. Require the same length and one changed letter for this signal.
  An alternative single edit or a similarly frequent two-edit reading
  blocks this extra rule. For example, both `английским` and
  `английском` can explain `английсктм`. Retain earlier decisions so
  keyboard distance alone cannot override spelling or context.
- Score the remaining words by frequency, character sequence improvement
  and edit cost. Correct for length before comparing character scores.
  Require a clear lead over the next candidate. Many Russian inflections
  have no frequency entry, so check competing forms in both dictionaries.

## Bounds and delivery

Walk the existing dictionary graph for inputs of 6–18 letters. Each
branch consumes at most two edits, then requires an exact suffix.
Abandon a search after 16,384 candidate edges or 64 distinct matches.
Partial results cannot establish a safe lead. The pass adds no
downloads, keyboard history, system spelling requests or model weights.

Keep the original marks and use one spelling edit. The normal editor
checks the full original and the external delivery path shortens the
changed suffix. Backspace restores the original text with its space.
Undo protects the pair from being rejoined or repaired fragment by
fragment at the same cursor. Moving to another field clears the context.
