# Hotkey display standard

Single source of truth for how Whytap renders hotkey hints in its UI.

## Default shortcuts

The table shows defaults. App connection keys, Help and Escape are fixed.
To change other shortcuts or assign one to a tool, use **Settings → Shortcuts**. In Settings, ⌘F focuses search and Return opens the first match.
Drop's shortcut and its Hold or Toggle can also be
changed on **Settings → Overview → Dictate text**, where a recorded key is saved at
once (a key another action uses is refused and recording stays open).

Use **Settings → Overview** to change the Agent, Meeting Notes or Google search
shortcuts on their own screens. Google text and voice keep the Right Option
tap/hold split until remapped. A remapped voice shortcut uses its saved Hold or
Toggle setting. Settings → Shortcuts shows the saved bindings.

In **Settings → Shortcuts → Main → Confirmations**, select the keys beside
**Confirm**, **Decline** or **Temporary access**, press a new combination
and click **Save**. Include Command, Option or Control. Shift can be added.
A single letter could answer a request while you type in another app.
Resolve any conflicts before saving. You can swap two shortcuts in one save.
Revert discards the draft. Reset to defaults restores the original choices.

Typed Agent requests, Case key access, Bypass and project deletion, Adaptive
Dictation and Type Helper show the current answer keys. Only Case can offer
timed access. Live accepts spoken approval and the Decline shortcut.
Local dialogs show their own keyboard actions. For example, Return cancels
a meeting deletion or a shortcut assignment requested by a link.

In Google voice Toggle, press once to start speaking and again to search.
Closing the recording, switching to text or disabling Google cancels the search.
While recording a shortcut, keys go to the editor. They cannot answer a
prompt, start a meeting or launch voice input. Escape cancels the edit.
A tap of Right Command or Right Option takes effect on release only when
used alone. Hold-Drop consumes the full Escape press that cancels it.

Type Helper leaves the manual shortcut to the foreground app when there
is no word to turn. With Type Helper on and two supported layouts, the
shortcut participates in conflict checks even with automatic switching off.
Agent and Case approval prompts take priority over the Type Helper question.

| Action | Default |
|---|---|
| Dictate into the focused field | hold <kbd>Space</kbd> |
| Revise or extend a verified dictation with Edit enabled | start another Drop within 10 seconds using the same shortcut. The island shows the Drop keys beside Edit, with Hold for hold bindings |
| Apply multiple voice edits during the same repeat | pause briefly after each request. Release Hold or press Toggle again to end recording. Whytap waits for the last edit |
| Cancel Edit while recording or waiting for the last answer | <kbd>Esc</kbd> restores the original when Whytap can still verify the field, draft and caret. After Edit ends, a new press closes a visible Agent answer |
| Ask the agent by text / by voice | tap / hold <kbd>Right ⌘</kbd> |
| Allow the Agent action once on a typed request | <kbd>⌥</kbd> <kbd>Y</kbd> |
| Deny the Agent action on the card | <kbd>⌥</kbd> <kbd>N</kbd> |
| Highlight the modifiers shown on a confirmation | Hold the indicated modifier keys |
| Case — allow one use of a key / decline | <kbd>⌥</kbd> <kbd>Y</kbd> / <kbd>⌥</kbd> <kbd>N</kbd> |
| Case — allow for the displayed minutes, when available | <kbd>⌥</kbd> <kbd>A</kbd> |
| Case — delete the selected projects / cancel | <kbd>⌥</kbd> <kbd>Y</kbd> / <kbd>⌥</kbd> <kbd>N</kbd> |
| Allow / decline an app connection | <kbd>Y</kbd> / <kbd>N</kbd> |
| Open the [Whytap Help Center](https://whytap.ai/help/) in your browser | <kbd>⌥</kbd> <kbd>H</kbd> |
| Google the selection / your voice | tap / hold <kbd>Right ⌥</kbd> |
| Start or stop a meeting recording | <kbd>⌥</kbd> <kbd>M</kbd> |
| Open Edge and focus search. Press again to close | Unassigned |
| History in Edge · mark or unmark the focused entry | <kbd>⌘</kbd> <kbd>Return</kbd> or <kbd>⌘</kbd> <kbd>Enter</kbd> on the keypad |
| History in Edge · paste the marked entries or the focused entry | <kbd>Return</kbd> or keypad <kbd>Enter</kbd> |
| Close the agent answer | <kbd>⌥</kbd> <kbd>Q</kbd> |
| Close the agent answer | <kbd>Esc</kbd> |
| Undo the last Type Helper correction while Edge shows the Backspace icon. Undoing a removed space keeps the punctuation you typed. | <kbd>⌫</kbd> |
| Turn the last word to the other layout while Type Helper is on, even with automatic switching off | <kbd>⌥</kbd> <kbd>Z</kbd> (change it in Settings → Features → Type Helper) |
| Answer the Type Helper question beside Edge. Stop replacing this word / keep replacing | <kbd>⌥</kbd> <kbd>Y</kbd> / <kbd>⌥</kbd> <kbd>N</kbd> |
| Answer the Adaptive Dictation question beside Edge. Yes, add the word / never ask about it again | <kbd>⌥</kbd> <kbd>Y</kbd> / <kbd>⌥</kbd> <kbd>N</kbd> (taken only while it asks) |

Keep this table in step with the defaults: the Ask assistant on whytap.ai
reads it to confirm the keys it shows in answers. WHY:
.project-docs/decisions/2026-11-21-hotkey-defaults-table.md

The Drop Mode shortcut switches between Fast and Smart. While recording,
the last selection before Stop applies to the whole dictation. Switching
after Stop affects the next dictation, including when Retry is available.

## Component

All hotkey hints route through one SwiftUI component:

- **`HotkeyHintView`** — `Sources/Sidekey/HotkeyHintView.swift`

`HotkeyHintView` composes an optional small label with one or more
keycap chips. The chip itself lives in `KeycapView`
(`Sources/Sidekey/KeycapView.swift`) and is an internal building
block — call `HotkeyHintView`, not `KeycapView`, from product code.

Modifier glyphs and their VoiceOver pronunciations live on
`HotkeyGlyph` (`Sources/Sidekey/HotkeyHintView.swift`).

## Rules

- **Capitalize labels.** Hotkey-context labels (the small text next
  to the keycaps) follow the macOS UI convention: `Help`, `Quit`,
  `Drop`, `Agent`, `Tap`, `Hold`. Never `help` / `quit`. Window
  titles outside the hint surface are not in scope for this rule.
- **No `+` glyph between keys.** Keycaps render side-by-side, each
  in its own cap. The visual separation is the gap between caps,
  not a punctuation glyph.
- **Each key in its own keycap.** A combo of two keys is two
  `KeycapView` chips, not one wide cap with both glyphs inside.
- **Modifier keys as glyphs, not words.** Use
  `HotkeyGlyph.option` (⌥), `HotkeyGlyph.command` (⌘),
  `HotkeyGlyph.shift` (⇧), `HotkeyGlyph.control` (⌃). Never the
  word `"Option"` / `"Command"` etc. as the cap label.
- **Side disambiguation lives INSIDE the keycap.** When a hotkey is
  wired to a specific physical side of a modifier key (e.g. Whytap's
  Agent uses Right Command only), use
  `KeycapContent.prefixedGlyph(prefix: "right", glyph: HotkeyGlyph.command, ...)`
  to bake the qualifier in front of the glyph inside the SAME cap
  (`right ⌘`). The qualifier must not become its own keycap — users
  read separate caps as keys they need to press, so an `R` cap next
  to ⌘ misleads them into trying to press a literal R key. The cap
  auto-widens horizontally to fit the qualifier; the vertical
  envelope stays the canonical 22pt so it sits flush with neighbours.
- **Letters, digits, and special keys as their visible character.**
  `"Q"`, `"H"`, `"/"`, `"1"`. Multi-letter keys spell out the key name
  in a single cap: `"Space"`. The shared `KeycapView` auto-widens a
  multi-character cap horizontally while keeping the canonical 22pt
  vertical envelope, so a wide cap sits flush next to single-glyph caps
  without clipping.
- **Use English physical-key labels in every input layout.** Letter caps
  always show uppercase US English letters: pressing the Russian `Ф` key
  records and displays `A`. Digits and punctuation use the unshifted US label
  too. `HotkeyTapCombo` resolves these labels from the hardware key code during
  recording and decoding, so existing saved Russian titles also display in
  English without rebinding. Live recorder caps, hints and VoiceOver use
  the same title; modifiers and activation behavior are unchanged.
- **Use the standard chip by default.** The standard `HotkeyHintView`
  renders inside an `.ultraThinMaterial` capsule with a subtle
  black overlay and white border. The chip is built into
  `HotkeyHintView` itself — callers don't add their own background,
  padding, or capsule overlay. The floating Keybindings hint and
  the response panel close row use identical chips. These styles opt out
  of the outer capsule: `.keycaps` (each cap draws its own mini
  chip) and `.bare` (loose
  glyphs, an API option with no production callsites today). Both
  still route through `HotkeyHintView`. The Edit legend uses `.graphite`.
  For a voice request, say “Confirm” after the prompt appears. Pressing
  the voice key again resumes listening. Only a spoken decision can
  approve the action. Decline (default ⌥N) can still deny it. With a meeting link
  selected, the link shortcuts open the note or insert its URL.
  Agent buttons always show the configured keys. Use
  `HotkeyHintView.confirmation` for compact actions and inline hints.
  Holding a modifier lights its keycap. Releasing it alone decides nothing.
- **Keep the shortcut reference in sync.** Add the action and its current
  binding to `Sources/Sidekey/Hotkeys/HotkeyReference.swift`. Read the
  binding from `HotkeyConfiguration`, including the gesture for voice input.
- **Drop defaults to hold-Space but is user-rebindable.** By default Drop
  is triggered by holding the Space bar (a `CGEventTap` gesture, detected by
  `SpaceHoldMonitor` — not a Carbon `RegisterEventHotKey` combo). Its row in
  Settings → Hotkeys is recordable: the user can assign any combo or bare key,
  or record a bare Space to restore hold-Space. All assignments go through
  `setDropShortcut(_:)`, which applies the Space hold-only rule: Space forces
  `.hold` gesture; other shortcuts keep the user's current gesture choice
  (`.hold` = release-to-stop, `.tap`/Toggle = second-tap-to-stop). The gesture
  switch is live for non-Space bindings and locked on Hold for Space. All Drop
  hints in Settings and Edge source the caps from
  `configuration.dropVoiceShortcut` and the gesture word from
  `configuration.normalizedDropGesture.voiceTitle`, so a rebind propagates
  everywhere from one source of truth. The Agent Voice and
  Agent Text hints do the same with `agentVoiceShortcut` /
  `agentVoiceGesture.voiceTitle` and `agentTextShortcut`. Settings row
  descriptions never name a remappable key in plain text (it would go stale
  after a rebind); they point to Hotkeys instead.

## During onboarding

Return advances through Meeting Notes and Whytap Agent. Those pages leave
the recording and agent shortcuts with their usual handlers. In the To Do
field, Return submits the task. Drop still uses the configured dictation
shortcut in its practice field.

## Agent input

Use the voice shortcut to talk to Whytap Agent. In Hold mode, press
and hold to speak and release to stop listening. In Toggle mode, press
once to start and again to stop. In both modes a short pause lets the
Agent answer or act while you keep talking. A ready answer waits up to
three seconds for you to finish a phrase. After your first words, a click
or another shortcut does not end the hold. Speak again to steer the
task. The Orb and transcript stay visible. A new answer replaces the
previous text. Say “Hide the answer” to dismiss a card. An aside can pass
without a reply. Stopping input closes the mic and sends any remaining
words once. The Orb stays active while the Agent finishes the task.
If only earlier replies are visible, the configured **Close the agent
answer** shortcut dismisses them and leaves the new voice task running.
With the answer controls active, **Escape** also stops the current task.
Tap the text shortcut to type without opening a microphone. Both default
to Right Command. Return submits. Escape cancels.

With Computer Use enabled, the built-in Agent can use the Mac during a
task and takes more requests in the same app while you hold the key.
Release it and the Agent finishes the task, then stops seeing the screen.
Say “stop” to end it earlier. Opening the text field ends screen sharing.
Hover over a completed answer and click **×** beside it to dismiss just that answer.

## Conflict model

Conflicts are detected at the level of the **physical key**, not the raw
`(gesture, key)` pair (`HotkeyBinding.ConflictKey` in
`Sources/Sidekey/Hotkeys/HotkeyPreferences.swift`):

- **Modifier keys (Right ⌘ / Right ⌥) allow a tap/hold split.** Their
  conflict identity includes the gesture, so `tap = Agent text` and
  `hold = Agent voice` on the same modifier coexist. Two modifier bindings
  conflict only when both gesture *and* key match.
- **Ordinary keys / combos / hold-Space are one physical key = one action.**
  Their conflict identity drops the gesture, so binding both a tap and a hold
  to the same ordinary key is reported as a conflict — the two gestures are
  indistinguishable to the user on a non-modifier key. `holdSpace` is its own
  conflict case, deliberately distinct from a `⌥+Space` combo.

A binding is a combination of modifiers + one symbol key. The modifier set
can be any combination of ⌘⌥⌃⇧ (left/right side not significant for combos);
a bare symbol key with no modifiers is valid (bare Space → `.holdSpace`); a
bare single RIGHT modifier (R⌘/R⌥) is also valid as a standalone
`.modifier` binding. Chords like ⌘⇧A (three physical keys) are fully
supported. `HotkeyTapCombo.recorded(from:)` is a separate legacy
modifier-required path (`guard modifiers != 0`), distinct from the Settings
`HotkeyShortcutRecorder`. Multi-key sequences (sequential) remain out of
scope.

## Voice hotkey gestures

Voice bindings (Drop and Agent voice) carry a `HotkeyGesture` that controls
recording lifecycle. The gesture is not the same as the shortcut — it is
stored separately and can be changed in Settings independently of the key.

### Hold vs Toggle

| Gesture | Label (UI) | Behaviour |
|---------|-----------|-----------|
| `.hold` | Hold | Press starts recording; release sends (grace-tail then commit). |
| `.tap`  | Toggle | First press starts recording; second press sends. |

After Drop accepts a Space or hold combination, releasing the key finishes
the take and Escape discards it, including while the microphone session is
starting. Changing the shortcut while holding it finishes the current take.

The assigned History shortcut also works while dictating into another app.
History takes the arrow keys while focused. Escape clears marked items or
closes History first. Releasing the Drop key still finishes the take and
returns the keyboard to the original field before delivery. The modifiers
of a held Drop combination still let History handle arrows, Enter and Escape.
After delivery the same open drawer can resume keyboard navigation if the
original editor still has focus.

With **Stop Drop automatically** on (Settings -> Features -> Drop), a Toggle
Drop shortcut needs one press: recording ends when the speaker has finished,
and a second press still stops it at once. Hold shortcuts are unchanged. See
`.project-docs/decisions/2026-11-11-drop-auto-stop.md`.

All UI surfaces that display the gesture word for voice bindings must use
`HotkeyGesture.voiceTitle` — `.tap` maps to **"Toggle"** (not "Tap"), because
"Toggle" correctly describes start/stop semantics. `HotkeyGesture.title`
("Tap") is for one-shot actions only. `HotkeysSettingsView.voiceGestureTitle`
delegates to `voiceTitle` (one source of truth).

### Space hold-only rule

Space is **hold-only**: a tap-Space would fire on every typed space, so the
`.tap` gesture is disallowed when the shortcut is `.holdSpace`. The gesture
switch in Settings is locked on Hold for Space and live for all other
shortcuts. `HotkeyConfiguration.normalizedDropGesture` enforces this rule at
read time — stale persisted `.holdSpace`+`.tap` heals to `.hold` without
touching UserDefaults.

### Recorder (Raycast release-to-commit)

The Settings recorder (`HotkeyShortcutRecorder`) uses a Raycast-style
release-to-commit model:

- **Press a combination** — modifiers accumulate as a high-water mask;
  the last non-modifier key pressed becomes the symbol. The field reflects
  the combination in real time while keys are held.
- **Release all keys → commit.** The moment every key and modifier is
  released the combination is committed as a `HotkeyShortcut`. Release is
  the commit signal — it never clears the snapshot (the old model cleared
  the modifier on release, losing the combo).
- **Valid shapes:** bare symbol (no modifiers → modifierless `.combo`, or
  `.holdSpace` for bare Space), bare single RIGHT modifier (R⌘/R⌥ →
  `.modifier`), or modifiers + symbol (any ⌘⌥⌃⇧ combination + one
  keyCode). Left/ambiguous bare modifier with no symbol does not commit
  (field waits for a symbol or right modifier).
- **Escape cancels** the recording without changing the saved binding.
- **Save applies** the draft to the runtime (`apply(draft)`); Revert
  restores the last saved value.
- Trigger matching is by physical **keyCode** (layout-independent).

### Monitor routing

The monitor that handles a voice binding depends on the shortcut type
and the gesture, as determined by `HotkeyShortcutMonitor.isDropHoldTap`:

| Shortcut type | Gesture | Monitor | Effect |
|---------------|---------|---------|--------|
| `.holdSpace` (normalized hold) | hold | `SpaceHoldMonitor` (CGEventTap, Accessibility) | Swallows Space; plain typing unaffected by release |
| bare combo (`modifiers == 0`) | hold | `SpaceHoldMonitor` (CGEventTap, Accessibility) | Swallows the key on hold; plain taps still type |
| bare combo (`modifiers == 0`) | tap/Toggle | Carbon `RegisterEventHotKey` | Key grabbed globally — **stops typing**; Settings shows a warning |
| modifier combo | hold | `SpaceHoldMonitor` (CGEventTap, Accessibility) | Swallows the key on hold |
| modifier combo | tap/Toggle | Carbon `RegisterEventHotKey` | Standard combo registration; modifier key still types normally |
| `.modifier` (R⌘, R⌥) | — | `ModifierOnlyHotkeyMonitor` | Tap/hold split on the same physical key |

`voiceTitle` in display: `.tap` shows as "Toggle" on voice rows;
`HotkeyGesture.rawValue` ("tap"/"hold") is for persistence only, never for UI.

### Drop permissions and shortcut recovery

Carbon tap/Toggle shortcuts stay registered when Accessibility is missing.
Pressing the saved shortcut, including a bare key such as `]`, opens the
existing permission-repair surface before a new recording starts. A Stop or
release for an active take is never blocked by the start-permission check.
Hold and modifier monitors still need Accessibility to install. Input
Monitoring is a fallback only when macOS cannot create the hold event tap;
it is not required for Carbon tap shortcuts. A failed tap or Carbon
registration is an installation failure, never a ready monitor.

Settings → Permissions shows the actual **Drop shortcut** state. **Retry
shortcut** reinstalls it even when the permission status has not changed.
A shortcut owned by another app or Whytap copy is reported as **Shortcut is
in use**, with **Hotkeys…** available to change it; this error does not ask
for more permissions. The repair view also identifies the running app in
Finder when an old Accessibility entry needs replacing.

Reopening Whytap, activating it, or pressing **Refresh** in Permissions
quietly reconciles permission state and monitor installation. While waiting
for repair, checks run once a second for up to 120 attempts and stop once
ready. These checks do not request grants or open background repair windows.
After that bounded session, reopening Whytap, Refresh, or Retry can start a
new session. Rebuilding a live monitor waits until the current capture can
stop; if a hold tap itself is lost, the captured take is finalized, including
a Stop received during setup. Saved shortcuts, gestures, modes and providers
are not changed by recovery.

Source contract: `DropHotkeyRecovery`, `AppDelegate.refreshRuntimePermissions`,
and `PermissionsSettingsViewModel`. The source correction and remaining
installed-app checks are recorded in the
[permission stability audit](../.project-docs/bugs/2026-10-19-permission-stability-audit.md).

### Secure Input: the holder's logo shakes

While another app holds Secure Event Input (a focused password field, or a
browser that kept it after Cmd-Tab), macOS drops the keys Whytap would see:
`SpaceHoldMonitor` (hold-Space and hold-combo Drop) gets nothing, and Carbon
combos whose modifiers are only ⌥ and/or ⇧ (⌥F Shot, ⌥M Meeting, ⌥H Help) do
not fire. Carbon combos with ⌘ or ⌃ and modifier-only shortcuts (R⌘ Agent,
R⌥ Google) keep working. Whytap does not work around the protection.

`SecureInputGuard` watches modifier changes, which still arrive. While a
background app keeps secure input on, a dimmed icon appears beside Edge.
If a blocked shortcut's chord is held for up to 3 s and no Whytap shortcut
arrives, only the icon shakes. The badge stays in place. Reduce Motion
suppresses the shake. Hover reveals the holder and a suggested action.
Whytap cannot see the key itself, so a
bare ⌥ tap also shakes it; that approximation is limited to this stuck state.
When the frontmost app holds secure input (its password field), nothing
shakes. A chord is judged 0.3 s after its release, so a Right ⌥ Google tap or
any other shortcut that did arrive is never blamed. The background holder is
the app the person left while secure input was on, read on the ⌘ that starts
Cmd-Tab (switch within 0.5 s of releasing ⌘, no click since it went down); a
click or Dock switch gives no such reading and the badge shows a lock instead
of a name. With Google on Right ⌥, Right ⌥+F looks like a Google tap and
nothing shakes; left ⌥+F is noticed. macOS's
`kCGSSessionSecureInputPID` names the frontmost app and is not used. Whytap's
own password fields show nothing. Once secure input is seen off, every badge
leaves at once. The panel follows the selected Edge display and honours
screenshot protection while it is up. A bare key or Space leaves no event
at all.
[Decision](../.project-docs/decisions/2026-11-26-secure-input-holder.md).

### Another app intercepts a modifier shortcut: its logo shakes

An app with its own event tap can swallow Right ⌘ or Right ⌥ before Whytap
sees it; Punto Switcher bound to Right Option silenced Google search this
way. `HotkeyPressProbe`, an active HID tap on `flagsChanged` only (it passes
every event and reads only which modifiers are down; Accessibility, no Input
Monitoring), sees the physical press first. When Whytap's `NSEvent` shortcut
monitors never see that same press held (matched per press by event
timestamp; a key pressed together with Shift or another modifier is never
judged, as the monitors would not take it either), `HotkeyInterceptionGuard`
reads `CGGetEventTapList` and names the owners of the very enabled active
flagsChanged filters (by tap id) that existed when the press began, with the
same app in front, as possible interceptors; a press whose context could not
be read promptly is left unattributed. The same Edge badge shows the
suspected interceptor at full strength for about 3 s, then hides.
Each lost press restarts the timer. Hover reveals a message such as
"Punto Switcher may be intercepting Right Option". Long labels wrap
within the available width. The probe follows shortcut, capability,
Accessibility and session changes at once. Whytap's
own, Apple's and listen-only taps are never named; with no candidate nothing
is shown. While Secure Input's dimmed logo is up, the shake covers it for
those 3 s and it returns. A remap below the taps (Karabiner, `hidutil`),
Carbon combos and hold-Space are not covered.
[Decision](../.project-docs/decisions/2026-11-26-hotkey-interceptor-taps.md).

## Tool hotkeys

Settings → Shortcuts → Edge tools lists the complete tool catalog. Record or
clear a binding there and use Save. Revert discards the draft. Escape cancels
recording. New installs do not reserve Option 1–5.

On an individual feature page, click the keycaps or keyboard icon next to
**Show in Edge**. The inline editor uses the same recorder and conflict check
as the panel's **Edge shortcuts** list. Clear removes only the optional
binding. Unchecking a tool hides it from Edge and keeps its shortcut. The
primary recording shortcut remains available under Meeting notes.
Open Edge lives under Shortcuts → Edge tools. Earlier versions call this tab
Hotkeys.

Assign **Open Edge** in **Settings → Hotkeys** and click **Save**.
The shortcut starts unassigned. A saved shortcut works on all four sides,
even with **Show tools on hover** off. Whytap releases the registration
during shortcut recording. Moving the light preserves the binding.

At rest, hover over the light or press Open Edge to type immediately.
If you opened the tools by hovering, the first press keeps them open for
keyboard use. Press the shortcut again to close Edge without running a
selection, even with a query. The next press opens an empty search field.
During dictation or Agent work, hovering opens tools without taking focus
from the current field. Use the magnifying glass or Open Edge to search.
Up and Down select saved commands when the field is empty. A query searches
all tools and selects the first available result. Return runs the selection.
Escape clears a query and restores the previous page. With an empty field,
Escape releases focus. The shortcut opens the fan independently of the
pointer, so Escape also closes the fan in that case.

In Edge, secondary-click or Control-click a command and choose **Set Hotkey**.
You can also open **+** and click the keyboard icon or the shortcut on a row.
Both use the same recorder. Release all keys, then press **Return** or
**keypad Enter** without modifiers, or click the checkmark. If you use Tab
to select a button, either Enter key activates that button, including Cancel.
A conflict leaves the editor open for another combination. Escape cancels
the draft. **Done** closes the picker. Clicking a tool name changes fan
membership only.
The Record row shows the meeting shortcut when no extra tool shortcut is
available. Editing this row sets the extra binding. Use Settings → Hotkeys
to change the primary meeting shortcut or remove a tool shortcut.

A hidden tool can still receive a shortcut through **+** or the tool row
in **Settings → Features → Hover**. Tab after recording focuses a review
button. Return activates it. Escape or the cancel control discards the
draft without changing the saved shortcut.

Bindings use stable tool IDs in `HotkeyConfiguration.toolShortcuts` and
`hotkeys.toolShortcuts.v1`. Moving or hiding a tool keeps its binding.
`ToolHotkeyBinding.resolve` produces registrations with independent Carbon
IDs. Fan commands, search results and hotkeys share `HoverSlotRouter`.
Inline panels follow the same input and expansion checks. Actions and
navigation run directly. Turning off **Show tools on hover** disables
automatic opening and file drops. Explicit panel requests remain
available. Output Language requires Smart mode.

Press an Edge tool's shortcut again to close its panel. A different tool's
shortcut switches panels. Pinned Case, detached To-do and system dialogs keep
their existing behavior. A temporary display level indicator becomes interactive
on the first press. Links and Settings buttons still open the requested panel.

⌥H opens the Help Center in the default browser. Help in Settings, search
and Edge opens the same page. Settings, Hotkeys and Notes
shortcuts close the active window on their respective home screens. A window
in the background comes forward. A second Notes shortcut leaves the active
note editor alone.

Translate and Subtitles have independent shortcuts. Pressing one again closes
only its own window. Opening Subtitles leaves capture off until you press Start.
The existing Meeting record row remains the primary record toggle; Record in
the Tools section provides an optional additional shortcut for the same action.

Edge shows assigned keys beside each command title. The add control
has its own target. VoiceOver announces the shortcut and marks the selected
command. Record shows its primary shortcut when it has no extra binding.
The hints and shortcut reference read the same configuration.
Unassigned tools have no shortcut hint. Conflicts use the existing
physical-key model, including the fixed Help shortcut.
If macOS cannot register a binding, its saved row shows an unavailable message
with permission/shortcut recovery guidance.

On first load, explicitly saved legacy `hotkeys.hoverSlotNShortcut` values
map to the first five slots of the old Hover layout. A custom Edge order
does not affect that mapping. Empty positions and
invalid or Drop-only Space values are ignored. The resulting dictionary is
saved once; an intentionally empty dictionary prevents old slots from returning
after a clear, reset or backup restore. Existing legacy keys remain untouched
for compatibility. Configuration backups include the new dictionary.

### Assigning from a link

`whytap://hotkey/<HoverTool rawValue>?keys=<modifiers>+<key>` (for example
`option+shift+s`) proposes one tool hotkey. Modifiers are `ctrl`/`control`,
`opt`/`option`/`alt`, `shift` and `cmd`/`command`; ⌃ or ⌥ is required so a link
cannot take app shortcuts or typed capitals. Keys are A–Z, 0–9, US punctuation
and F1–F20. Quit cannot be assigned. Whytap shows its own dialog with Cancel as
the default and Assign enabled after one second; Assign saves through
`HotkeyPreferences.apply`, like Settings Save, then shows Settings → Hotkeys.
Keys owned by another action show a conflict and change nothing. An open
Hotkeys pane without unsaved edits picks up the new binding.

WHY: [Feature hotkeys](decisions/2026-10-19-feature-hotkeys.md),
[Hotkeys from links](../.project-docs/decisions/2026-10-21-whytap-link-hotkeys.md).

### Assigning from the Agent or a coding tool

The Agent ("give Shot ⌥S") and the plugin's `whytap_hotkey_set` use the same
key rule as links (⌃ or ⌥, no Quit, no coming-soon tool) and save through
`HotkeyPreferences.assignToolShortcut`, the Hotkeys Save path. There is no
dialog: the request itself is the user's, and the Agent shows
`Hotkey: Shot — ⌥S` above its answer. Keys owned by another action are refused
and change nothing. Guide: [application control](customization/app-control.md).
WHY: [Island tools and hotkeys](../.project-docs/decisions/2026-11-22-agent-toolbox-hotkeys.md).

Every hotkey is reachable the same way: `whytap_hotkeys_get` lists Drop
(dictation), the Agent, Google search, meeting recording, Open Edge, the answer's link
keys, Agent close and each tool with keys, Hold/Toggle mode, allowed modes
and default; `whytap_hotkey_set` with a `hotkey` id changes keys and/or mode
or resets it. It accepts exactly what the recorder accepts for that row —
bare keys such as `` ` `` and ⌘ combinations included — applies the row's
rules from Settings → Features (`FeatureHotkey.assign` / `setGesture`: Space
alone is Drop's and hold-only) and saves through `HotkeyPreferences.apply`,
so the conflict model above and the live re-registration are the Settings
ones. The reply carries `previous`, a one-call `undo` and, for keys taken from
other apps, a `takenEverywhere` line; a hold Drop on a bare key still types on
a quick press. Tool hotkeys and Open Edge can be cleared. WHY:
[Every hotkey from the Agent](../.project-docs/decisions/2026-11-28-agent-all-hotkeys.md).

## History

In Edge, History starts on the newest entry in the current tab. ↑ and ↓
move the focus and preview. ← and → switch between Agent, Drop and
Clipboard, stopping at each end. Each tab opens on its first available
entry. You can also click a tab name or an arrow next to the active tab.

Press **⌘Return** on the main keyboard or **⌘Enter** on the numeric
keypad to mark the current entry and keep History open. Press the same
keys again to unmark it.
⌘-click does the same for the row under the pointer. The numbered marks
keep their order across tabs. Marking an entry again after removing its
mark puts it last. Escape clears the marks.

During hold-to-record Drop, History ignores the modifiers already held
for Drop. If the recording shortcut includes Command, pressing Return
without another modifier follows the plain Return rule above.

- **Click** to copy the marked entries in order, or the clicked entry if
  nothing is marked. Marking and copying work without a paste destination.
- **Return** or **keypad Enter** without modifiers pastes the marked
  entries in order, or the current entry if nothing is marked. History
  checks the destination captured on opening and the clipboard before
  pasting. Whytap sends no Enter keystroke to submit a message.

A single pasted entry stays on the clipboard. After a multiple-entry paste,
History restores the previous clipboard unless a newer copy replaced it.
These keyboard controls apply to History in Edge. The embedded Toolbox
view does not take over the keyboard.

## Meeting-record hotkey

Manual Meeting Notes recording has a configurable global hotkey (default
⌥M, tap = toggle): press starts a recording immediately — mid-call too,
bypassing the detector nudge (empty pre-record lead-in, detector cooldown
engaged). Press again to stop through the regular finalize path. Record in
the fan starts a meeting through `MeetingsCoordinator.toggleManualRecording()`.
During recording, the timer and Stop control remain beside Edge while
Record is hidden in the fan. The saved order stays intact.

- Binding: `HotkeyConfiguration.meetingRecordShortcut`, row in
  Settings → Hotkeys, standard physical-key conflict model, Carbon tap
  registration (`RegisterEventHotKey` — ⌥M stops typing µ while bound).
- Capability off → the standard Take notes / Skip nudge doubles as the
  enable prompt: accepting IS the opt-in (flips the capability through
  `UserPreferencesCache`, then starts the recorder in the same gesture).
  Never a silent no-op.
- The "Meeting record" shortcut and its hint come from the live
  configuration like other shortcuts.

## Brightness keys

The Mac's own brightness keys are not a Whytap hotkey: they have no
`HotkeyConfiguration` binding, recorder row, `HotkeyHintView` or shortcut reference
entry. Settings → Features → Display → Brightness keys (off by default) lets
Whytap take them from macOS (`BrightnessKeys`, `BrightnessKeyEventTap`).

- A head-insert session tap for system-defined events (needs Accessibility)
  swallows brightness up/down presses, so the macOS indicator does not show.
  Each press steps the selected display's backlight by a sixteenth (⌥⇧: a
  sixty-fourth) and opens the Display strip as a glance: about 2 s, no
  keyboard focus, never over another panel under the pointer or a focused
  search.
- Two brightness-up presses at the maximum within 1.5 s, timed when the tap
  sees them, turn Extra on; the press that reaches the maximum and repeats
  from holding the key do not count.
- With Extra on, the first intercepted brightness-down press only turns Extra
  off and leaves the backlight and slider unchanged, including repeats while
  held. The next press lowers brightness normally (also with ⌥⇧). A first
  slider decrease likewise consumes the whole drag; a new drag or accessibility
  adjustment can then lower the backlight. Native macOS brightness changes,
  automatic brightness and battery or idle dimming keep Extra on; only
  Whytap's own first decrease (above), its switch, heat, a display change or
  another app adjusting the display end it.
- ⌘, ⌃, ⌥ or ⇧ (other than ⌥⇧) and an unadjustable display leave the keys
  with macOS. Turning off **Show tools on hover** still allows a
  brightness key to show the strip briefly (WHY:
  `.project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md`); ⌥ still opens Displays settings. Fn and
  Caps Lock do not matter. A press belongs wholly to whoever got its first
  event, Whytap or macOS, also across the hotkeys' rebuild. After a longer
  gap or a tap macOS disabled, the presses in progress finish with macOS.
- The tap is reinstalled with the other monitors after wake or an
  Accessibility change. As with every monitor, key contents are never logged
  or stored (invariant #2).

## Case Approve keys

In Case **Accept** mode, a prompt appears beside Edge when an app asks
to run a command with project keys. Answers match the physical key and
modifiers saved in Confirmations, including on a Russian keyboard layout.
These examples use the default bindings.

- **⌥Y** allows once. **⌥N** denies. **Escape** never answers a key request.
  When offered, **⌥A** allows all project keys for this app for the displayed
  1–240 minutes (default 15).
  Holding a modifier highlights its keycap. While both cards
  are visible, Case owns the shared shortcuts and Agent remains clickable.
  Recording a shortcut suspends key-use shortcuts. Connecting a harness or
  dictation client separately still uses Y, N and Escape.
- `CaseApprovalKeyTap`, an active head-insert session tap for key down/up
  (needs Accessibility), exists only while a prompt is queued. Only those
  answer chords are swallowed with their repeats and key-up. Bare letters
  and any combination that does not match pass through. Caps Lock does not change the match.
- Only the duration field is digits-only: letters and mixed pastes are rejected
  before insertion. Clicking or focusing it suspends the answer keys until editing
  ends. Return finishes editing and Escape restores its previous value. Opening
  a prompt keeps focus on the neutral card, without selecting the minutes.
- Nothing is swallowed or answered (keys and clicks) until the keyboard has
  been quiet for 300 ms: every key press while the prompt is unarmed starts
  the wait again, so ongoing typing in another app cannot answer it.
  Autorepeat of a key held before that passes through.
- 60 s without an answer denies. Several requests queue; one is shown at a
  time with a «+N» badge for the rest, and each gets its own arming delay.
- Without Accessibility the tap is not created and the prompt is answered
  by clicking. Key contents are never logged or stored (invariant #2).
- The buttons use `HotkeyHintView` (`.keycaps`) and `CaseApprovalKey.contents`.
  See [answer keys and numeric minutes](decisions/2026-10-21-case-approval-minutes-input.md).

## API examples

```swift
HotkeyHintView(label: "Quit", keys: [HotkeyGlyph.option, "Q"])  // response panel close row
HotkeyHintView(label: "Help", keys: [HotkeyGlyph.option, "H"])  // floating Keybindings hint
HotkeyHintView(keys: ["Space"])                                 // Drop = hold Space (the row already labels it)
HotkeyHintView(label: "Hold", keys: [HotkeyGlyph.command])      // Distinguish hold from tap
// Compact keycaps for a tool command
HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .compact)
// .bare remains for overline glyphs without per-cap chips.
```

Prefer sourcing the caps from config rather than literals where a binding
is involved: `HotkeyHintView(contents: configuration.dropVoiceShortcut.contents)`.
This keeps a rebound shortcut in sync across every surface.

## Checklist when adding a new hotkey

- [ ] Registered through the appropriate monitor — Carbon
      `RegisterEventHotKey` (`Sources/Sidekey/CarbonHotkeyMonitor.swift`)
      for a combo, `ModifierOnlyHotkeyMonitor` for a modifier gesture,
      or `SpaceHoldMonitor` (CGEventTap) for the hold-Space Drop gesture.
      All route through `HotkeyShortcutMonitor`.
- [ ] Surfaced via `HotkeyHintView` in every UI surface where the
      hotkey is relevant (close rows, hints, panels) — source the caps
      from `configuration.<shortcut>.contents`, not literals.
- [ ] Added a row to `HotkeyReference.swift`
- [ ] Pure-logic test for the register / unregister lifecycle
      (`Tests/SidekeyTests/CarbonHotkeyMonitorTests.swift` pattern)


## Screenshot editor

Screenshot uses the existing optional named tool shortcut in Settings →
Hotkeys → Tools. A single press starts area selection immediately. The
on-screen hint shows the configured keys until you start selecting. Release
and press again while the hint is visible to select the display under the
pointer and open the toolbar. A quick second press also works before the
hint appears. Enter copies the selection. A held key or
double mouse click leaves the selection unchanged. Choose Scroll before
annotating to capture a long page or wide table, then Done to edit. Local editor keys
come from `ScreenshotEditorKeys.tools` and are included in the shortcut reference.
A/R/O/P/T/B/N choose Arrow/Rectangle/Oval/Pen/Text/Redact/Numbered steps.
The removed Select/crop and Highlighter tools have no local shortcuts. ⌘C copies, ⌘S downloads PNG directly into Downloads, ⌘Z undoes and ⇧⌘Z redoes using the physical Z key in either English or Russian input. The screenshot toolbar contains four shortcut buttons, each grouping its tool icon and arrow keycap inside one border:
↑ Redact, ← Shape, → Pen, ↓ Text by default. Drag any toolbar tool/action or
an existing arrow assignment onto another pair to replace only the destination;
the source stays available. Click anywhere in a pair to choose any tool/command from its
native menu or reset that direction. Changes save immediately and preserve the
screenshot. The physical arrow keys execute the assigned functions. Shift-arrows move the crop 10 points; Option-arrows resize it. Assign
Move crop in an arrow menu for 1-point movement. Copy text is also available in
the menu. An arrow previously assigned to Share uses its default action again.
Other assignments stay in place. Screenshot temporarily releases
Agent Useful Links hotkeys so it owns arrows first. A bare arrow assigned to
another tool switches from a new empty label. While editing text, arrows move
the caret. Agent registrations return after the editor closes, using the
latest visible actions. Delete removes a selected
annotation. Tab and Shift-Tab move between enabled toolbar/settings controls and
the visible text move handle. With that handle focused, arrows move its label
one point (Shift: ten), and Return reopens text editing instead of exporting.
Return requires an explicitly selected area, then copies it and closes, waiting for active text redaction or Download to finish. Escape cancels
the current text edit or stroke, then the capture. Native inline text entry keeps
ordinary cursor, selection, clipboard and undo commands; Return commits the
label and copies/closes the editor. Shift-Return adds a line. Marked input keeps
its native composition confirmation/cancellation first. See [screenshots](screenshots.md).

## Case project deletion

While the project deletion question is visible in the focused Case window,
By default, ⌥N cancels and ⌥Y deletes the named project and its keys. Both buttons also
accept clicks. Additional modifiers and key repeats do nothing. These local
shortcuts yield to Agent and Case approvals.

For deletion through the Whytap plugin, one card lists the selected projects
and their key counts. By default, **⌥Y** permanently deletes the listed projects and
their keys on this Mac. **⌥N** or **Escape** cancels. An unanswered request
expires after 100 seconds. Temporary access and Bypass cannot approve deletion.

## Pinned Case project Escape

While a key project is pinned, the Esc and × controls on Edge close
that project. The first bare Escape belongs to the pin through key release,
including when another app has focus. It leaves recording, pending approvals
and Agent answers in place. The normal priority resumes on the next press.
If system interception is unavailable, click × or press Escape in Edge.
Modified Escape shortcuts keep their normal behavior.

## Agent answer Escape

The first bare Escape closes the visible Agent answer and is consumed before
it reaches the frontmost application. Its held repeats and release belong to
that same press. After the answer closes, the next separate press passes
through normally. Recording, composing, acting without answer content and idle without an answer
never arm this answer interceptor; modified Escape chords and other keys keep
their existing behavior. Drop recording, Screenshot, Case approval, shortcut recording
and Edge search temporarily keep Escape while an answer remains visible. Only a
still-visible answer rearms. The answer tap follows capture taps in the session
chain, preserving cancellation even before an activity flag updates. It does
not activate Whytap or steal keyboard focus.
Unavailable Accessibility interception leaves the close button and configured
Agent close shortcut available, without a passive double-action fallback.
See [decision](decisions/2026-10-23-agent-answer-escape-consumption.md).
