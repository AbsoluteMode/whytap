---
id: interrupted-meetings-2026-12-21
type: decision
title: Recover completed meeting chunks before the first processing attempt
summary: Capture starts with a partial manifest. Quit records deferred processing. The first launch with Meeting Notes on can process the recording even after a day, without extending the retry window.
status: confirmed
tags: [meetings, recovery, storage, privacy]
canonical_for: [meeting-first-attempt-after-interruption]
verified_at: 2026-12-21
sources:
  - type: repository
    reference: Sources/Sidekey/Meetings/MeetingsCoordinator.swift
    confirmed_at: 2026-12-21
  - type: repository
    reference: Tests/SidekeyTests/Meetings/MeetingsCoordinatorLifecycleTests.swift
    confirmed_at: 2026-12-21
  - type: repository
    reference: Tests/SidekeyTests/Meetings/MeetingsStagedAudioRetentionTests.swift
    confirmed_at: 2026-12-21
related: [2026-10-22-no-retained-meeting-audio.md]
---

# Recover completed meeting chunks before the first processing attempt

## Context

An interrupted first recording left no manifest. Quit wrote one but deferred
processing. Launch cleanup could delete the former after an hour and the
latter after a day, before either reached the processor.

## Decision and rationale

Write the recording ID, start time, language and any continuation parent
before starting capture. Stop still pins the final language and chunk list.
After a crash, discover only complete recorder WAVs beside the checkpoint.
The recorder rotates every 30 seconds. Audio still in memory cannot survive
a crash. Inferring meetings from loose files would risk repeating old jobs.

Quit marks deferred work with `awaitingFirstAttempt`. For an older final
manifest of an ordinary recording, a missing progress row indicates that
processing had not started. The parent row of a continuation cannot give that
evidence. Older final continuations keep their existing expiry rule.

## Consequences

With Meeting Notes enabled, a valid interrupted recording can have its first
attempt on launch even after 24 hours. An overdue failure loses its staged
audio in the same pass. The original retry deadline stays anchored to the last
chunk. With Meeting Notes disabled, cleanup still applies. No change to
imports, provider selection, stored notes or manifest-less files.

This extends the [retention decision](2026-10-22-no-retained-meeting-audio.md)
to interrupted recordings.
