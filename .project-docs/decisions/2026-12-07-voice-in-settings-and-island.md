---
id: voice-in-settings-and-island-2026-12-07
type: decision
title: Voice lives in Settings and in the island; the meeting suggestion and the Voice window no longer offer it
summary: Voice translation's settings are a Features screen (Translate my voice, language, voice, own-voice level, Whytap Microphone, Test with its text). The island's Voice tool turns translation on and off; while it is on, the island's right side shows the language over bars in Voice's gradient, and during Meeting Notes the recording's own waveform takes that gradient. The meeting suggestion is back to Take notes / Skip, and the Voice window, its Translate palette entry and the pill under the island are gone.
status: proposed
tags: [voice, translation, island, settings, ux]
canonical_for: [voice-settings-screen, voice-island-indicator, voice-hover-tool]
verified_at: 2026-12-07
sources:
  - type: user-confirmed
    reference: The maintainer's review on 2026-12-07 asked to take Translate out of the meeting detector (too niche; perhaps a toggle in the hover), to move the Voice window's settings into Settings, to show an indicator in the island's right side while translation is on, with its own look alone and the existing speech indicator filled with a gradient during Meeting Notes. The contributor chose the hover tool as the switch, that it lasts until the call ends, and that text shows only in Test.
    confirmed_at: 2026-12-07
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/VoiceTranslationSettings.swift
    confirmed_at: 2026-12-07
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandVoiceTranslationSlot.swift
    confirmed_at: 2026-12-07
  - type: repository
    reference: Tests/SidekeyTests/VoiceTranslation/VoiceCallCoordinatorTests.swift
    confirmed_at: 2026-12-07
related: [2026-12-04-voice-always-on-microphone.md, 2026-12-07-voice-test-mode.md, 2026-11-24-settings-around-features.md]
---

## Context

Voice had three surfaces of its own: a floating Voice window (from the
Translate palette's context menu), a pill under the island during calls, and
a Translate button in the meeting suggestion. The maintainer found the window
too complex and the suggestion the wrong place for a niche feature, and asked
for Settings plus an island indicator that works with Meeting Notes.

## Decision

- **Settings.** `AppFeature.voiceTranslation` ("Voice translation", island
  tool Voice) has its own screen, `VoiceFeatureSettings`: Translate my
  voice, the language the call hears, the translator's voice, the user's
  own level, Whytap Microphone (Install/Update/Remove) and Test. Test's text
  is the only text Voice shows; a call's text is never shown. Its clip is not
  made yet, so the screen shows the caption in its place.
- **Switch.** `HoverTool.voiceTranslation` ("Voice", an action tile, status
  "On · EN", "Off" or "Stopped", tinted with Voice's color while on) and the
  screen's switch call `VoiceTranslationHub.setTranslating`. Turning it on
  first checks, off the main thread, for a Google key and Whytap Microphone;
  if one is missing, translation stays off, and the tile opens Voice's
  screen, which says what is missing. A `whytap://` link to the tool only
  shows its Toolbox pane.
- **Until the call ends.** On, it translates the call that reads Whytap
  Microphone or waits for the next one, and turns itself off when that call
  ends ([always-on microphone](2026-12-04-voice-always-on-microphone.md)).
- **Island.** `VoiceIslandIndicator` (waiting for a call, connecting,
  released, listening, translating, failed) and the microphone's levels go
  through `AppState`. Alone, `IslandVoiceTranslationSlotView` draws the
  language code over the meeting recording's twelve bars in Voice's
  gradient: dim while waiting, breathing while the connection rests, a sweep
  while it connects, the user's levels while listening, a flowing wave while
  the call hears the translation (the user's cue to wait), red on failure.
  A call that reads Whytap Microphone while Whytap may not use the
  microphone hears silence: the indicator shows that in red even with
  translation off (the removed pill used to), and Voice's screen offers
  Allow the microphone.
  It sits below the agent flow and the meeting layers in the right band and
  lets hover through. While it shows, the island does not hide itself when
  idle (blocker B16), as during a meeting recording. During a meeting recording the recording's own
  waveform takes the gradient, flowing while the translation plays. Reduce
  Motion stops the movement.
- **Removed.** The meeting suggestion's Translate (back to Take notes /
  Skip), the Voice window and its palette menu item, and the pill.

## Rejected

- **A toggle inside the meeting suggestion's hover.** The suggestion is
  shown for a few seconds at the start of a meeting; translation is wanted
  in calls Meeting Notes may not even detect.
- **Keeping the pill.** A second surface beside the island, which the
  maintainer asked to replace with the island's own indicator.
- **Showing the call's text in the island.** More surface for little use;
  Test shows the text when the user wants to check it.
