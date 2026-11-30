---
id: history-preview-solid-plate-2026-11-30
type: decision
title: The History preview is a solid dark plate, not adaptive glass
summary: The History hover preview left of the drawer draws an opaque dark plate with a hairline rim on every macOS version, like the To-do and Calendar previews; the drawer's macOS 26+ Regular glass turned the small card light over a bright window and hid its white text.
status: confirmed
tags: [history, island, hover, glass, preview]
canonical_for: [history-preview-surface]
verified_at: 2026-11-30
sources:
  - type: user-confirmed
    reference: On 2026-11-30 the owner sent a screenshot (relayed by the orchestrating session) of the History preview for a Clipboard text row drawn as a pale, almost white plate with white text over a white web page, next to a dark drawer, and said it happens only sometimes.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/History/HistoryHoverPreview.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandHoverGlass.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Planner/TodoHoverPreview.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/SidekeyTests/History/HistoryPreviewSurfaceTests.swift
    confirmed_at: 2026-11-30
  - type: url
    reference: https://developer.apple.com/videos/play/wwdc2025/219/
    confirmed_at: 2026-11-30
related: [2026-11-21-history-backdrop-always.md, 2026-10-17-native-hover-glass.md]
---

# The History preview is a solid dark plate

## Context

Hovering a History row whose content does not fit shows a preview bubble to
the left of the drawer, in the island window's reserved left zone. That zone
lies over whatever app window is under it. Since the
[History backdrop decision](2026-11-21-history-backdrop-always.md) the bubble
used `islandHoverGlassSurface`, the drawer's backdrop: on macOS 26 and later
that is SwiftUI `glassEffect(.regular)`.

The owner reported the bubble as an almost white plate with white text over a
white web page, while the drawer beside it stayed dark, and only sometimes.

## Cause

Regular Liquid Glass adapts to the content behind it, whatever appearance the
window pins. Apple describes the rule in
[Meet Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/219/):
small glass elements flip between a light and a dark look with their
background, while large ones adapt without flipping. The
[native hover glass decision](2026-10-17-native-hover-glass.md) chose Regular
for exactly that adaptive contrast.

That explains every part of the report:

- the bubble (280 pt wide, often a few lines high) is a small element and
  flips to the light look over a bright window; the drawer is large and does
  not;
- its text is a fixed white (`white.opacity(0.88)`), so on the light look it
  disappears;
- it happens only when a bright window is under the left zone, hence
  "sometimes". Over a dark window or wallpaper the same bubble is dark.

The island window is pinned to dark Aqua; that pin does not stop the flip.
Nothing else in the path depends on state: no setting, permission or macOS
appearance changes the bubble's surface (Reduce transparency already gave it
an opaque card).

The flip itself was not reproduced on screen: offscreen capture draws no
glass at all, and feature sessions do not run their own app. The cause is
named from the code path, the screenshot and Apple's description.

## Decision

- The History preview draws `HoverPreviewPlate`: an opaque `white: 0.14` fill
  with a 0.5 pt white 16% rim, corner radius 11, on every macOS version and
  with any accessibility setting. It no longer uses
  `islandHoverGlassSurface`, a material or glass.
- These are the values the To-do and Calendar previews already draw in the
  same zone for the same reason, so the three previews look alike.
- The drawer, the music strip and the rest of History keep their backdrops.

This replaces one point of the
[History backdrop decision](2026-11-21-history-backdrop-always.md) ("the
History preview bubble uses the same surface on every system"); the rest of
that decision stands.

## Why

A preview exists to be read, and it is the one History surface that always
lies over foreign content. Text contrast there must not depend on what is
behind it. An opaque plate is the only surface whose result is the same over
any window and can be checked without a screen: white at 88% on the plate has
a contrast ratio above 12:1, the dimmest text (white at 50%) above 4.5:1.

## What we checked

- `HistoryPreviewSurfaceTests.test_every_preview_is_the_same_dark_plate_over_any_window`
  renders the bubble offscreen for Clipboard text, image (with and without
  its bytes), files, Drop and Agent entries, over white and over black, in
  light and dark window appearance, and reads the plate's colour: the same
  dark value in all 24 cases. Before the change the test failed: the bubble
  had no fill of its own and the white page showed through.
  `WHYTAP_HISTORY_PREVIEW_RENDER_DIR` saves the images.
- The plate is fully opaque and the text contrast holds (same file).
- Not checked here: the look next to the live drawer on macOS 26+ and on
  macOS 14/15. The owner checks it in the installed app.

## Rejected

- Keeping Regular glass with a dark tint or a dark layer over it: the glass
  under the layer still flips, so the plate's brightness would keep changing
  with the window behind it, and none of it can be rendered offscreen.
- Clear glass with a dimming layer: Clear does not flip, but it was dropped
  on 2026-10-17 for losing contrast over white, and it cannot be checked
  offscreen either.
- The macOS 14/15 material with its 80% dark layer on every system: readable,
  but a third look next to the To-do and Calendar plates.
- Switching the text to dark when the glass turns light: the app cannot read
  which look the system picked.

2026-11-30 · PR: see the branch `claude/history-preview-washed-out-fa0af8`.
