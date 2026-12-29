---
id: adaptive-dictation-2026-12-28
type: decision
title: Adaptive Dictation offers Vocab, Replace and Filler changes with proof that matches the cost of a mistake
summary: Adaptive Dictation counts edits only when a send gesture and two blank readings of the original field indicate submission. A one-line question beside Edge offers to add a word to Vocab, Replace or Filler. Only a Yes changes the lists.
status: observed
tags: [drop, vocab, filler, replace, privacy]
canonical_for: [adaptive-dictation]
verified_at: 2026-12-29
sources:
  - type: repository
    reference: Sources/Sidekey/AdaptiveDictation/AdaptiveFieldReader.swift
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-29 the user chose to count the corrected term across different recognition errors for Vocab and keep source-specific counts for Replace.
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-29 the user chose to count repeated manual word substitutions independently of unchanged text or spelling and offer Vocab first, then Replace if corrections continue after acceptance.
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-29 the user chose to learn recurring corrections bounded by unchanged words and skip ambiguous rewrites instead of interpreting sentence structure.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/AdaptiveDictation/AdaptiveEditDiff.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/AdaptiveDictation/AdaptiveDictationLedger.swift
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: On 2026-12-28 the user asked for the look of the chip on Edge because the notch is being abandoned, saw the pictures and asked to move the feature to Edge (translated).
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user asked to put the detector into the app with a chip that offers to add the detected word to the matching list, and corrected the idea of Filler - not parasite words but the words the user deletes before sending; Whytap does not decide which word suits the sentence, it only helps with three actions (replace, add, delete) behind an accept (translated).
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user questioned why a filler needs so many repeats and said a short list of filler words looks poor in a multi-language app (translated), and asked which suggestions would fire on their own dictations.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user asked for automatic improvements in the next update (offer Vocab first, Replace when one word keeps being heard as another, Filler for speech noise the user keeps cutting), asked to think the feature through and test it, and named it Adaptive Dictation.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/AdaptiveDictation/AdaptiveTakeWatcher.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/AdaptiveDictation/AdaptiveDictationRules.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/AdaptiveDictation/AdaptiveDictationRulesTests.swift
    confirmed_at: 2026-12-28
related: [2026-11-23-drop-learning-shelved.md]
---

## Context

Drop learning did this in November and was shelved as too raw
([record](2026-11-23-drop-learning-shelved.md)). Its known faults were the
Y/N keys, a broken animation and a one-word take that taught nothing. Running
its rules on typical edits showed a larger one: any spoken word cut in two
takes became a Filler suggestion, including common pronouns and negations, and
"15" changed to "16" twice became the Vocab term "16".

## Decision

- **Count only likely submissions.** A user may switch windows or start
  another take while still composing. Require Return or Enter (including
  Command, excluding Shift, Option and repeats) or a click on a recognized
  English or Russian Send button in the same foreground app. The original
  field must also read blank twice at least 80 ms apart. The gesture expires
  after 1.5 s. Accessibility can report the first blank before the passive
  event arrives, so allow 120 ms for that event. Sending can move focus
  before the field clears. Only check the original editor's length and
  metadata after focus moves. For Return require the same frontmost window
  and reject focus on another editor before and after each count. A nonzero
  length can only keep a pending gesture alive while the length matches the
  last observed draft. Clearing alone, switching apps, losing access, field
  removal, a new dictation or the 2-minute limit discards the observation.
  Apps that replace the editor on send may still be missed.
- **Keep the draft through a no-op Edit.** A second press can open voice
  Edit without writing anything. Pause learning during that repeat. Resume
  only if the original draft stayed intact, no send occurred, Edit reports
  no change and a final check still sees exactly the same text in the same
  focused editor. Keep the original deadline and vocabulary snapshot.
- **Allow a one-word correction to pass through an empty field.** Deleting
  the only pasted word may leave punctuation or the surrounding draft.
  With no send signal, allow 1.5 seconds to start a new word in place.
  Keep the original editor and draft boundaries. Resume only for a single
  word. The final submission needs a new gesture and two fresh blank reads.
  A missed send followed immediately by a new one-word draft in that same
  field can resemble a correction. Independent repetitions and explicit
  confirmation are still required.
- **Let the editor receive the paste before subscribing.** A chat editor may
  wait for Whytap's main thread to supply promised clipboard data. Registering
  Accessibility notifications on that thread can then block both apps until
  the requests time out, exhausting the focus deadline. Return from delivery,
  poll for the exact paste in the original editor, and subscribe once it is
  visible. Ignore send gestures until that point.
- **Verify focus when the system query fails.** On macOS the system-wide
  focus query can return AX error −25204 while the foreground app still
  reports a focused editor. Only for this error, require agreement between
  the workspace, the target app, its focused window and the editor's own
  focus and window attributes. Retain the process, security and field
  checks around reads. Never use this path to enable accessibility in an app.
  During paste, retry an inconclusive focus lookup at 50 ms intervals for
  up to 600 ms. Require the original process, editor and security metadata.
  Stop on a confirmed switch or denial. Once tracking begins, a failed
  read discards the draft.
  An invalidated range during Send needs a fresh count of zero before it can
  count as one blank. Diagnostics record only fixed reasons and counts.
- **The bar follows the cost of a mistake.** Vocab is a hint to the provider;
  Replace and Filler rewrite every later take without asking.

  | Suggestion | Takes with the fix | Left as it was, at most |
  |---|---|---|
  | Vocab, same submitted term | 2 | not counted |
  | Replace, same pair after saving the Vocab term | 3 | not counted |
  | Filler, one or two words the user deletes | 2 | 25 % of edited takes |
  | Filler, made-up closing sentence, up to 6 words | 2 | 10 % of all takes |
  | Undo of a rule, term or filler | 2 | not counted |

  The window is 30 days.
- **Vocab, then Replace.** A saved term needs three new corrections of
  the same pair before a Replace offer. The counts for the two stages
  have separate keys. A full list offers the editor. An unsupported
  route cannot trigger a Vocab offer. Neither bypasses the first stage.
  On this Mac, Parakeet applies Vocab in its final pass for terms with
  at least three non-space characters. Recovery and Retry use the original
  speech route to judge whether an entry can help the next take.
- **Filler is what the user deletes.** Any word they delete themselves before
  sending counts; Whytap does not judge whether it is a good or a bad word and
  offers it after two takes. The only brake is their own behaviour: a word they
  leave in more often than they delete is not offered.
- **Cut where the user cut.** The provider marks pauses with punctuation.
  Deleting "well" from "We could, well, meet later" teaches
  `AdaptiveFillerFilter` to cut it only between pauses. "It works well"
  and the entire sentence "Well." both stay intact. A word deleted inside a sentence is cut
  everywhere, and a word learned between pauses can later be widened the same
  way. The question says which. The manual Filler list keeps cutting everywhere.
- **The question.** One per take, one line beside the light: what to do, the
  word or both words, and Option-Y or Option-N, the same keycaps as an Agent
  request. The surface and the 52 pt height are those of the meeting question.
  Option-N is remembered for good; silence for 8 s starts the count again; a
  Yes shows Undo for 3 s. Bare Y and N always reach the text field. A question
  that meets a busy Edge waits up to 2 minutes and is then dropped, so no
  waiting list keeps the words on disk.
- **An offer, not a request.** The chip does not give the light its waiting
  state and does not close the tools, unlike an Agent, meeting or Type Helper
  question: nothing stops while it is unanswered. It keeps a dimmed light awake
  and yields to a take, an Agent run and every request that does wait.
- **Edge only.** The first version sat under the notch island in the Switch
  card's look. It was finished and tested there, then moved the same day,
  because the notch is being abandoned.
- **On by default,** as the user decided for Drop learning in November; the
  switch and the Replace rules are on the Drop screen in Settings.
- **No word lists.** From the first take the user edits, the ledger counts how
  often each one- or two-word phrase was left alone. A word they normally keep
  ("not", "nicht", "the") is known before its first cut, so meaning is protected
  in any language. Takes without an edit say nothing about fillers: they may
  not have been read.
- **Skip** repeated-word cuts, changes to pure numbers and version changes.
- **Match corrections between unchanged words.** Compare only the verified
  pasted span. Its two ends can also bound changes. An expansion at the end
  stays together, so a single word can become a two-word name. Consider
  separate edits independently only when the best alignments agree on all
  unchanged words. Repeated anchors that admit different placements, words
  moved elsewhere, and short rewrites with multiple changed spans are
  ambiguous. Check ambiguity only on the final text, since an unfinished
  edit can still become clear. A large cut (over six words) or a cut alongside
  a separate insertion gives no Filler evidence.
- **Separate the counters.** For a single word corrected to another word,
  compare the verified paste with the text submitted in that field. Keep
  unchanged words and abbreviations out of the pair. A recurring change
  to an unfamiliar spelling can be intentional, even if the two words
  sound different. Spelling checks, prefixes, endings and the transcript
  before Smart cannot disqualify this pair. A recognizer may miss the same
  term differently every time. Vocab counts the submitted spelling once
  per submission across all such edits. It ignores case and preserves
  accents, matching the vocabulary store. Replace needs the same source
  as well because its rule will rewrite that source. Unchanged occurrences
  do not affect either count. Reversing an applied replacement still
  contributes to removal of that rule. Earlier Vocab counters store only
  pair digests, so counting by term starts fresh without changing saved
  lists, declined offers or Replace evidence.
- **Longer changes.** Require a sound match for a multi-word correction.
  When several words changed together, keep only the uniquely closest
  matching part and ignore the remainder. Skip ambiguous rewrites.
- **Storage:** salted hashes with day numbers and counts in local defaults,
  outside backup and sync. New against Drop learning: hashes of the phrases
  kept in edited takes, up to 10,000 per 15-day period. New key
  `sidekey.adaptiveDictation.ledger.v1`. Ignore earlier Adaptive Dictation
  counts because they may include drafts. Keep explicit declines and accepted
  rules. The separate Drop learning ledger remains unused.

## What we tested

Tests cover distinct recognition errors corrected to the same word, two
corrections within a single message, and independent counts for Replace
after acceptance. The figures below describe earlier versions of the rules.

A local replay of 343 recorded submissions included 65 edits. Five instances
of the same one-word change resulted in a Vocab offer after two and a Replace
offer after three more, with simulated approval of the Vocab offer. The
recordings only supply the two texts. Replay cannot verify live editor events.

The local evaluation used a read-only sample of dictation history.
Only aggregate results are included here.

- History did not record edits after pasting, so this experiment used Smart
  corrections as a proxy. The first version applied every approved deletion
  everywhere. Five suggestions broke the surrounding sentences.
- With the pause rule none of those five is offered: 11 Vocab, 4 Replace and 43
  Filler suggestions over 147 days, a median of 2 a week, at most 7. Smart cuts
  more than a person would, so this is an upper estimate.
- Of 60 random cuts, judged by the agent, 3 broke the sentence and 7 changed
  its meaning.
- 1,284 random edits of meaning on the real text: 0.7 unwanted Filler
  suggestions over the whole history, none of them a function word.
- Asking for 3 or 4 cuts instead of 2 offered nearly the same words.

On synthetic data, with the real system dictionary:

| | Old rules | New rules |
|---|---|---|
| Vocab, Replace and must-stay-silent cases | 38 of 67 | 66 of 67 |

The simulation and the nine filler cases were written without punctuation, so they no
longer say anything about fillers; the history above replaces them.

The history run above used 5 cuts for a word inside a sentence; the rule is
now 2 for every word. An earlier run with 2 cuts everywhere gave 4.7 unwanted
suggestions over the 147 days, about one a month, each only a question.

The existing Filler step also left a comma before a full stop in some sentences. A regression test covers this fix.

On Edge the first test run showed the panel 1 pt high: its host leaves the
window's size alone and so reports none. The chip is now measured by a host of
its own, and the test checks the panel's size on all four sides. A second fix:
an Agent request takes Option-Y and Option-N the moment it appears, so the
chip frees them in the same step; macOS gives a key to one owner.

Known misses: languages written without spaces (Chinese, Japanese, Thai) are read as one
long word, so only whole short takes can teach there.

## Open

- Word segmentation for languages without spaces.
- An add-by-hand editor for Replace rules; Settings only lists and removes them.
