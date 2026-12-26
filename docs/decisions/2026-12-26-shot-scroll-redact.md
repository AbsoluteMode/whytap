# Shot display selection, scrolling and redaction

A first press needs an immediate still. A second distinct press within
the system double-click interval promotes that still to a selection on the
display under the pointer. The same action remains available while the
shortcut hint is visible because the double-click interval is too short
to read it. Show the hint on the frozen canvas only for shortcut launches.
Remove it on mouse-down before a crop can begin on any display.
The release edge excludes held-key repeats.
An in-flight capture remembers the display point. A drag or existing
selection takes priority. Full display starts in the normal editor, so
only an explicit command can copy or save it.

A scrolling page requires more frames, which the separate Scroll control
requests before editing. The user chooses the viewport and scrolls it.
The first crop comes from the frozen screen. Wheel events in that region
drive additional cropped stills and a trailing sample. An idle page has no
capture timer. Use whole-point capture bounds and trim to the exact pixels
because fractional origins can shift a Retina capture. Matching and assembly
run on a serial actor. Infer one axis from the first unambiguous pixel
match so the user can start at either end or in the middle. A turn onto
another axis would leave missing corners. Track the viewport position
even when retracing an earlier region. Join inside the moving part of the
overlap to keep fixed headers and columns at the edges. Ambiguous matches
leave the last accepted frame intact. A limit of 48 million pixels or
32,768 pixels along the capture axis bounds the assembled bitmap. Done opens a
scrollable document at native point scale. Cancel discards the strips and
returns to the first frozen frame. No injected input or recording stream.

Small, low-contrast digits can escape automatic detection. Use a solid,
opaque rectangle by default. Automatic redaction is an explicit choice
and uses the same opaque renderer on detected boxes. The editor retains
mask coordinates for Undo, so removing one mask cannot restore stale
pixels from an older patch. Copy, Download and OCR use flattened pixels.
The existing blur action identifier preserves stored arrow bindings.
