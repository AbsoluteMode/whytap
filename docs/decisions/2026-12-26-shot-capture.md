# Keep visible Edit ink and completed Shot edits in the same frame

An Edit panel with sharing disabled can appear in the capture window list
while its pixels are absent. Making that panel shareable could expose the
decoration in other screen captures. Shot snapshots just the visible Edit
layer before it changes focus, clips the bounds of covering windows and
composites it into the affected display in memory. Rectangular clipping can
hide extra ink under a transparent part of another window. The protection
setting disables this addition. Agent capture never adds it. The app being
edited still owns the underlying text.

An in-progress drawing has no final pixels yet. Ignore export during the
gesture. Once processing begins, Return may queue a copy. Use the exact
downloaded bytes while editing is locked and release them on completion.
Stage the PNG before clearing the clipboard to avoid reading all prior
payloads, which may be large or remote. A system failure after clearing can
still lose the previous contents.

Masking text before Vision contour detection can change recognition elsewhere.
Skip the supplemental pass only for a dense page with a single exact pixel
value everywhere outside the covered regions. A single differing pixel
keeps the original full pass. Cancellation reaches Vision, whose current
request may still run to completion. Discard its result and skip later work.
Faint isolated digits can escape automatic detection, so review stays essential.

ImageIO creates a bounded History preview on a serial queue that also writes
the sidecar, SQLite row and eviction. A decode failure leaves the preview
empty. Existing large previews age out under the normal History limit.
