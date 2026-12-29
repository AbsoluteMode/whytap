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
    reference: On 2026-12-29 the user expected a Vocab suggestion after correcting a name before an unchanged abbreviation in separate messages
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
  event arrives, so allow 120 ms for that event. If Send takes focus, check
  only the character count of the original editor. Clearing alone, leaving
  the editor, losing access, field removal, a new take or the 2-minute limit
  discards the observation. Apps that keep the text after sending may be missed.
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
  | Vocab | 2 | not counted |
  | Replace, heard is no dictionary word | 3 | 34 % of edited takes |
  | Replace, another form of an accepted rule | 1 | 34 % of edited takes |
  | Replace, ordinary word for a foreign name | 4 on 2 days | 10 % of all takes |
  | Replace, ordinary word for another | 5 on 3 days | 10 % of all takes |
  | Filler, one or two words the user deletes | 2 | 25 % of edited takes |
  | Filler, made-up closing sentence, up to 6 words | 2 | 10 % of all takes |
  | Undo of a rule, term or filler | 2 | not counted |

  The window is 30 days.
- **Vocab, then Replace.** Replace is offered only when the term is already in
  Vocab and still comes out wrong, or when Vocab cannot reach the model
  (a full list, an unsupported term, an error Smart made). On this Mac,
  Parakeet applies Vocab in its final pass for terms with at least three
  non-space characters. Recovery and Retry use the original speech route to
  judge whether an entry can help the next take.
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
- **Never offered:** Filler for a repeated word; anything from a changed number,
  a changed prefix ("enable", "disable"), a grammar ending or the user's own typo.
- **Match corrections between unchanged words.** Compare only the verified
  pasted span. Its two ends can also bound changes. An expansion at the end
  stays together, so a single word can become a two-word name. Consider
  separate edits independently only when the best alignments agree on all
  unchanged words. Repeated anchors that admit different placements, words
  moved elsewhere, and short rewrites with multiple changed spans are
  ambiguous. Check ambiguity only on the final text, since an unfinished
  edit can still become clear. A large cut (over six words) or a cut alongside
  a separate insertion gives no Filler evidence.
- **Count the pair.** Replace needs independent takes with the same normalized
  source and target. Different source spellings can still support one Vocab
  hint if they sound like the same term. An anchored single word repeatedly
  changed to a distinctive technical spelling (a Latin name across scripts,
  internal capitals, or a known Vocab term) can count even without a sound
  match. This exception requires the original speech transcript to contain the
  source and uses the exact pair. A route without Vocab support can still
  provide evidence for a later route that supports it.
- **Keep an unchanged abbreviation with a corrected name.** A repeated
  correction of a familiar word to an unfamiliar longer spelling can look
  like a typo in isolation. Include the following uppercase abbreviation
  (2–6 letters) when it is directly adjacent in speech, paste and submission.
  It can be joined to the original word in both speech and paste if the
  correction separates it with whitespace and preserves its exact capitals.
  Require close spelling in the same script. Allow two or more extra letters
  with the same sequence of at least three normalized consonants, or one
  missing initial sound with at least two consonants remaining and three
  in the full spelling. For Vocab, combine similar readings of the same full
  name across submissions. Keep each Replace pair separate.
- **Sound.** Compare spelling, consonants across scripts and spoken letters
  of abbreviations. A multi-word span can contain a deletion beside a term.
  Keep only the uniquely closest matching part and ignore the remainder.
  Up to six words may be corrected as a whole if they sound alike.
- **Storage:** salted hashes with day numbers and counts in local defaults,
  outside backup and sync. New against Drop learning: hashes of the phrases
  kept in edited takes, up to 10,000 per 15-day period. New key
  `sidekey.adaptiveDictation.ledger.v1`. Ignore earlier Adaptive Dictation
  counts because they may include drafts. Keep explicit declines and accepted
  rules. The separate Drop learning ledger remains unused.

## What we tested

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

Known misses: a name corrected only in its last letters looks like a grammar
fix. Languages written without spaces (Chinese, Japanese, Thai) are read as one
long word, so only whole short takes can teach there.

## Open

- Measure repeat corrections across independent submissions. Ordinary History
  entries alone cannot identify what the user edited after pasting.
- Word segmentation for languages without spaces.
- An add-by-hand editor for Replace rules; Settings only lists and removes them.
