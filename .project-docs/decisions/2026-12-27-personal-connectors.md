---
id: personal-connectors-2026-12-27
type: decision
title: Personal service connections for Whytap Agent
summary: Users authorize their own accounts and confirm each outgoing action by default.
status: confirmed
tags: [agent, connectors, oauth, privacy]
canonical_for: [personal-service-connectors]
verified_at: 2026-12-27
sources:
  - type: user-confirmed
    reference: The maintainer selected task creation and sending messages and email with individual confirmation.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Assistant/Connections/ConnectorOperations.swift
    confirmed_at: 2026-12-27
related: [2026-12-23-agent-connectors.md, 2026-12-29-agent-bypass-review.md]
---

# Personal service connections for Whytap Agent

## Context

A native Agent cannot inherit the credentials of a separate coding client.
Open-source builds need a connection path without a shared secret or a
Whytap account service.

## Decision

Use a personal Google Desktop client, a workspace Slack app or dynamic
client registration for Linear, Notion and Jira Cloud. Bind authorization
to a fixed provider and local connection ID. Keep GitHub and Telegram
compatible with existing setups. Connect in Read only. Offer Ask before
sending only for supported service operations. Check the same arguments,
tool definition and connection at dispatch. Ask once by default. A Google
continuation can require its own one-time decision. Agent
[Bypass](2026-12-29-agent-bypass-review.md) skips both prompts.

## Consequences

The user manages provider grants. An organization may block sign-in.
Credentials and refresh grants stay in Keychain on the Mac. Results may
reach the user's selected model. Answers derived from Slack real-time
search are excluded from saved history. An ambiguous response ends the
request without retrying the operation.

See [Google setup](https://developers.google.com/workspace/guides/configure-mcp-servers),
[Google approvals](https://developers.google.com/workspace/guides/mcp-elicitation),
[Slack desktop authorization](https://docs.slack.dev/authentication/using-pkce/)
and [Slack data handling](https://docs.slack.dev/apis/web-api/real-time-search-api/#data-privacy).
