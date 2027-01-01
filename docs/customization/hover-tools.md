# Add or change a hover tool

Edge shows up to five commands at a time. Scroll the fan to reach the rest.
Use **+** or **Settings → Features → Hover** to choose tools. Drag a command
in the fan to reorder it, or use the move actions in Settings and VoiceOver.
Settings itself can move or be removed. Clicking the idle light still opens
Settings, and **+** stays available even when the selection is empty.

Search covers the full catalog. Activating a result leaves the saved order
alone. A named shortcut belongs to a tool, so it keeps working after a move
or removal. Right-click a command and choose **Set Hotkey**, use the keyboard
control in **+**, or edit the binding in Settings.

## Source map

All paths below start at `Sources/Sidekey/`.

| Responsibility | Source |
| --- | --- |
| Persisted identity, title, icon, description and kind | `Settings/HoverTool.swift` (`HoverToolRegistry` is in the same file) |
| Effective order, legacy fallback, insertion, removal and reordering | `Settings/HoverLayoutStore.swift` (`edgeTools`) |
| Tool to activation effect, inline panel requests | `DynamicIsland/HoverSlotRouter.swift` |
| Action closures and preview defaults | `DynamicIsland/IslandActions.swift` |
| Visible commands, frames and shortcut labels | `DynamicIsland/EdgeFanWindow.swift`, `DynamicIsland/EdgeFanLayout.swift`, `DynamicIsland/EdgeShortcutLabel.swift` |
| Inline tools, size and placement | `DynamicIsland/IslandView.swift`, `DynamicIsland/EdgeCommandLayout.swift`, `DynamicIsland/EdgeCommandSurface.swift` |
| Floating text translation and system-audio subtitles | `Translation/TranslationWindowController.swift`, `Translation/LiveSubtitleModel.swift` |
| Inline monitoring, picker and refresh lifecycle | `Monitor/MonitorHoverPanel.swift`, `Monitor/MonitorStore.swift` |
| Inline brightness strip, backlight hold, Extra boost (display table + EDR trigger) | `Brightness/IslandBrightnessStrip.swift`, `Brightness/ScreenBrightnessController.swift`, `Brightness/GammaBrightnessBoost.swift`, `Brightness/BrightnessHeadroomTrigger.swift` |
| Brightness keys (event tap, steps, Extra gesture) and the Settings -> Features -> Display settings | `Brightness/BrightnessKeys.swift`, `Brightness/BrightnessKeyEventTap.swift`, `Brightness/DisplayBrightnessSettings.swift` |
| Press ownership, scrolling, drag and context menu | `DynamicIsland/EdgeFanPanel.swift`, `DynamicIsland/EdgeToolInteraction.swift` |
| Measured targets inside a tool | `DynamicIsland/IslandHoverHitBridge.swift`, `DynamicIsland/IslandPanel.swift` |
| Tool picker and shortcut editor | `DynamicIsland/EdgeShortcutPicker.swift`, `DynamicIsland/IslandHoverHotkeyEditor.swift` |
| Search state, filtering, aliases and text input | `DynamicIsland/EdgeFanSearch.swift`, `DynamicIsland/EdgeToolSearch.swift`, `DynamicIsland/IslandHoverToolSearch.swift` |
| Tool list, switches, move actions and bindings | `Settings/Features/HoverFeatureView.swift` |
| App services and hotkey dispatch | `AppDelegate.swift` (`onToolHotkeyActivated`) |
| Feature hotkey labels and hints | `Hotkeys/HotkeysSettingsView.swift`, `HelpWindowController.swift` |
| Inline Tasks and daily Calendar | `Planner/TodoHoverView.swift`, `Planner/CalendarHoverView.swift`, `Planner/CalendarConnectionFlow.swift` |

## Tool contract

1. Give the tool a stable camelCase `HoverTool` case. `rawValue` is persisted in
   UserDefaults: do not rename or recycle an existing ID.
2. Add registry metadata. Choose `.action`, `.inlinePanel`, or `.navigate` to a
   Settings destination. Prefer an existing destination when it already fits.
3. Extend `HoverSlotRouter.effect(for:)`. For an action, add the matching
   `IslandActions` closure with a harmless preview default and a real production
   handler in `AppDelegate`. For an inline panel, also add its panel state and
   view in `IslandView`.
4. Keep the tool's effect consistent across the fan, search and feature
   shortcuts. Include aliases in search. Check how a hotkey handles a
   command that is already open.
5. Derive the visible slice from `HoverLayoutStore.edgeTools`. A profile
   without an Edge selection inherits the older Hover order. An explicit
   empty selection stays empty. Preserve the full saved list when scrolling,
   filtering or hiding Record while the meeting timer and Stop are visible.
6. Use the same frames for rendering and hit testing. Keep navigation,
   shortcut labels and VoiceOver descriptions usable on every side. Respect
   Reduce Motion and expose hover, pressed, focus and disabled states.
7. Check the tool's actual state when building its label and status. Dash
   uses `.inlinePanel` / `.openPanel(.monitor)` for its dashboard picker.
   Display opens the brightness strip.
   Brightness keys can show the strip briefly without taking keyboard focus.

`scaffold-hover` creates an isolated view and checklist, not a registered feature.
The native app has no executable plugin loader. Integrate the requested source
change and rebuild it with the canonical development script.

## Checks

```bash
python3 scripts/customize.py test --filter 'HoverToolTests|HoverLayoutStoreTests|HoverHotkeyTests|EdgeCommandTests|EdgeDragScrollTests|EdgeFanSearchTests|EdgeFanTests|EdgeInputTests|EdgeShortcutTests|EdgeToolInteractionTests|EdgeToolSearchTests|IslandHoverHitBridgeTests|OpenEdgeHotkeyTests|MonitorDashboardTests|BrightnessHoverToolTests|ScreenBrightnessControllerTests|GammaBrightnessBoostTests|BrightnessBoostFrameTimerTests|BrightnessKeysTests'
python3 scripts/customize.py build
```

- Exercise empty, short and scrolling selections on all four sides. Add,
  move and remove tools, including Settings. Check the saved order and
  shortcuts after relaunch. Check the meeting timer without losing Record's
  position.
- Search for an unpinned tool. Test keyboard and pointer activation,
  clearing the query with Escape, and clicking outside to release focus.
  Idle hover can focus search. During dictation or agent work, passive
  hover must leave keyboard focus with the current app. Open Edge and the
  magnifier explicitly request search.
- Check the Dash picker, a native dashboard and Back in the same panel.
  Check that an HTML report opens in a window. Check the Display strip
  and the brightness-key preview. Use fake displays and input taps in tests.
  A live Extra check needs consent because it brightens the screen.
- Keep fixture windows offscreen. Record macOS, backdrop and accessibility
  settings with visual evidence. Offscreen rendering cannot verify how
  macOS composites these windows over the desktop.

## Diagnose hover regressions

For a missed command, compare `EdgeFanPanel`'s press and release targets
against `EdgeFanLayout`. A drag must never launch the command. Check the
pickup frame and the destination after scrolling in `EdgeToolDrag`.
For a missed click inside an open tool, inspect the measured target and
viewport in `IslandHoverHitBridge`. Changing context or closing the tool
must cancel the press. Keep the search field active until a selected result
can handle its mouse-up.

For a focus regression, distinguish an idle hover, a deliberate search and
a transient brightness preview. Verify Escape with and without a query.
In Vocab, check that typing survives pointer exit and Escape releases text
focus without saving the draft.
