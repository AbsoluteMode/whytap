---
id: live-computer-use-reliability
type: decision
title: Make Computer Use finish what it starts and say what it is doing
summary: Clicks and scrolls carry their window, a lost view or phrase is answered instead of ending silently, only models that see the screen drive the Mac, and the Agent can show a checklist.
status: observed
tags: [agent, computer-use, models, accessibility, speech, macos]
canonical_for: [computer-use-models, live-task-plan]
verified_at: 2026-12-27
sources:
  - type: user-confirmed
    reference: On 2026-12-27 the user asked for plain checklists when helpful, without a highlighted panel, separate completion mark, click coordinates or tool activity lines.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user asked to combine the planned fixes with the useful points of an external audit, to offer the models available for Computer Use, and left the choice of fixes to the developer. The same day they asked that a task becomes a checklist worked through step by step.
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacPointer.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/AIRouting/ModelVision.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveTaskPlan.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveTaskPlanTests.swift
    confirmed_at: 2026-12-27
  - type: url
    reference: https://platform.claude.com/docs/en/api/models/list
    confirmed_at: 2026-12-27
  - type: url
    reference: https://developers.openai.com/api/docs/models/gpt-6.2-sol
    confirmed_at: 2026-12-27
  - type: url
    reference: https://openrouter.ai/api/v1/models
    confirmed_at: 2026-12-27
related: [2026-12-26-live-mac.md, 2026-12-26-agent-live.md, 2026-12-27-dictate-during-reply.md, 2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md]
---

# Make Computer Use finish what it starts and say what it is doing

## Context

A review of the voice Agent found places where it stopped without a word.
Switching apps before the first screen arrived ended the provider stream
silently, and the Agent looked busy until it was dismissed. Clicks and
scrolls were posted to a process without a window number. AppKit, WebKit
and Chromium drop such events. Saying “no” to a question was consumed as a
brake. One failed recognition discarded an answer already on its way.
Anthropic refused the whole tool catalog over `minimum` and `maximum`.

Nothing stopped a text-only model from being chosen for Computer Use. It
failed at the first screen with a provider error.

## Pointer events

Look up the window under the point, build the event for that window with
public AppKit and Quartz calls and post it to its process. The user's
pointer does not move. Accept a hit on the window itself, since canvases
and drawn views expose no elements, and on an open menu that belongs to
the window. The system menu bar stays out of reach.

A blinking caret no longer makes a view look changed. Any wider difference
still requires a new look before the click.

## Nothing ends silently

If the user brings another app to the front before the first view, tell the
model and let it answer. If a share or window is revoked in the middle of
a turn and the session still waits, end the stream with an error that asks
the user to check the result. A turn the user stopped ends without one.

“No” and its variants stop running work. With nothing to stop, they are an
answer and go to the Agent. “Wait” and “pause” never do.

When a follow-up is not recognized, keep the running answer and ask the
user to repeat. While the Agent controls the Mac the lost words could have
been “stop”, so everything still ends. Releasing the key after half a
request hands it to the Agent, see
[Key-up ends the request](2026-12-27-hold-until-release.md).

Closing an automatic share keeps the beginning of the user's next phrase.
A step cancelled before any input [stays open](2026-12-28-agent-live-speed.md)
and does not fail a task that is finished later.

## Protected apps

Add common password managers to the apps the Agent never reads. Typing or
clicking in a terminal or script editor can run a command. Without Bypass
mode it needs the same approval card as a command. The user's Bypass choice
covers it as before.

## Models for Computer Use

A model needs tools and image input. Read image input from the provider:
Anthropic's `capabilities.image_input`, OpenRouter's `input_modalities`.
OpenAI's list has names only. Use the same model in OpenRouter's public
catalog if it is loaded, then a short list of documented families.

The Agent settings show **Computer Use model** under the switch. Its list
contains only suitable models from providers with a key, and the model in
use with a warning if it does not fit. Models on the user's own server stay
in the list, since the user added them and no catalog describes them. The ordinary Agent list keeps every
model with tools and marks the ones that can't see the screen.

This is the Agent's own model, not a second route. A question, the action it
leads to and the follow-up share one conversation and one prompt cache.
Changing models mid-task would lose both.

A model known to lack image input never receives the display or a captured
picture. Computer Use stops before capture and names the setting. A model
nobody describes is allowed: the user picked it, and new models appear
before catalogs do.

## Plan of a longer task

The Agent can show one to six user-facing steps when they help explain
the task. It sends the checklist with an action. Titles stay visible on
completion. The running step has a blue indicator. A check belongs to a
confirmed step. Unfinished steps remain open and a failure marks the active
step. Quiet actions, tool calls and clicks add no card of their own.

The plan is text from the model. It never approves an action, counts as a
receipt or replaces the check of the result on screen. The approval card
hides it while a decision is needed. It is not written to history.

## Fields and review

During a share, request Electron's accessibility tree when it is off.
Release this request with the last share. A system focus fallback must
belong to the same process and window and identify a visible editor.
A new instruction withdraws a pending approval. A voice decision can
answer a visible Computer Use card. A typed
request still replaces a spoken card. The three-minute limit of a turn and
the ten-minute limit of a take stay.

## Checks

Unit and integration tests cover each rule with a stubbed network and a
fake display. On 2026-12-27 the app's own pointer code clicked, right
clicked, scrolled and picked menu items in small AppKit and WKWebView test
windows. The same events worked in a temporary Chromium window. The user's
own apps, a real microphone and paid models were not driven and still need
an interactive check.
