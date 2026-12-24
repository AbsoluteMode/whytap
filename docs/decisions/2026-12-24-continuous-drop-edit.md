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

The user changed the Stop decision on 2026-12-24 after seeing missed
edits. Stop ends capture and waits for the last requested correction.
Keep its answer while final recognition drains. If the speaker stopped
before the first pause, use the final transcript once. If a confirmed
phrase has more words after it, send only those words against the updated
draft. A final revision alone cannot reopen a completed edit. Never
resubmit the same words after a wait, a failure or an acknowledgement.
An empty final can settle a pending answer but cannot promote a clipped
preview to a complete command.

Freeze the destination at Stop. Recheck the focused field, selection and
exact draft at delivery. A possible write without confirmation requires
inspection. Only a fresh insertion already observed at Stop and verified
again may use ordinary Drop. Later typing cannot create one. If the first
command could not be applied, mention History only if the existing
preference allowed a successful save. An acknowledgement adds no entry.

Renew the ten-second offer only at completion. Run the changed-word
highlight after confirmation so the animation never delays a live edit.

Escape during recording or final processing cancels pending requests.
Restore the original only if the latest verified text, range, caret
and target still match. The editor's
Undo history may include manual work. Replacing our own confirmed range
keeps that recovery bounded. A cancelled request may already have reached
the provider. One take can incur charges for several model calls.
