# Keep model handoffs with their tasks

A model report belongs to one task. Storing it in the Planner archive keeps
its lifetime tied to that task, including History, and avoids populating the
personal Dash picker. A personal board can still be attached by ID. The two
fields update independently under the same lock.

A local link identifies the current report by task UUID. A personal link
from Tasks carries both identifiers. Resolving the exact attachment prevents
an old message from opening a different board after detachment. Only a
targeted task read returns the report body. The drag carries the URL as
plain text and a URL so the user can add feedback before sending.

Any website can open a custom URL. These routes only display local content.
Server status needs a separate gesture to connect. The task opens as one
interactive file so the reader sees the result and can check it in place.
Use one offline view and isolate the layout styles from any supplied notes.

Older builds reject the whole Planner archive if a handoff lacks a nonempty
result. Encode a fallback with a generatedResult flag for HTML-only files.
Hide that fallback on read and retain text that the author supplied.
