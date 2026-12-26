# Apply spoken corrections during a repeat Drop

The user wants to see each change in the field while recording and be
able to refine it immediately. Keep the existing Edit offer and shortcut.
On 2026-12-24 the user reported finishing a command while the live
transcript kept changing and the field still showed the original text.
The recognizer supplies cumulative previews. A case change, new spacing
or trailing punctuation can arrive during silence. Counting every such
update as new speech kept restarting the 350 ms pause.

Ask for an edit after 350 ms of stable words and quiet audio. A completed
sentence followed by new speech can also settle for 350 ms independently
of its changing tail. If room noise keeps rising above the quietest
microphone sample, two stability intervals with unchanged words let the
model decide. The recording continues. An incomplete phrase can still
receive `["wait",[],""]`.

A shorter preview can briefly retract the end of a command. Block the
write immediately and keep the pending request for a matching return.
A stable new instruction or an authoritative final replaces that request.
A comma joining two clauses can also change the meaning of the first.
Check the words again at the paste boundary. After confirmation, send
only the remaining speech with the updated draft. A brief noise or held
modifier can delay a ready answer without another model call.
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

A field can temporarily stop exposing its selection. Treating that
failed check as a completed request lost the phrase even when the editor
recovered before Stop. Keep the unsent words through a failed local check.
During recording, probe the original field at the existing pause interval.
Stop also checks it for a nonempty final transcript. Once a response is
available, keep that response through another failed check before writing.
Only the exact original field, draft and caret can resume the operation.
Never replay a possible write. A blocked check logs the turn ID, check
result and whether an answer was already available.

An append can encounter a stale AX length twice. At Stop a cached
answer can outlive the last polling cycle, and the editor can report
a stale count again while the clipboard settles. For a cached append
after a confirmed change, allow one more field-check interval at Stop.
At the posting boundary keep the same pending append for up to 300 ms
if the length disagrees. Only the original focused field and stationary
caret qualify for this wait. The complete draft, caret and length must
match again before posting. The same paste operation rechecks the target
and clipboard ownership. No request or write is replayed.

Freeze the destination at Stop. Recheck the focused field, selection and
exact draft at delivery. A possible write without confirmation requires
inspection. Only a fresh insertion already observed at Stop and verified
again may use ordinary Drop. Later typing cannot create one. If the first
command could not be applied, mention History only if the existing
preference allowed a successful save. An acknowledgement adds no entry.
Keep the ID from that insert on the local notification. A newer take may
already exist when the user opens it. The notice never carries the transcript.

On 2026-12-25 a field changed after the first confirmed append. A later
answer failed the field check, but completion still reported success for
the whole take. The saved draft contained only the earlier change.
After the final field check, mark this outcome as partial and leave the
editor alone. Keep the existing verified draft and original transcript.
When the applied speech is a known prefix, offer the remaining words in
a separate History row. A cached answer may cover just the first of
several remaining sentences, so use the final transcript to find the
boundary. If the prefix changed, link only to the last verified draft.
An uncertain post still requires inspection and never produces a second
copy of words that may already have reached the editor.

On 2026-12-26 the release review reproduced two more interruptions.
A model timeout or wait after an earlier change or acknowledgement left
the new words unaccounted for. Preserve that outcome through Stop. A final
request tells the model recording ended. An incomplete last command can
still receive a wait and a completed acknowledgement can still change
nothing. Keep unsolicited commands out of the editor. Link the notice
to the unapplied words using the same rule as a failed field check.
When that insert fails, Retry only attempts to save those words again.

Closing a broken stream as an empty final also discarded the retained PCM.
Use the normal speech route and batch deadline before closing the Edit.
Wait for read-back of an in-flight write. A batch transcript may differ
from live speech. Only an aligned prefix authorizes the remaining words,
and the same draft and caret must still verify. If the original model
is unavailable or batch fails, close the editor and retain the audio for
Retry. Manual recovery can then save words to History without issuing a
text request, changing the clipboard or touching the field. A possible
unconfirmed post still requires inspection and rules out replay.

A batch timeout used to leave the preview behind when the editor closed.
If Retry then returned silence, the turn ended without saving those words.
Keep the complete preview in memory with the closed context through
repeated failures. Use it only for History when recovery returns no words.
The same applied prefix rules still protect against saving a duplicate.

Renew the ten-second offer only at completion. Run the changed-word
highlight after confirmation so the animation never delays a live edit.

Escape during recording or final processing cancels pending requests.
Restore the original only if the latest verified text, range, caret
and target still match. The editor's
Undo history may include manual work. Replacing our own confirmed range
keeps that recovery bounded. A cancelled request may already have reached
the provider. One take can incur charges for several model calls.

Edit and a visible Agent answer share the bare Escape monitor. A phase
change alone cannot identify the owner while final recognition runs.
Suspend the answer before arming Edit and rebind the answer immediately
on release. The shared monitor drains a held cancellation through key-up.
