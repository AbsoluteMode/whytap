---
id: settings-overview-2026-12-28
type: decision
title: Overview and per-feature access in Settings
summary: Organize preferences by task, offer repairs only for unmet requirements, and edit Edge visibility and shortcuts in place.
status: confirmed
tags: [settings, features, edge, permissions, hotkeys]
canonical_for: [settings-overview, edge-feature-access, edge-placement]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: The maintainer chose the Settings prototype, requested failure-only checks and dragging from either side, and requested the same checkbox and shortcut as Edge shortcuts.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-29 the maintainer clarified that the two grips belong only in the Settings preview and requested that Edge stay on the screen perimeter.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Settings/Features/SettingsOverview.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/Settings/SettingsOverviewTests.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/DynamicIsland/EdgePositionTests.swift
    confirmed_at: 2026-12-28
related: [2026-11-24-settings-around-features.md, 2026-11-26-notifications-in-notify.md, 2026-12-30-settings-integrations.md, 2026-12-30-visible-settings.md]
---

## Decision

The first visit should answer where to find a tool and how to start using
it. Open Overview, group the tasks by purpose, and keep the existing link
identifiers. Search opens a setting. Back names the previous page.

A working feature needs no health label. When a required permission or
model is missing, explain the affected action and put the remedy on the
same screen. Text translation, dictation output and live subtitles have
different prerequisites. Notification sounds belong to the source in
Notifications. Local examples use sample content and are clearly marked.
A bundled video opens on demand. Dictation links to the editors for
vocabulary and filler words. The same page contains Adaptive Dictation
and the saved replacements it lets the user remove.

A person can use a keyboard shortcut without keeping a tool on screen.
Show in Edge edits the same membership as Edge shortcuts. Removing a tool
preserves the order of the remaining tools and keeps its keyboard binding.
Adding it again appends it to the list. A tool shortcut
for Record is additional to the primary meeting-record shortcut.

Keep Edge on one of the four sides while moving and after release. Save
the side and the fraction along it. A previous free placement resolves to
the nearest side on the selected display. Reading it leaves the profile
intact until the next move.

Either grip moves the miniature in Settings. On the desktop the light
or ring moves Edge. A command drag still reorders tools. Escape cancels
the move. Project the drag in display or preview points so a wide screen
and a tall screen each use their own distances to the four edges.
