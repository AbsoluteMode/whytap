---
id: agent-live-speed
type: decision
title: Follow-ups without re-entering Computer Use, one card to send, no stale answers
summary: Computer Use stays on between requests in one app, Electron fields take keys, a message needs one approval, and a new answer replaces the old text.
status: observed
tags: [agent, speech, computer-use, macos]
canonical_for: [agent-electron-typing, agent-open-steps, agent-card-replacement]
verified_at: 2026-12-28
sources:
  - type: user-confirmed
    reference: On 2026-12-28 the user asked for a very fast Agent, reported a lag on entering Computer Use and disliked that outdated messages stay visible.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user approved keeping Computer Use on until stop, another app or 60 seconds of silence, after being told that a screenshot then goes to the provider with each phrase.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user approved direct typing in Electron, one card for typing and Return, saving failed turns, and replacing an old answer except a Shot, draft, links or a card they opened.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user reported two nearly identical answers in a row and an "Action failed" notice after a finished task.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacTyping.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/AgentActionReceipt.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/AskResponseStore.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveSpeedTests.swift
    confirmed_at: 2026-12-28
related: [2026-12-26-agent-live.md, 2026-12-26-live-mac.md, 2026-12-27-live-computer-use-reliability.md, 2026-12-27-live-mac-review.md, 2026-12-27-hold-until-release.md, 2026-12-28-agent-initiative.md, 2026-12-29-agent-bypass-review.md, 2026-12-29-agent-reviews-visible-answers.md, 2026-12-29-no-computer-use-ring.md, 2026-12-30-release-ends-computer-use.md, 2026-12-30-agent-hears-the-user-out.md]
---

# Follow-ups without re-entering Computer Use

## Context

In one recorded minute the Agent made 17 model requests that took 37 of
the 40 busy seconds. Four of them only asked for the display again, because
the share closed with every reply. Text for a Discord message was reported
as entered and never appeared. The user saw an error after a click that was
cancelled in time and then repeated successfully. A card about a finished
step outlived five newer answers.

This record changes the earlier rules that an automatic share ends with
its task and that two answers stay together.

## Computer Use stays on

An automatic share survives the reply while the voice input is open.
[Release ends it](2026-12-30-release-ends-computer-use.md) once the task is done.
It also ends when the user says stop,
brings another app to the front, opens the text field or says nothing for
60 seconds. The time counts from the last word or answer and never during
work. Lock, sleep, secure input, a revoked permission, a changed display or
model and the setting itself still end it at once.

- The next phrase starts with the current view, so it needs no separate
  request for the display. A screenshot therefore goes to the chosen model
  with each phrase during that time. No request is made in silence.
- After key-up the microphone is closed. The running task keeps the screen
  until it is done.
- An app opened by the Agent, or the app of a follow-up that joined a
  running task, becomes the app of the task.
- Words already spoken when the share closes are kept and sent without it.
- A single Shot or screen read does not keep the share. Nothing in it says
  that the next request needs the screen.
- The text field reads the selection itself, so opening it ends the share
  and starts an ordinary typed request.

A shorter time would bring the lag back between two thoughts. No limit
would keep sharing after the user walked away.

## Typing in Chromium and Electron

Chromium can acknowledge `AXSelectedText` and `AXValue` on a rich editor
and leave it unchanged. In a page with a Chromium node ID inside an
`AXWebArea`, type with keyboard events to that process, as Drop does, and
read the field back. The address bar keeps the Accessibility write.

Type a first piece of up to 32 UTF-16 units and check it before the rest.
Allow for invisible marks, a final line break and a placeholder that the
field reported as its value. Any other difference is unconfirmed, with no
second attempt. Existing text is still replaced through its value. Never
select everything and type over it.

## One card for typing and Return

`text_pc` takes `submit`: none, send or publish. A submission shows one
card with the exact text and the field before anything is typed. After
approval Whytap types, verifies the field, checks for new words, the app
and the focus, and presses Return once. If the user speaks in between, the
text stays in the field and nothing is sent. Refusal types nothing. [Bypass](2026-12-29-agent-bypass-review.md) skips
the card and keeps the same checks before typing and Return.

## An attempt that did not happen is not a failure

A step cancelled before any input is open: the window moved, the target or
focus was missing, or the user spoke first. So is a failed window read. A
later successful action closes it. A task with an open step cannot earn a
[completion check](2026-12-19-agent-action-check.md). An input whose effect is unknown still fails the whole request.

A Live request that ends in an error leaves the user's words and one
app-owned line in the conversation, so “try again” has a meaning. It holds
no tool output and says whether something may have been done. A turn that
read a connected service leaves nothing. Outside Live nothing changes.

## Words said while the reply is on its way

The user finished a sentence while the answer to its first part was being
written. The rest became its own request 86 ms after that answer, and the
model answered again in other words.

Mark a request whose words began before the last reply appeared:
`[Said before your last reply appeared]`. If the reply already covers them,
the model stays silent and the answer remains. A new question or a change
is still answered. The mark never enters saved history.

Since 2026-12-30 a ready answer [waits for a phrase in progress](2026-12-30-agent-hears-the-user-out.md),
for up to three seconds. The mark applies to words after that.

## Cards and the ticker

A new answer replaces plain text. A Shot, a draft, links or a card the user
opened stays beside the next answer only. The Agent can decide otherwise:
[it reviews the cards on screen](2026-12-29-agent-reviews-visible-answers.md)
with each reply. Closing a card does not bring an older one back. Plain text also goes after the second quiet action. History
keeps every answer.

The ticker shows the phrase being spoken or the request in progress. It
empties with the answer, whose card carries the request as its title.

## Checks

Tests use a simulated microphone, display, window and model. They cover
follow-ups in one hold and across holds, silence, another app before and
during a phrase, stop, the text field, secure input, fields that ignore
keys, lost focus, one approval, refusal, words spoken before Return, both
recorded failures and the repeated answer. Discord, a real microphone and
paid models were not driven. Whether a model stays silent on marked words
depends on that model.
