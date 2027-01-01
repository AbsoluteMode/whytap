---
id: confirmation-drops-2026-12-29
type: decision
title: Show the current answer keys on Whytap confirmations
summary: Separate the question from its glass controls and keep the displayed shortcuts in sync with the active bindings.
status: confirmed
tags: [approvals, shortcuts, case, agent, edge, accessibility]
canonical_for: [confirmation-shortcuts-and-surfaces]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: On 2026-12-29 the owner selected the first glass keycap design and requested remapping and a shared design across confirmation windows.
    confirmed_at: 2026-12-29
  - type: repository
    reference: Sources/Sidekey/Confirmations/ConfirmationDrop.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/Hotkeys/ConfirmationShortcutTests.swift
    confirmed_at: 2026-12-29
  - type: repository
    reference: Tests/SidekeyTests/Confirmations/ConfirmationPanelTests.swift
    confirmed_at: 2026-12-29
related: [../hotkey.md, ../DESIGN.md, ../architecture.md]
---

# Confirmation controls and shortcuts

## Context

A prompt can appear over another app. The user needs to see the choices,
the exact shortcut for each and what will happen before pressing a key.

## Alternatives

Colored outlines competed with the content. Revealing the keys only on
Option made a custom shortcut difficult to discover.

## Decision

Use a neutral glass surface for the question and each decision. Keep the
shortcut visible. Light up held modifiers without moving the targets.
When a remap removes the Y or N mnemonic, add a persistent check or cross
to the compact key. Named actions keep their verbs.

## Rationale

Independent controls keep a disclosure click separate from consent.
Each caller still owns its arming delay, scope, deadline and input routing.
A single preference publishes all three bindings together so a swap never
briefly assigns both answers to one press.

## Sources

See [Shortcuts](../hotkey.md) for defaults and the source and test files
listed above for the implementation.

## Comments and objections

The owner asked to remove red and green outlines and show the hotkeys.

## Resolution

The glass edge stays neutral. A destructive action keeps an explicit label.
A result mark acknowledges an answer after the interactive controls close.

## Consequences

Background answers require Command, Option or Control. Plain letters could
otherwise answer a question during ordinary typing. Only key-use prompts
can offer timed access. A Live approval still requires speech. Connection
requests and window-local dialogs retain their own keyboard actions.

## Supersedes

This replaces fixed answer bindings and the Option-only reveal on typed
approval cards. It leaves voice confirmation, duration editing and access
policies unchanged.
