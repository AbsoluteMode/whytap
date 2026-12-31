---
id: visible-settings-2026-12-30
type: decision
title: Show controls directly on each Settings page
summary: Keep settings visible and reserve interaction for choosing values, opening forms and inspecting long or sensitive content.
status: confirmed
tags: [settings, features, models]
canonical_for: [visible-settings-sections]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: The maintainer asked to remove the extra disclosure steps across Settings after reviewing the Drop cards.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Settings/Features/SettingsSection.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Settings/APIAndModels/APIAndModelsView.swift
    confirmed_at: 2026-12-30
related: [2026-12-28-settings-overview.md]
---

## Decision

People should be able to scan a page and use a control immediately.
Give related controls a static heading where the rows need context.
Avoid repeating a title or an On indicator that the card already shows.
Keep value pickers, setup forms, long prompts and secret fields behind
their existing actions.

## Long sections

Keep the word editors above saved replacements. Put shared model choices
first, followed by compact per-feature controls. Links and Show scroll
directly to the relevant setting. Rendering these controls must preserve
saved routes and avoid requests for every custom OpenRouter provider list.
