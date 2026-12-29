# Deliver a short correction directly in Codex

An Edit could reach the History warning with the old phrase still in
the Codex composer. The warning establishes that Whytap attempted the
write. It cannot distinguish an ignored event from a delayed response.

For a single exact patch in com.openai.codex, keep its locally verified
UTF-16 range. If replacing it reproduces the whole intended result and
the new phrase fits one printable Unicode event, select just that range
and use the existing PID-targeted input path. This avoids asking the
composer to paste an entire draft for one correction. Check the whole
draft, focus and selection before sending. Recheck the result in full
and move to the draft end only from the exact caret produced by the
correction. Losing focus cancels that move. Deletions, multiline changes,
longer replacements and multiple patches retain the existing paste path.

A delayed paste in a test editor exposed a separate race. At 600 ms
Whytap collapsed its selection while a renderer could still read the
clipboard for up to two seconds. The late paste appended a second copy.
Check immediately and allow the standard clipboard deadline including
the quiet interval for a posted Edit. Restore the original caret on a
refusal only before any possible write. Never send a second event as a
fallback. Keep unconfirmed results in History when enabled. Log only
the failure category and flags alongside the existing turn ID.
