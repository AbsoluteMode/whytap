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
  - type: repository
    reference: Sources/Sidekey/Planner/TodoCompactBar.swift
    confirmed_at: 2026-12-24
  - type: repository
    reference: Tests/SidekeyTests/Planner/TodoCompactBarTests.swift
    confirmed_at: 2026-12-24
related: [2026-12-16-floating-todo.md]
---

Use a single floating window. Keep its expanded host, preferred height,
position and edit state while a short strip replaces its content.

The status field is free text. Read explicit leading labels for action,
review and work. An unknown label says nothing about whether someone is
working on the task. The arrow therefore remains available even when all
three counts are zero. Completion remains a separate property.

Count active roots in the list's current scope. Rank roots only, leaving
each subtree attached to its parent. Apply that rank in the view so an
agent reading the archive sees the same task order before and after a click.
