# Interface decisions

## Voice orb · 2026-12-23

Keep the dark center visible even in the compact island. Three ribbons
of light share a fixed footprint. Loudness bends the strands and lights
them up. Recent accents change how fast the wave travels so a quick,
quiet phrase can still look quick. Pauses soften the light. Drop uses
silver on black and dark strands on light backgrounds. Agent uses pink,
violet and blue. Reduce Motion holds the folds still and varies brightness.
Idle and text entry keep their existing rings.

## Drop Edit · Silk · 2026-12-21

Use the same Drop gesture for a follow-up. Keep attention in the editor.
While the draft is eligible, show the current Drop shortcut beside Edit
in the idle island. Use a matte graphite keycap with a fine rim. Prefix
hold bindings with Hold and leave toggle bindings unprefixed. Let the
drawer and active tasks take precedence over this passive hint.

While the user speaks and the model decides, a continuous reflection
moves across the underline beneath the verified draft. The gradient runs
from berry through orchid, violet, blue and azure to teal. Taper the ends.
Use 1.5 pt on Retina displays and 2 pt at 1× where the row spacing permits.
The host editor draws all letters and its own selection.

Once the answer arrives, fade unchanged lines and contract the strokes
under the words being replaced. Remeasure after the native paste. Open
each new stroke from its center, let a pale glint pass, then fade. An
addition opens only under the new words. A deletion ends on the old side.
An unchanged result skips the glint. Reduce Motion keeps the strokes still.

## What's New window — 2026-11-24

Opens once after an update and from the version in Settings. 440 pt wide, as
tall as its list up to 740 pt, then the middle scrolls. Settings tokens,
following the system appearance; a transparent title bar with the close
button only. A mono caption ("WHAT'S NEW", or "WHAT'S NEW SINCE 2.2.25"
after a jump over releases), then the onboarding's serif at 34 pt: "Whytap"
and the version in italic. One card per release (14 pt radius, hairline
border); with several releases each card has its version above it in mono.
A row is a 28 pt accent-tinted tile with an SF Symbol, a 13 pt semibold
title, a 12 pt secondary body and, when the item has one, a quiet accent
action ("Open Models ›") that opens that Settings tab. The first row of the
newest release carries its clip at 368 × 207 pt above the text: the still
frame at once, the silent loop over it, the still frame alone under Reduce
Motion. One primary button on the right, Got it (Return); Escape and the
close button do the same. The window comes up with the keyboard at the
Settings level, so it is never under Settings or another app's window.

Why: a person who just updated wants to know in a few seconds what is
different. Five short rows are read at a glance, one clip shows the main
change at work, and one button ends it. The look is Settings', because the
window belongs to the app's ordinary surfaces, with the serif headline as
the one thing shared with the first launch. See
`.project-docs/decisions/2026-11-24-whats-new-window.md`.

## Server window — 2026-11-22

The person comes to connect their own server and say what runs on it. First
they see the address and each model with its type and whether it works; then
they add or fix a model and save once. Direction: the maintainer's "one
window" request (REV 6 mockups approved before wiring).

- The Custom server tile and each server's tile open a 600 pt sheet, not the
  inline key form: title (the server's address name, or "Add your server"),
  one 11.5 pt line on what fits, then two inset groups. Connection: Base URL
  and API key as labeled rows (88 pt label column). Models: one row per model,
  "+ Add model" as the group's last row, an explanation under the group.
  Footer: Remove server (existing only), a one-line summary, Cancel, Save.
  Why: one object, one window, one Save.
- No name field. The title and the tile show the address
  (`ServerEndpoint.displayName`). Why: the name was useless and drifted.
- A model row is a monospaced name field with a ▾ of the server's
  `/v1/models` inside it, a 176 pt LLM/Transcription segmented control, a
  104 pt status column (reserved even before the first check, so rows line
  up) and ×. Status: spinner + Checking…, green Works, red Failed with the
  server's reason as a full-width line under the row, orange Not checked.
  Why: the type and the result sit next to the model they describe.
- Save is disabled while a row is checking and turns into Save anyway when a
  failure is on screen; the summary says what Save anyway does in red. Save
  errors use the same summary line. Cancel is the cancel action, Save the
  default action.
- The connection and model groups scroll past 460 pt and shrink further
  when the window has less room; the title and the footer keep their height.
  Why: a long model list must not push Save off the screen.
- A typed key that was already sent is cleared when the address moves to
  another server, with "The key was typed for another address. Type it
  again to use it here." under the field. Why: a key goes to one server.
- When the address moves to another server and no key is typed, the key
  field reads "Optional" with "The saved key stays with the old address.
  Type it again to use it here." under it. Why: the saved key is not sent to
  another server, and the user should know before Save removes it.
- Colors are the shared Settings tokens (status green/red/orange, row
  separators, card groups) in both appearances; no new tokens.

Offscreen renders cover new, two models of both types, a failed check, a
new server's first check and 16 models (scrolling) in light and dark, plus
the tiles. Real pointer,
keyboard focus order and VoiceOver in the installed app remain acceptance.

## Edge commands — 2026-12-23

General previews Notch and Edge with a display glyph on each segment.
The thumb follows the selection. Arrow keys move the selection and focus.
In Edge, General names the idle effect “Dim edge light when idle”. The compact
eye moves to General as “Show tools on hover” so a hidden fan can be
restored without switching modes. Both modes use the same saved choice.
The resting light is 4 × 30 pt, parallel to the selected edge and 2 pt
inside the work area. A thin dark outline keeps it visible on light
backgrounds. The menu bar and a visible Dock keep their space. The center
can approach to within 24 pt of each corner. The tools turn inward.
After 110 ms of hover the stroke opens into the standard 48 pt Whytap ring.
The pointer target extends 17 pt into the display and stays active through
the movement. The ring center stays clear until a command is active.
Each glass button is 32 pt high and fits the title, icon and available
keycaps. The fan wraps into rows or columns as needed. All labels stay
horizontal. Crossing a gap keeps the fan open and lets the app underneath
receive the click.

During a meeting, the recorder's recent audio levels extend inward from
the resting light. Silence leaves the light steady. Show a pause mark
instead of the waveform when paused. On the left and right edges, the
waveform spans the full height of the light. Keep Stop and elapsed time
together in a 90 × 32 pt panel, visible whether tools are open or closed.
Reserve its position before placing notifications. Only the Stop button
ends recording. Hide Record in the fan and search until recording ends,
preserving the saved order and key assignments.

Hover brightens a button and grows it by about 10% toward the desktop.
Its neighbors stay still. The hit area includes the enlarged part.
Pressing increases contrast. Unavailable tools stay dim. Reduce Motion
skips both movement and enlargement. Clicking the idle light or the center
of the ring opens Settings directly, even with hover turned off. When a
command is open, clicking the ring still closes it. Dragging by 5 pt or
more moves the light and snaps it to the nearest edge on release. The
display choice stays intact.

Island panels use the insertion point to show where typing will go.
Focusing a field leaves its background in place, so opening Case or Tasks
doesn't draw a bright outline above the list. Hover brightens the field.
A rejected entry keeps its error feedback. Keyboard focus on buttons and
rows changes the fill or the icon brightness. Selection marks still show
which items are selected.

The fan follows Toolbox until customized. Show up to five commands and a
separate plus, with a small scroll indicator when more commands are available.
Scroll one command at a time. Keep the host and the opening direction stable.
Hold or drag a card to lift it. Slide the intervening cards one place
toward the vacancy. Mark the insertion point with a dashed outline.
Keep the card opaque and within the command area as the pointer moves
or the list scrolls. A straight vertical drag follows the rows even
when the fan curves away from the pointer. On either vertical edge, pause
over the first or last visible command to scroll during a drag. Increase
the pace toward the outside of that row. Stop when the pointer leaves
it or reaches the end of the list. Release over a command or between
two commands to save. Escape or release outside to cancel.
A secondary click opens Set Hotkey and Remove from Edge. The plus opens
Edge shortcuts. Keep tool selection and hotkey recording separate.

Open the fan with a focused 184 × 32 pt search field. Use the command
cards’ dark tint, 10 pt corners and gentle hover. Make the field opaque
so text underneath cannot show through. Use a white loupe, text and
insertion point. Soften the placeholder to distinguish it from a query.
At the top the field shares the ring's band. At the bottom it sits above
the highest row. On either vertical edge it leads the column.
Keep the field still as matches change. Arrow keys highlight a saved card
even before typing. A query replaces the cards with up to five results
and moves the scroll indicator from the plus to the field. Give the
selected card a lighter fill. Only a nonempty query changes the ring
to × so the idle ring still opens Settings and can be dragged.
Clearing the query restores the saved viewport. Dismissing search while
hovering leaves a compact loupe to reopen the field.

During dictation the ring follows the voice level. When voice editing is
available after a verified paste, place the Drop key and Edit beside the
light in one short, passive label. The resting light is red while recording
a meeting and amber while paused. The timer also turns amber on pause.
Opening tools next to a completed answer moves that answer toward the
center of the display.

On meeting detection the existing Edge light signals a pending request.
Keep the title and countdown together in a 290 × 52 pt dark ribbon.
Place the seconds beside a thin bar under the title. Take notes is light
and Skip is secondary. A reconnect offer widens to show the gap, Notes for
a new meeting, Reconnect for the previous one and Skip. On narrow displays
the buttons move below the countdown at their original size. A manual
request while the feature is off asks to enable Meeting Notes.

Center each card on the light along the selected edge. Move only as far
as the visible display bounds and other surfaces require. A live speech
strip reserves space for the whole line until input ends.

Use the edge facing the light as the fixed side of a detached card. Keep
its final pointer target during entry. Notify grows inward on hover, including
its hit area. Secure Input shakes only its icon. History, Calendar and To-do
previews start beside their row. A timer tick, streamed word or layout update
leaves the current presentation in place. Reduce Motion skips the pulse,
travel and expansion. Keep labels and the remaining time readable.

| Concurrent activity | Presentation in Edge |
| --- | --- |
| Voice and meeting recording | Voice animates in place. The transcript grows inward. Stop and the timer stay together, clear of the transcript. |
| Fast or Smart and a keyboard layout change | The panel and highlight move together on entry. Only the highlight changes position on repeat presses. Mode and keyboard layout feedback expire independently. |
| Notify during any of these | One measured card sits by the ring or alongside the open tools. The existing message queue advances independently. |
| Agent answer and dictation | The question and response share one card. The same ring shows listening, live words, processing and insertion. The reply stays open. When Close is available, center a plain × in the existing 48 pt target and show the Esc key below it only while Escape can close the answer. |
| Agent answer and a tool | The answer and the tool have separate hit areas. Optional row previews yield to the answer. |
| Meeting, Case or Switch question | Each request has its own measured area. Its controller owns the decision and any countdown. New speech and passive messages cannot accept or dismiss it. |

A brief amber bolt marks Fast. Two small stars glint in sequence around
the Smart symbol. Keep the effect inside the selected segment so both
labels stay readable. Reduce Motion shows the final selection immediately.

A 12 pt gap separates the active ring and the input capsule. Agent text has
a 248 × 36 pt field with a centered line, a matching placeholder and
horizontal scrolling. Live speech grows inward up to 360 pt wide and leaves
12 pt after the text. Side anchors stack cards above and below the voice
line. At the top and bottom the timer and Notify can sit on opposite
sides of the orb. The
transcript and larger cards extend toward the center of the display.
Near a corner or on a short display, the next card can use a free column.
The usable display frame excludes a visible menu bar and Dock.

A shortcut opens its command directly. The ring carries its symbol while
the card is open. The top-level Back button, Escape and the ring dismiss
the command. A nested Back stays within that tool. The outgoing card keeps
its contents while fading out, including when another command opens quickly.
The tool grid, Search all tools and More tools belong only to Notch.
The plus button still edits Edge shortcuts.

Keep the input and output language lists at the same height and preserve
native names and variants. Use a globe for input and a text box for output.
Duplicate terms keep the edit visible with the explanation by its field.

Put the History back button and three tabs in one row. Keep up to five results between this row
and the hints. Reserve a separate line for the paste target. Escape clears
marks before dismissing the drawer. The calendar picker fits its connected accounts.
In Tasks the input replaces Add a step while a subtask is being entered.

A card measures its own contents. A short brightness control and an empty
task list take only the room they need. The recording timer, attached
requests and notifications use the remaining space. Keep the hover icon
for secure input under the pointer when the label opens.

Each panel enters from the ring in one motion with its background.
A brightness track extends along its length, lists travel 8–13 pt, and
editable fields move without scaling the text. Entry takes 200–270 ms.
Reduce Motion places the content directly. Launches of separate windows
briefly show their symbol. Capture and Quit skip that feedback.

## More tools in Hover — 2026-12-16

- Each 30 pt capsule retains its symbol and name. The main button launches
  the tool. A separate circular plus at the right adds it before Settings.
  The footer explains the action under the pointer, including Quit Whytap
  and Add Quit to Hover.
- Reserve 25–27 pt for the plus. The symbol fits a 13–18 pt square, sized
  from the column and the title. A two-word title can wrap between words.
  Hover and press leave all three columns and the glass panel in place.
- Only the active side highlights. Pressing darkens it. The plus switches
  to a light disk with a dark glyph on hover or focus. Each native button
  has its own focus ring and accessible name. Reduce Motion skips the fade.
  A tool marked Soon cannot launch. Its plus still controls placement.
- Bind Hotkey replaces the capsule in place. The strip above the grid names
  the tool or explains a conflict. One or two keycaps and the 21 pt cancel
  and confirm buttons fit in a single column. Longer combinations extend
  over one disabled neighbour, to the left in the last column. The rounded
  outline clips to the capsule. Rows and panel bounds stay fixed.
- Hovering the main button shows saved keycaps beside the description in
  the strip. Moving onto the plus or away from the tool clears them.

## Set Hotkey in Hover — 2026-12-15

- The selected capsule becomes a 62 pt recorder in its 68 pt row. Its
  centre and column width stay fixed so the rest of the grid stays still.
- A keyboard symbol and “Press keys” give way to live keycaps. On release
  the same cell shows Cancel and a cyan checkmark in 26 pt targets. The
  footer names the tool because its title is temporarily hidden.
- A conflict turns the outline orange, dims the unavailable checkmark
  and names the owner in the footer. Pressing another chord retries.
- Each button highlights on hover, darkens on press and has a separate
  keyboard focus ring. Reduce Motion skips the 150 ms crossfade.
- Updated 2026-12-16. Only the capsule under the pointer shows keycaps
  2 pt above it. They disappear in the gaps, while editing and on close.
  Switching tools replaces the hint immediately, without a crossfade.
  VoiceOver includes the shortcut in the tool description. Long shortcuts
  scale within the column. The overlay leaves all hit targets in place.

## Toolbox: tool hotkey and selected tile — 2026-11-22

The user selects a tool in Toolbox and wants to give it a key there, then
change the tool's settings below.

- A selected tool pins its title row and a Hotkey block above the scrolling
  tool panel: a soft hover-tinted band with a keyboard glyph and "Hotkey"
  ("Extra hotkey" for Record), and on the right Set (tinted), or the keycaps,
  Change and a remove glyph. Recording shows dashed live keycaps, a hint and
  Cancel; a conflict turns them red with an orange warning line and keeps
  recording. It saves without a Save step.
- Selected tile: 20 % accent wash on the circle, accent symbol, semibold
  label-color caption, no outline. Keyboard focus is a 2 pt accent ring 4 pt
  outside the circle; focus a click gives draws nothing. Why: the system
  click-focus ring drew a thick rectangle around circle and caption;
  ring/solid variants were rejected because a ring reads as focus and a solid
  fill as an "on" state. Hover and press anywhere on the tile tint the circle
  with MacButton's 10 % / 18 % label-color highlight; hover also lifts the
  caption to the label color. Tiles stay draggable: the feedback is observed,
  never a gesture (`2026-11-22-toolbox-tile-drag.md`). Variants and reasons:
  `.project-docs/decisions/2026-11-22-toolbox-tool-hotkey.md`.
- Offscreen renders cover the minimum content size in both appearances; the
  live focus ring and VoiceOver remain installed-app checks.

## Shared Speech and LLM rows — 2026-11-22

- Models opens with two cards, Speech ("Drop, voice, Meetings") and LLM
  ("Text features"), each a single model menu that sets every feature
  of its kind. Subtitles keeps its own card below them.
- The menu label tells the whole state in one line: "Choose a model",
  "ElevenLabs · scribe_v3_live", "Anthropic · claude-opus-5 · 1 custom",
  "· 2 not set", or "Mixed · 4 custom". A card with no model or with features
  still unset keeps the orange setup contour.
- Under the menu, one line per feature the pick could not serve, with the
  reason ("Agent: no tool support · kept …"), and "Checking…" while the single
  probe runs.
- "Advanced · a model per feature" (chevron, collapsed by default) holds the
  former per-feature groups. Since 2026-11-24 the Agent is one card like Drop
  Smart and Meetings: Speech (the Agent voice route), then Text. It starts expanded for Mixed, a link
  to one feature, and "Show" for features without a model.
- Re-picking with custom features asks in a native dialog: Keep custom models
  (default), Replace them too, Cancel; the message names those features.

See the [shared model rows decision](../.project-docs/decisions/2026-11-22-shared-model-rows.md).

## Search row — 2026-11-22

- A third card under Speech and LLM, laid out like them: "Search" with the
  caption "Agent web search" and one menu. The label is what the Agent uses
  now: "Anthropic · built-in", "OpenAI · built-in", "OpenRouter · web",
  "Tavily" or "Off — add a Tavily key".
- The menu offers the Agent model's built-in search (when it has one) and
  Tavily, with a checkmark on the current one; without a Tavily key it offers
  "Add a Tavily key…", which opens API keys.
- Under the menu, "Follows the Agent model: <provider> · <model>." names the
  model the search follows (the Agent can keep its own model while the LLM row
  shows another), then one line names the price and who bills it. Off keeps
  the orange setup contour and turns the price line orange.

See the [provider web search decision](../.project-docs/decisions/2026-11-22-agent-provider-web-search.md).

## History · 2026-12-25

- Back and the three tabs share one line. Underline the active name and
  flank it with the available directions. Each arrow opens the adjacent tab.
- Keep five entries in view. Place time below the title and the thumbnail
  on the right. Keyboard focus uses a short leading mark and stronger text.
  Pointer hover changes the text. Leave the row surface clear.
- Show the vertical navigation hints beside the active entry's time.
  The pressed arrow briefly brightens. Reduce Motion keeps geometry fixed.
  Keep titles and arrows monochrome during tab changes. The saved Drop
  marker, numbered selection badges and clipboard previews retain their colors.
- Put click and ⌘-click hints on one line. Show the paste destination and
  Enter together below it. Omit this line without a target.
- Open on the newest entry. Left and Right switch tabs without wrapping.
  Return and keypad Enter paste. When showing a saved dictation, respect
  its requested ID even if it has since been deleted.
- ⌘-click marks rows. A numbered badge shows the order without filling
  the row. A click copies the marked set and clears it. Escape clears
  marks before dismissing the drawer.
- Keep pointer instructions as plain text (see the
  [decision](../.project-docs/decisions/2026-11-22-history-hint-keycaps.md)).
  Without marks, click copies one entry and Enter pastes it.
- Marked rows stay marked while switching Agent, Drop and Clipboard, so text
  and files from different tabs can go out together in mark order.

See the [History multi-paste decision](../.project-docs/decisions/2026-11-22-history-multi-paste.md).

## Structured agent answers — 2026-11-21

- The first line of the answer stays in view when the turn completes so the
  reader sees the conclusion immediately. The Markdown viewport scrolls in the
  space left by the title and action cards.
- Comparisons use a header and horizontal row separators when up to three
  columns each have at least 72 pt. Record cards keep the name and its labeled
  values together when a grid is too narrow. VoiceOver reads each row as one
  item, beginning with its name.
- After eight rows, a full-width button reveals the remaining rows beneath it.
  The button stays in place and has visible hover, press and keyboard focus.
- In Edge, keep the icon and title of each suggestion on the left of an
  inset row. The selected row has a lighter fill. Separate the keyboard hint
  on the right from the clickable title. Reserve the widest configured hint
  so the title stays in place as the actions change. In Notch the hint
  remains to the left of the selected suggestion.
- Note and Warning use a tinted surface, a text label and an icon so their
  meaning is available without color. Code and source cards retain their
  existing controls.

See the [structured answer decision](../.project-docs/decisions/2026-11-21-structured-agent-answers.md).

## Recording wing width — 2026-11-16

Drop and agent voice open a compact wing fitted to `listening…` and the
provider mark. The right edge follows the width of the letters as they appear
and holds its furthest position through pauses and shorter revisions. At the
width limit the line scrolls to keep its newest letters visible. The letters
and their particles use the space up to the capsule edge, with a 1 pt inset.
During a correction, the reader's attention stays on the word being dictated.
Only first reveals at the advancing edge use particles. Earlier corrections
appear legibly in place. In a full wing, any scroll adjustment tapers to zero
at the current word. Reduce Motion fits each visible transcript update immediately.

## Live and editable screenshots — 2026-12-26

The empty built-in Agent composer offers a mint **Live** button beside
the placeholder. Typing restores the full text width. The nonactivating
364 × 62 pt panel sits 20 pt above the bottom of the selected visible frame.
Keep microphone state, a short transcript or status and Stop visible.
A recoverable error replaces these controls with Retry and Close.
The island owns the full answer and all approvals.

A Shot preview fits the answer width. Enlarge opens a popover. Undo and
Redo sit on the left, Copy and Save on the right. Narrow cards retain
symbols, accessible names and help. All controls show hover, press,
keyboard focus and disabled states. Both panels handle the first click
while another app stays active.

## Agent voice model mark — 2026-10-22

The user speaks to the agent and wants to recognize the selected model's author.
First keep the transcript legible; the small mark identifies who will answer.
They explicitly chose the existing star beside the voice ticker, not new UI in
the model list. Keep the 15 pt mark in the 16 pt slot, existing gaps and capsule
measurements. The mark is an accessible labelled image, not a button.

- Model-author identity follows the exact Agent route, independent of an
  OpenRouter hosting-provider pin. Google search and Drop keep their own marks.
  Unknown/Auto OpenRouter authors use the existing router mark rather than a
  guessed company logo. No routes or preferences change.
- Bundled prewarmed artwork is immediate. Optional background cache refresh has
  no spinner, error banner or layout change; failed/offline refresh keeps usable
  artwork. A completed old download cannot replace a newly selected model.
  Reason: a decorative asset must not delay voice capture or change the task.
- Flatten logos to neutral 72% white using source alpha, preserving source aspect
  ratio. On black, the opaque mark has 10.54:1 contrast; the existing pulse's
  dimmest frame remains 3.91:1. Reason: colored source artwork must remain legible
  in the black voice capsule and must not become differently tinted company marks.
  Only model-author marks use this neutral mask; Drop/Google search retain their
  previous alpha wash and colors. Perplexity uses a 3-unit contour instead of its
  1-unit source line so the symbol remains visible at 15 pt, including after refresh.
- Keep the existing Core Animation pulse (scale 0.94–1.08 and opacity 0.58–0.96,
  1.15 s autoreversing). Reduce Motion removes scaling/pulsing and parks at 0.78
  opacity (6.51:1 for opaque mark pixels). There is no new animation, focus stop,
  hover target or keyboard action.

Verification uses native offscreen voice fixtures at 180/280/400 pt, both
appearances and Cyrillic transcript text; component tests cover pulse/reduced
motion, author selection, stale-download rejection and warm/offline cache paths.
Physical voice, system Reduce Motion and VoiceOver remain installed-app acceptance.
Assumption: the supported author marks are recognizable at 15 pt; the user can
confirm that in the installed voice ticker. Static OpenRouter image paths may
change; bundled fallbacks protect the voice experience.

## Screenshot inline text — 2026-10-29

The user comes to place text at a chosen spot on a screenshot. First they see
an insertion caret where they click. Then they type/edit in place or grab a
separate move handle. This supersedes the toolbar label field described below.

- Text clicks create a native transparent NSTextView at that point; clicking
  an existing label places the caret. Why: placement must precede typing.
- Text selection and cursor gestures stay in the text; only a separate 28pt
  handle drags the object. Why: editing must not accidentally move the label.
- Hover outlines the text and reveals the handle; selection/editing retains it.
  The handle uses a white surface, black icon/border, darker hover/press and a
  separate focus ring. It stays outside the text when space permits. Why: the
  drag target must be visible and reachable without covering the caret.
- Tab reaches the handle; arrows move the label and Return edits. Native text
  undo and input methods remain with NSTextView. Why: keyboard actions follow
  the current focus rather than activating assigned screenshot tools.
- Return commits and copies/exits; Shift-Return adds a line. Escape restores the
  current edit; empty labels add no undo step. Export commits live text first.
  Why: preserve the existing finish shortcut without losing the current label.
- Text wraps at the crop's right edge; editor/export share font and measurement.
  All chrome is separate from flattened annotation rendering. No animation is
  introduced, including under Reduce Motion.

Generated unshown native fixtures and keyboard/mouse dispatch tests cover these
states. Physical pointer, input-method and VoiceOver acceptance remains on the
one installed app after builder promotion; fixtures do not prove live capture.

## Screenshot shortcut pairs — 2026-10-26

The person comes to annotate a region and configure four quick tools without
leaving the editor. First identify which arrow belongs to each tool; then use
the physical key or click its pair to change that assignment.

- Enclose each 16 pt tool icon and 22 pt HotkeyHintView arrow keycap in one
  57 × 30 pt native button, with 11 pt gaps between buttons. The group is
  261 × 30 pt. A shared solid border and adaptive background make membership
  visible at rest. Why: on 26 October the user could not tell which adjacent
  icon belonged to which key in the equally spaced dashed-square layout.
  This supersedes the separate square/keycap click targets from 21 October.
- The icon and keycap share one click, drag/drop and keyboard-focus target.
  Whole-pair hover and pressed fills, valid-drop emphasis and native focus
  rings cover the same bounds. Keycaps add no focus stop and pass events to
  their button. Busy disables the button/menu/drop and dims the keycap;
  disabled hover has no response. Why: the grouping must also explain where
  clicking works, without a dead area over the visible key.
- Clicking anywhere in a pair opens its native assignment menu and Reset this
  arrow. Dragging replaces only the destination and saves immediately. Physical
  keys execute actions. Defaults, custom assignments, migration, Screenshot's
  priority over Agent, text navigation and Command-Z remain unchanged.
  Why: this correction addresses readability rather than shortcut behavior.
- Keep the four pairs together while surrounding toolbar controls wrap. Use
  existing AppKit materials/semantic colors; add no animation. Why: stable
  grouping remains readable on narrow displays and with reduced motion.

Native offscreen toolbar renders cover 320/390/768/1024/1440 pt in light/dark
appearances; 390 pt also covers hover, pressed and disabled states. Synthetic
hit tests cover both icon and keycap within each button. Measured idle border
contrast is 3.31:1 light / 4.06:1 dark; symbol contrast is 5.66:1 / 4.96:1
against the rendered button background. Measurements decode the PNG through
NSBitmapImageRep and convert each sample usingColorSpace(.sRGB) before WCAG
luminance; raw Generic RGB channel values must not be treated as sRGB. The
render regression checks every enabled pair against 3:1 in both appearances. Physical dragging, menu/keyboard/VoiceOver
and installed-app acceptance remain
separate from these fixtures. Assumption: shared borders and larger inter-pair
gaps resolve the reported ambiguity; this still needs the user's live check.

## Screenshot toolbar and capture reliability — 2026-10-21

The user comes to annotate a screenshot, discover the available tools, then
copy or download the result. First see the crop and every tool on the main bar.
Then change the selected tool's settings in an adjacent accessory and finish
with the visible **Copy & exit ↩** action or Enter.

- Expose Arrow, Shape, Pen, Text, Blur, Numbered steps, Copy text, Undo, Redo,
  Download, Copy & exit and Cancel. Remove More and the Select/crop control;
  keep the initial area drag. Clicking the active tool again stops drawing
  and restores direct selection/annotation adjustment without another button.
  Highlighter, Spotlight, Pin above
  windows and Output size are removed, including their hidden commands and
  shortcuts. Why: the user chose a smaller annotation-focused tool set after
  reviewing every action; full pixel resolution remains automatic.
- Show Copy text with the text viewfinder symbol and the same
  native button, whole-area hover, pressed, focus and disabled behavior. It is
  also assignable to the four arrow slots without changing saved assignments.
  Why: on 21 October the user found a use for extracting screenshot text and
  reversed the earlier removal of this action. Recognize only the edited crop,
  show local progress, allow Escape and keep the editor on empty/error results;
  success copies plain text and exits. Why: the user can recover without losing
  edits, and text extraction follows visible Blur/annotation output.
- Blur uses text alone; Download uses its downward arrow alone with a tooltip.
  Why: the user explicitly removed Blur’s icon and Download’s label.
- Keep color, width, shape, blur mode and label input in `ScreenshotToolSettings`,
  a separate native child panel. It follows the main bar without moving its
  targets when tools change; the label field uses a second accessory row.
  Why: the user explicitly replaced the previous inline-settings requirement.
- Preserve semantic AppKit typography, popover material and the accented finish
  action. All buttons highlight their full area on hover/press; native focus
  rings and control behavior remain. Accessory controls gain a hover outline;
  disabled controls suppress it. Borderless buttons draw semantic foregrounds
  without inline-cell dimming; native offscreen Blur text contrast measures
  9.02:1 light and 6.73:1 dark. Why: interactivity and text must stay readable.
- Wrap main-bar controls onto more rows at the width where they stop fitting,
  retaining order, full hit areas and every command. Why: exposing more tools
  must not hide Copy or clip controls on smaller displays.
- Enter and the copy button both copy the selected area and exit. The button
  names the outcome and shows ↩ in its own square keycap via HotkeyHintView.
  Center the label/keycap group and both elements vertically; the hint passes
  clicks through to the same button. Why: the user asked to distinguish and
  center Enter. No passive instruction strip remains; errors,
  processing and download results still appear when relevant. There is no
  full-display Enter/double-click mode. Why: the user wants area capture only.
- Cmd-Z / Shift-Cmd-Z undo/redo edits from both panels;
  a focused text field keeps native text undo. Tab/Shift-Tab traverse enabled
  controls in both panels. Unknown editor keys terminate locally instead of
  bubbling back into the forwarding window. Why: outcomes and shortcuts
  must be discoverable and match macOS editing behavior.
- Capture the visible Hover before any focus/search/hover cleanup or island
  wake. Hold its current open/closed mouse latch until pixels are frozen;
  include Whytap's visible windows in the capture. Why: the user expects the
  same visible-state freeze as Apple's region screenshot.
- Repeated Screenshot activation preserves the current capture. Unchanged
  screen-parameter notifications do not cancel it; actual display layout or
  Space changes still discard stale pixels. Sanitized lifecycle logs record
  reasons only. A 10-second capture deadline releases activity and permits retry
  even if ScreenCaptureKit does not return; it ends before editing starts.
  Why: repeated hotkey events must not toggle the editor off or leave it stuck.
- Request filter content points multiplied by ScreenCaptureKit's pixel scale
  with best capture resolution. Why: the affected Retina display reports
  1728×1117 through the legacy display functions but has 3456×2234 source
  pixels; exporting lossless PNG cannot recover detail already lost at capture.
  PNG also records its original point scale, avoiding a double-sized Retina paste.
- Keep both bars below a display's top safe-area inset. Why: full-display crops
  must leave controls reachable on Macs with a notch.
- Draw the primary accent fill independently of window activation, choosing
  black/white text for the stronger contrast. Why: the floating toolbar is
  usually not the key window, but Copy & exit must remain the leading action.

The later 21 October tool reduction also supersedes the initially expanded
21 October catalog. The earlier single-row/More/inline-settings decisions below are historical and
superseded by this user request. No new animation is introduced; reduced motion
uses the same immediate layout. Offscreen fixtures and generated pixels provide
local verification; actual hotkey delivery and capture remain single-installed-app
acceptance after the designated builder promotes the reviewed source.

## Screenshot editor polish — 2026-10-20

The person comes to mark a screenshot and copy or download it quickly. First
they see their crop and a single toolbar row. Next they choose a tool, adjust
its settings beside it, and finish with Copy/Return or Download.

- Tools, contextual controls and export actions share a 42 pt horizontal row.
  Why: the user explicitly rejected settings on a second row. Keep system
  typography, adaptive popover material and semantic accent/label colors.
  Selected tools retain label-color text on an accent wash; accent-blue text
  on that wash had insufficient contrast in the native dark snapshot.
- Show only settings relevant to the active tool. Color/width use existing
  per-tool preferences; the label field is 160 pt. Why: the screenshot is the
  workspace, and tool configuration should stay nearby without a permanent form.
- Copy remains the accented primary action. Download has a downward arrow and
  explicit text, writes directly to Downloads and keeps the editor open with
  its actual filename. Why: file destination and success must be visible without
  a Save dialog or interpreting a Share symbol. Name collisions never overwrite.
- Return/keypad Enter copies and closes after selection; during Blur the command
  waits for the completed patch; during Download it waits for the file. Without a crop it copies the whole display and closes in one action.
  Return in the label field also copies/closes. Typing is preparation;
  click the screenshot to place the label first. The placeholder/help explicitly
  say that an unplaced label is discarded, keeping the requested one-Return finish. Failed processing stays open.
- No entrance, resize or tool-switch animation delays input; reduced motion uses
  the same immediate behavior. Busy state disables mutating/export controls and
  reports processing; Escape stays available. Copy and Download encode off the
  main thread. Fast Vision regions plus a bounded isolated-glyph atlas avoid accurate
  OCR’s per-build cold start; dark crops are normalized for detection only.
  Copy text retains accurate OCR as a separate action.
- Text masks have 3 px padded, subtly rounded edges; strength follows each text region’s height,
  rather than the selected area's dimensions or the median of other labels.
  Overlapping masks apply stronger blur last. Entire area covers every pixel.
  Why: avoid oversized smears while preserving the existing text/number contract.

Native offscreen fixtures cover the real AppKit toolbar in both appearances,
all main tool states and 640/768/1024 pt available widths; generated images cover region detection, crop/annotation
alignment, flattened pixels, unique downloads and keyboard commands. These
checks do not establish live capture permission, real clipboard delivery, physical
keyboard focus or perceived smoothness in the installed application. Those remain
acceptance after the designated builder promotes the reviewed source.

## Provider key tiles — 2026-10-21

Tiles, form actions and picker rows show full-target hover and pressed feedback,
with distinct keyboard focus. Disabled controls are dimmed and ignore hover.
Feedback is local to Keys & models; shared MacButton behavior stays unchanged.
Dark pressed overlays are capped at 8% to preserve small blue/white text contrast.

The person comes to connect a provider. First they see every available provider,
including OpenAI and Anthropic, then open its square to enter and check a key.
The chosen direction is the user's tile-to-inline-form request.

- Use square provider buttons in a responsive 2/3/4-column grid, with a 12 pt
  gap and 12 pt corners. Each tile is an independent provider connection, so
  its boundary has a purpose. Show the brand, provider name, speech/language
  purpose and key status even before a key exists. No decorative statistics.
- Clicking a tile expands a full-width form immediately below that tile's row.
  One form is open at a time; a thin accent outline marks it. Native keyboard
  focus has an outline too. Escape or repeating the tile closes it;
  closing returns focus to that tile. Input receives focus on expansion.
- Keep the shared system typography and adaptive Settings colors: 13 pt title,
  11.5 pt explanation and 11 pt tile status. Hover never changes geometry.
  Expansion is immediate, including Reduce Motion. At narrow widths the grid
  reduces columns and the form retains the full row width.
- As amended by the user on 2026-10-21, the inline form contains only the key
  field and Save/Remove actions. Remove is unavailable before a key exists;
  removal is direct, with no extra confirmation row. Custom endpoints retain
  required name/URL fields. There is no helper, permanent form status, Check now,
  Cancel or detailed error copy. Why: the user rejected technical explanation
  and explicitly requested two simple actions with a brief result notice.
- Save validates before persisting and disables competing actions with a small
  spinner. A rejected/unreachable check preserves the draft and old key. A
  successful save clears the draft. No model-assignment sheet opens from inline
  Save. The panel shows only Key accepted / Key not accepted for 2.5 seconds,
  anchored to the visible panel instead of scrolled content, and announces it
  to accessibility. Repeating Save resets the notice lifetime; the notice never
  captures clicks or shifts fields/buttons. Existing keys are never read back.
  A failed Tavily deletion uses "Couldn’t remove key" in the same brief notice,
  so a storage failure is not described as a rejected credential.
  Add-key entry points in Models open this same API keys surface.
- OpenAI and Anthropic are ordinary LLM providers for all text modes. Adding a
  key never assigns routes silently; model selection retains its own synthetic
  check. Why: the user rejected limiting API setup by individual features.

Native offscreen fixtures cover collapsed tiles and OpenAI, saved OpenRouter and
custom-server forms at 600/900 pt in both appearances. Shared token contrast on
tile surfaces is 17.01:1/14.58:1 for primary text (light/dark), 6.62:1/7.98:1
for secondary text and at least 5.59:1 for key-entry actions; selected-state
status text retains at least 5.98:1. Physical keyboard focus,
VoiceOver, actual key entry and live provider responses remain installed-app
acceptance; all automated transport checks use synthetic keys and stub servers.

## Searchable model selection — 2026-10-20

The user comes to choose a model without scrolling a long catalog. First they
see a focused search field, then matching model IDs under their provider.
The closed control retains the shared 30 pt popup label and existing widths.

- Open a 440 pt native popover with a fixed search band, 300 pt scrolling list
  and a fixed result count. Why: searching and browsing need no maintenance
  commands; the user removed Refresh models and Other model ID on 2026-10-21.
- Match every query term in any order, ignoring case, diacritics, width and
  separators. Split letters/digits: `qwen 27` and `qwen27` find
  `qwen/qwen3.8-27b`. Prefer contiguous matches within each provider. For a
  nonempty query, equally relevant models sort by newest catalog date, with
  unknown dates last; equal/missing dates retain catalog order. An empty query
  retains catalog order and provider groups never move. Why: relevance comes
  first, then recency helps choose between equivalent matches.
- Keep provider headings, current-selection checkmarks, cached-refresh failures
  and disabled unsupported models. A two-line model label and full-ID tooltip
  handle long names. Exact account/model pairs remain distinct.
- Show a secondary date line under each dated model: Anthropic `Released`,
  OpenAI `Created`, OpenRouter `Added to OpenRouter`. Why: their APIs describe
  different events, so a shared release label would mislead. Hide missing,
  malformed and Unix-epoch dates without a placeholder. Format the provider's
  UTC day in the user's date locale; dates participate in search announcements.
  Refresh older metadata caches once on opening, retaining offline results.
  No new controls or motion; the existing full-row feedback covers the date.
- Show OpenRouter's list price as one more secondary line under the date:
  `$1.25 in / $10 out per 1M tokens`, or `Free` when the catalog states zero for
  both sides. Why: the cost of a model was invisible at the moment of choosing
  it. Per-million units match provider price pages; two decimals from $1, three
  significant digits below, so a small price never reads as zero. An unknown,
  malformed or router (-1) price has no line and no placeholder. Direct
  Anthropic and OpenAI rows take the line (and Smart cleanup's "always reasons,
  slower") from the same model in OpenRouter's cached catalog, keeping their
  own date label; without that catalog or a matching ID they show nothing.
  Other providers show none: their catalogs carry no prices. The line joins
  the search announcement but is not searchable text.
- Sections run speech providers, Anthropic, OpenAI, the user's servers, then
  OpenRouter. Why: OpenRouter's catalog of several hundred models came first
  and pushed the direct providers below a 300 pt list, so a valid Anthropic or
  OpenAI key looked unavailable. With more than one section, a row of capsule
  buttons under the search field (All, then each provider with its model
  count, horizontally scrollable) shows one provider at a time; the selected
  one is accent-tinted and carries the selected trait. A refused or unreadable
  key keeps its section, with `· Key not accepted` / `· Couldn't read the key`
  in the header. A provider with that problem (or a failed first catalog)
  and no rows still shows its header, a one-line reason and, for a key, an
  Open API keys action, never the anonymous "No matching models". Server rows
  use `Added` for a real `created` date.
  Sources: [Anthropic](https://platform.claude.com/docs/en/api/models/list),
  [OpenAI](https://developers.openai.com/api/reference/resources/models),
  [OpenRouter](https://openrouter.ai/docs/guides/overview/models#model-object-schema).
- Speech selectors use the same line and date tie-breaker. Deepgram shows
  `Updated` from the newest dated API version already cached by the app,
  including the plain `nova-3` alias. Soniox and ElevenLabs omit release dates
  in their model API schemas, so shipped stable IDs use an exact-ID release
  registry with checked official launch sources: Soniox `stt-rt-v6` and
  `stt-async-v6` 2026-11-03; ElevenLabs `scribe_v3_live` and `scribe_v3` 2026-11-10
  (they replaced `scribe_v2_realtime` 2025-11-11 and `scribe_v2` 2026-01-09). They show `Released`, including offline and catalog-less
  states. Unknown models/aliases inherit no date. Why: speech models need the
  same recency context without fabricating API fields or release dates.
  Sources: [Deepgram model metadata](https://developers.deepgram.com/guides/fundamentals/model-metadata),
  [Soniox model changelog](https://soniox.com/docs/stt/models),
  [Scribe v2 Realtime launch](https://elevenlabs.io/blog/introducing-scribe-v2-realtime),
  [Scribe v2 launch](https://elevenlabs.io/blog/introducing-scribe-v2),
  [Scribe v3 launch](https://elevenlabs.io/blog/scribe-v3).
- The native search field owns normal editing and IME composition. Up/Down
  moves through enabled results and scrolls them into view; Return selects.
  Escape clears the query, then closes; outside click dismisses. Focus returns
  to the originating control. There is no new animation.
- Empty results offer Clear search; absent providers offer Add API key. Opening
  the picker automatically refreshes stale/failed catalogs, keeping the query
  and cached models. Successful catalogs are cached for one day; requests are
  single-flight per account. Search/arrow
  movement alone never selects or checks a model. An explicit pick uses the
  existing verification and route-preservation path.

Offscreen native fixtures cover the 440 pt picker in both appearances, filtered,
empty, absent-provider, stale-catalog and long/disabled-row states. Search and
native editing-command tests cover matching, stable ordering, account identity,
keyboard bounds and IME Return. Dated fixtures add all three date meanings,
unknown dates and long IDs in both appearances. Secondary date text contrast
is 6.62:1 light / 6.84:1 dark, or 5.30:1 / 5.45:1 on the active row.
Tie-order tests preserve better matches, unknown-last ordering and stable ties.
These checks do not prove physical focus,
popover dismissal or VoiceOver on the installed app; those remain acceptance.
The interpretation that a family plus size is the useful search input follows
the user's example; typo correction and model aliases are outside this change.

## Update actions and first mouse — 2026-10-27

The user reported repeatedly clicking Update before anything happened. The
nonactivating island already dispatches measured down/up sequences through
NSWindow for tools; update actions now use that same path, with distinct
Download, Skip, Restart and Later identities. Why: an inactive SwiftUI gesture
can lose first mouse. The existing 24 pt targets and 5 pt gap stay fixed;
hover and press change the circle fill rather than scaling its hit geometry.
Native Button retains keyboard and accessibility activation and a visible focus
outline. Disabled controls have no active hover or registered pointer target.

Update actions remain clickable alongside another open hover tool; they do not
enable that tool's disabled pointer targets. A drag out, removed target,
stage change or new build cancels the press; the gap activates neither action.
The compact label exposes accessibility actions for its current stage.
Hovering the pill reveals the buttons even with the drawer hidden in Notch
or closed in Edge.
The controller publishes the downloading spinner as soon as it accepts the
click, before invoking Sparkle, so there is feedback before the first bytes.
The existing render-server spinner and reduced-motion glyph stay unchanged.
Download/Skip and safe Restart/Later behavior and version guards are preserved.

The reproduced failure is at the native-dispatch seam and immediate feedback,
not evidence that the exact physical user click was captured. Native offscreen
fixtures and down/up tests cover both action pairs, repeated mouse-up, a drag
between buttons, stage replacement and disabled controls. Existing native
spinner tests cover its reduced-motion glyph and render-server animation.
Physical first mouse, Tab/Return, VoiceOver and the real Sparkle download remain
installed-app acceptance; no real update is started by the tests.

## Keys & models costs — 2026-10-20

The user chose four tabs in one surface: API keys, Models, Costs, API hints.
Costs first shows the nearby period, then the total, then used features with
one Price column; USD and ElevenLabs credit values retain explicit units,
including both lines when a feature used both. Model details appear on the
feature: hovering anywhere on its row opens them, a click opens or closes them, and the
detail's header repeats the feature's total (2026-11-19, on the user's
request: the detail used to open only from the name at the row's left edge,
and the total sat under the list). Why: compare
feature expenses without a permanent model-level grid or scattered period control.

- One existing bgCard surface, 14 pt corners, shared underlined tabs and quiet
  separators. No extra metric cards, chart, entrance or number animation.
- Period choices are Today, Last 7 days, This month and inclusive Custom dates.
  Each entry into Costs starts at This month. Local-calendar date labels stay
  beside the table header. Invalid dates, loading,
  empty history and a recoverable storage error have explicit states.
- System typography: 15 pt heading, 13 pt feature/value rows, 11.5 pt secondary
  labels. Aligned numeric columns use monospaced digits; colors reuse adaptive
  MacSettingsTheme tokens. Estimates and incomplete totals use visible secondary
  labels beside their amounts, so meaning does not rely on symbols or color.
- From/To controls share the period menu's 30 pt geometry, neutral fill and
  typography. They open a 310 pt calendar with separate month menu and editable year combo.
  Selecting a day or Today applies and closes; month/year browsing never changes
  the filter, and Done/Return/Escape close without applying the browsed month.
  Year offers the recent 100 years and accepts any earlier positive year; future
  days and next-month navigation after today are disabled. Why: the user found
  the native whole-calendar focus ring distracting and year navigation unclear
  (2026-10-21). Focus stays visible on individual controls/day buttons, with
  full-area hover and pressed feedback; disabled days never respond to hover.
  The neutral closed controls retain their keyboard focus outline. The month
  selector uses a local native popup with an enabled-gated highlight drawing;
  shared plain menus are unchanged. Why: its pressed state must be verifiable
  from the real native control, rather than assumed from SwiftUI Menu styling.
- The detail and the row fill always belong to the row under the pointer.
  Entering the table from outside opens after 0.2 s; with a detail open,
  moving to another row switches at once, and leaving both the open row and
  its detail closes it at once. The pointer may rest on the detail where it
  covers other rows. A click opens at once (a click on the open row closes
  it); keyboard focus opens and owns the detail until the pointer really
  moves; Escape or a click off the rows and the detail closes. The detail is
  an application-defined NSPopover that only the state closes; hiding
  Settings retires it. Row positions come from SwiftUI
  frames, never from NSViews inside the ScrollView. A period change, loading,
  empty or error state retires all detail state (2026-11-27,
  `.project-docs/decisions/2026-11-26-costs-models-popover-hover.md`).
  The model list scrolls at 320 pt while its heading and explanation stay visible.
  Rows retain their geometry during disclosure; no new motion needs reduction.
- Historical feature/provider/model snapshots drive expenses. Unknown price is
  Unavailable, never free. Each amount has its own Estimated label when needed
  and a count of unpriced calls excluded from that currency's subtotal. The
  permanent bottom explanation stays removed at the user's request; model
  details explain the affected providers. ElevenLabs credits are never combined
  with dollars or inferred from a plan.

Update 2026-10-21: one feature table remains the cost surface. Soniox exact
request prices replace estimates when available; API delay/failure retains ≈
values. ElevenLabs uses recorded minutes and cached model credit/minute rates;
the separate workspace usage block is removed to follow the user's chosen
calculation policy. Rates are learned from credit/minute statistics, retained
across outages and never converted from USD. A new model without a rate stays
unavailable. Price checking leaves history visible, shows a small header spinner
and disables Refresh; failures show concise text near the period. Refresh,
period/date and calendar actions retain full-area hover/press, focus outlines
and inactive disabled states. Existing feature disclosures and layout stay intact.

Update 2026-10-21: ElevenLabs model details distinguish missing recorded audio
duration from a missing model rate, beside the affected historical model.
A durationless attempt cannot be priced by fetching a rate; it does not trigger
that lookup or a misleading rate warning. Unknown costs stay excluded from
partial totals. Known estimates are unchanged; no cost is inferred from a
failed connection or borrowed from another model.

Update 2026-10-27: the user could not interpret the trailing + on the total and
asked for a clearer presentation. Amounts now stand alone; a smaller visible
line underneath says Estimated and/or the number of unpriced calls. Both USD
and credits retain separate amount/status groups in feature rows, Total and
model details. Fully priced reported amounts have no status line; wholly
unpriced usage says USD/Credits unavailable with its excluded-call count.
This keeps the existing one-table layout and makes incomplete data readable
without a tooltip. Numeric accounting and recorded history are unchanged.
No controls or animations are added; existing hover, focus, pin and Escape
behavior remains. The layout assumes the existing English Settings language.

The revised date popover has 310 pt offscreen fixtures in English/Russian and
both appearances. Calendar arithmetic covers leap days, DST, previous years
and future bounds; native month highlight snapshots cover rest/pressed/disabled
(with disabled/highlighted drawings identical), and native month actions reject
disabled future choices. Native year-editor Return is tested without selecting a day
or closing the popover. Physical day-grid keyboard navigation and VoiceOver
remain acceptance on the shared installed application. White selected-day text
on the shared #0064D2 fill has 5.59:1 contrast.

Offscreen native fixtures cover all four tabs at 600/900 pt, both appearances,
long model histories, custom dates, empty/error states and synthetic temporary-store
usage. Calculated text contrast on the card is 17.01:1 / 6.62:1 for primary/
secondary text in light appearance and 12.49:1 / 6.84:1 in dark appearance; the
selected-tab underline uses the primary text color. Physical pointer
transfer, keyboard/VoiceOver and live provider billing remain shared-app
acceptance. Tracking starts with this update; earlier history is not inferred.

## Model disclosure — 2026-10-20

The user chose compact function rows that open their settings on click. The
person comes to see which models each function uses; first they see the function
and selected model IDs, then they can open that function to change its routes.

- Closed headers are 48 pt high, with a 116 pt name column, a single-line model
  summary and a reserved 12 pt disclosure arrow. Paired speech/text routes show
  their model IDs together, separated by a dot, truncating in the middle.
  Full provider/model labels remain available through native help; accessibility
  announces both model IDs and expansion/setup state. Why: model names must not
  move other rows or cause uneven header heights.
- A click anywhere on the header, Space or Return opens settings directly below
  it. One function is open at a time; another click or Escape closes it. Escape
  returns focus to that header. No expansion or entrance animation is added.
  Why: configuration should stay compact and connected to the chosen function.
- The summary stays visible while open. The expanded controls use Speech/Text
  labels for paired routes and Model for a single route. Transport labels such
  as real-time, recorded and LLM with tools are removed from the main list.
  Model filtering still follows the unchanged internal feature modes.
- Selected model IDs are derived directly from the saved routes. Changing or
  removing a route updates the summary; opening/closing rows writes no route.
  Unselected routes show Choose a model and retain the existing warm contour.
- Actual errors, language warnings and recovery actions stay visible even when
  collapsed. Configuration-error links and Show expand the target function
  before scrolling to its stable group ID. Why: disclosure must not hide a
  required repair or break runtime links into Settings.
- Existing system typography, adaptive colors, card contours and 10 pt gaps
  remain. Expanded model fields have equal widths, with reserved space for the
  optional provider menu. Checking… and its progress indicator remain visible
  below the header even when closed; repeated checks are ignored until the
  pending check completes. Native menu behavior is retained.

Offscreen fixtures cover 600/900 pt content panes, both appearances and closed
and open paired rows, using temporary stores, synthetic keys and offline
providers. They do not establish physical keyboard focus, VoiceOver or native
menu operation on the installed app; those remain promotion acceptance.

## Independent subtitle models — 2026-10-20

The user requested both subtitle model roles in Settings and explicitly chose
an independent subtitle LLM. The existing compact disclosure stays: one
Subtitles header summarizes both model IDs and opens Speech then LLM selectors.
Text Translation retains its own row and route. Why: changing the text
translator must not change the model used by live subtitles.

Keep 48 pt headers, existing equal-width model controls, theme colors, keyboard
disclosure and visible errors. Both subtitle error links open this same group;
Speech and LLM prefixes identify the required repair. No new animation is added.
Existing subtitles keep their prior model/provider once at migration; clearing
the new LLM never reconnects it to Translation. Offscreen fixtures cover closed
and expanded Subtitles at 600/900 pt in both appearances. Native menu/focus and
real provider output remain acceptance in the shared app after promotion.

## Screenshot permission — 2026-10-20

First launch update (2026-10-26, replaced 2026-11-21 by the onboarding below):
a new Mac with missing permissions opened this existing screen once alongside
the island. The marker stays on that Mac and
does not travel in backups. A fully authorized Mac is not interrupted. The
Screen Recording Allow action shows a small progress indicator in its reserved
60 × 26 pt action slot while macOS handles the request; repeated requests are
ignored. The native request completes before any system settings fallback.
Existing MacButton hover, pressed and keyboard-focus feedback stays unchanged.
Why: make required setup discoverable and register the screen-access request
before sending the user to its system list. See
`.project-docs/decisions/2026-10-26-first-launch-permissions.md`.

The user requested a screenshot access entry in Settings -> Permissions.
Keep the existing permission group, MacRow and MacButton: this is one
more permission in the same workflow. A persistent explanation names
screenshots and tells them to finish current work before a macOS-requested reopen.

Only clicking Allow requests access; a denial
opens the system privacy pane. Returning to the app and Refresh reread access
without prompting. A missing grant never blocks launch or Drop. Existing native
button focus, keyboard activation, semantic colors and scroll behavior apply;
there is no new hover-only action or animation.

### Permission row status — 2026-10-20

The user requested one quiet indicator instead of dot chips and differently
labelled buttons. All three permissions use the same trailing slot:

- Granted: a 22 pt green `checkmark.circle.fill`, with no button or status chip.
  The icon exposes the permission name and Allowed to accessibility.
- Missing, not requested or denied: one Allow button, with the permission name
  in its accessibility label. Existing request handlers still choose the native
  permission prompt or the appropriate System Settings pane.
- The 60 × 26 pt slot keeps row height and text wrapping stable when access
  changes. The adaptive success color retains contrast in both appearances.
  No motion or hover-only information is added.

Offscreen native fixtures cover all granted, all missing and mixed access in
light/dark at 739 and 1059 pt content widths (the existing 960 and 1280 pt
Settings shells). Real TCC prompts, keyboard focus, VoiceOver and post-promotion
refresh remain installed-app acceptance. This presentation assumes the circled
checkmark is recognizable without a visible Allowed label.


## Meeting minutes — 2026-12-22

Readers need the outcome first. Give the subject a 31 pt system serif heading
and the short lead 16 pt. Use a single 630 pt reading column. Put decisions
before numbered tasks and finish with open questions. Omit empty sections.
Small tracked headings and a shared 28 pt gutter align the lists. Keep owner
and deadline together under the task with room for Add to Tasks at the right.

Instructions opens the writing brief. Edit changes this note. Download shows
the actual HTML after 180 ms of hover. Leave 240 ms to cross to the preview.
Click to hold it open, read either format or save. This keeps the reader in
place, even on a narrow pane. Both formats follow the same reading order.
HTML uses the same typography and muted palette with narrower margins on phones.

## Back navigation in Settings and notes — 2026-12-24

Use a neutral 30 pt capsule with a leading chevron and the destination name.
The owner chose the labelled variant so the next screen is clear before
hovering. In Settings the button starts 24 pt from the content edge, with
14 pt above and 12 pt before the title. In an open note it shares the bar
with Note and Transcribe. Show hover and press across the entire capsule,
a visible keyboard focus ring and a muted disabled state.

## Meetings overview — updated 2026-12-24

The user approved the Overview composition: recent meetings first, History
beside the screen title.
The person comes to reopen a recent note; first they see the newest five
meetings, then they can open a note or browse the complete history.

- Keep one source, selection and refresh path for overview and history.
  Why: continuing a call, deleting a meeting and opening a notification must
  describe the same meeting in every surface.
- Show one Recent meetings heading. Take the five newest recordings first,
  then group by local date. Put the month and day in a left column and include
  the year for older years. Within each day align start times beside titles,
  then show duration when known and a disclosure chevron. One date per group
  makes several calls on the same day easy to distinguish.
- Use secondary text and a crossed-out microphone for an unchanged silent
  recording. Keep the row actionable. A title alone cannot identify silence.
- History keeps every date-grouped meeting. The header stays visible while
  scrolling. Back from a note returns to the page that opened it; the Settings
  Meetings entry and direct note links use the overview as their parent.
  Why: browsing older notes must not repeatedly reset the user's context.
- In Settings each screen offers one step back. The overview links to Meeting
  Notes settings. History links to Meetings. A note keeps Back beside Note and
  Transcribe, including while loading. Removing the outer row on nested screens
  keeps the destination clear and the top of the pane available for navigation.
- Each task has Add to Tasks at bottom right. The assignee and deadline can stack
  and wrap beside it. The button has hover, press and keyboard focus feedback.
  A saved task gets a green checkmark and Added in the same space. A failed
  save keeps the button available with a retry message on that task alone.
  This lets readers choose individual commitments and see which ones they kept.
- Use the adaptive Settings palette and system font. Screen titles are 23 pt
  semibold. Day groups are 16 pt apart with a 14 pt corner radius. Recent
  rows are at least 60 pt high with 18 pt side insets, 14 pt titles, 13 pt
  times and 12 pt durations. History keeps its 13 pt titles and 12 pt dates.
  Titles wrap to two lines with the full text in the native help tooltip.
  Why: long Russian meeting titles need room while date/status remain readable.
- Each row is a native Button with stable hover/selection geometry. Preserve
  deletion's context menu, status restrictions and confirmation. Return to the
  list requests keyboard focus on the selected meeting, or navigation if it
  is outside the overview. No entrance or navigation animation is introduced.
  Why: keyboard use and repeated navigation should stay immediate.
- Initial loading, a successfully empty store and a failed load are distinct.
  Retry preserves the last readable list until a new load succeeds.
  Why: a storage error must not suggest that saved meetings disappeared.

The native supported window remains at least 800×600; renders inspect both
800 pt and a 600 pt Settings content pane, including long names, processing,
failure and empty states. Offscreen renders do not establish real keyboard
focus, compositor appearance or screen-reader behavior on the installed app.
In the original feature fixture on a synthetic dark 0.12-gray backdrop, normal title/date contrast is 11.44:1 /
5.44:1, selected title/date/status contrast is 7.34:1 and unselected failure
text is 4.53:1. Selected and hovered statuses/dates use the primary text color
to retain contrast over their brighter fills.
Five recent meetings and the future preset details remain product hypotheses
to revisit after normal use; actual presets require a separate feature.

Combined with adaptive Settings, native overview/history/error fixtures also render in light and dark appearance on the matching page surface. Semantic token contrast remains covered by MacSettingsThemeTests.


## Settings appearance and switches

### Purpose and attention

Settings is a working surface for configuring providers, shortcuts and optional
features. The user first identifies the selected section, then reads each setting
and its current value, then changes that value without losing context.

### Direction and layout

- Use iOS inset groups within the existing macOS sidebar window. Groups describe
  related settings. In Keys & models, independently configured functions have
  separate contours and a 10 pt gap, so their setup states do not run together.
- Keep the current tabs and navigation. Sidebar rows use text alone, following
  the user's 2026-10-20 request to remove the colored icon tiles.
- Use 14 pt group corners, 14 pt row insets and 12 pt vertical row padding.
  Shared dividers are one point, inset on both sides, with 2 pt breathing room
  above/below. Long descriptions wrap instead of shrinking the control.
- The window keeps its 960 pt minimum width; verify the minimum and a larger
  1280 pt window. This desktop window does not have a phone-width layout.

### Typography and color

Use the system font: 22 pt semibold page titles, 13 pt regular row names,
11.5 pt explanations, 12 pt semibold group captions. Keep Cyrillic legible.

`MacSettingsTheme` owns dynamic AppKit colors shared with SwiftUI. Light surfaces
are grouped grey with white groups; dark surfaces are charcoal with lighter
groups. Text, separators, fields, status text and menu labels all resolve for
the current system appearance. The open Settings window follows appearance
changes without saving an override or changing any feature preference.

Blue labels indicate navigation/actions; filled blue actions keep white-label
contrast. Green/red/amber status text has separate light and dark values.
`MacSettingsThemeTests` measures normal text and status labels at 4.5:1 or better
against their intended surfaces. Disabled controls are explicitly dimmed.

### Feature status in words

As amended 2026-11-24: the Features list and every feature screen say a
feature's state as a sign, a word and a reason, never as colour or glow.

- **Ready**: a check mark and "Ready" in normal text; a short note under it
  when a part does not work ("typing only").
- **Off** and **Not set up**: a dash and the word in tertiary grey, and the
  row's name and phrase at 78% opacity. Off is a feature whose switch is off;
  Not set up is an island tool that lacks something. Neither shows a reason in
  the list: a feature the person does not use asks nothing.
- **Needs setup**: an open circle and "Needs setup" in semibold normal text,
  with the first missing step and the count of the rest under it ("No
  speech-to-text model +2"). Only a feature that is on can need setup.
- On a feature's screen each requirement has a mark (done, missing, optional,
  asked later by macOS), its name, one sentence and one action in place.
- Amber stays for something that broke after it worked (a refused key, a
  shortcut that could not be saved), always with words beside it.
- VoiceOver reads the name, then the word, the reason and what the feature
  does.

Why: the first outside tester saw orange outlines on models of features he
did not use, could not tell what they meant and closed Settings. The outline
below remains on the older Keys & models rows until those rows move to the
feature screens; new screens do not use it.

An unconfigured model function in Keys & models uses a static orange outline and a soft 5 pt
outer glow (12% light, 18% dark). The outline has at least 3:1 contrast on both
the row and page surface; the glow is decoration, never the only boundary.
The normal `Choose a model` action stays visible. `Not set` and warning triangles
are removed from these rows; actual error explanations and recovery actions
remain text. Native accessibility exposes `Needs setup`; the picker group also
explains that a model and its provider key are required. Reduce Transparency
removes the glow while preserving the solid contour. There is no pulse or
attention animation; Reduce Motion also disables programmatic row scrolling.

### Switch reference and behavior

The user supplied `toggle-switch-glass.tsx` on 2026-10-20. Adapt its green track,
white pill thumb, short spring, press feedback and drag-to-set behavior directly
in SwiftUI; the native app does not acquire a React runtime or npm dependencies.

- Settings switch: 60 × 33 pt with a 35 × 28 pt thumb. The island retains its
  compact 30 × 18 pt blue switch because it must fit its existing control row.
- Click/Space toggles. Left/Right select Off/On on the focused control. Drag
  settles at the nearest endpoint; a quick swipe uses its projected direction.
  A drag commits once on release. Escape cancels a drag.
- External binding changes remain authoritative. Disabled controls cannot change
  state, including through accessibility. A native Toggle accessibility proxy
  exposes the setting name and state, with a visible keyboard focus ring.
- Hover highlights the switch's full capsule without changing its geometry;
  disabled switches do not highlight. Press and keyboard focus retain their
  separate existing feedback.
- Only thumb position/press scale animate: a short spring (0.22 s response,
  0.88 damping) and a 0.1 s press transition. Reduce Motion removes these
  movements; Reduce Transparency uses an opaque white thumb. Native glass is
  guarded for macOS 26, with a simple highlighted thumb on macOS 14/15.

### Agent confirmation in the island — 2026-12-13

The user checks who will receive a message, reads the exact text, then decides.
The answer slot shows one dark card with a 12 pt service and action label, a
16 pt recipient, title or file name and 14 pt literal text. Only the body scrolls
so long messages never push the buttons offscreen. Known services use local
marks, including the Gmail M and Telegram plane. Other tools use an action
symbol. On narrow cards the service and action can occupy separate lines.
Gmail puts recipients above the subject and shows copy recipients, attachments,
readable body text and link destinations. Group related fields with indentation
and put permissions and destructive flags before prose. Keep scheduled times
in the supplied zone. Commands and file changes use 12 pt monospaced text. The
agent's own words about a command come after it, marked as a note. No clickable
links in a draft.

The header keeps ⌥Y and ⌥N visible at the right edge. Each pair uses the island
hit bridge, a 46 × 30 pt target, hover, pressed and focus feedback. The recipient
stays visible unless the name itself needs to scroll. An inline path shows the
folder in gray and the file name in semibold. Long drafts have a scroll hint and
character count. Yes waits half a second, so a key meant for something else does
not confirm. The shortcuts work from any app and the card takes no keyboard
focus. Holding Option lights both modifier caps. A keypress or click sends the
choice immediately. The selected pair lights up as the content fades.
Case and Agent use one result mark on Edge and in the notch. An approval
shows a plain green check. A refusal shows a circled red cross. The mark
stays still for 3.25 seconds before a 400 ms fade. In the full row it
shares the 76 pt face with the close controls.
It acknowledges the decision only. The card releases its hit area immediately.
The mark is passive. Escape and VoiceOver can still close the answer while
the pointer close target is hidden. Reduce Motion fades in the full mark.

Once the Agent is idle, show only the decision mark in the 70 pt Edge
capsule or the right band of the notch. An action completed without a text
reply uses the same plain check on its own timer. The idle orb yields to
these results. The active Agent keeps its activity indicator and controls.

Since 2026-12-15 asking is how the Agent works, not a mode. Settings show the
exception instead: **Bypass mode** under Allow file edits and commands, with an
orange triangle and the consequence in words, hidden while actions are off.

### Earlier OpenCode permission wording

- The existing action switch is named **Bypass mode**. The person comes to
  let the agent work without interruptions; the label matches that intent
  instead of suggesting only that tools exist. There is one control, bound
  to the existing preference, with no migration or default change.
- The visible explanation states both outcomes: On runs file edits and
  commands without approval using the Mac user's permissions; Off blocks
  those actions. It also states that changes apply to the next request.
  Why: OpenCode controls local approvals; OpenRouter routes model requests.
  Off must not imply an interactive approval mode that Whytap does not offer.
- Keep the established row, wrapping subtitle, switch size, keyboard and
  accessibility behavior. Live pointer and keyboard acceptance remains in
  the single installed app; offscreen renders only establish text/layout.
- Verification: eight offscreen images cover On/Off in light/dark at
  739 × 560 and 1059 × 760 pt content sizes (960/1280 pt Settings windows).
  Theme tests verify text contrast ≥4.5:1 and control borders ≥3:1.
  VoiceOver remains a live check because AppKit omits even the native switch
  from invisible-window accessibility trees.

### Embedded surfaces

The island stays dark. Toolbox embeds actual island editors on the Settings
background, like every other tool pane (user decision 2026-11-20: one
background for all tool settings). Their foreground is `IslandInk`: white in
the always-dark island, near-black on light Settings, so overlay text does not
disappear on a light surface. The earlier explicitly dark preview cards are gone. API hints and key/model sheets follow
the parent window's system appearance.

### Verification and hypotheses

Offscreen render tests use temporary fixture stores and offline providers and never
show a window, start an app runtime, record audio or request permissions. They
cover both appearances at 960 × 560 / 1280 × 760 pt, Cyrillic descriptions,
disabled switches, fields and notes. A hosted-window test changes appearance
without rebuilding its root. Screenshots are visual evidence only; live keyboard,
drag and Reduce Motion/Transparency remain explicit acceptance checks in the shared
installed app. Older-macOS fallback needs device acceptance.

### Decision log

- 2026-10-20 — Follow system appearance automatically: the user asked for light
  and dark support, so a separate theme preference adds unnecessary state.
- 2026-10-20 — Adapt the supplied component to SwiftUI: existing Settings is
  native, and retaining native focus, bindings and accessibility matters here.
- 2026-10-20 — Group rows with consistent insets: this brings the requested iOS
  settings rhythm while preserving the established macOS navigation.
- 2026-11-24 — Feature status is a sign, a word and a reason; the warm contour
  is not used on the Features screens: without words it read as an unexplained
  error, and it lit up for features the person did not use.
- 2026-10-20 — Replace unconfigured model alarms with a warm contour and soft
  glow: the user requested a calm setup cue, plus clearer separation of rows.
  Each model function gets its own contour because its routes form one setting.

## Text-only Settings sidebar — 2026-10-20

The user requested removal of the sidebar icons and animation on hover.
Keep section names, order and 220 pt sidebar width. As amended 2026-10-21,
rows have 30 pt hit targets, 4 pt gaps and 10 pt vertical list insets. The eleven
sections (Features first, since 2026-11-24) and pinned footer fit at the minimum Settings size without scrolling;
the ScrollView remains a fallback if the section list grows. Why: the user
requested smaller buttons so every section is immediately visible.
Removing the icon and gap gives labels 180 pt instead of 144 pt, without
changing text size or moving any row during interaction.

- Hover fades the rounded background in/out over 140 ms with ease-out. It
  signals which row is clickable, accepts reversals immediately, and affects
  only background opacity. Text and hit geometry stay fixed.
- Unselected rows use the existing adaptive hover color at 85% opacity; the
  selected blue row gets a 10% white overlay (white-label contrast 4.67:1).
  Selection remains recognizable during hover.
  FAQ and Quit use the same feedback. Existing navigation highlights remain.
- Reduce Motion makes the hover response immediate. Native Button actions,
  keyboard access and focus are preserved. Press adds a stronger full-row
  fill; keyboard focus has an inset outline, and the selected row exposes its
  selection to accessibility. Disabled buttons dim and suppress hover/press/focus
  highlights. No function requires hovering.

Offscreen native Settings fixtures cover the minimum 960 × 560 pt and larger
1280 × 760 pt window in both appearances. Physical hover, focus/VoiceOver and
system Reduce Motion acceptance remain on the shared installed app after
builder promotion; the feature session does not launch another app instance.
Offscreen cacheDisplay captures intermittently omit sidebar glyphs, including
the selected label on the unmodified base. These images establish layout only;
check every label in both appearances on the installed app.

## Case and persistent hover menus — 2026-10-20

The person comes to find a key, then use it or configure access. The existing
native SwiftUI/AppKit surface, notch-derived width and 320 pt Case viewport
remain. Search, projects and keys get the available space.

- Connected apps appear as their icons, without a status lamp or text caption.
  The icons describe saved Case registrations, not whether a process is running.
  Clicking an icon opens access settings; an empty state has a link icon for
  setup. Native help and accessibility name the app and action. A horizontal
  strip supports more registrations without widening the drawer.
- Access explains Approve/Bypass in one line. The Touch ID requirement and
  shared-terminal Bypass consequence remain concise and visible where relevant.
  Back uses white at 88% opacity, matching the island's navigation.
- Case has no Doppler import action, integration, or background synchronization.
  The requested one-time transfer is operational work; removing the integration
  does not establish that the user's real keys were transferred.
- Every explicitly opened inline menu stays open through pointer exit, including
  Case authentication success/denial. Back and normal selection retain their
  existing navigation; outside click or bare Escape dismiss the menu. The outside
  click still reaches its target. Native submenu and file-picker interactions
  temporarily suspend dismissal. Activity/preemption policy still wins.
- Root tools retain hover dismissal. Hardware brightness glances retain their
  two-second timeout and leave keyboard focus in the user's app. Entering the
  glance converts it to an ordinary persistent menu. Timers cannot dismiss an
  explicitly opened submenu. Search keeps its own focus behavior.

No new entrance animation or decoration is introduced. Existing density, system
font and motion settings remain. The app icons are 18 pt in 28 pt targets.
Offscreen native fixtures use synthetic names and values, widths 310/390 pt,
320 pt content height and a dark backdrop. They cover connected icons, long
names and access modes without launching an app runtime or requesting Touch ID.
White navigation has 14.28:1 contrast and the explanation 13.36:1 over the
synthetic 0.08-gray backdrop; the 60% footer has 7.12:1 there. These measurements
do not establish contrast on every live glass backdrop. Native event classifier
checks cover outside/inside clicks and bare/modified Escape; pure state checks
cover every inline mode, pointer exit, stale hover zones and brightness glances.

Actual keyboard focus, compositor appearance, menus/file pickers and physical
Touch ID remain acceptance on the one signed installed app after promotion.


# Backup: automatic synchronization — 2026-10-20

As requested on 2026-10-21, a short explanation above the status card states
the recovery purpose (keys, passwords and settings), local encryption, private
GitHub storage, automatic synchronization after the first backup and keeping the
recovery code. GitHub
receives ciphertext, not the recovery credential. Why: the status alone does
not explain what is protected or who can read the stored copy. Keep the existing
13 pt secondary text role and multiline wrapping; no new disclosure or setup
step. The native offscreen fixtures cover the longer content at 560 and 760 pt.
The shared MacButton style and the Backup GitHub link highlight the full hit
area on hover, use a stronger pressed overlay and show a separate focus ring;
disabled controls suppress those active states. Why: the user explicitly asked
for visible interaction feedback on 2026-10-21. These state changes add no motion
and preserve control geometry and existing native keyboard activation.
Colored-text buttons use a hover outline, strengthened on press, instead of
brightening their background. Why: the recovery-code action's dark-theme blue
text would drop from 4.92:1 to 3.59:1 on hover and 2.76:1 on press with the neutral
overlay. The outline keeps its text contrast unchanged and marks the whole hit
area. The state matrix includes this ghost action in both appearances.
The backup regression tests cover key-only automatic
sync and clean-profile recovery. Native offscreen renders cover 560/760 pt in
both already-supported Settings appearances and normal/hover/pressed/focus/
disabled control surfaces. The explanation has 8.35:1 dark and 5.94:1 light
contrast; white primary-button text stays at least 5.59:1 through active states.
Physical pointer, Tab navigation and VoiceOver remain shared-app acceptance.
The first code is shown once after upload. Leaving before completion retains
a visible Save your recovery code status, with a Save recovery code action;
subsequent Show recovery code uses the same ghost action. Both require Mac
authentication. Repeating Back up does not reveal the code. These states keep
recovery possible without claiming that merely showing the code proves it was saved.

Pause and resume (2026-10-21): once a copy reached GitHub, a separate card below
the status card holds an **Automatic backup** row with the shared MacSwitch; it
stays visible while GitHub is unreachable because local captures continue. Its
subtitle says the cadence ("At most hourly, only when something changed") with
the next check time, or "Paused. Back up still saves one copy and keeps this
off." Why: the pause was previously reachable only through Cancel during a sync
or a hidden preference, and Back up silently resumed it. A persistent setting
uses the macOS switch idiom rather than a one-shot button; it stays enabled while
a sync runs so it can cancel an automatic capture. The status card's paused hint
is removed. Offscreen fixtures cover paused/on states at 560 pt and the synced
state at 560/760 pt in both appearances; live switch pointer, keyboard and
VoiceOver checks remain installed-app acceptance. WHY:
`.project-docs/decisions/2026-10-21-backup-capture-pacing.md`.

The user opens Backup to confirm their data is protected, then open its GitHub
copy or restore it. The existing native Settings card, primary actions, system font
and dark theme remain. Direction is supplied by the user: a compact status with
a backup link, without the connection caption or date. Use a 13 pt medium status
and a 12 pt GitHub link on one row, existing green only for verified sync, existing
neutral text for waiting/paused, and the existing actionable error banner.

The row never hides the link behind hover. Link participates in native keyboard
navigation, opens GitHub Releases and has an explicit accessibility label.
Status changes add no animation; busy/cancel and restore-code focus retain their
existing behavior. The scheduler waits for idle; edits during upload remain
pending. The status must not imply success from a historical upload alone.

Offscreen native fixtures cover 560 and 760 pt synchronized states, connection,
recovery code, restore, pending, syncing, paused and error without presenting a
window or uploading real data. The synchronized label and GitHub link have
6.95:1 and 11.43:1 contrast on the synthetic native dark card (sRGB #323235).
The screenshot matrix was inspected after successful render tests. Live pointer/keyboard checks remain acceptance on
the one installed app after builder promotion. Existing Settings is a dark
surface; a new light-theme system is outside this change.

## Planner: tasks and calendar — 2026-10-20

### Feature connections — 2026-10-21

The user comes to connect a calendar capability. First they see the provider's
calendar feature, its current state and permissions. Then they can connect that
feature, add an account or disconnect an existing one.

- Integrations keeps its GitHub section and adds Google Calendar, Outlook Calendar,
  Apple Calendar and Zoom Calendar. Each provider has one grouped card with a
  13pt title, 11pt status, 12pt permission copy and account actions. Why: separate
  capabilities must not imply access to unrelated email, recordings or transcripts.
- Connect starts the provider browser/macOS prompt directly; there is no
  intermediate sheet, account-name field or Advanced setup. Native client
  configuration belongs to the build. Why: a feature connection is a user task;
  app registration is an owner task.
- Pending Google verification and Zoom publication are visible before interaction.
  Their shared-client action is disabled; existing accounts retain Disconnect.
  Why: the user explicitly rejected sending public users through Google's warning.
- While browser sign-in is active, all additional connect actions are disabled
  and its provider shows progress. Cancel closes the browser receiver; failures
  stay inline on the provider card. Leaving Integrations cancels its flow.
  Sign-in completion/cancellation releases restart/restore
  deferral. Why: Settings and Planner must share one connection flow.
- A backup operation, staged restore or pending backup maintenance also blocks
  new calendar connection changes, with a reason above the cards and inline after an attempted connection.
  Why: restored account metadata must not overwrite a newly connected account.
- Disconnect uses a native confirmation alert and keeps original provider events.
  Corrupt connection metadata stays preserved with a visible error. Long labels
  and permission/error text wrap. Why: recovery must not silently discard accounts.
- Scoped Integrations buttons/links share full-area hover,
  pressed and 2pt keyboard focus feedback. Disabled controls dim and ignore hover
  and press. Only color transitions animate (80–100ms), with no animation under
  Reduce Motion. Why: the user requires visible interaction feedback consistently.

Offscreen synthetic fixtures cover 500/739/1059pt, both appearances, direct
connection progress/cancellation and inline errors, pending states, long account labels, malformed metadata
and forced normal/hover/press/focus/disabled surfaces. Reduced Motion is injected
into the same control rendering used by the native environment. These fixtures
do not prove physical keyboard navigation, live browser consent or system alerts.
Static Reduce Motion images check layout only; the native preference and temporal
behavior remain live acceptance. Code review verifies animations become nil.
Calculated contrast: white primary labels 5.59:1 normal, 7.08:1 hover, 8.40:1 pressed;
secondary text 6.62:1 light / 6.84:1 dark; warning copy 6.54:1 light / 8.69:1 dark.
Focus blue against secondary control fills is 4.79:1 light / 3.22:1 dark.
Provider approval and installed-app acceptance remain separate.
The independent Claude Opus 5.5 review led to the reverse restore gate, a single
metadata error, truthful unavailable accessibility labels and clearing an old
desktop secret when the client ID changes. Zoom's missing shared registration
deliberately retains the known public publication status; independent source-user
setup remains available through Planner.
WHY: `.project-docs/decisions/2026-10-21-calendar-integrations.md`.

### Existing Planner and To-do decisions

The person comes to write down a task or find the next appointment. First they
see the task list or selected day, then they can add/edit local content or join
a connected meeting. Calendar retains its native sidebar and detail pane.
The user subsequently selected a compact inline To-do list; that supersedes
the original window entry for the To-do catalog action (details below).

- The earlier Calendar window design below is superseded by the 2026-10-21
  inline Calendar decision. To-do opens in Hover. Historical rationale: the month grid needed
  desktop space; quick task capture needs a small surface. Saved slots stay intact.
- Use the system font, native controls and semantic surfaces. Titles are 28pt
  bold, object names 13pt, metadata 11–13pt. MacSettingsTheme.text2 keeps metadata
  readable in both appearances; the selected date uses the shared #0064D2 fill
  with white labels. Why: both Russian text and calendar counts remain legible.
- Task entry stays above the active/completed list; Return adds it. Search, edit,
  complete/reopen and delete actions are visible without hover. Delete asks first.
  Why: this is a short repeated workflow, so secondary actions cannot shift rows.
- Calendar retains a month grid and a scrolling day agenda. Minimum height leaves
  at least one agenda row; remaining events scroll in place. Local event editing
  uses a sheet, external event details offer Join/Open original. Why: the source
  calendar remains authoritative for connected events in the first version.
- A sheet remains attached when another tool hotkey opens Planner. Account sign-in
  shows browser progress, cancellation and actionable error text. Closing the main
  window ends polling. Why: navigation and closing must not lose drafts or leave
  hidden network work running.
- Validation errors belong to their editor and disappear with it. Moving Start
  keeps the event duration, and All day preserves its prior times of day. Notes
  and day counts have explicit accessibility labels. Why: correction and date
  changes must not contaminate another editor or silently discard entered times.
- A registered build asks the user to select a calendar provider and sign in. Native
  client settings are advanced setup; an unregistered build exposes that setup
  honestly. Why: owner registration is a packaging responsibility, not a repeated
  task for every account holder.
- Planner/To-do visibility or a retained new-task draft defers update restart and restore.
  Backups continue to capture saved data. Why: protecting edits must not pause all
  backup synchronization while someone keeps their calendar open.
- No additional motion is introduced; native focus, keyboard shortcuts, sheets
  and accessibility labels remain. Why: repeated editing should stay immediate
  under Reduce Motion as well as ordinary settings.

Offscreen synthetic fixtures cover empty/populated tasks, the month/day calendar,
connect and event editors, at 820 and 980pt in both appearances, plus calendar
visibility-limit feedback in both appearances. Measured metadata contrast is 6.62:1 on the light surface; white selected-date
labels on the shared blue fill are 5.59:1. Separate Codex and Claude Opus 5.5 reviews
inspected layouts and data/backup contracts. The Claude review led to repairs in
token backup behavior, editor errors, date editing, accessibility and packaging
configuration discovery. Real OAuth, system permissions, VoiceOver, physical keyboard/focus and
compositor appearance require acceptance on the one installed application. The
priority of a unified calendar over separate provider windows remains a product
hypothesis to revisit after ordinary use.

## Notify history — 2026-12-19

A busy source should leave room for the others in the island. Each source
shows its name and latest notification. The 22 pt heading opens older
items in place. The count and chevron sit beside the name when a group has
more than one item. The latest row stays visible and keeps its own action. A second
press on the heading folds the group. Other groups keep their state.

Clear sits at the right of every heading, including a single notification.
Its separate 44 × 22 pt target leaves an 8 pt gap before the disclosure
button so expanding a group and clearing it are distinct actions.
Hover anywhere in either target brings its label to full contrast, including
the count and chevron. Press dims the label and keyboard focus underlines
the text. The space between the labels stays transparent. Empty bodies take
no extra line since the source is visible above the row.

# Notification cards — 2026-10-20

The user comes to notice a completed event and open its result. First they see
the source, title and short message. They can click to open the destination or
hover to keep the card visible while reading.

- All sources use the existing left-side card. Small notifications and the type
  selector are removed at the user's request; older icon sources become cards.
- Hover retains the 3% enlargement, brightness and paused expiry. It grows left
  and down from the top-trailing corner, preserving top alignment and the 8 pt
  island gap. Transparent panel overflow fits the whole card; the click region
  follows its transformed size. The inset border stays within the rounded shape.
- Each source has a speaker icon left of its enable switch (no separate sound
  row, at the user's request on 2026-11-20). Off, the default, shows a dimmed
  crossed-out speaker; a chosen sound shows a plain speaker in the text color.
  Clicking it opens the native menu with Off, Glass, Ping and Pop. Choosing a
  sound plays a preview. The full icon target uses the shared Settings hover,
  pressed, keyboard focus and disabled states.
- Existing type, spacing and colors stay in use. Keyboard and VoiceOver can
  reach the sound selector. Reduce Motion suppresses hover growth and transition
  animation. Live pointer/audio acceptance follows
  promotion of the one signed installed app; offscreen renders use fixtures.

Offscreen native checks cover 560 and 760 pt settings widths, enabled/disabled
sources, idle/hover/reduced-motion card states. Pixel bounds prove that the
card really enlarges while remaining inside its panel with rounded edges. Synthetic card text contrast is 11.44:1 for primary
and 5.44:1 for secondary text on the sampled dark backdrop. This does not claim
live pointer, VoiceOver or audio-output acceptance before installed promotion.

Combined integration also renders notification Settings in both system appearances using the shared adaptive tokens; island cards retain their dark appearance. The earlier Backup fixture measurements above describe that original dark fixture, while current shared Settings follows the Settings appearance section.


## Case Connect, project scope and search — 2026-10-20

The person comes to find a key or give an agent access to it. First they see
key search, their projects and the connected app icons. Then they can use a
key, add one explicitly, or choose Connect and review an agent's rights.

Keep the existing native SwiftUI/AppKit surface and 320 pt viewport. The user's
chosen flow is Connect → agent → rights, and an existing icon → that agent's
rights. No alternative composition or decorative screen is needed.

| Component | Behavior and reason |
| --- | --- |
| Search | Finds project and key names/descriptions, including empty projects and General. A project match shows all its keys; a key match shows just matching keys under its project. The project with the best match (own or a key's) comes first; equal ones keep project order. A query word that starts a word of a project name lets the rest of the query match that project's keys. The + in a project header opens both key fields together. Return in search cannot create a key. Empty results say Nothing found. |
| Connected icons | Open the selected registration directly. Connect stays visible beside the horizontally scrolling strip, including when empty. Codex/OpenAI uses blue, Claude/Anthropic orange, Cursor a white halo. Hover/focus change color and glow without changing geometry; keyboard focus has an outline. Reduce Motion removes the short opacity/color transition. |
| Client picker | Discovers Whytap Agent and installed Claude Code, Codex and Cursor only after Connect. Shows bundled brand marks (Whytap Agent: the Agent orb in colour, since 2026-11-23), loading, no installed clients or already-connected states. Selecting a client opens a draft; nothing is registered until Connect on the rights screen. The arbitrary program picker is removed. |
| Rights | Default Accept asks before use; Bypass allows use without prompts. All projects includes future projects (explained in native help); Selected shows searchable checkboxes and denies unchecked projects at the broker. Filtering preserves the full draft selection. Existing per-project overrides remain visible/editable. An empty saved scope closes access; a new connection needs at least one project or All. |
| Save | One transaction stores mode and scope; registration, widening access and enabling Bypass require Touch ID. Pending authentication disables edits and Back. Failure preserves the draft and explains recovery; connector errors remain visible after registration, with Retry setup reusing the same registration and rights. |
| Back / disconnect | Back discards unsaved rights. Disconnect revokes access before editing client config. Existing island outside-click and Escape dismissal still apply. |
| Approval | Click the project header to review the command. The list offers Allow once (⌥Y), Allow all project keys (⌥A) for the displayed duration and Deny (⌥N). Edit minutes directly in the numeric field (1–240 min, default 15). Editing alone grants nothing. Grants expire on timeout, policy change or restart. |

Display metadata and project sections are rebuilt when the vault changes and
reused for renders. Search only filters/ranks metadata; values never enter its
index. The list is lazy so closed projects and offscreen rows do not create a
full hierarchy on every keystroke. Touch ID remains the opening gate.

Validation uses offscreen native fixtures, synthetic names and values, and fake
authentication. The installed application is reserved for acceptance through the
shared builder. These fixtures do not prove live keyboard focus or glass
contrast on every desktop; those remain runtime acceptance checks. The user's
reported lag may have been concurrent build load, not a confirmed app fault.


### Case search correction — 2026-10-20

A newly created empty project must be findable before it has keys. The user's
report corrects the earlier key-only interpretation: search is separate from
creation and includes projects too. Project matches reuse cached full sections;
key-only matches remain filtered. Search results expose + so the found
project can be used without clearing the query manually. Adding explicitly
expands that project before leaving search; existing cached metadata and
lazy rendering remain.

### Case project actions — 2026-12-16

The full rounded project header highlights on hover. Its name toggles the
section, while +, pencil and trash are separate buttons. The + opens the key
form even when the project is collapsed. General has no delete button.
The ordinary list has no extra add row. The pinned project keeps + Key above
its list so the next key can be entered without scrolling. A newly saved key
appears first until the vault locks, then returns to its alphabetical position.

After saving a key, the agent icons and Connect stay within reach below the
scrolling list. With no connections, a short label explains how to use keys
with an agent. The picker explains plugin installation before approval.
Connecting shows the restart step and a sample request with the key name
when the selected scope includes it. Done returns to the same project.

The project deletion question shows the project name and key count. The grey
⌥N button cancels and the red ⌥Y button confirms. Only the current visible
question in the focused window accepts these shortcuts. Agent and Case
approval prompts retain their own shortcuts.

### Case creation forms — 2026-12-16

Project and key creation use a fixed form above the list. The 32 pt fields
use 13 pt text. Both the editable key name and secure value are visible at
once, followed by Cancel and Add Key. The pinned drawer and its pointer
region fit the form and rows up to 320 pt. Only longer lists scroll.
Errors stay in the form. Return invokes the enabled action.
Project editing and Case in Settings keep their inline editors.

In the island, + and the key pencil pin the selected project, clear the
search filter and replace the project list with that project's keys. The editor
stays mounted above the list when focus moves to another app. Save or Cancel
returns to + Key in the same project. Esc and × in the right wing close the pin.
On Edge the two share a single 70 pt control. The activity indicator stays
at the screen boundary. The editor reserves its active size and an 8 pt gap
so recording can start and stop without moving the form or its close target.
The Notch retains its left orb and original inline hint.
A vault lock discards the draft and removes the pin.

A connected harness can request the same form by project ID with a suggested
key name and description. A valid name focuses the empty secure field. Saving revalidates the current name.
Requests leave an active draft or another pinned project untouched. The user
enters the value and confirms the save. The editor never reads the clipboard.

### Case search ranking — 2026-10-21

Sections follow each project's best match instead of the alphabet, so the
project holding the wanted key is scanned first. `whytap github` finds
whytap's GITHUB keys, below any key spelling out the whole query; a project
matched only by its first word then shows just its matching keys.
Later query parts that start a key-name word add to a partial match; parts of three or more letters may be one typo off (`github_lan` finds GITHUB_LENDING_KEY). WHY:
`docs/decisions/2026-10-21-case-search-project-ranking.md`.


## Tasks list and statuses — 2026-12-25

- The island and detached panel share one monochrome list. Draw a 0.5 pt
  separator between top-level tasks, starting at the title. Leave room
  to drag the window between rows. Keep the row background clear.
- Put the 13 pt title beside the completion circle. Use the second line
  for an 11.5 pt status or step count when available. Otherwise the title
  can use both lines. Hover brightens only the title text. Keyboard
  focus uses a solid underline when the pointer is elsewhere.
- Review rows show “Готово” and up to three lines of the requested check.
  Clicking the title reveals longer text in place. The task stays open
  until the user confirms it with the circle. Hover brightens and enlarges
  the circle within a fixed hit target.
- Click the title to read the full instruction, project, source and recent
  updates. Steps align with the title. Further levels indent by 14 pt.
  Add a step, Move to project and an optional source link follow the steps.
  Right-click to rename or edit status. Return saves and Escape cancels.
- Hover previews show the full text without shifting the list. The island
  uses its opaque charcoal bubble. The detached panel uses a native tooltip.

## Tasks projects — 2026-12-24

The filter button beside History opens the project and status menu.
Changing the filters leaves assignments intact. The separate Move to project
action opens the destination list and a field for creating a project.

## Floating Tasks — 2026-12-16

Drag the existing title and the space beside it, between Back and History.
Inset both Tasks and History by 8 pt inside the same full-width drag region.
The hover, press and keyboard highlights never move the text. A four-point
drag closes Hover immediately and moves the list without animation. A new
pill entry can open Hover again. × closes quietly until the next Tasks call.
Clip the frame and host to the glass's 16 pt corners and omit the rectangular
window shadow so activation cannot expose a second outline.
Back becomes × in the same 32 × 24 pt slot. This keeps History and the input
in their original positions and leaves the island free. Use the same glass
and tree, a 310 × 210 pt minimum, and extra space for the scrolling rows.
The detached panel only requests keyboard focus from an explicit click.
A new drag keeps the last size. Keyboard detachment recalls the position too.

## Compact To-do in hover — 2026-10-20

The user chose one small list, with immediate capture and completion. First see
active tasks and the input; History is secondary. This replaces only the To-do
catalog entry's former large-window direction.

- Use the existing island width (including 310pt) and a 290pt content band inside
  the shared glass drawer. The 26 pt header includes Back, Tasks, the filter
  button and History. Rows scroll within the panel. History dates use 10 pt.
- One 32pt field filters task titles as the user types. Its placeholder
  explains that Return adds a task. Keep the caret and focus while results
  change. When nothing matches, show how to add the task. Empty input does
  nothing. Invalid input or failed persistence keeps the draft.
  A successful Return scrolls the new row into view, including in a long list.
  Opening the tool explicitly acquires keyboard focus, ordinary hover does not.
  Why: capture takes one action without stealing focus from the user's editor.
- Clicking the circle toggles completion. Completed rows stay at the
  bottom during this opening, with a checkmark and strikethrough; the next opening
  shows active tasks only. History sorts completed tasks by completion time and
  supports reopening. Why: accidental completion is reversible before closing.
- History shows completion date and local time. The optional persisted timestamp
  decodes old archives without migration; legacy unknown times stay explicitly
  unknown. Reopening clears the timestamp, and a later completion writes a new
  one. Why: history must describe an actual action rather than an invented date.
- Rows keep fixed geometry on hover. A native help tooltip exposes the full title;
  accessibility labels retain the full title and completion state/date. Native
  buttons and text input provide keyboard access. Why: long titles remain readable
  without shifting the next target. Native keyboard navigation to buttons follows
  the macOS Keyboard Navigation / Full Keyboard Access preference.
- Back returns to tools; Escape/outside click closes through the existing menu
  observer. Pointer exit keeps an explicitly opened panel available. The input
  draft survives dismissal and defers restore/update restart until saved or
  cleared. Ordinary backups still capture saved tasks. Why: closing must not
  silently discard text or allow a restore to replace it.
- No task movement animation; Reduce Motion also disables panel-mode animation.
  White text at 76% or above is used for secondary text on the dark hover surface.
  Why: completion remains precise and text retains a readable contrast.

Validation uses temporary archives and synthetic offscreen fixtures at 310, 360
and 500pt. Native text-field Return dispatch was exercised in an invisible window,
without activating the app. The history-date fixture measures 9.67:1 against its
row background (RGB 211/41). Physical keyboard/VoiceOver, native tooltip timing and compositor glass
appearance require acceptance on the one installed application.


### Shared Back controls — 2026-10-27

To-do, Monitor, Calendar, Notify, Display and Case access use
`IslandHoverBackButton`. The user reported difficult Back clicks in To-do and
Monitor. These buttons now register their complete rendered label with the
existing window-level first-mouse dispatcher, while keeping native Button
keyboard and accessibility actions. Why: an inactive, nonactivating island can
drop a SwiftUI first click; enlarging only the drawn arrow cannot repair it.

The user confirmed on 2026-10-27 that every Back should be the same compact,
arrow-only button, without visible Tools or Dashboards text. Every target is
32pt wide and 24pt high, fitting the smallest existing header row. Monitor's
88pt and Notify's 68pt side slots remain layout reservations around the compact
button; their empty space is not clickable. Header heights and Monitor's title
centering stay fixed. Contextual accessibility labels still name the destination.
Why: navigation must look consistent without shifting neighboring controls.

Use a standalone left arrow in panel headers. Calendar keeps the short
chevrons for moving between days. Hover brightens the arrow and shifts it
1.5 pt left. The capsule fill is 10% white on hover, 17% for keyboard focus
and 23% while pressed. Reduce Motion keeps the arrow stationary. Disabled
buttons use 42% opacity and have no active feedback or pointer registration.

Navigation waits for mouse-up. Dragging out, Escape, hiding the panel,
changing the destination or disabling the button cancels the press.
Offscreen tests cover both appearances, five feedback states and repeated
first clicks on To-do and Monitor at widths of 310 and 360 pt.

### Case Connect polish — 2026-10-21

The person comes to connect an installed agent. First they see OpenCode and/or
Cursor with their logos. Clicking one opens its access mode and project scope;
only Connect commits the draft after authentication. The user chose this flow.

- Offer OpenCode then Cursor, only when their existing locators find them and
  they are not registered. Do not offer a program chooser, Claude Code or Codex
  for a new connection. Keep all saved legacy registrations and their policy
  editors. Why: limit new setup to the two requested integrations without
  silently revoking existing rights.
- Bundle the official OpenCode mark and Cursor 2D cube as square transparent PDF
  templates, reused by the picker, policy header and connected strip. Why: the
  same agent should remain recognizable throughout setup, even in fixtures or
  after its app is removed. Sources: [OpenCode](https://opencode.ai/brand) and
  [Cursor](https://cursor.com/brand); SVG sources live beside their PDFs.
- Use 44 pt logo/name/disclosure rows, 22 pt marks, 10 pt corners, system 12 pt
  medium labels and the existing white-on-dark island palette. Hover changes
  the fill; keyboard focus adds an outline without moving the row. Native
  buttons expose the agent name and setup action. No new animation is added.
- Put Accept/Ask first and Bypass/No prompt inside the mode choices, with an
  outline for selection and amber Bypass. Keep the shared-terminal consequence
  visible inside this group when Bypass applies. Why: the decision and its
  consequence should read together, without detached explanatory lines.
- Put all/selected project controls and their checklist in a separate
  group. All includes current and new projects, explained in native help; unchecked projects
  remain denied. Existing project overrides get their own group. Why: scope
  must stay clear without a loose footer between unrelated controls.
- The primary Connect/Save button contains a Touch ID glyph. Native help and its
  accessibility hint explain which changes require authentication. Why: this
  explanation belongs to the commit action; normal mode/scope navigation does
  not request authentication. Errors and retry remain visible above the editor.
- Loading and both empty states are contained surfaces. With no installation,
  explain to install Claude Code, Codex or Cursor and reopen Connect; with saved supported
  registrations, point to their icons for editing rights. No client config,
  secret, route or vault migration changes are part of this polish.

Validation uses synthetic native offscreen fixtures at 310/390 pt and the
320 pt viewport, fake authentication, isolated connector files and every
installed/absent combination of the offered clients. Calculated contrast on the synthetic
0.08-gray backdrop: group headings 10.56:1, selected/unselected mode text
10.15:1/9.58:1, picker labels 13.19:1, selected-mode border 4.35:1 and primary
button text 4.52:1. These do not establish contrast on every live backdrop.
Physical focus/VoiceOver, real Cursor
reconnection and live glass contrast remain shared-app acceptance after the
builder promotes the reviewed source. Grouping and logo recognition follow the
user's chosen direction; they have not been tested with other people.


Case control feedback follow-up — 2026-10-21: every custom/plain access control,
including Back, retry, mode, scope, project rows, disconnect and Save/Connect,
uses a shared full-target hover overlay and distinct pressed and keyboard
focus fills. Disabled controls are dimmed and ignore hover/pressed/focus highlights.
Why: the user requires visible evidence of interactivity, beyond a button shape
or tooltip. Picker rows use the same feedback family. Offscreen state fixtures
cover normal/hover/pressed/focus/disabled at 310 pt; physical focus remains
shared-app acceptance. No authorization or registration behavior changes.

Case access polish — 2026-10-21: the user requested thin horizontal rules between
the "Access mode" / "Projects" headings and their controls. Keep the existing
groups and 7 pt spacing; use a 1 pt white rule at 14% opacity. Remove the visible
"Current and future projects" caption. "Selected projects" adds a 28 pt search field with a
loupe and clear action, matching every word against project names/descriptions
without case or diacritic sensitivity. General remains searchable. No matches
shows "No matching projects". Why: a long project list needs filtering while the
current layout already satisfies the user. Search affects only visible rows;
hidden selections remain in the saved draft. The field has full-area hover,
native text editing and a caret. Clear and project rows retain shared
hover/press/focus/disabled feedback. Escape keeps the existing panel dismissal.
Synthetic offscreen fixtures cover 310/390 pt, long names, matches, no matches
and disabled controls; native field edits verify search never writes the scope.
On the synthetic 0.08-gray backdrop, the search border is 3.38:1 at rest and
3.07:1 on hover; its 70%-white placeholder is 6.99:1 at rest and 5.95:1 on hover.
Physical input and compositor contrast remain installed-app acceptance.

Case English copy — 2026-10-21: the user chose to translate Case before its
motion video, so every visible Case string, accessibility label, tooltip, error
and connector problem is English, in the short sentence case of Settings and the
hover tools. Case, Connect, Accept, Bypass, General, key names, layout and
behavior are unchanged. Touch ID reasons are lowercase verb phrases ("open
Case", "connect Cursor to Case") because macOS shows them as "Whytap is trying
to <reason>." Hover search keeps the old Russian aliases and adds English key
terms. Why: Case was the only Russian surface in an English app and website.

## Case key Bypass — 2026-12-22

Keep Allow next to Connect below the keys. In the 320 pt drawer, anchor
the back action, agent marks, search and confirmation around a scrolling
list of projects and keys. Search preserves selection. The search field
brightens on hover and shows the insertion point without a focus border.
The count filters
to selected rows for a final check. The footer states the number of keys
and recipients and explains that future use skips prompts. Allow Bypass
requires both selections.

The plugin card starts with the requester's name. Its mark is selected
and locked. Other connected agents remain available. Both surfaces use
the same brand marks, restrained glow and blue check for selection. Keep
the name below the mark and use the full name for VoiceOver. Group exact
key names by project in monospaced text. Cancel and Allow Bypass stay
visible as the list scrolls. A successful save triggers the checkmark.
Individual grants appear under Allowed keys in the agent editor.

Case buttons track the entire clickable area. Hover raises the contrast of
the action text or symbol only. In Allowed keys, the name stays still and
Remove or Undo brightens. Keyboard focus underlines the action. White labels
on primary blue buttons keep full contrast and use an underline on hover.
Selected modes, selected keys and drop targets keep their persistent marks.
Disabled controls ignore hover, and Reduce Motion skips the transition.

## Case approval controls — 2026-10-21

App and harness connections retain their own confirmation. Ordinary Case
key requests use an action list at the existing Edge or notch location.
Agent action prompts keep their own review and choices.

- Explicit key-use decisions show for 3.25 s. On idle Edge, center one
  mark in a 70 pt capsule without the orb. Allow and temporary access show
  a plain green check. Deny keeps the circled red cross. The notch shows
  the same marks in the right wing and hides the idle orb.
  A new question replaces the mark immediately. Agent, meeting, update and
  mode statuses take priority. Automatic grants and technical dismissals stay
  silent. Connecting a harness keeps its separate confirmation.
- The header shows the project, caller, key count and queue count.
  Each complete key name occupies a monospaced branch below the header.
  Wrap long names, including the project. Scroll large key lists independently
  of the actions. Open the header to inspect the complete command.
  The command keeps literal text, line breaks and punctuation. Its 12 pt
  monospaced viewport wraps long lines and scrolls independently of the
  decisions. Colors are a reading aid. Arrows step through case-sensitive
  identifier matches in the received text. An occurrence does not establish
  runtime access. The viewer never looks up referenced files.
- Separate the keys from three rows with a single hairline. Order the rows
  Allow once (⌥Y), Allow all project keys (⌥A) and Deny (⌥N). The second
  action is available only when temporary access is supported. Give each
  action a leading symbol and a right-aligned shortcut. Holding Option
  highlights the available modifier hints. Case takes shortcut priority
  over simultaneous Agent actions. Escape never answers key-use prompts.
- Show a directly editable number with its unit “min” in the temporary row.
  Selecting the number or its border edits only the duration. Only the action
  or ⌥A grants timed access. The default is 15 minutes, range 1–240.
- Invalid/empty drafts remain editable, show warning text color and disable the
  temporary action. They never change the grant duration; blur/Return restores
  the last valid number. Escape restores the pre-edit number and does not deny
  the key request. Return only finishes editing. Why: a partially typed duration
  must neither grant access nor silently authorize a different displayed number.
- The nonactivating panel does not take keyboard focus when it appears. An
  explicit field click or keyboard/AX first responder enables native editing.
  Approval hotkeys are suspended before the first typed character; clicks on
  the other actions still work after the existing quiet period. Finish editing,
  timeout, hide or replacement by a queued prompt releases the old field editor
  and key status. Why: numeric entry must not trigger approval answers or trap later
  typing in a panel that no longer contains the original field.
- Action labels brighten and shift slightly on hover, dim on press and show
  a ring for keyboard focus. Keep the minutes field outside the action target.
  Disabled buttons stay dim without hover feedback. The number field shows
  hover and focus feedback. Button motion respects Reduce Motion.
- Tool ergonomics: names-only `case_list_keys(query:)` matches all query words
  across authorized key name, description and project name, ignoring case and
  diacritics. Instructions show the existing `case run --only KEY` route for a
  known key; ambiguity retains explicit project choice. Why: agents can find a
  needed key directly without fetching all projects or changing value delivery.

Native offscreen fixtures cover short/long/queued/no-timed/unarmed cards at
310/312 pt. Focused controller/native-field tests cover keyboard first responder,
editing during arming, invalid text, Return/Escape, timeout and queued replacement
without ordering a panel front. Synthetic MCP tests confirm metadata-only search;
broker authorization and secret delivery remain unchanged. Physical pointer,
VoiceOver, native tooltip timing, text selection/IME and real Touch ID remain
shared-app acceptance after promotion. A real authorized key-presence check on the
previous installed build returned only a static presence confirmation; it does
not validate this new UI. No secret value was printed or sent over the network.

Numeric approval follow-up — 2026-10-21, superseded: the earlier change to
1/2/3 misunderstood the request. The user meant numeric-only duration input,
while keeping Y/N/A answer keys. The Case approval controls above define current shortcuts.


Case English copy and interaction feedback — builder review,2026-10-21:
Use English for Case panels, creation/editing/recovery messages and approval
copy while preserving IDs, rights, authentication, timing and data. Answer keys
follow the Case approval controls above.
The translated project headers, add-key rows, icon actions, reset/retry,
create/submit and delete-confirm controls use the existing Case access button
feedback: full-area hover, press and keyboard focus; disabled controls dim and
show no active hover. Text fields highlight on hover/focus and their full
capsule focuses the existing editor; bindings, submission and cancellation stay
with their callers. Edit fields keep their own native focus state.
The armed reset copy accurately says a new Case is created and the old encrypted
file is retained, matching CaseVaultStore.reset; it does not promise recovery
without the original key. The two-step reset and its handlers are unchanged.
Final English offscreen fixtures and the combined full suite are builder gates;
physical pointer/keyboard/VoiceOver and the real Touch ID panel remain separate.

Approval minutes correction — 2026-10-21 (shortcuts updated 2026-12-16):
⌥Y allows, ⌥N denies and ⌥A grants temporary access. Escape leaves the request pending. Only the minutes
editor rejects letters and mixed pastes, using native partial-string validation.
Empty/out-of-range digit drafts retain existing recovery; Return confirms and
Escape restores the previous duration, without answering the request.
The card is the panel's neutral initial first responder. Showing a new request
clears duration editing and releases key status; the field gains its bright
outline/selection only after explicit focus. Why: selecting 15 on appearance
would make the request look like an active editor and suspend the answer tap.
The real selected-field/shortcut report was not reproduced by the initial
offscreen test; the explicit focus target prevents default field traversal.
Focused tests cover native insertion/paste, neutral initial focus, shortcut
arming, duration editing, queue replacement and offscreen English card hints.
Installed physical keyboard acceptance remains pending until a new request.

## Smart Decision — 2026-10-21

The user opens Drop Smart to see and change the speech, decision and editing
models independently. Keep the chosen disclosure layout: Speech → Decision → Text,
with the current provider/model visible in each row. Decision is a separate model
type and never appears in text-generation or agent pickers. A short explanation
below the selectors describes Fast/Smart routing and uncertainty.

Reuse the searchable ModelMenu and existing popup hover, pressed, focus, disabled,
Escape and focus-return behavior. No new interactive component or animation is
introduced. Existing adaptive system colors and desktop widths remain authoritative.
Offscreen fixtures cover the expanded group at 600/900 pt content widths and both
appearances, plus the two-provider decision picker. Physical pointer/keyboard
interaction and live provider inference remain acceptance on the installed app.
The 0.05 cutoff is conservative policy; its quality on real dictation is an
unvalidated assumption, not a measured classifier accuracy guarantee.

## Calendar logos — 2026-11-21

The user asked to drop calendar hiding and the Refresh button, to make the
main buttons narrower, and to tell calendars apart by a small logo instead of
colour.

- Every event block is the same blue (#0A84FF at 30%, 45% hover, 55% pressed)
  with the 3 pt edge. A 15 pt logo leads the title (13 pt on one-line blocks,
  15 pt on all-day chips). Why: the service is what tells events apart; the
  calendar name stays in the second line.
- Logos are the services' own full-colour icons: bundled Google Calendar,
  Outlook, Zoom and Whytap, and the installed Calendar app icon. Transparent
  margins are trimmed so they match in size. An unknown calendar gets a
  calendar symbol. Why: the user found drawn tiles small and poor next to real
  icons (2026-11-21).
- The day switcher is one compact row: 24 pt chevrons and "Today  21 Oct" on one
  line, centered. A mini spinner appears beside it while calendars update.
- No filter button, no calendar list page and no Refresh button. The attention
  banner opens Connect, which now lists connection errors, the store's Retry and
  28 pt logos on provider rows. Apple shows Connected once enabled; a connected
  web provider offers Add account.

Verification: offscreen fixtures at 310/360/500 pt (day with logos, Connect with
logos and a connected Google). Real pointer behavior and VoiceOver remain
acceptance in the installed app.
WHY: `.project-docs/decisions/2026-11-21-calendar-logos.md`.

## Calendar day view — 2026-11-20

The user comes here to see the shape of the day: what is booked, for how long,
from which calendar, and where the free time is. They notice the current time
and the next event first. Then they can join a meeting or open an event in its
own calendar with one click.

- The agenda list is replaced by an hour grid. Hours are 44 pt, labels are 9.5 pt
  medium at 76% white in a 38 pt gutter, and lines are 14% white. Why: the classic
  calendar day the user asked for, and the labels stay readable.
- Events are blocks from start to end. Fill is the calendar colour at 30%
  (45% on hover, 55% pressed) with a solid 3 pt leading edge and 5 pt corners.
  Tall blocks have an 11 pt semibold title, then a 10 pt "time range · calendar"
  line. Short blocks have the title and start time on one line. The minimum
  height is 18 pt. Why: colour and name answer "which calendar" at a glance.
- Overlapping events share the width in columns. All-day events are chips
  above the grid. A red 1.5 pt line with a dot marks now on today.
- The grid opens an hour before now (or before the first event, or at 8 AM).
  The hour label above the line stays visible.
- A click joins the meeting, else opens the original. A block without either
  is not a button. The tooltip names the action. Focus brightens the block.
- The empty day keeps the grid with a centered dark note. The copy is the
  former empty state.
- Superseded on 2026-11-21 (below): calendar colours and the calendar list.

Verification: offscreen fixtures at 310/360/500 pt (day from two fake Google
calendars, all-day chip, now line, long Russian title, sources, empty next
day). Pointer hover, the click and `ical://ekevent` in Calendar remain
acceptance in the installed app.
WHY: `.project-docs/decisions/2026-11-20-calendar-day-view.md`.

## Calendar inside Hover — 2026-10-21

The user comes here to see today’s schedule without opening a separate app window.
The first items are the current day, events, and a persistent Connect action.
The user can inspect an event or connect another provider without losing Hover.

- One 350pt surface, 12pt insets, 8pt spacing. Agenda, event details, feed selection,
  provider choice and connection use the existing dark glass drawer. Why: the
  user explicitly asked to stay within Hover, including setup entry points.
- Calendar opens on today through the tile, search, hotkey and deep link. Day
  arrows and Today navigate in place; each reopening starts on today again.
- Superseded on 2026-11-20 by the day view above: event rows with a 45pt time
  column and inline scrollable details were removed.
- Connect stays in the header. Google, Outlook, Apple and Zoom lead to the same
  CalendarConnectionFlow authorization used by Integrations. Connect immediately
  opens the provider browser or macOS permission prompt. The user clarified on
  2026-10-22 that there must be no intermediate form, account-name field or
  Advanced setup. The build supplies native client configuration.
- Provider selection shows only each calendar's name and Connect in a compact
  row. The user requested this simplification on 2026-10-22: introductory copy,
  connection-status subtitles and disclosure chevrons add noise before selection.
  The whole row retains its existing hover, pressed and keyboard-focus feedback.
- Pending Google/Zoom approval prevents authorization and appears inline after
  Connect; no additional page is opened. The active row shows progress, all
  further connections are disabled, and Cancel is available on the source list.
  Empty, loading, disconnected, stale/error and busy states retain a path back.
- All rows and header actions use a full-target rounded highlight (6% normal,
  15% hover, 23% pressed white), a brighter fill on focus and 42% disabled opacity.
  Disabled controls suppress active hover/press. Foreground is 96% white, secondary
  text at least 76%. Reduce Motion removes the short hover color animation and
  disables panel transactions; geometry never changes during hover/press.
  On the 12% gray fixture backdrop, secondary label contrast is 8.72:1 normal,
  6.78:1 on hover and 5.33:1 pressed. Actual glass contrast remains native acceptance.
- A provider browser/macOS prompt is an explicit setup handoff; the Calendar
  panel remains open during its serialized connection. Settings connections
  do not pin Hover. Permission work lives in CalendarConnectionFlow outside the
  view, so temporary meeting/agent priority and repeat opens do not cancel it.
  Success returns to the agenda without stealing focus from a priority surface;
  errors retain a retry path and announce changes to accessibility clients.
  Connecting rows have an explicit Connecting accessibility label. Explicit
  Cancel/Back cancels it. Settings listens to its own retained window closing,
  so closing another window does not cancel authorization. Repeated accounts
  receive distinct provider-based names automatically, without another form.
  Source events and local archive data keep their current formats.

Verification: synthetic NSHostingView fixtures at 310/360/500pt cover the agenda,
long event list, details, providers, inline pending Google, direct connections,
feed selection and a busy connection. A separate fixture disables animations.
These fixtures use temporary stores, fake credentials and no network. Physical
hover/keyboard/VoiceOver, system Reduce Motion and live provider consent remain
separate native acceptance; no second app or worker package is launched.

Assumptions: daily browsing is sufficient for the compact entry; event editing
and a month grid are not added to Hover. The explicit current-day requirement
supersedes the former window presentation. See
`.project-docs/decisions/2026-10-21-calendar-hover.md`.

## Agents: native runtime and Tavily (2026-10-22)

- Keep the existing macOS Settings card/row typography and spacing. The selected
  model, workspace and connection stay together; no runtime
  installation card remains. Reason: the agent is now built in.
- Tavily belongs in Keys & models → API keys, alongside every other API key.
  The user corrected its original Agents placement on October 22. Its search tile
  uses the existing provider grid and minimal secure Save/Remove form; the shared
  accepted/rejected notice is announced without adding a model route. Its saved
  Keychain account remains unchanged, and failed replacement retains that key.
  Leaving the form or closing its own Settings window clears the draft.
- Key tiles and form actions retain the shared APIModel hover/press/focus/disabled
  feedback and secure native field; saving disables competing tile/form actions.
- Open folder exposes the permanent app-data workspace; the action switch says
  Allow file edits and commands. Reason: describe current behavior while approve
  and bypass modes remain future work. Context reset after 15 minutes means no
  reuse, not timed deletion of the last local conversation file.
- Verification uses offscreen native views in light/dark at compact/roomy sizes,
  plus fixture save/error/disabled states. No animated transitions were added, so
  reduced motion follows the existing shell without extra movement. Real key
  acceptance and native Screen Recording remain installed-app checks.

## API hints: rows by category (2026-11-19)

- Replace the grid of large offer cards with rows grouped under Speech to
  text, Language models and Web search. Reason: the user wanted offers compared
  within one job, and cards already scrolled at five offers.
- A row is two lines high: logo, provider over what it takes to start, the
  allowance over its period, and Get offer. No chips: "Paid plan" and "Card
  required" use the warning color, "No card needed" stays secondary.
- Details (conditions, that offer's check date) open in a popover on the
  trailing side of Get offer on hover or keyboard focus. Reason: the row has a
  button to click, so unlike Costs the popover must not sit over the control
  or the row being read.
- The header carries "Reviewed monthly · Last checked <newest date>".
- Verified offscreen only (light/dark, 440/560/760 pt, both scroll ends). The
  popover's placement and hover timing need a check in the installed app.

## API hints: Tavily search (2026-10-22)

- Keep the existing offer cards, typography and semantic colors; add Tavily as
  web search for Agent with a neutral globe symbol. Reason: a search API should
  not appear as another LLM model.
- Lay out all offers dynamically: two columns from 560pt, with the odd final
  card spanning both; below 560pt use one column. Keep the offer grid scrollable.
  Reason: five offers must not leave an empty half-row or hide the last provider.
  The tab has no footer since 2026-11-19 (user request): no explanatory lines
  and no Add API key button under the offers.
- Show verification dates on each card: existing offers retain October 19, Tavily
  uses October 22. Reason: adding one verified offer does not reverify the rest.
- Point all key setup, including Tavily, to Keys & models → API keys.
  Use MacButton interaction surfaces for full link/button hover, pressed,
  focus and disabled feedback without layout shifts or added animation.
- Check light/dark native offscreen layouts, narrow/wide, embedded/standalone and
  scroll extremes. Physical pointer/keyboard/VoiceOver acceptance remains pending;
  Claude Opus 5.5 independently reviewed source and offscreen images without
  UI blockers; physical acceptance remains separate.
  Link/card contrast is 5.59:1 light and 4.92:1 dark; date/card contrast is
  6.62:1 light and 6.84:1 dark using the shared semantic tokens.



## Translate and Subtitles in Edge — 2026-12-24

Keep the call visible while the user translates a reply. Center the whole
new panel on the ring along the selected edge. Preserve manual positions.
Allow 460 pt of visible width for both tools, excluding the subtitle
resize border. Use the same dark glass, 16 pt corners and 12 pt gap as the
other commands. Show the full ring, field, caret and language buttons together
in their final positions. Sliding the editor inside its window clips the
outermost button. Only captions use the 9 pt slide when motion is enabled.

In Edge the first line gets the ring’s 48 pt height. Put the language chips
on their own backgrounds 8 pt below the glass, aligned toward the ring.
This keeps the document visible around the controls on light and dark pages.
On submission, replace the chips with a separate rounded result 8 pt below
the input. Keep the gap and corners clear of glass, shadows, loading and
hover effects. Only the visible result copies on click. Both rows use 20 pt
text, with medium weight for the result. Long text still wraps and scrolls
independently. Keep the existing Notch and Toolbox sizes.

The initial subtitle setup uses one compact row of languages, a white Start
button and a short hint below. At Start, give the captions their reading
height once. Retain the 15 pt original and 18 pt translation and reveal
controls over the top of the live box so phrases stay still. Preserve the
user’s saved size and position. The second panel uses free space, shrinking
the viewport for long text before covering the first panel.

The ring carries the Translate glyph while editing, then returns to Subtitles.
Hover reveals ×. The ring closes just the indicated tool. An active command,
voice, a pending request and search keep their existing controls. The fan
remains available to open the other tool. Notch keeps its usual appearance.

## Quick Translate: two text rows — 2026-10-26

The user explicitly chose the standalone Realtime Translator layout: input and
translation only. This is a quick working palette, so remove the title, mode
selector, language toolbar, field labels, cards and button footer from text
mode, including its embedded Toolbox view. A plain 22pt input and a 24pt medium
result carry the task; embedded typography is 17/18pt. The user then chose two
full-width horizontal tones: a slightly lighter input band above the darker
result. Remove outer text-mode padding and the gap between rows; keep 26pt
horizontal text insets (12pt embedded). The input has 18pt vertical padding
(12pt embedded), result content 14pt (12pt embedded). No animation is needed. The compact floating frame starts
at 560×140pt and remains resizable down to 360×120pt; its new autosave key avoids
restoring the old tall form. These dimensions are implementation choices.

Return and Command-Return submit. Give the native editor focus before showing
the palette, including when reopening after selecting output. The first key
goes to the editor and a subsequent Tab keeps its destination. Embedded
panes retain their own focus.
The user rejected the input hint and blue outline after seeing the installed
window; on 2026-11-29 the user asked for the hint back ("Type your text here")
and for target-language chips in place of the "Translation" placeholder: see
"Translate: target chips and loading fill" below. Keep the input with no
border; a subtle
full-width white tint (6.5%) lightens the input, rising to 10% on hover. The
result uses an 8% black tint over the same material. Their flush boundary forms
the horizontal division without an extra border or inset field container; the
native caret indicates input focus.
Use a borderless rounded text panel to remove the empty title bar and native rim.
Secondary text on the dark fixture remains 5.45:1.
A click anywhere in the result block copies the whole translation and shows a
"Copied ✓" capsule (12pt semibold, 72% black) at its bottom-right corner for
1 s. The whole block, not the text's lines, takes the hover (8%) and pressed
(14%) fills and the accent focus outline (2026-11-25, user request).
Return copies the whole result when it has keyboard focus. A drag still
selects part of it (2026-11-24, user request). Subtitles do not copy on click.
Loading, empty, over-limit and failure messages replace the second row rather
than adding rows. Setup failures are actionable with full-area hover/press and
keyboard focus feedback. The floating palette grows with the actual wrapped
input and result (2026-12-16). Keep about ten lines of each before scrolling
each band independently. Reserve room for the language chips, and share the
available height on short displays. Grow equally above and below the centre
of the display’s usable area, or the centre chosen by dragging the palette.
Near an edge, shift only as far as needed to fit and return to the chosen
centre when the text shrinks. Preserve a manual scroll when the result arrives. The embedded Toolbox field keeps its
existing height. Escape uses the panel’s existing
close/cancellation path. An outside mouse click dismisses only the floating text
palette, cancels its request and still reaches its original target. Local and
global pointer observers are installed only while it is visible and removed on
close or settings repair. Clicks in Subtitles and the Edge fan leave the editor
open. Native menu tracking and modal
interaction suspend outside dismissal; subtitles retain their existing floating
behavior. Embedded Toolbox controls never install dismissal observers. No request
starts merely by opening or hovering.

Keep native selection/copy and existing target preferences. Right-click offers
secondary copy/clear/cancel/language actions; the floating palette also offers
access to Subtitles in a separate window (Toolbox uses its own tile);
the input’s accessibility hint describes Return and these menu options. Do not
change provider routes, read the clipboard automatically or trigger audio.
Subtitles keep their separate Speech/LLM setup and explicit Start/Stop journey.
Their two-stage pipeline is not evidence of the standalone audio model’s latency
or translation quality. Fake-provider flow checks and offscreen renders do not
prove live permissions, physical keyboard/focus or provider quality.
## Subtitles: compact caption overlay — 2026-11-21

The user called the titled 440×400 pt Subtitles window a huge application and
asked for the neat overlay of their standalone RealtimeTranslator, allowing only
languages to be added. Subtitles are glanced at over a video or call, so the
caption is the whole surface: a transparent borderless panel (760×190 pt,
clamped, 72 pt above the bottom of the island's display) holds one bottom-anchored
box, black at 60 % with 14 pt corners and a soft shadow. The caption is 20 pt
rounded medium white, the newest translated phrases as one paragraph, at most
five lines with older words leaving at the top. The box height hugs shorter
text; its width spans the panel like the original, so it does not jump with
each phrase.
Status (Connecting…, Waiting for speech…, Translating…, an error with Open API &
Models) replaces the caption. One row inside the box holds source → target,
Start/Stop (Cancel while connecting/finishing) and ×; it shows while idle and on
hover while running, easing over 0.15 s (none with Reduce Motion).
With VoiceOver or keyboard focus the row stays available. No title,
mode switch, labels, audio status, Original/Follow, empty-state screen or
footer. Copy translation, Clear and Translate text live in the context menu.
Showing subtitles does not make the panel key. Toolbox shows the same row and
box (15 pt caption) only when there is text. Offscreen renders cover idle,
result and Toolbox listening; hover and live focus are unverified. WHY:
`.project-docs/decisions/2026-11-21-compact-subtitle-overlay.md`.

## Display: brightness hold (2026-10-28)

The user opens Display to keep a chosen brightness steady. The slider remains
the first control to notice; the adjacent lock shows whether that level is held.
The next action is to adjust in Whytap or unlock for macOS controls.

This extends the existing compact native strip rather than changing its
composition: Back, white slider, 24 pt Hold lock, Extra. The strip stays 68 pt
and the band stays 76/126 pt. Hold and Extra are separate because a fixed
backlight and an EDR boost have different meanings. Settings names the same
choice explicitly as Hold brightness, above Extra and Brightness keys, within
the existing scrollable Toolbox viewport. Contract and rationale:
[Brightness hold](../.project-docs/decisions/2026-10-28-brightness-hold.md).

The lock has no background or border. An open white lock means Hold is off.
A filled blue lock means it is on. Hovering anywhere in the 24 pt target
brightens the icon. Pressing dims it. Keyboard focus brightens the icon
without outlining it. Disabled
uses 42% opacity with no hover response or native first-mouse activation,
including inherited disabled state. The native Button retains keyboard and
accessibility semantics with an On/Off value and an explanation. A second
activation unlocks without moving focus or restoring an older level. Reduced
motion removes the 0.1 s hover fade. Errors appear in the existing status line.

Verification: 126 focused controller, brightness-key, strip and native hit-bridge
tests pass. Offscreen native fixtures cover strip widths 310/330/500 pt, the
268x188 pt Settings viewport with scrolling, and lock idle/hover/pressed/focus/
disabled states. Reviewed PNGs show no new clipping. A same-engine independent
review found an inherited-disabled activation bypass; it is fixed and covered
by actual native bridge dispatch tests. These fixtures do not establish physical
keyboard/VoiceOver behavior, native glass or a second-Mac brightness result.
Different-engine review is pending; Claude consultation requires an explicit
user request in this environment. White icon contrast against the active blue
and neutral control backgrounds measures at least 4.26:1 across enabled states
from the rendered sRGB pixels (3:1 non-text control requirement).
No new screen-level layout or animation is introduced. The remaining assumption
is that a separate opt-in lock is clearer than changing Extra's existing role.


### Failed dictation: Close and content width (2026-10-29)

The persistent “Couldn't deliver” face keeps Retry and adds a separate × button.
Close returns Drop to idle and discards only that failed take's in-memory retry
payload and paste target; saved history is untouched. A stale Close is ignored
once Retry or a fresh recording has started.
Edge uses the shared plain × in its full 22 pt target and always keeps the leading
inset, including at the width cap. Only the Notch has a left orb slot.

The full-height left slot keeps the ring centered on the controls even when
Edge removes the passive hints. The face measures its message and fixed
Retry/Close footprints with 12 pt insets and 8 pt gaps. At the 290 pt cap it
uses the leading inset next to the orb, then tightens the text before truncating.
The complete message remains available on hover.
The black surface and the host hit zone use that same measured
width; transparent host-window reservation does not add a black trailing tail.
Both actions use measured window down/up dispatch, including with the hover drawer
closed. Dragging away cancels activation. Native buttons retain accessibility and
keyboard activation, visible hover/pressed/focus feedback and an inactive disabled
state. No automatic retry or change to provider routing is introduced.

Validation uses invisible non-key native fixtures for distinct first-mouse targets,
text/gap exclusion, drag cancellation, removed/disabled controls, content width and
rest/pressed/disabled images. Physical pointer, keyboard and VoiceOver behavior
remain shared-app acceptance.

## Dash · 2026-12-26

The board is the result. Use the native title bar for window controls so
the author's composition has the entire content area. Start at the author's
width and fit the measured height on the selected display. Keep the top
edge steady when details open and respect manual resizing. The compact
picker retains the muted island surface, 12 pt titles, 10 pt context and a
small outward arrow for documents. Keep the remove target separate.
In Tasks keep Open file and Open Dash under the status, also in History.
Each has a separate chain for dragging or copying the local link. Stack the
groups on narrow rows. Repeat the chain in the document title bar. Only the
personal board has a chooser. Open the file directly. Optional review notes
follow the custom layout in the same scroll view.

Lead with the outcome and whether it is available now. Pair each change
with the action that uses it. Show before and after for a changed screen
or show a new control in context. Let reviewers enlarge real screenshots,
label mockups and include a compact interaction when it helps explain
the change. Keep limitations visible and omit build logs.

**Comments** uses either a selected passage (up to 500 characters) or the
whole file. **Add** collects notes locally so the reader can keep reviewing.
**Send** groups them into one message. For a private inbox, queued means
the agent can pick up the message. **Approve** applies to this version alone.
Keep earlier feedback with its version so a new file cannot appear approved
because the previous one was.

## First-launch onboarding — 2026-11-21, redesigned 2026-11-22

The former paid onboarding's look, with today's content. One always-dark
960 × 600 pt window (OnboardingTheme tokens: near-black background, three
surface steps, purple accent, green for success and free offers). Left pane
380 pt: a mono step caption ("SPEECH · 1 / 5"), a 44 pt Instrument Serif
headline with one italic word, at most one short line, the page's controls,
and a footer aligned right (quiet text actions beside one white capsule), with a
quiet ‹ Back on its left on every page but the first (← and ⌘[ outside text
fields do the same).
Right: a stage with a soft purple wash (green on the try page after success)
showing mock windows with traffic lights, the real island orb, or a 16:9 clip
with the person's own keycaps under it. Pages fade (0.28 s); the left pane
slides 10 pt in; Reduce Motion keeps the fade and shows clip posters.

Speech: the language picker (a dark label opening a searchable list), the On
this Mac card with its white button, and a card of seven provider tiles in a
4-column grid (muted badge, logo, name, offer). Selected tiles get the accent
outline; the key field and Save appear under the grid and Get offer beside the
card title. The saved speech key Drop will use says For Drop in the accent with
the same outline; the footer's right place is Continue with "Drop will use X"
(or the refusal in orange) on its own line above, else the quiet Set up later. Permissions: two cards with Allow / Open Settings / a green check,
and a dashed secondary row for Screen Recording ("Optional · for Shot").
Try: three numbered italic verbs, the real field in a note window. Make it
yours and Turn on more: selectable cards (accent outline) that pick the stage's
clip, with switches, "Add a model" or Connect at the end of the row.

Why: the first contact should impress and read in seconds; the stage explains
so the left side can stay short. Offscreen renders of every page were reviewed
by the maintainer (`WHYTAP_ONBOARDING_RENDER_DIR`); live hover, focus, the
native TCC dialogs, playing clips and the real island remain acceptance in the
installed app. See
`.project-docs/decisions/2026-11-21-first-launch-onboarding.md`.

## Translate: target chips and loading fill — 2026-11-29

The user's layout for the idle palette: the upper band shows the hint "Type
your text here"; the lower band shows chips instead of the word "Translation":
each language the user added, named in English ("Russian", not "Русский"), then "+" in a circle of the chips' height that lights up under the pointer like a chip. The chosen chip is white with
black text, the others a 10% white capsule (18% on hover); a chip
carries a small cross that removes it, except the last one left. Chips are 28 pt high
with 13 pt medium text (24 pt and 12 pt embedded), 6 pt apart, and scroll
horizontally when they do not fit. After Return the chips leave and the lower
band shows loading, not progress: a 10% white fill grows from the left edge to
the full width and recedes, 1.8 s there and back, for as long as the request
runs (it promises no finish time). With Reduce Motion the band shows
"Translating…" instead. The result or an error then takes the band; editing
the input or choosing another target brings the chips back. Sizes, tints and
the period are implementation choices.
WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md

### Case copy confirmation — 2026-12-10

The owner asked for feedback when a Case key is copied: the copy button gave
none, so a click looked like nothing happened.

- After a successful copy the key's copy button shows a green checkmark
  (`checkmark`, green 92% on a 16% green circle) in place of `doc.on.doc` for
  1.5 s, the lifespan of History's "Copied" toast, then goes back. A failed
  copy shows the error line as before and no checkmark.
- Copying another key moves the checkmark to that key and gives it the full
  time. The checkmark is still the copy button: a click copies again.
- VoiceOver hears "Copied"; the button's label reads "Copied" while the
  checkmark shows. With Reduce Motion the icon changes without the symbol
  transition.
- Not chosen: the centered "Copied" toast used by History. Case rows are
  small and the pointer is already on the button, so the answer appears
  where the click was; a toast in the middle of the screen would also name
  nothing about which key was copied.
