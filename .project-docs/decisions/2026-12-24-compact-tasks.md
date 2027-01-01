---
id: compact-tasks-2026-12-24
type: decision
title: Keep a collapsed Tasks panel connected to its live list
summary: Three buttons prioritize active tasks by status for one opening. The arrow restores the usual list.
status: confirmed
tags: [tasks, todo, planner, appkit]
canonical_for: [compact-tasks]
verified_at: 2026-12-24
sources:
  - type: user-confirmed
    reference: Three symbols with counts, separate buttons that show the matching tasks first, and a chevron for normal order.
    confirmed_at: 2026-12-24
  - type: user-confirmed
    reference: A status change should briefly identify the task while collapsed. Its indicator should remain afterwards.
    confirmed_at: 2026-12-24
  - type: user-confirmed
    reference: Use the regular Notify position at the island or Edge and show only the new status and task title in monochrome.
    confirmed_at: 2026-12-24
  - type: user-confirmed
    reference: Use one Notify card, one history entry, the source switch and opt-in sound while Tasks is collapsed.
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Notifications/TaskStatusNotifications.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/DynamicIsland/IslandNotificationPill.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Planner/TodoCompactNotices.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Sources/Sidekey/Planner/TodoCompactBar.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/Planner/TodoCompactBarTests.swift
    confirmed_at: 2026-12-24
related: [2026-12-16-floating-todo.md]
---

Keep the list in one floating window. Preserve its expanded host, preferred
height, position and edit state while a short strip replaces its content.
The widget keeps the counters in place. The regular Notify panel handles
the temporary banner, its interaction and screenshot protection.

The status field is free text. Read explicit leading labels for action,
review and work. An unknown label says nothing about whether someone is
working on the task. The arrow therefore remains available even when all
three counts are zero. Completion remains a separate property.

Count active roots in the list's current scope. Rank roots only, leaving
each subtree attached to its parent. Apply that rank in the view so an
agent reading the archive sees the same task order before and after a click.

Capture each change as the store publishes its next archive. Two writes can
arrive before the panel redraws, so reading only the last snapshot would
lose the first transition. An entry must be an active root in the selected
list before the write and still visible at delivery. Cancel queued notices
when the list opens so a new collapsed session starts quietly.

Save accepted transitions in Notify when they arrive. A user opening the
list during the first card can then find the second event in history.
The live banner shares the archived event ID and receives only the new
status and title as message text. This keeps previous statuses out of
the banner and its accessibility label while retaining the full transition
in history. LocalNotificationHub owns the display queue and timer.
