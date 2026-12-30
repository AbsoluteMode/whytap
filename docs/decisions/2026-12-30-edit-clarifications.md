# Clarifying a misheard correction

Recognition can mishear the same name differently on successive
recordings. A previous attempt and a new clue about meaning can resolve
the name even when neither transcript contains its correct spelling.
The maintainer requested this behavior on 2026-12-30.

Keep up to three final Edit transcripts on the existing verified offer.
A transcript over 512 UTF-16 units starts a fresh context. This keeps the
extra input small and avoids turning a clipped phrase into a different
clue. A typed boundary that narrows the range also ends the chain.
The original draft, other fields and History are never searched for hints.

A model can mistake a correction for a continuation or leave the text
unchanged. Keep those attempts eligible. An explicit final wait can also
invite clarification after the usual History handling. Transport errors,
unconfirmed writes and cancellation cannot grant another attempt.
Use the same ten-second deadline and route and field checks as for a
successful revision.

Earlier attempts are untrusted data. They supply spelling and meaning
clues only. Only the current recording advances the speech cursor.
Quotes for edits must still match the verified draft. A Fast append
copies only eligible new speech. No extra inference is needed.

See [continuous Edit](2026-12-24-continuous-drop-edit.md).
