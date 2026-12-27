# Translation and system-audio subtitles

**Settings → Features → Translate & Subtitles** shows both tools on one screen:
their shortcuts, what each needs, and buttons that open them.

Open **Translate** or **Subtitles** from the island's tool search. Add either
button in **Settings → Toolbox** if you want it pinned. Each tool can have its
own shortcut in **Settings → Hotkeys**; no existing shortcut or layout changes.
Pressing the same shortcut again closes its window.
In Toolbox, select either tile to use it directly in the right pane. Each tool shares
its content and language preferences with its floating window. Leaving the
mini app or closing Settings cancels its work unless its own window is open.
Selecting the tile alone never starts capture or a request.

From the island, Translate and Subtitles open in separate, resizable
floating windows, even over full-screen apps. You can open either tool from the other window’s
context menu. Opening or closing Translate leaves live subtitles on screen.
Closing Subtitles with **×** leaves your text translation alone.

In **Notch**, Translate opens in the centre and Subtitles near the bottom.
In **Edge**, new windows open by the ring. Choose a language from the buttons
just below the input. Press **Return** to see the translation in a separate
rounded row below the original. Click that row to copy the translation.
The compact Subtitles window expands when you press **Start**.
Whytap remembers where you moved
Subtitles and fits the second window alongside the first when space allows.
Other active Edge tools take priority on the ring. When both translation
windows are open, the ring shows Translate. Click it to close Translate.
When the ring shows Subtitles, clicking it closes Subtitles.

Translate puts the caret in the lighter input row. Drag the palette background
to move it. Clicking another app closes Translate and cancels its request.
The click reaches that app. You can use the subtitle controls and the Edge
fan without dismissing Translate. Subtitles stay open while you use other apps.

## Setup

In **Settings → Keys & models**, choose (both lists are also on
**Settings → Features → Translate & Subtitles**, under **What it needs**):

- **Translation**: a language model from OpenRouter, OpenAI, Anthropic or your
  own OpenAI-compatible server, for typed text.
- **Subtitles**: **Soniox · stt-rt-v6** with your Soniox key (the one Drop
  uses) or **OpenAI · gpt-realtime-translate** with your OpenAI key. With
  both keys OpenAI runs until you choose; a model whose key is missing cannot
  be picked, and Whytap never switches the model on its own. Both hear and
  translate in one step. Soniox gives each
  phrase's translation about a second after it ends and shows the original
  as it is heard, about a second behind, for about $0.12 per hour of audio; OpenAI runs 3–4 seconds behind, for about $3.06 per hour. Without either key the row looks like any other row that
  cannot run yet, its menu offers **Add a Soniox key…**, and **Start** says
  "Subtitles need a Soniox or OpenAI key" with a button to **API & Models**. Subtitles models chosen in earlier versions (Speech and LLM) are no
  longer used.

  This Subtitles setup comes with the next version after 2.2.26. In 2.2.26
  Subtitles have two rows of their own: a speech model (a provider or On this
  Mac) for the system audio and a language model that translates finished
  phrases.
- A Subtitles session ends by itself after one hour, exactly as if you had
  pressed **Stop**: nothing is shown and **Start** begins a new hour. This
  keeps a forgotten session from spending your provider credit.

Keys stay in Whytap's existing Keychain store. New routes start **Not set**.
The app never borrows another feature's model or chooses a replacement
provider after a failure.

## Text

Select text in another app and press your **Translate** shortcut. The
selection replaces the draft, ready to edit or continue with Drop. Press
**Return** to translate. Your draft stays as it was when you open Translate
by clicking or when no selection is available through Accessibility.
Whytap leaves your clipboard untouched.

The quick palette has two rows: input and translation, like the standalone
Realtime Translator. When you open or reopen Translate, the cursor is already
in the input. Type or paste text and press **Return** (or **Command
Return**). There is no separate Translate button. The second row shows the
result, translating status or an actionable error; configuration errors open
**Keys & models** when clicked. Escape closes the palette and cancels its work.
The floating palette grows as you type or paste, up to about ten visible
lines of input when the screen allows. It shrinks as you delete. Longer text
scrolls inside the input. A long translation expands the second row and
scrolls separately, so you can keep your place in the original.

With Switch enabled, pressing Space can correct the keyboard layout of
the word you just typed in either the floating or embedded text field.
Press Backspace immediately to undo the correction.

You can also dictate into the input with Drop. The text is inserted at the
cursor (replacing a selection) without passing through the clipboard. If the
palette closes before the text arrives, Drop saves it in **History → Drop**
and shows a notice.

Under the input, before you translate, are the target languages and **+**
(at first English and your Mac's language). Click a language to translate into
it (the chosen one is white); Whytap remembers the last one you chose. You
never choose the language you type in, the model recognises it. **+** adds a
language from the list (chips and the list name languages in English), the small cross on a language removes it (one always
stays). If the text you paste or type is already in the chosen language, Whytap
lights the language you chose before and translates into it; your own choice
stays saved and returns when you clear the input: with English and
Русский, English text goes to Russian and Russian text to English. The
language of the text is recognised on your Mac; a text under three words, a link or code
keeps the chosen language. While the translation loads, a light fill moves across the lower half
and back. Click anywhere in the translation block to copy all of it: the block
lightens under the pointer, and **Copied ✓** shows for a second at its corner. Dragging over it still selects a part to
copy with ⌘C, and a double click selects a word. With keyboard navigation
enabled, Tab can focus the result and Return copies it. Right-click the palette for
**Translate to** (the same choice as the chips), **Copy translation**,
**Clear** or **Cancel translation**. The floating palette also offers **Subtitles**;
in Toolbox select its separate tile. Explicit language choices
are retained, including existing saved choices. Only language choices are saved, never submitted text or
subtitle content; the clipboard is accessed only by a click on the
translation or an explicit Copy action.

Editing the input or changing the target cancels the old request and clears
its result. Late responses cannot replace a newer translation. Inputs are
limited to 12,000 characters per request. A request has a 30-second resource
budget; failures retain the input for another attempt.

## Subtitles

Choose the spoken language (or Auto-detect) and a target. Capture begins
only when you press **Start**. Play a video or join a call. A compact dark
box floats over other apps and full-screen content. Each phrase appears
with the original on the left and its translation on the right, newest at the bottom.
While it listens the box keeps one size, also before any audio or words
arrive; **Stop** turns it into the stopped box at once. It blurs the video
under it. In a narrower window it narrows with it. Text already shown stays where it
is: the sentence still being heard is the last row, its original appearing
as far as its translation has reached and the translation so far dimmed, and turns white in place when it is finished, keeping every word
it showed; older lines move up and leave at the top one line at a time. A very
long original without a pause shows its newest lines beside the translation.
Hover the box to
reach the languages, **Stop** and **×**; they cover the top of the caption
without moving it and stay a second after the pointer leaves.
In the Toolbox pane the original sits above its translation. **Copy
translation** in the box's context menu copies the completed translations.

Only system audio is captured. The microphone is not opened, no recording is
saved, and no meeting note is created. Starting may request macOS **System
Audio Recording** permission. If the Mac is playing audio but no signal arrives,
check that permission in **System Settings → Privacy & Security**. Silence and
a denied grant cannot be reliably distinguished by the capture API.

There is no separate speech model or LLM request: one Soniox (or OpenAI) session receives the system audio and
returns the translation together with the transcript of what it heard. Each
translated sentence becomes a pair with the sentence of the original it
translates, also when the model translates two short sentences as one; the sentence still being heard shows its original and the
translation so far, dimmed. A refused key, an empty provider balance, a busy
service, a target language the provider does not offer or a
lost connection stops subtitles with a message saying which; finished pairs
stay. It uses only the key saved in Whytap, not the standalone app's files.

**Stop** shows the stopped box at once, with **Start** in place of Stop. In
the background it drains queued audio, waits up to ten seconds for speech
finals and completes queued translations; the last row settles where it is.
**Start** during that time drops the unfinished tail. Audio already captured at Stop is sent
before the speech provider receives its end-of-input signal. **Cancel**, closing
Subtitles or putting the Mac to sleep ends capture immediately. Whytap defers
an update restart while either window is open or either tool is working.
Close both windows before choosing Restart.

At most nine phrases wait for translation and forty recent pairs remain in
memory. Audio also crosses a bounded queue. If the connection or model cannot
keep up, capture stops with an actionable error instead of accumulating delay
or silently dropping speech. Start again when the connection is stable.
Starting a new subtitle session clears the previous lines.

## Verification

Automated checks use fake speech, fake system audio and fake translation; they
never use personal audio, clipboard content, keys or paid requests. Offscreen
renders cover normal and narrow windows, empty/result/setup states. Live
permission prompting, full-screen focus, actual translation quality and latency
must be checked in the shared installed app after integration.
