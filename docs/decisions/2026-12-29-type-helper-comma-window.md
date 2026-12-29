# Reconsider comma positions while typing

A word like «что» can introduce a clause or be part of «что угодно».
Adding a comma early and taking it back later changes visible text twice.
Delay that decision until the next word. At each new space, also reconsider
the last four gaps with up to twelve completed words from this field.
The eight older words never authorize a spelling change. A fifth gap is
available only for a confirmed Russian «и» or «или».

## Decision and delivery

- `SentencePunctuation` handles short introductory phrases, forms of address
  and explicit vetoes. It tracks whether the real sentence opening is still
  in the short window. English word tags use only available system assets.
- `CommaReview` tracks a pending proposal, prior support and veto per gap.
  With a context score, a short model suggestion requires 0.50. An independent
  proposal requires 0.94 at the nearest gap or 0.90 at the second. Older gaps
  need 0.97, or 0.90 after earlier support of at least 0.80. Specific grammar
  rules can confirm a clause or veto a quantity. They do not own delivery.
- `RussianClauses` distinguishes a list or a shared predicate from a second
  clause. A shared setting, question or condition can block a suggestion.
  Repeated conjunctions and a command followed by a consequence have separate
  checks. A single «или» can start a question. Wait for stronger evidence
  before inserting a comma. The Russian pass sees the same four scores as
  `CommaReview`. It can use a score of 0.77 after two words on the right,
  or 0.56 with a personal pronoun or finite verb, subject to the checks above.
  For repeated «и», a short list can end after one more word. Allow 0.90
  at that point and 0.62 after a second word, preserving idiom checks.
  A leading pronoun can govern both arms of «или … или» with a score of
  at least 0.77. Exclude a second personal pronoun immediately after the
  first «или» to avoid joining separate choices. A noun after «об» or «обо»
  cannot justify an inverted subject in «упала и ударилась об пол».
- In «Я только что нажал кнопку, и открылось меню», «только что» expresses
  time. Accept this reading between an explicit personal pronoun and a
  matching verb only when the right side has independent clause evidence.
  A high score alone could split «Я только что нажал кнопку и открыл меню».
  A separate «что» can still govern both actions.
- In «Мне нужно идти, или я опоздаю», a stated obligation followed by an
  infinitive can lead into a consequence. Wait for a period or exclamation
  point and a personal subject with a predicate on the right. A choice
  between two infinitives or a question can use the same opening. Check
  for a shared question after «узнать» or «уточнить» even when a visible
  comma separates the verb from its two alternatives.
- A subject can follow both verbs in «Играли и смеялись маленькие дети».
  Require evidence of an earlier actor before using this inverted phrase
  as a second clause. Words governed by a preposition and durations such as
  «долгие годы» are unreliable actors. In «возьми или чай, или кофе», the
  governing verb can precede the first «или».
- A request in the polite form can look like a future-tense verb. When the
  form is missing, check its singular imperative after removing `те`.
  This extra reading needs both an independent predicate and a final period
  or exclamation mark. Wait for the ending in «Выберите вариант или я выберу
  сам?» too. Object pronouns in «мы его удалим» can precede the predicate,
  but «я ему» and «мы им» alone supply none.
- In «Я открыл дверь, и тут же зазвонил телефон», the subject arrives
  five spaces after «дверь». That position can use the existing word roles
  alone. No extension of the model input, wait budget or Return path.
- A simple closing quote or bracket, or two short digit groups separated by
  a colon, clears pending decisions. Keep the exact token for an immediately
  following «а», «но», «и» or «или». For «и» and «или» earlier words may
  help identify a predicate. Excluded words, calls like `fn(x)`, addresses
  and sentence-final punctuation inside quotes cannot be such anchors.
- A visible comma is never a removal candidate for this pass. The existing
  narrow spelling recovery for an app-inserted comma before «что-то» keeps
  its own provenance checks. A manual comma is preserved. Only the short
  spelling model can propose letters. Recheck the original suffix, honor
  exceptions, and limit the edit to 64 UTF-16 units. An immediate Backspace
  restores the whole edit. A rejected change, undo, field change or double
  space discards pending evidence. No expanded check on Return.
- Each serial worker admits one job. Both workers share the existing 10 ms
  wait budget. A busy or late context model cannot block the short predictor
  beyond that budget. No late result can change an editor. Disable punctuation
  to unload the extra model independently of spelling.

## Optional local data

This builds on the [short predictor](2026-12-29-local-type-helper.md).
The separate `Sidekey/TypeHelperModels/context-v1/` folder in Application
Support holds exactly the eight files pinned by `ContextAssets.swift`.
Check file types, sizes and SHA-256 digests before loading. A missing or
incompatible model leaves the short path available. No model data ships
in the repository or app. There is no download, training or helper service.

The local export uses `Horizon-Labs/punctuation-restoration-base` revision
`cad9d84041553942242dbaf499d3b79d4302783f`. Its metaspace BPE and quantized
embeddings feed a fixed 32-token Core ML graph. Use the comma probability
at the final subword of each candidate gap. Unknown pieces or excessive
length skip scoring. The Russian role table contains grammatical flags for
dictionary forms analyzed with pymorphy3 and OpenCorpora. It contains no
history from the keyboard. Only availability is logged.

## Reproduction

Run `swift test --filter 'Switch|LocalWriting|CommaReview|SentencePunctuation|RussianClauses'`.
Set `WHYTAP_TEST_MODEL` and `WHYTAP_TEST_CONTEXT` to the two local data
directories to include the optional hidden-editor checks. Ordinary tests
use substitute predictions and temporary folders. No test posts keys.
