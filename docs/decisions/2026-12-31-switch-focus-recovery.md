# Recover Type Helper after a Whytap window gives up the keyboard

A Whytap panel can close with the same application still in front.
If the last focus notification reports the outgoing window, the session
can stay local even after the other application receives the keys.
The keyboard tap skips external input in this state, including the check
for another panel. A synthetic test reproduces the missed correction by
supplying this sequence of focus readings.

Check again on the next main queue turn after a blocked resignation.
The existing 0.2 second layout poll covers a missed notification. Inspect
focus only when the route still blocks external typing and the controller
is working. Keep the tap lock free while asking AppKit. No extra
Accessibility call runs on ordinary keystrokes.

Keep local windows, Secure Input, competing switchers and unknown owners
protected. Reuse the usual app exclusions and focus transition to discard
the old word and undo. The diagnostics report the route and count recoveries
without storing text.
