---
id: agent-hears-the-user-out
type: decision
title: The Agent does not cut in while the user is speaking
summary: A ready answer waits up to three seconds for the phrase in progress and covers all of it. Only key-up, Escape or "stop" ends a conversation.
status: confirmed
tags: [agent, speech, hotkeys, macos]
canonical_for: [agent-answer-during-speech, agent-hold-interruptions]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user reported that the Agent interrupted itself while they were still holding the voice key and that it should not work like this.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/Agent/RightCmdGestureMonitor.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-30
related: [2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md, 2026-12-28-agent-initiative.md, 2026-12-30-release-ends-computer-use.md]
---

# The Agent does not cut in while the user is speaking

## Context

In the recorded hold the user answered the Agent's question with one word,
paused and went on. The Agent answered that word alone. The answer appeared
90 ms before the rest of the phrase was sent as its own request. The system
volume, lowered for recording, came back at the same moment. macOS reported
key-up 0.8 seconds later. The model then judged the remaining words covered
by its reply and stayed silent, so they left no answer and no history.

The log shows key-up as an ordinary event and does not say whether the key
was physically released.

## Decision

- An answer that is ready while the user is in the middle of a phrase waits
  for the end of that phrase. The model gets the new words with its unshown
  answer and gives one reply to everything. If the words change nothing, the
  app shows the ready answer without writing it again.
- The wait is at most three seconds per request, counted from its first ready
  answer. After that the answer appears beside the speech as before. A long
  talk cannot hide a reply until release.
- Someone who has stopped speaking gets the answer at once. A sound without
  recognized words counts as speech for one second only.
- Words that arrived in time never end as a silent decision.
- The system volume stays lowered while the voice key is held, also when the
  Agent works or shows a reply.
- Once words were recognized in a hold or a task is running, a click, another
  key or a Whytap shortcut does not end the hold. Before that it still means
  that the user only wanted Command. Escape always cancels.

## Alternatives

Showing every answer at once kept replies fast and split one thought into two
requests. Waiting for key-up was rejected on 2026-12-27, because a direct
question must get its reply during the hold.

## Consequences

Speaking over a ready answer costs one more model step. The local log records
what closed the voice input and whether the keyboard still reported the
shortcut's key as pressed. It contains no other keys and no words.

## Supersedes

Changes the rule in
[Follow-ups without re-entering Computer Use](2026-12-28-agent-live-speed.md)
that a ready answer never waits. The mark for overlapping words stays for
phrases that outlast the wait.
