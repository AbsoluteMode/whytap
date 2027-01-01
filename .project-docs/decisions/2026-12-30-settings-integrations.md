---
id: settings-integrations-2026-12-30
type: decision
title: Manage connections from Integrations in the Settings sidebar
summary: Give Agent connectors, plugins and app connections a single entry point while preserving each feature's access decisions.
status: confirmed
tags: [settings, integrations, connectors, plugins, calendar, todo, backup, case]
canonical_for: [settings-integrations-navigation]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: The maintainer asked for one place to find connectors, plugins and app integrations.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Settings/SettingsIntegrationsView.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Settings/SettingsWindowView.swift
    confirmed_at: 2026-12-30
related: [2026-12-28-settings-overview.md]
---

## Decision

Users previously had to know which feature owned each connection.
List Integrations in the sidebar and link each feature to the relevant
section. Keep the existing settings identifier so saved links still work.
A direct visit starts with Connectors. Back from a feature link returns
to that feature, even after switching sections.

## Access

Use Connectors to let Whytap Agent use services. Use Plugins to let
other apps use Whytap. Case still grants access to projects and keys. A Google Calendar connection for the Agent cannot select the
calendars shown in Edge. GitHub access for backups is separate from reading
repositories. To Do keeps its own service choices and rules.
