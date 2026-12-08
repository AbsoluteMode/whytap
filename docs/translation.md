# Translation and system-audio subtitles

**Settings → Features → Translate & Subtitles** shows both tools on one screen:
their shortcuts, what each needs, and buttons that open them.

Open **Translate** or **Subtitles** from the island's tool search. Add either
button in **Settings → Toolbox** if you want it pinned. Each tool can have its
own shortcut in **Settings → Hotkeys**; no existing shortcut or layout changes.
Pressing the same shortcut again closes its window.
In Toolbox, select either tile to use it directly in the right pane. The floating
window and Toolbox share translation content and language preferences. Leaving
the mini app or closing Settings cancels its work unless the floating translator
is also visible. Selecting the tile alone never starts capture or a request.

From the island, both tools open the same floating, resizable window, including over full-screen
apps. Escape closes it and cancels translation/capture. The borderless text
palette has no title bar or input hint. Its full-width input band is slightly
lighter than the result below. Every open returns the caret to the input. Click outside it to close and cancel
translation; the click still reaches the app you chose. Its context menu stays
usable. Subtitles stay open when you interact with the video or another app.
Drag the palette background to move it.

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

The quick palette has two rows: input and translation, like the standalone
Realtime Translator. Type or paste text and press **Return** (or **Command
Return**). There is no separate Translate button. The second row shows the
result, translating status or an actionable error; configuration errors open
**Keys & models** when clicked. Escape closes the palette and cancels its work.
Long input scrolls horizontally; long output wraps and scrolls in the second row.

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

Choose the spoken language (or Auto-detect), a target, then **Start subtitles**.
Play a video or join a call. A compact dark box floats at the bottom of the
screen over other apps and full-screen content. Each phrase is a pair: the
original on the left and its translation on the right, newest at the bottom.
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
before the speech provider receives its end-of-input signal. **Cancel**, closing the window or
Mac sleep cancels immediately. Switching to Text leaves subtitles running;
the Subtitles tool or the palette’s context menu reopens them. Updates defer app-initiated
restart while this window is open or a translation session is active, preserving
unsent text as well. Close the window before choosing Restart.

At most nine phrases wait for translation and forty recent pairs remain in
memory. Audio also crosses a bounded queue. If the connection or model cannot
keep up, capture stops with an actionable error instead of accumulating delay
or silently dropping speech. Start again when the connection is stable.
Starting a new subtitle session clears the previous lines.

## Voice

Voice translation speaks your own words into a call in another language. Its
settings are in **Settings -> Features -> Voice translation**; in the island
it is the **Voice** tool (add it to Hover in Toolbox).

1. Add a Google key in **Keys & models** (Google AI Studio).
2. **Install Whytap Microphone** once, on Voice's screen. macOS asks for an
   administrator password, and all sound pauses for a moment while Core Audio
   reloads. If the device does not appear, restart the Mac.
3. In Zoom, Meet, Teams or Telegram choose **Whytap Microphone** as the
   microphone once and keep it: without translation it carries your own
   voice unchanged, as long as Whytap is running.
4. Pick the language the call hears and the voice that speaks it (**Male**
   by default, **Female**, or **Like mine**, a copy of your own voice that
   starts a little later).
5. During a call, click **Voice** in the island, or turn on **Translate my
   voice** on Voice's screen. Turned on before a call, it waits for the call.
   It turns itself off when the call ends.

While Voice is on, the island's right side shows the language and bars in
Voice's colors: they follow your voice while you speak, run as a wave while
the call hears the translation, breathe while Voice rests during silence, and
turn red if it stopped or if Whytap may not use your microphone, so the call
hears silence (Voice's screen says why and how to fix it). During Meeting Notes the
recording's own bars take Voice's colors instead.

To hear yourself the way the call will, press **Test** on Voice's screen (no
Whytap Microphone needed). The same translation plays in your own headphones,
with your voice underneath at the level you set, and its text shows there;
nothing goes to a call. Use headphones: from speakers the sound reaches the
microphone again. A test is a real Gemini session and costs the same.

The people in the call hear the translation at normal volume and your own
voice quietly underneath; **Your own voice in the call** sets how quietly
(Off to 0 dB, −24 dB by default). The translation starts while you are still
talking. After your last sentence it starts about 1.5–2 seconds after you
stop and then takes as long as the sentence itself: wait until the island's
wave stops before you go on or expect an answer. Wear headphones, so the
call's audio does not reach your microphone.

Voice sends your microphone to Google's Gemini 4 Live Translate with your
key, and only while you speak: the connection opens when you start talking
and closes after 30 seconds of silence, so you pay for the time you talk
(about $2.2 per hour of open connection), not for the whole call. The first
sentence after a long pause starts one to two seconds later while the
connection opens; nothing you said is lost. Whether you speak is decided on this Mac
(a small speech detector, downloaded once). No audio or text is saved; Keys
& models -> Costs shows each connection's estimate under Translation. A
reconnect every few minutes is normal: your own voice plays at full level for
about a second meanwhile. Plugging in or removing a headset is fine: Voice
switches to the new default microphone in under a second. If Whytap
Microphone itself is the default input, Voice uses the built-in microphone.
To remove Whytap Microphone, use **Remove…** on Voice's screen.

## Verification

Automated checks use fake speech, fake system audio and fake translation; they
never use personal audio, clipboard content, keys or paid requests. Offscreen
renders cover normal and narrow windows, empty/result/setup states. Live
permission prompting, full-screen focus, actual translation quality and latency
must be checked in the shared installed app after integration.
