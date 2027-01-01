# Let people try each feature before setup

People may open Whytap without knowing whether dictation, notes, the agent
or Edge will be useful. A question at launch made them choose before seeing
any results. Give each feature a page. Keep Continue in the same position
and show the effect even when the user has no keys or microphone access.

The two call simulations made people practice controls before learning
what they would get. Keep a short explanation and an illustration on
each page. Show when recording starts and stops, where decisions come
from, and a concrete project question the agent can answer with the
right connections. Only Drop and To Do use live input in the tour.

Decide whether to offer a language model separately for each feature.
Someone who chose transcripts only can still add summaries later. The
agent has its own model with tool support. A missing speech model or a
disabled feature alone should never produce a request for another LLM.

Optional setup belongs to the feature where it started. On completion or
deferral, return to that page so the user can try it immediately. Remember
only navigation across a restart. Reopening the tour through
`whytap://show/onboarding` leaves the first-run bookmark alone.
