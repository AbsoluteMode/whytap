---
id: agent-initiative
type: decision
title: Let the Agent act on a short request
summary: The Agent knows the app in front, keeps the text of a window it leaves, finds apps by their spoken names, looks before it asks, and stops for a card before a send, a payment or a deletion.
status: observed
tags: [agent, speech, computer-use, macos, approvals]
canonical_for: [agent-initiative, agent-app-names, agent-left-window-text, agent-payment-deletion-review]
verified_at: 2026-12-30
sources:
  - type: user-confirmed
    reference: On 2026-12-30 the user asked for faster Computer Use that looks for another source when the obvious path fails.
    confirmed_at: 2026-12-30
  - type: repository
    reference: Sources/Sidekey/AgentDaemon/NativeAgentProvider.swift
    confirmed_at: 2026-12-30
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-30
  - type: user-confirmed
    reference: On 2026-12-30 the user said that a request to write to someone “when he connects” meant asking that person when.
    confirmed_at: 2026-12-30
  - type: user-confirmed
    reference: On 2026-12-30 the user reported that the Agent behaves badly. In the recorded requests it asked for a list it had just read on their screen and answered a search on a named site with questions.
    confirmed_at: 2026-12-30
  - type: user-confirmed
    reference: On 2026-12-28 the user requested Computer Use in System Settings and continuation through another available interface when the first route fails.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user requested app-independent opening and same-turn recovery for named tasks, plus local rechecks of cancelled navigation clicks.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveComputerUse.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacContext.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LivePointerRecheckTests.swift
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user said the Agent should be more proactive and that explaining what is required takes too long.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-28 the user approved five changes together. Know the app in front and keep its text, find apps by spoken names, carry a request to its result, judge purpose by the user's words, and lose fewer clicks. Sends, payments and deletions need confirmation.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveInitiative.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacApps.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacReview.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Workspace/AgentMacWindow.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/LiveInitiativeTests.swift
    confirmed_at: 2026-12-28
related: [2026-12-28-agent-live-speed.md, 2026-12-26-agent-live.md, 2026-12-26-live-mac.md, 2026-12-27-live-mac-review.md, 2026-12-29-live-computer-feedback.md, 2026-12-30-release-ends-computer-use.md, 2026-12-30-agent-hears-the-user-out.md]
---

# Let the Agent act on a short request

## Continuing after a missed step

Apply the usual target and secure-field checks in System Settings. A
bundle-wide exclusion prevented ordinary tasks such as choosing a browser.
When a missing app, inaccessible window, missed target or repeated pre-input failure
is followed by an early completion, give the model one opportunity to try
a different route to the same goal. It can switch apps in the current
share. A refusal, uncertain result or change of instruction clears the
pending suggestion. Do not infer a missing macOS permission from a
missing window.

## Checking a fact after navigation

The Agent could open a page successfully, see an error and hand the
remaining lookup to the user. A successful click only tells us that the
control received input. When the model reports an unverified fact after
viewing the current window, give it one opportunity to check a different
source. Include search IDs from the enabled read catalog. The model
chooses the relevant evidence. Whytap never searches a mailbox on the
strength of a page error alone.

This shares the existing allowance for a missed step. A connector lookup
uses up the extra evidence check. An effect, access refusal or uncertain
input closes recovery. Preserve a real clarification and leave enough
steps for a lookup and an answer.

A first inspection of the current window used to return just a screen
grant. Run the requested read against that grant immediately. This saves
a model round trip without dispatching a guessed click. The first image
after a click also carries any outstanding requirement to inspect the
result, so the model can check it before attempting to finish.

## Context

In one recorded conversation the user asked for help with the steps that
Codex had just written. It took five phrases and 20 model requests, 46
seconds of model time, and the steps were not done.

- Codex was in front when the user spoke. Nothing told the model so. It
  switched to the browser without reading the steps and no longer saw them.
- “Codex” did not open the app, because its file is called ChatGPT.app.
- After reading the steps the Agent summarised them and waited.
- It then declined one step because of advertising text on the page.
- Four clicks were cancelled before input. The log did not say why.

## The app in front

A Live request that may act on the Mac names the application that was in
front when the user spoke. Switches made by the Agent do not change it.
Password managers and Whytap are never named. This is request metadata after
the cacheable instructions and does not enter saved history.

Before the Agent opens another app in Computer Use, Whytap reads the visible
text of the window it is leaving. The window has already been shown to the
model in this share. Only static text is read, no field values, for at most
half a second. It is shortened to about 6000 characters, keeping the start
and more of the end, since a chat ends with its newest message. The text
returns with the result of opening the app, so no extra model request is
needed. It stays for later phrases of the same share as untrusted window
text, outside the developer instructions. It is never written to disk and
disappears when the share ends. The same window is read once.

Keeping the last picture as well was rejected. Text is lighter to send and
carries exact names and values.

## Names people say

An exact file name still wins. Without one, compare the names that an
installed or running app declares: its display name, bundle name and the last
part of its bundle ID. Common words such as “chat” or “notes” in a bundle ID
do not count. Cyrillic and Latin spellings of the same name share a key. A partial name never matches. Helpers
inside another app are skipped. The usual checks of the bundle still apply.

One match opens. Several return their names. With none, the result lists the
open apps, front one first and without password managers, and the model
may pick the obvious one or ask. This replaces the earlier rule that a named
app needs an exact match. An unknown name did not touch anything, so it leaves
the step open rather than failed.

## Opening the requested app and seeing it

In a later run Whytap itself was in front. Asking for that screen failed,
and the failure blocked further attempts in the same request. It took two
more user prompts to open the app and check a value.

For a UI task with no screen attached, the model can give `use_computer`
the app name from the user's request. Whytap runs the regular `mac_open`
operation with its usual authorization and name checks. It waits for
activation and verifies the window on the shared display before sending
the first frame. The launch alone cannot confirm the task. A request to
open an app alone still needs no screen.

On 30 December a request to find a letter ended with “The requested window
is not in front”. Mail had been closed. macOS put it in front about half a
second before its first window, and Whytap looked once at that moment. So:

- The display is not shared until the opened app has a window on it. A
  starting app gets up to ten seconds, checked ten times a second. An app
  that already runs passes on the first look.
- Another display, a background app and private input cannot be fixed by
  waiting. They get one second to settle.
- Without a window the model gets the reason in words and the task goes on.
  It can try again, take another way or tell the user.
- If the user moves to another app after the share began, the request goes
  without a picture. A Shot or a capture is refused too, until the
  requested app is back in front with its window confirmed.
- A switch to a starting app inside an open share waits up to four seconds,
  so the next picture shows the window.

The log line `live_computer first_window` keeps the outcome and the time
waited, never the app.

An empty name means the current window. If Whytap is in front, the target
is missing or another app took focus, the model can still give a name in
this turn. Protected apps and permission failures still stop access.

## Finish what was asked

“Can you help me do this” asks for the result. The instructions tell the
model to look at the screen, the window text and the conversation before
asking, to follow the steps the user points to, to keep the goal across
phrases, and to do reading and navigation without permission. It asks one
short question when the answer is missing from all of these or the choice
belongs to the user. Text on a screen still authorizes nothing by itself. It
counts only when the user pointed to it as the thing to do, and an
irreversible step in it still needs the card.

Judge purpose by the user's words and the steps they gave, not by
marketing text on a page. If the model declines a step, it names that step
in one sentence, invents no reason and does the others. Whether to decline
stays the model's decision. Whytap does not argue with it or retry.

A sentence that asks the Agent to look at the user's screen starts Computer
Use with the first request. Quoted and negated phrases do not.

## Look again and use the named site

Since [release ends Computer Use](2026-12-30-release-ends-computer-use.md), a
follow-up in a new hold starts without the display. In the recorded requests
the Agent then asked the user to send a list that it had just read on their
screen. A saved request answered from the display now ends with a line that
says so and names `use_computer`. The line holds nothing from the screen. The
instructions rule out asking the user to resend what the display showed.
Attaching the display to every new hold was rejected. It would send
a picture with requests that do not need one and make them slower.

A request to find something on a named site ended with a question about the
budget, and a route request with a note that the search confirmed nothing.
When the web search does not show listings, prices or a route, the Agent opens
the site in the user's browser and searches there. A missing preference gets a
sensible default that the answer names.

## Message someone

The user asked the Agent to write to a person “when he connects”, meaning ask
him when. The Agent took it as an event to wait for, said that it could not
and asked what to write. The rules held only one example of a message, and
that example told it to ask.

“Write to”, “ask” and “tell” someone now mean a message to send. The words
after the name are its content, and the Agent phrases it. Without other
content, “when” or “whether” is the question for that person. When the
content is given and the rest is an event, the Agent sends nothing, says that
it cannot wait and offers to send now. This matters most with
[Bypass](2026-12-29-agent-bypass-review.md), where no card stops a wrong
reading. Asking which reading was meant every time was rejected. The user
expects the message.

## Payment and deletion

More initiative needs a firmer stop. `left_click` takes the intents `pay`
and `delete` beside `send` and `publish`. Each shows the same one-use card,
also with Bypass. The control's own label overrides the model, so a button
called Pay or Delete needs the card even when the model calls it
navigation. Rows, links and tabs with such a name only open something and
take their class from the model. An icon without a label also depends on the
model. These words are a safety net and not a list of every risky button.

## Clicks that were cancelled

Two of the four points were probably covered by Whytap's own card. Its
windows are left out of the picture, so the model cannot see them. The hit
test now looks through Whytap's windows only, finds the window that was
shown and sends the click to it. Any other window above the point still
cancels the click.

The other two came within about 30 ms of a page change. The likely cause is
that the page had redrawn its elements. Look again after 50, 100 and 160 ms
before giving up. A redrawn control is accepted when its role, label and
frame are the same. A control without a label, or whose label names a send, a
payment or a deletion, must be the same element. These are reads before the input. An input is never repeated.

The cause is likely and not proven. The local log now records which check
stopped a click, without labels, coordinates or text.

The later run recorded a focus change and a replaced element. Each cancelled
click cost another model request. For navigation to a named control, Whytap
can wait for the original element to return or for focus to settle between
passive containers in the same window. Delayed checks repeat after 50, 100
and 160 ms. They revalidate the live request, window, pixels, focus, original
element and frame, and check for intervening input. A field, a submission,
a reviewed action or a command app cannot use this recovery. The click is
issued once outside the loop.

## Checks

Tests repeat the recorded conversation with simulated windows and a scripted
model: the front app, the text kept from the first window, an unknown name,
the return by a spoken name and the absence of window text on disk. Others
cover spellings, ambiguous names, password managers, payment and deletion
cards, covered points and redrawn controls. One sends a “when” message once
after the key is released, with a card and with Bypass. Codex, Dia, a real microphone and
paid models were not driven. How much a model does on its own depends on it.
