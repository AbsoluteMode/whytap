# Apply spoken corrections during a repeat Drop

The user wants to see each change in the field while recording and be
able to refine it immediately. Keep the existing Edit offer and shortcut.
After 350 ms of quiet audio and stable words, ask the selected text model
about the latest instruction. A pause can fall inside a sentence, so the
model can return `["wait",[],""]`. New words supersede outstanding work.
An ordinary continuation waits for Stop. A held modifier can interfere
with paste, so defer those writes until the shortcut is released.

After each replacement, read back the field before advancing the draft
and the applied speech. Send only the remaining instruction as new
speech. Earlier commands provide context for follow-ups such as “no,
make it Thursday”. If recognition revises the applied prefix or the
user changes mode, reconsider the entire instruction against the initial
draft. Refuse an append of that replay. A rolling local preview needs an
unambiguous overlap with the previous words. If alignment fails, wait for
the full transcript. Never recover a clipped preview as a complete take.

Stop freezes new writes, waits for any posted change to settle and
reconciles the final speech. An identical outstanding decision or failure
is reused. A possible write without confirmation requires inspection.
Renew the ten-second offer only at completion. Run the changed-word
highlight after confirmation so the animation never delays a live edit.

Escape cancels pending requests and restores the original only if the
latest verified text, range, caret and target still match. The editor's
Undo history may include manual work. Replacing our own confirmed range
keeps that recovery bounded. A cancelled request may already have reached
the provider. One take can incur charges for several model calls.
