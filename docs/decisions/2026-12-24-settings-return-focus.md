# Return keyboard focus when Settings closes

After the last Settings window closed, macOS could leave Whytap active
with only its passive island visible. Drop then captured Whytap at the
start of the next recording. The system alert sounded when the paste
shortcut reached a window without an editor.

SettingsWindowController remembers the foreground application before
activating Settings. While the window stays open, each switch to another
application updates that reference. A tab change inside Settings keeps it.
The controller releases the observation on close. On the next main queue
turn it checks that Whytap still has focus, Settings has stayed closed,
and no other window needs the keyboard. It then asks the last application
to activate if it is still running and visible.

A hotkey can arrive before activation finishes. Drop first respects the
native editor and the Paste responder of an active Whytap window. If macOS
still lists Whytap without a receiver, Drop checks for an external editor
whose process matches the system's focused application. A pending transfer
from Settings can supply the destination while it is in progress. The
transfer ends on deactivation, another key window, reopening Settings or
a rejected request.

Drop binds that destination at the start of the recording. History can
capture its own app without changing the target for processing, insertion
or recovery. Before sending the paste shortcut, Drop checks that a Whytap
panel has not taken keyboard focus from the destination.

With no recipient in Whytap, sending a shortcut would produce an alert.
Keep the finished text for Retry. Only that explicit action can bind a
previously unaddressed take to the newly focused application. A take with
a known external recipient stays bound to it throughout Retry. Sending a
second copy after a keystroke has already gone out could duplicate text.
