# Keep Edit aligned with the verified draft during scrolling

One missed reply from Accessibility used to retire the offer or stop
the recording watcher. A timeout or missing focus value can now be
checked again on the same element. Hide unverified ink in the meantime.
A different application, window or editor still fails the focus check.
The original ten-second deadline, speech processing and posting checks
stay in force. No measurement can initiate a request or a write.

In a Chromium contenteditable, two block paragraphs can count as ten
UTF-16 units in the field but only nine in its text markers and selected
range. Require one missing separator per boundary, a marker length for
every child group, and an exact sum. Read the requested range and compare
the reconstructed sequence with the dictated text. Reject ambiguous
interior endpoints. Verify the mapping again before selecting and check
the resulting selection. A real line feed already in the marker range
keeps its own offset.

For display, match adjacent static text nodes from the caret back through
the verified text. Reclip existing rows when the visible area moves across
them. For long ranges with letter positions, find the visible rows before
measuring their ends. The previous Drop's measured end can survive a
change to a clipped vertical inset at the same paragraph width.

When Chromium supplies only frames, the text and its parent can report
the exact same viewport at many intermediate scroll positions. Keep
the line advance from before paste and use the revealed end of the last
line as the initial estimate. Observe vertical wheel movement over the
field while its offer or recording watcher lives. For Codex, follow
[Chromium's macOS wheel conversion](https://chromium.googlesource.com/chromium/src/+/main/components/input/web_input_event_builders_mac.mm)
for continuous input and its
[Cocoa tick size](https://chromium.googlesource.com/chromium/src/+/main/ui/events/cocoa/cocoa_event_utils.h)
for a discrete wheel. In a two-row field a 40 pt tick can move only 30 pt.
Match the [scroller limit](https://chromium.googlesource.com/chromium/src/+/main/cc/input/input_handler.cc)
per discrete event. In the same field continuous input can move farther
than one viewport. Bound the offset by the measured paragraph and
recalibrate at either visible edge. A scrollbar
drag or a programmatic scroll between identical clipped frames can still
be invisible to Accessibility. Leave host accessibility settings alone.
This path needs no screen capture and stores no scroll history.

## Compact Codex fields

Two visible rows at a 15 pt advance can hide the first row and both
vertical insets. A condensed 10 pt face can then match the widest
frame while wrapping words onto the wrong rows. In the reproduced
case the last visible row measured 271 pt and the old fit gave 141 pt.
When Codex has supplied neither a font nor tracking, try fractional
body metrics before the generic fit. The enclosing width and the
measured line spacing still constrain the result. Reuse the same
advances for a changed word. A fully hidden row contributes no stroke,
even if the underline itself could extend into the panel.
