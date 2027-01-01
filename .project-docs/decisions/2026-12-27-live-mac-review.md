---
id: live-mac-review
type: decision
title: Confirm one Computer Use submission during live voice input
summary: Preview sends and publications, bind the decision to one visible request, and keep listening during review.
status: observed
tags: [agent, speech, approvals, computer-use, macos]
canonical_for: [live-mac-review]
verified_at: 2026-12-28
sources:
  - type: user-confirmed
    reference: On 2026-12-28 the user requested spoken approval before sending or taking an irreversible action, with ordinary navigation and preparation proceeding immediately.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-12-27 the user asked for one voice confirmation before a send or publication through the UI. Ordinary clicks and typing should proceed immediately. Existing review rules still apply.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user requested a visible animated confirmation and expandable details for service sends.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-27 the user requested English controls, real app icons only, a short app label and Allow and Deny.
    confirmed_at: 2026-12-27
  - type: user-confirmed
    reference: On 2026-12-28 the user requested two rows with details available from the first and buttons in the second.
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/AgentReviewCard.swift
    confirmed_at: 2026-12-28
  - type: repository
    reference: Sources/Sidekey/Agent/Live/LiveMacReview.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Sources/Sidekey/Agent/Live/AgentLiveSession.swift
    confirmed_at: 2026-12-27
  - type: repository
    reference: Tests/SidekeyTests/AgentDaemon/NativeAgentAppControlTests.swift
    confirmed_at: 2026-12-27
related: [2026-12-26-live-mac.md, 2026-12-27-hold-until-release.md, 2026-12-28-agent-live-speed.md, 2026-12-28-agent-initiative.md, 2026-12-29-live-conversational-review.md]
---

# Review a single action while speaking

## Decision

Keep recording while a decision is pending. Show the app name and its
icon when available in the first row. The second row shows a spoken
prompt for a voice request or Deny and Allow for a typed request.
For a spoken send or publication, show the [Agent's question](2026-12-29-live-conversational-review.md)
with a preview of the actual message when available.
Clicking the first row reveals the window, action and any draft
below both rows so the buttons stay in place. Keep the original content
in its own language.
Use the model's click intent together with the local control label and
identifier. A submission label overrides a navigation hint. Return outside
a verified search field requires review. So does a final click that
[pays or deletes](2026-12-28-agent-initiative.md). A message is typed and sent
[after a single card](2026-12-28-agent-live-speed.md). A custom control with no label still depends on the
model identifying its purpose correctly.

Wait until the visible card accepts input. For voice, start a separate
phrase and say “Allow” or “Deny”.
“Confirm”, “Cancel” and the Russian commands still work. Use only
the final transcription of that phrase in the same session, job, share
and presentation. A partial transcript, casual agreement, an earlier
recording and a different request have no authority. Reopening voice
input for a pending Computer Use action keeps its card. Recheck the
window, focus, target and current frame before issuing the action once.

The 2026-12-28 voice decision supersedes manual approval for spoken
requests. The speech requirement belongs to the request even during
key-up. A connector can have a pending send without any screen share.
The same job and card stay pending while the microphone reopens. Buttons
and keyboard approval remain available for typed requests.
A decision authorizes an attempt. Report what the app can verify afterward.
A refusal ends the submission. Never replay an uncertain effect.

## Checks

Use a fake display and provider to exercise speech before arming, stale
cards, approval, refusal, a changed front app and a missing control.
Render both cards in offscreen hosting windows and press their registered
hit areas. No test needs to contact a recipient.
