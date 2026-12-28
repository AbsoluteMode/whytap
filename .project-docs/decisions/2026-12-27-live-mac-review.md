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
  - type: user-confirmed
    reference: On 2026-12-28 the user asked to make the shortcuts discoverable and limited the new button styling to Deny and Allow in the confirmation card.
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
related: [2026-12-26-live-mac.md, 2026-12-27-hold-until-release.md]
---

# Review a single action while speaking

## Decision

Keep recording while a decision is pending. Show the app name and its
icon when available in the first row. Keep Deny and Allow in the second
row with the shortcuts visible beside the labels. Clicking the first
row reveals the window, action and any draft
below both rows so the buttons stay in place. Keep the original content
in its own language.
Use the model's click intent together with the local control label and
identifier. A submission label overrides a navigation hint. Return also
requires review. A custom control with no label still depends on the
model identifying its purpose correctly.

Wait until the visible card accepts input. The user can press a button,
use a shortcut, or start a separate phrase and say “Allow” or “Deny”.
“Confirm”, “Cancel” and the Russian commands still work. Use only
the final transcription of that phrase in the same session, job, share
and presentation. A partial transcript, casual agreement, an earlier
recording and a different request have no authority. Reopening voice
input for a pending Computer Use action keeps its card. Recheck the
window, focus, target and current frame before issuing the action once.

Service sends still use their own confirmation policy and manual controls.
A decision authorizes an attempt. Report what the app can verify afterward.
A refusal ends the submission. Never replay an uncertain effect.

## Checks

Use a fake display and provider to exercise speech before arming, stale
cards, approval, refusal, a changed front app and a missing control.
Render both cards in offscreen hosting windows and press their registered
hit areas. No test needs to contact a recipient.
