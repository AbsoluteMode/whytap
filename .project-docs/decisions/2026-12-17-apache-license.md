---
id: whytap-apache-license
type: decision
title: Apache-2.0 for the Whytap open-source core from 2.3.1
summary: Whytap retains the MIT notice for earlier releases and contributions while adopting Apache-2.0 for the open-source core and new contributions.
status: confirmed
tags: [licensing, apache-2.0, mit, contributions, distribution]
canonical_for: [open-source-license]
verified_at: 2026-12-17
sources:
  - type: user-confirmed
    reference: The maintainer chose Apache-2.0 for the open-source core from 2.3.1 and retained earlier MIT rights.
    confirmed_at: 2026-12-17
  - type: commit
    reference: a73cac381a29a02987b89f6fa160faa19e8b81f1
    confirmed_at: 2026-12-17
  - type: repository
    reference: NOTICE
    confirmed_at: 2026-12-17
related: []
---

# Whytap 2.3.1 licensing

## Context and alternatives

Through [v2.3.0](https://github.com/AbsoluteMode/whytap/tree/v2.3.0), Whytap
accepted contributions under MIT. Keeping MIT for all future work would
leave out the explicit patent terms in section 3 of Apache-2.0.

## Decision and rationale

Use the [Apache License 2.0](../../LICENSE) for the open-source core from
2.3.1 and for [new contributions](../../CONTRIBUTING.md#contribution-terms).
Retain the [original MIT text](../../docs/licenses/Whytap-through-2.3.0.txt) for earlier material.
This keeps the provenance of contributions clear without assuming that
earlier contributors agreed to grant additional rights.

## Consequences

Include both licenses and [NOTICE](../../NOTICE) with the source, app
and local plugin. The plugin is installed from its own directory, so it
carries its own copies. When reviewing an older pull request, preserve
the terms under which its contents were submitted.

Any future Enterprise modules developed and distributed separately would
have their own terms. This leaves rights to the open-source core intact,
including the right to use it commercially.

## Sources

- [Apache License 2.0, sections 3–5](https://www.apache.org/licenses/LICENSE-2.0)
- [Whytap v2.3.0](https://github.com/AbsoluteMode/whytap/tree/v2.3.0),
  lines 100–101 of the contributing guide

## Comments and objections

The change must preserve the terms under which contributors supplied their
work. The [calendar access](https://github.com/AbsoluteMode/whytap/pull/359)
and [event details](https://github.com/AbsoluteMode/whytap/pull/377) changes
were both submitted under MIT.

## Resolution

The MIT notice is a byte-for-byte copy of the license in v2.3.0. The switch
preserves the terms of previously accepted contributions. Section 3 of
Apache-2.0 governs patent grants under that license.

## Supersedes

Only the license choice for new releases in the
[original open-source decision](../../docs/decisions/2026-09-04-fully-local-open-source-pivot.md).
