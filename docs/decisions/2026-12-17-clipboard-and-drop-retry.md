# Preserve remote copies and stop after an interrupted Unicode paste

A request for clipboard data can start a transfer from another Mac.
`Pasteboard.snapshot(of:)` checks the board and every item's advertised
types before requesting any bytes. A remote marker or an ownership change
cancels the snapshot. Only an empty board can produce an empty snapshot,
because restoring one clears the board.

Agent skips its simulated Copy when preservation is unavailable. It checks
again after the copy settles so another device's text cannot become agent
context. Shot leaves the board alone and reports a failed text copy.
History stops multi-paste before the first write if the snapshot goes stale.
These checks depend on the macOS marker and change count. The system offers
no atomic compare-and-write across processes.

Drop can retry a refused paste that sent no text. With a remote copy,
direct insertion outside the ChatGPT desktop app requires the focused
element to accept AXSelectedText. A rejected write leaves the take available
for Retry. There is no fallback keystroke into an arbitrary editor.

After the first successful Unicode post, the original process ID cannot
identify the same conversation or caret. Replaying a take could duplicate
its prefix or send the rest to another chat. On interruption, Drop reports
partial delivery, keeps the full take in History → Drop once, and offers
neither text nor audio Retry. This applies to processed text, raw transcript
recovery and an interrupted manual Retry. The notice reports a failed
history save when storage is unavailable. It contains no dictated text.
Posting an event cannot prove that the receiving app rendered it.
