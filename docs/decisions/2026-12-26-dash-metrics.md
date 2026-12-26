# Keep Dash independent of Tasks

Dash keeps the custom HTML and native metric layouts, independent window
sizes, live updates and local collectors. The task attachment experiment,
its sharing links and feedback transports are retired. Neither the task
interface nor coding tools offer those operations.

Earlier local builds saved attachments and comments in the Planner archive.
Keep their fields as opaque values only on disk. When rebuilding tasks from
the editable tree, copy those values by task ID from the latest locked
archive. This keeps an ordinary task or calendar edit from discarding old
data or restoring a field removed by another writer. The offline helper
already merges edits into existing JSON objects. Task lists, commands and
links cannot return these fields.
