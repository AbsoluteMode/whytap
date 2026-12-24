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

Redirecting a completed dictation to a previous app could put words in
a different document. Returning focus at close lets the user choose a
different field before starting Drop. The normal target checks still apply.
