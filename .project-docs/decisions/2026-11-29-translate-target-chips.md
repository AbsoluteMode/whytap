---
id: translate-target-chips-2026-11-29
type: decision
title: Translate shows target-language chips and a loading fill
summary: The idle Translate palette shows a hint in the input and, in place of the "Translation" placeholder, chips for the target language (the user's languages with a remove cross, "+" to add). The automatic RU/EN direction is removed; the last choice is remembered. The source language is never chosen; text already in the chosen target goes to the previous choice. While a request runs the chips give way to a fill that crosses the result band and returns.
status: confirmed
tags: [translation, design, languages]
canonical_for: [translate-target-chips]
verified_at: 2026-11-29
sources:
  - type: user-confirmed
    reference: On 2026-11-29 the user asked to choose the target language in the Translate palette while the app itself recognises the language typed, and described the layout (hint above; chips, a plus and a cross below instead of "Translation"; chips leave on submit).
    confirmed_at: 2026-11-29
  - type: user-confirmed
    reference: The same day the user said the indicator must read as loading, not progress, because nothing guarantees the answer arrives when a bar ends, and asked for a fill of the lower part going there and back.
    confirmed_at: 2026-11-29
  - type: user-confirmed
    reference: The same day the user asked to remove Auto (the app cannot know where the user wants to translate), to remember the last choice instead, and to switch to the choice before it when the text entered is already in the chosen language.
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/Translation/TranslationView.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Sources/Sidekey/Translation/TranslationService.swift
    confirmed_at: 2026-11-29
  - type: repository
    reference: Tests/SidekeyTests/Translation/TranslationTests.swift
    confirmed_at: 2026-11-29
related: [2026-10-20-translation-tools.md, 2026-11-24-click-to-copy-translation.md]
---

# Translate: target chips and a loading fill

## Context

The user sometimes translates English text and wants to say only where to
translate to. The palette already could: "Translate to" in its context menu
set an explicit target, and the prompt never names a source language. But the
choice was hidden behind a right click, and the default "Auto" was a fixed
Russian/English pair chosen by whether the text had Cyrillic letters.

## Decision

- The empty input shows the hint "Type your text here".
- The idle result row shows chips instead of the word "Translation": the
  user's languages in the order they were added, and "+". The chosen chip is
  white. A chip has a cross, except the last one left; removing the chosen
  language chooses the first that remains. "+" lists the languages that have
  no chip yet.
- Auto is removed. A target is always chosen, and the last choice is restored
  on the next launch. A first launch, or a stored "auto" of an older build,
  starts with English and the Mac's own language, English chosen.
- Text already in the chosen language is translated into the previous choice,
  and that chip is lit as soon as the text is pasted or typed, while the chips
  are still in view (the user expected to see the chip move). The check runs
  on every change of the text and on Return, whatever chip was clicked: on
  build 1813 a click on the text's own language switched the swap off until
  the input was emptied, and the owner's next paste did not move the chip.
- The swap is computed from the text and never saved. The saved choice and
  previous choice change only by the user's click. The batch review of
  2026-11-29 found that the first version rewrote the choice on every
  keystroke: "Hello" followed by a German sentence ended in another target
  than the same text pasted at once, and the wrong step was saved.
- The language is named only from plain words (links, addresses and code are
  skipped), at least three words and twelve letters. With two chips this gives the old
  back-and-forth for any pair. The language of the text is named on the Mac
  (`NLLanguageRecognizer`), with no request; a guess under 0.6 confidence is
  ignored and the chosen target is used.
- "+" is a circle of the chips' height that lights up under the pointer, and
  opens a native menu at the pointer. It is a plain button: a SwiftUI `Menu`
  with the borderless style drew only its glyph, so build 1821 showed a small
  oval the owner asked to replace. The menu opens under the button itself
  (an AppKit anchor view behind it), so the keyboard and VoiceOver get it at
  the button; the review of this change found that a menu placed at the
  pointer opens elsewhere for them.
- In the Toolbox pane, which follows the system appearance, chip and fill
  tints come from the text color, so they show in the light theme too.
- Saved: the chips (`sidekey.translation.textLanguages`), the choice
  (`textTarget`) and the previous choice (`textPreviousTarget`); all three are
  in the settings backup. A target chosen by an older build, or in the context
  menu, gets a chip.
- While a request runs, the chips leave and a light fill crosses the result
  band and returns until the answer or an error arrives. Reduce Motion shows
  "Translating…".

## Why

- The source needs no control: the request is "translate into X", and the
  model reads any input language. Only the target was missing from view.
- The app cannot guess where the user wants to translate, so Auto goes; what
  it can know is the user's last choice, and that the text is already in it.
  Then the only sensible target is the one chosen before.
- Recognition on the Mac is instant, costs nothing, sends nothing, and lets
  the chip change before the request; asking the model to decide would hide
  which language the answer is in.
- Chips in the idle result row cost no height and keep the two-band palette of
  2026-10-26; the row is empty exactly when a target is being chosen.
- A determinate bar would promise an end time the provider does not give; a
  fill that goes there and back says only "working".

## What was checked

- Model and storage tests: choosing, adding, removing down to one chip,
  restart, stored state of an older build ("auto", a single language) and
  broken values, the target sent for inputs in three languages, the swap to
  the previous choice and back, no swap for one chip, another language or an
  unsure guess, the settings backup keys.
- Offscreen renders of the floating palette (560×140, 360×120) and the Toolbox
  pane with chips.
- The owner used builds 1812 to 1816 and accepted the chips and the swap.
- Not checked in a running app by this session: the first click on a chip
  while the palette is not the key window, the Toolbox pane in the light
  theme, and the fill's look in motion.

## Rejected

- Keeping Auto as a chip: it was a guess about the target from the script of
  the text, and only for Russian and English.
- A target chip inside the input row: the user chose chips in the lower band.
- A language prefix typed in the text ("to Spanish: ..."): the model may
  translate the prefix, and the format has to be remembered.
- Letting the model swap the target ("if already in X, translate into Y"): the
  palette would not know which chip to show.
- A progress bar: it implies a known duration.

2026-11-29, branch `claude/whytap-translator-auto-detect-eb1b6a`.
