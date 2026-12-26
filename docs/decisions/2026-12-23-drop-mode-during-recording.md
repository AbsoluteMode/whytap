# Apply a manual Drop mode switch to the current dictation

A speaker may decide halfway through a message that it needs editing.
The indicator already showed the new mode immediately, but the original
output policy still handled the text.

The last manual selection before Stop controls the full transcript. The
hotkey, island and Settings all use the same action. Reading preferences
again when recognition finishes could let a later change or a background
settings update send a Fast transcript to the cleanup model.

Keep the speech feature and route chosen at the start. Restarting recognition
could lose words or move audio to a different provider. Recovery and Retry
use the original speech route and the output choice made before Stop.
The existing Edit rules still apply.

This updates the timing in [Strict Drop modes](../../.project-docs/decisions/2026-10-19-strict-drop-modes.md)
and [API and models](../../.project-docs/decisions/2026-10-19-api-and-models.md).
