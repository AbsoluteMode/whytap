---
id: floating-todo-2026-12-16
type: decision
title: Detach the existing To-do list by its header
summary: Drag the header to move one live To-do list into a nonactivating floating panel. The close control returns it to the island.
status: confirmed
tags: [todo, hover, planner, appkit]
canonical_for: [floating-todo]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: Task 142 REV 2, whole list on top across Spaces, no extra pin control, preserve editing and leave other apps focused.
    confirmed_at: 2026-12-16
  - type: user-confirmed
    reference: Fit the detached list to its contents and make the edge and corner grips visible on hover.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Planner/TodoFloatingPanel.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/Planner/TodoFloatingPanelTests.swift
    confirmed_at: 2026-12-24
related: [2026-10-20-todo-hover.md, 2026-12-24-compact-tasks.md]
---

## Decision

The island owns the entire pointer sequence because the header goes away at
lift. The floating window tracks screen coordinates through mouse-up and then
fits inside the destination display. A subsequent drag uses the saved width
under the pointer. Keyboard detachment restores the saved position. Display
changes fit it into a remaining visible work area. Only geometry is saved.

On 2026-12-24 the owner requested a close fit around short detached lists.
The stored height is the user's preferred limit. A short list fits its rows
and a long list scrolls. Replacing the limit with the fitted height would
permanently shrink the panel after a visit to an empty History. Both the
native perimeter and the inner grips respect the measured content bounds.

The system can keep the foreground application's cursor inside a background
panel, even when the grip receives mouse events. Show a short luminous stroke
at the pointer, bending around the same rounded corner as the panel. Its
tracking area stays active without taking focus. The drawing never intercepts
clicks, adds a margin or replaces the system's outer resize perimeter.

One opening of the existing model spans both hosts. Reopening the tool raises
its existing panel. Lift dismisses the drawer without a trip through the tool
grid. A release over the pill requires leaving and entering it again. The
close action parks the list for the next explicit invocation without sending
a navigation event. Floating panel events do not dismiss another tool.
The activity guard covers the drag and any unsaved text after closing.

Keep native edge resizing. The AppKit frame and SwiftUI host both clip to
the continuous glass corners because the optical backdrop shapes only its
own pixels. Disable the separate window shadow.

The window uses the floating level and joins Spaces and ordinary full-screen
apps. Its header handles only its own drag. Keyboard focus requires explicit
interaction. No system window level, global input listener or app activation
is needed.
