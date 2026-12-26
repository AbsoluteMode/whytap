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
Server status needs a separate gesture to connect. Keep the plain text
checks separate from optional HTML so custom styles cannot hide them.
