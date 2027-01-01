---
id: native-agent-plugin-2026-12-19
type: decision
title: Share the complete Whytap plugin with the native Agent
summary: The native harness uses the unified plugin catalog and the existing registered Case identity for project, metadata and Add Key requests.
status: confirmed
tags: [agent, plugin, case, permissions, mcp]
canonical_for: [native-agent-plugin-parity]
verified_at: 2026-12-19
sources:
  - type: user-confirmed
    reference: On 2026-12-19 the maintainer requested full plugin coverage for Whytap Agent after it could list keys but could not open Add Key.
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentAppControl.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/WhytapCaseKit/CaseMCPServer.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Sources/Sidekey/Case/Broker/CaseBroker.swift
    confirmed_at: 2026-12-19
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-19
related: [2026-12-19-whytap-harness.md, 2026-11-22-native-agent-app-control.md, 2026-11-21-one-whytap-mcp-server.md, 2026-11-27-drop-list-removal-mcp.md, 2026-12-26-agent-local-requests.md, 2026-12-26-agent-objects.md]
---

# Share the complete Whytap plugin with the native Agent

## Context

The restored Agent used the app-only catalog, excluded Vocab and Filler
removals and exposed a separate shell command to list Case keys. It could
describe Add Key but had no tool to open it.

## Alternatives

A second native tool list could drift again. Starting the bundled helper
for every request would add a process and a round trip back to the app.

## Decision

Use `AppControlMCPServer.pluginTools` for the existing strict `whytap`
function. Dispatch app controls to the shared controller. Validate Case
calls with the plugin's parsers and use the same Case broker and results.

## Rationale

One catalog preserves provider schema limits and makes missing operations
testable by comparing the first request with the shipped plugin.

## Sources

The maintainer request and repository references above cover the decision.
The broker tests use synthetic vaults.

## Comments and objections

Plugin availability must never imply access to a user's Case projects.
Form acceptance does not mean a secret has been saved.

## Resolution

The broker selects the existing Whytap Agent registration internally.
External callers still use their verified helper ancestry. The in-process
route cannot request a command environment or impersonate a terminal.
Case enforces project scope, exact draft metadata and deletion review.

## Consequences

The Agent can open a pinned draft with public metadata. The user unlocks
Case if needed, enters the value and saves it. Project and key metadata
returned by tools may reach the selected model. Actions off blocks mutations.

## Supersedes

Replaces the external-only restriction in [the removal decision](2026-11-27-drop-list-removal-mcp.md)
and extends [native app control](2026-11-22-native-agent-app-control.md) to
the [unified plugin](2026-11-21-one-whytap-mcp-server.md).
