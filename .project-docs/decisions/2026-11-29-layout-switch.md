---
id: layout-switch-2026-11-29
type: decision
title: Switch retypes a word typed in the wrong keyboard layout, with a frequency core and no neural model
summary: Switch (Settings -> Features, off by default, English and Russian) follows the keys of the word being typed, compares both layouts' readings with bundled word-frequency and character 4-gram tables at each space, retypes the word and switches the layout. Backspace within 3 s or Option-Z takes it back. It is the one place Whytap reads what is typed, so nothing typed is stored and it stays out of terminals, editors and password managers. This is the owner's trial build; the open choices are listed.
status: confirmed
tags: [switch, keyboard, layout, event-tap, privacy, features]
canonical_for: [layout-switch]
verified_at: 2026-11-29
sources:
  - type: user-confirmed
    reference: On 2026-11-28 and 2026-11-29 the owner asked for a layout switcher smarter than Punto and Caramba (the keys of "next gen" and of "llm" typed in the Russian layout must become those words), built first as a tool outside the app and measured on corpora, core in Swift, pairs "a language and English"; he accepted frequency tables counted from subtitles and Reddit (to be removed if anyone objects). On 2026-11-29 he asked to put it into his current Whytap build to try the scenarios himself and to design its place in Settings.
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/Switch/Core/LayoutSwitcher.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: tools/layout-switcher/README.md
    confirmed_at: 2026-11-29
related: []
---

# Switch: the smart layout switcher

## Context

The owner types Russian and English and wanted wrong-layout words fixed
better than Punto Switcher and Caramba do: with context, so short words and
abbreviations work (the keys of "next gen" or "llm" typed in the Russian
layout), and without
breaking correct text.

## Decision

### Whytap editors (2026-12-16)

Agent Text and Google use the same nonactivating key panel. Checking the
frontmost app alone misses it. Pausing for every key window disabled both.
The global tap now leaves a Whytap key window to its own editors. A field
opts in explicitly because some credentials use ordinary-looking text fields.
AppKit can reuse one editor for multiple controls, so the control, caret and
expected text must still match. A single native insertion keeps the edit
with that control, including when a binding moves focus.

### Shared decision engine and external apps

- **Core** (`Sources/Sidekey/Switch/Core`, no AppKit): at each space the
  pressed keys are rendered in both layouts and scored by a word-frequency
  list (top 100,000) plus a character 4-gram model per language. Rules: a
  word of 4+ letters alone; a run of up to 4 leaning words together; a short
  word alone only when the other reading is far more frequent and the one on
  screen is not an established word (common Russian two-letter words on the
  keys of "of" and "in" stay, also as a pair);
  abbreviations only towards Latin; a bonus for returning to the layout the
  person just left.
- **In the app**: `SwitchKeyTap` (tail session tap, only while on) feeds
  `SwitchSession`; the replacement is typed as tagged Backspaces and Unicode
  key events and the layout is selected with TIS. No clipboard.
- **Taking it back**: Backspace right after a replacement, before any other
  key and within 4 s (10 s until [2026-12-29](../../docs/decisions/2026-12-29-switch-mixed-lines.md)),
  restores the word and the layout; the island shows the
  layout code with a Backspace mark exactly while that holds. Option-Z (the
  owner found the first choice, Option-Shift-Space, too awkward; the shortcut
  is recorded on the Switch screen) only turns by hand the last word Switch
  left alone. A word of two letters or more that was taken back stays as typed
  until the cursor moves; taken back twice, the Switch screen offers to
  leave it as typed for good.
- **Where**: Settings -> Features -> Switch, a feature with a switch, off by
  default, needing Keyboard control. English + Russian only.
- **Stays out**: password fields (Secure Input delivers no keys), terminals,
  code editors, password managers, remote desktops (`quietApps`); paused
  while Punto Switcher or Caramba runs; no replacement on Return; the first
  word after a manual layout change is replaced only on the strongest
  evidence (a known word of the other language where this one reads as
  nothing): in the owner's first try, leaving it alone kept the keys of the
  Russian "hello" as typed right after he switched to English by hand.
- **Privacy**: the one feature that reads typed keys. They live in memory
  for the last few words and are forgotten on a click, shortcut or app
  change; nothing is logged, stored or sent. `docs/privacy.md`, invariant 2
  in `docs/architecture.md` and `docs/SPEC.md` say so.

## Why

- A frequency core is small (1.7 MB for two languages), instant, explainable
  and measurable; a neural model would need weights, latency and would still
  need the same guard rules.
- Deciding at the space, not mid-word, is what lets context work and keeps
  the text from changing under the fingers.
- Backspace as undo only in a short visible window: a later Backspace must
  stay a plain delete (the council split: never / 4 s primary / alias in a
  visible window; the visible-window alias was taken).
- Unicode key events instead of paste: the clipboard and its history stay
  untouched, and the result does not depend on the layout macOS has selected
  at that instant.
- Off by default and quiet in terminals and editors: there a "word" is a
  command, an identifier or a secret.

## What was tested

- Development sets built from Wikipedia, OpenSubtitles and Tatoeba as key
  presses (clean text, whole lines in the wrong layout, mixed lines):
  Russian clean text 0.2 broken words per 10,000, wrong-layout words fixed
  99.7%, synthetic mixed lines 95.7% exact.
- An independent Reddit check: Russian clean 1.7 broken per 10,000, English
  0.3; whole wrong-layout lines 97% exact. Adding Reddit, Hacker News and
  Pikabu counts fixed the vocabulary gap ("llm" and colloquial Russian
  short words).
- 14 more languages run through the same core (Kazakh, Ukrainian,
  Belarusian, Thai, Greek 1-3 broken per 10,000; phonetic layouts such as
  Bulgarian and Serbian 13-16): not offered in the app yet.
- `SwitchSessionTests` replay the owner's scenarios against the shipped
  tables: retype, context, undo by Backspace and by the shortcut, late
  Backspace, exceptions, manual switch, pause, cursor moves.
- Not tested: the held-out test sets (never run on purpose), a Punto or
  Caramba baseline, real apps beyond the owner's trial (Electron fields,
  browsers, IME).

## Rejected

- A neural classifier: weight size and latency for no measured gain.
- Deciding on every key: text changes while typing, context unavailable.
- Paste through the clipboard: pollutes History and the clipboard.
- Backspace as undo at any time: breaks ordinary deleting.
- Plain Y/N keys on the exception question, as the Case prompt has: those
  are letters the person is typing. The owner chose the Case prompt's look
  with Option-Y and Option-N instead (2026-11-29); the question shows under
  the island after the second undo and leaves after 7 s.
- A menu bar item: Whytap has none by design.

## Found in the owner's trial

- The character carried by a key event was tried as the truth about the
  active layout and dropped the same day: the trace showed it lagging one
  switch behind, which sent the core to the wrong layout and made replacement
  look random. The layout is now read from macOS by notification and a 0.2 s
  poll.
- The owner asked for two lists he can fill by hand, Always replace and
  Never replace, each entry as typed with its counterpart shown.
- After Russian worked, the owner asked to try other languages: the pair is
  English and one more language at a time, chosen on the Switch screen. Nine
  languages whose development sets broke at most about 6 words per 10,000
  ship their tables (7.9 MB together); phonetic layouts (Bulgarian, Serbian,
  Macedonian, Georgian, Hindi) and Thai wait.
- A question that timed out is "not seen", not "no": it returns at the next
  undo, twice at most.

- One- and two-letter words typed alone were left as typed: the short-word
  bar assumed the layout on screen was the intended one. Until a word of the
  active layout has been typed (or the layout was chosen by hand), a bare short
  word now needs less evidence (`openThreshold`, `singleThreshold`), and a run
  is not held back by "established" junk tokens. Only bare letters qualify:
  hyphens and punctuation inside a token read both ways too easily. A small
  list of everyday Russian short words (`Config.kept`) keeps the old bar,
  because their keys spell far more frequent English words (the keys of "of"
  and "in"); those two English words are therefore not turned alone. Measured
  on the Russian development set: 0.2 broken words per 10,000 of clean text,
  the same as before the change.

- One bare letter is never turned alone, only next to another word that
  leans the same way (`paired`, `singleThreshold`): the owner tried it turned
  at once and found that a letter typed on purpose was changed. Cost on clean
  English forum text: 0.4 broken words per 10,000 (0.1 before short words).
- Undo goes in steps. When the last word was replaced on its own evidence and
  earlier words only came along, the first Backspace returns the words that
  came along and keeps the last one; the next Backspace returns the rest. The
  owner's case was a short English abbreviation followed by a mistyped Russian
  word: one undo used to return both.

- The owner chose Backspace as the only way to take a change back: the
  hand-flip shortcut no longer does it, and the Backspace window is 10 s.
- A comma or a full stop typed after a word stays punctuation unless the word
  needs the letter on that key; a token of punctuation only is never turned
  into a letter. The owner typed the English comma key after a mistyped
  Russian word and got the Russian letter of that key glued to it.
- The island hover has a Switch tool with both word lists; the Always field
  also takes the wanted word and stores how it comes out, because the owner
  entered a pair with two letters swapped and the rule never matched.

- A council of three models reviewed short words and undo (2026-11-29). Taken
  from it: the Backspace mark ends with the first other key or click, as the
  undo itself does (it used to stay for the whole window); one letter taken
  back is neither remembered nor counted towards the exception question,
  because the same key is a word in one phrase and a label in the next; one
  letter is turned in a pair only with a different key and only while nothing
  typed confirms the layout on screen, so the same key twice stays as typed.
  Clean text is back to 0.2 broken words per 10,000 (Russian set) and 0.1
  (English forum text). Rejected there: Backspace cycling through readings,
  Backspace turning one more word per press, not switching the layout after
  one word, and a stored per-person word count (it averages a key that is
  both a word and a label, and it would write typed words to disk).

- The second label. Typing two Latin labels with a Russian word between them
  in the English layout, the owner got a Russian letter for the second one:
  the word between was turned and took the layout along. After one Latin
  letter left as typed and one word turned into the other language, one
  letter typed next is retyped as the Latin letter of its key and the layout
  stays (`secondLabel`, `staysInLayout`); one Backspace gives the letter back.
  The council split on this; the owner chose to guess. Known limits: a first
  label that is itself taken along with the turned word, and labels separated
  by commas. Cost: mixed synthetic text 22.3 broken words per 10,000 (21.4
  before); clean text unchanged.

- Fifteen languages and a beta label. The owner asked for the remaining
  non-Latin languages the research data covers (Bulgarian, Serbian,
  Macedonian, Georgian, Hindi, Thai) and for the feature to be marked beta
  and stay off by default. Latin-script languages are left out: their
  layouts differ from the English one by a few keys or by none, so the wrong
  layout is rare and the evidence weak. All rules were tuned on Russian; on
  the development sets clean text loses 0.2 words per 10,000 in Russian, 0.7
  to 3.9 in the nine languages added first, and 1.8 to 14.5 in these six
  (Bulgarian 14.5, Hindi 12.9, Serbian 11.0), which is why the screen says
  the other languages are less exact. None of them was typed live: the
  owner's Mac has only the English and Russian layouts.

- For the release the counts line and the trace are behind a debug switch
  in the defaults, off by default; the stored copies are removed when it is
  off.

- The council review before the release (2026-11-29) and what was fixed from
  it. The Case approval tap took a letter Switch typed (key code of "A", no
  modifiers) as the person's answer and would have granted timed access to a
  secret; it now skips keys Whytap typed itself. The key tap no longer waits
  for the main thread without a limit (150 ms at most) and forgets its words
  when macOS switches it off. Switch stays out of Whytap's own fields. Its
  timers stop when it is turned off. The setting that turns it on and the
  second language are not synced between Macs. A word on the Never list
  stays with punctuation around it. Backspaces are counted in code points.
  The release build fails without the word tables. Left open: a key pressed
  while a replacement is being typed can land between its Backspaces (not
  reproduced in the owner's trial), and the key tap and the controller have
  no tests of their own.

- Hindi and Thai were taken out before the release (2026-11-30), on the
  council's advice and the owner's word: nobody typed them live, Thai has no
  spaces between words while Switch decides at a space, and a Hindi syllable
  is built from several keys. Thirteen languages are offered; the two tables
  are no longer bundled (11 MB instead of 14) and stay in the research
  tool's data.

- A three-letter word right after the layout changed (2026-11-30). The owner
  typed the keys of a common Russian three-letter word in the English layout
  and it stayed Latin until a second word came; his trace read "w3:waits
  chosen certain". The layout had just changed (macOS switches it with the
  app, and the core cannot tell that from a change by hand), and in that
  state only a word of four letters or more was turned. Now three letters are
  enough when nothing reads on screen and the other layout has a known word
  that is not an abbreviation (`minChosenLetters`). Two letters and single
  letters still wait: they are too often typed on purpose. Not measured on
  the development sets, which have no layout changes; covered by a session
  test.

- Letters on punctuation keys (2026-11-30). The owner typed two everyday
  Russian short words whose keys print a bracket or a semicolon in the
  English layout ("[p", ";t") and they stayed. Such a token was not a bare
  word for the short-word rules, and one Latin letter beside the bracket was
  scored as the frequent English one-letter word. Now a token whose only
  non-letters are "[", "]", ";" or a backtick (`rareMarks`), and whose keys
  are all letters in the other layout, is a bare word; when one letter is
  left on screen it counts as no word at all. The first version took every
  punctuation key and broke clean English with quotes and apostrophes beside
  one letter (0.5 words per 10,000 on forum text); with the narrow set clean
  text is unchanged (Russian 0.2, English forum text 0.1).

- The late layout notice (2026-11-30). The owner typed a two-word Russian
  phrase and got its first letter left Latin and the rest turned without it.
  macOS switches the layout with the app and reports it a moment late; the
  core then dropped the keys of the word being typed and read the rest as a
  whole word. Keeping the keys always was tried and broke clean Russian text
  (36 words per 10,000): a change by hand in the middle of a token, after a
  bracket or a quote, is common. So the keys are kept only while no word has
  been finished since the person arrived (`justArrived`: another app, a
  click); the research tool keeps the old behaviour and its figures are
  unchanged. Not covered: the Globe or Caps Lock key pressed inside the very
  first word after arriving (the tap does not see those keys).
- The Russian "ok" typed alone. Its keys print "jr", a token of English
  text of about the same frequency, so it stayed. `Config.favoured` lists
  such keys; they are turned alone only while nothing typed confirms the
  layout on screen, so "jr" after English words stays. One entry so far.
- Council review of the 2.2.31 batch (2026-11-30, Carbon, Fable, Astra).
  Two findings in the short-word rules, both fixed. The "one letter beside a
  bracket or semicolon is no word" rule replaced the on-screen score without
  asking whether the layout was confirmed, so "throw e; " and "float f; "
  after English words turned into Russian two-letter words; it now holds only
  while nothing typed confirms the layout (`unconfirmed`: no confirmed word,
  or the word right after a layout change). And a favoured or bracket word
  did not act right after macOS changed the layout with the app, the moment
  a lone Russian "ok" is typed: the word after a layout change needed three
  letters. Both now act there too. Clean text is unchanged (Russian 0.2,
  English forum text 0.1, Russian forum text 1.2). Left as recorded above:
  the Globe or Caps Lock key inside the very first word after arriving.

## Open after the trial

Backspace window length, the number of
undos before the question, "always replace" and per-app exceptions, per-app control in Settings, code editors on by
choice, other language pairs.

2026-11-29, branch `claude/smart-layout-switcher-b52b12`.
