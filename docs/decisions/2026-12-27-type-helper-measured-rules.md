# Rank spelling candidates on the Mac

The [phrase tables](2026-12-27-type-helper-context.md) can settle some
typos immediately. Many phrases are too rare to have a reliable count.
For those cases, **Fix typos** can combine word frequency, character
sequences, keyboard distance, dictionary membership and neighboring words.

## What can change

- Keep direct repairs for familiar slips, Russian spelling patterns and
  long English words with a single plausible reading. Separate terms
  protected from spelling edits from those that must also keep their
  layout. For example, `ble` can represent the Russian word «иду».
- Keep the original word in every candidate list. A more frequent phrase
  alone can change the meaning of correct text, such as the number in
  «через девять минут» or the verb in `I fund myself`. Do not apply a
  general rule for replacing valid words with more frequent neighbors.
- For an unresolved lowercase spelling, score up to 14 alternatives.
  Short words and submission require higher confidence. When revisiting
  an earlier word, require evidence for the new pair. A specific tie
  between an English article and a pronoun can wait for the following
  word, as in `by thi way` and `is thi true`.
- Rare English typos such as `avaiable` can enter the frequency table.
  At a space, allow one missing interior letter in a word absent from the
  spelling dictionary. Require weak letter evidence, one alternative
  at least 100 times as frequent, and a confident model score. Deletions
  could change a technical term such as `ipython` to `python`.
- Use the same uninterrupted history of at most three words, exceptions,
  suffix check, undo and feedback as the other spelling edits. A local
  repair can keep the current layout or follow an independently supported
  switch. The model cannot initiate a layout switch or add punctuation.

## Implementation

The two [offline models](../../tools/layout-switcher/README.md#spelling-ranker)
score numeric features from the shipped dictionaries and tables. The app
and trainer share the Swift candidate list and all 44 inputs. Each model
has two 48-unit hidden layers and a scalar score per candidate. A softmax
compares these scores within one list. The thresholds reflect development
data and are not calibrated probabilities of correctness in chat.

The weights total 37,208 bytes. Validate the language, format, length,
checksum and numeric ranges before enabling each model. With a missing
model or an incompatible dictionary, keep the available rule-based edits.
The keyboard path needs no download, user history or background inference.
