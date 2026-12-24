# Apply spoken corrections during a repeat Drop

The user wants to see each change in the field while recording and be
able to refine it immediately. Keep the existing Edit offer and shortcut.
After 350 ms of quiet audio and stable words, ask the selected text model
about the latest instruction. A pause can fall inside a sentence, so the
model can return `["wait",[],""]`. The recognizer stays live during inference.
A stable phrase keeps its request when recognition adds a new phrase.
After the editor confirms the change, the next request uses the new
draft and the remaining words. A revised prefix or a comma joining two
clauses supersedes the pending request. A brief noise or held modifier
can postpone a ready answer until the next quiet sample or continuing
words confirm the prefix. Recheck the field before posting it. This
avoids paying for the same inference again after a transient interruption.
For a completed phrase the model can edit, append a continuation, combine
the two or return `["none",[],""]`. An acknowledgement belongs to the
conversation with the editor. It advances the speech cursor without a
paste. A wait keeps the unfinished words for the next request.

After each replacement, read back the field before advancing the draft
and the applied speech. Send only the remaining instruction as new
speech. Earlier commands provide context for follow-ups such as “no,
make it Thursday”. If recognition revises the applied prefix or the
user changes mode, reconsider the entire instruction against the initial
draft. A revised pure continuation replaces its earlier version. Refuse
a replay that would append a spoken editing instruction. A rolling local preview needs an
unambiguous overlap with the previous words. If alignment fails, wait for
another usable preview. Never recover a clipped preview as a complete take.

The user accepts the visible text by stopping Edit. An earlier build
could apply an outstanding answer or reinterpret a final transcript after
Stop. Revoke permission to write at the gesture, including during selection
and paste preparation. Cancel pending inference and allow only read-back
of events already sent. No final transcript, fallback or Retry may replace
or extend that draft. This also covers a release before the first answer.
A held modifier can prevent a paste. A possible write without confirmation
requires inspection. A verified fresh insertion after sending a draft or
typing new text still belongs to ordinary Drop. Capture that insertion at
Stop and verify the same candidate again. Later typing cannot create one.
When no result arrived, the existing History preference governs retention
of the unprocessed transcript. A local notice points to History only when
the save succeeds. A deliberate acknowledgement adds no entry or notice.

Renew the ten-second offer only at completion. Run the changed-word
highlight after confirmation so the animation never delays a live edit.

Escape cancels pending requests and restores the original only if the
latest verified text, range, caret and target still match. The editor's
Undo history may include manual work. Replacing our own confirmed range
keeps that recovery bounded. A cancelled request may already have reached
the provider. One take can incur charges for several model calls.
