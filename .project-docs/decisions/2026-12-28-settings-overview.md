---
id: settings-overview-2026-12-28
type: decision
title: Overview and per-feature access in Settings
summary: Organize preferences by task, offer repairs only for unmet requirements, and edit Edge visibility and shortcuts in place.
status: confirmed
tags: [settings, features, edge, permissions, hotkeys]
canonical_for: [settings-overview, edge-feature-access, edge-free-placement]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: The maintainer chose the Settings prototype, requested failure-only checks and dragging from either side, and requested the same checkbox and shortcut as Edge shortcuts.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-29 the maintainer clarified that the two grips belong only in the Settings preview and reported the desktop light jumping away from the pointer.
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
related: [2026-11-24-settings-around-features.md, 2026-11-26-notifications-in-notify.md]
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

Save a normalized position on this Mac when a drag ends. Keep the old
side and fraction until the first move. Either grip moves the miniature
in Settings. On the desktop only the light or ring moves Edge. A command
drag still reorders tools. Escape cancels the move.

The desktop light changes sides relative to its commands when crossing the
display midpoint. Anchor placement to the visible light so reversing the
menu never shifts it by the width of the menu.
