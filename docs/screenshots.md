# Screenshots

**Settings → Features → Screenshots** shows Shot's shortcut, Screen Recording
and a Capture button.

Find **Screenshot** in the island's **Search all tools**, or add it from
Settings → Toolbox. Settings → Hotkeys → Tools can assign its optional named
shortcut. Existing layouts and shortcuts are preserved.

Settings → Permissions → **Screen Recording** shows a green checkmark when
access is granted, or **Allow** when it is missing. The first **Allow** only
asks macOS; later presses read **Open Settings** and open System Settings →
Privacy & Security → Screen & System Audio Recording. Returning to Whytap or
clicking Refresh updates the status. Screenshot invocation can also request
this access; opening Settings or launching Whytap never requests it. In the next version
after 2.2.26, the first Screenshot press without access shows only the macOS
dialog; its button leads to
System Settings. A later press without access shows Whytap's own explanation with
Open System Settings. It is optional for other features. Follow macOS's reopen instruction after finishing
current work.

The visible screen freezes before the editor opens, including Whytap's current
Hover. Hover keeps its current open/closed state during capture; capture does not
wake, close or exclude the island first. Press the Shot shortcut once and drag
to select a region. A hint at the bottom shows the shortcut. Press it again
to select the entire display under the pointer. You can take time to read
the hint. It disappears when you start dragging or select the display.
The first press freezes the pixels immediately. Holding the keys
or double-clicking the mouse does not select a display. The toolbar opens
with the selection. Edit first or press **Enter** to copy and close.
A second press cannot replace a gesture or existing edit.
With Screenshot protection off, Shot includes the visible Edit underline.
Protected Case banners stay hidden. If a display is unavailable, check
its connection and retry. Selection belongs to the display where it starts. The floating toolbar stays
outside the crop where space permits, flips above a bottom-edge crop and is
never included in the image.

The main toolbar uses icons for every command. After the four arrow shortcuts
come Arrow, Shape, Pen, Text, **Redact** (filled rectangle), Numbered steps,
**Scroll** (four arrows), **Copy text**, Undo, Redo, **Pin**, **Download**,
**Copy & exit** (two pages next to the Return keycap) and Cancel.
Drag to select a smaller region. The toolbar wraps on narrow displays.

Hover over any toolbar button or tool setting to see what it does and its key,
for example **Copy text — recognize the text in the selection, copy it and
close (OCR on this Mac)**. The first hint appears after about half a second;
moving to the next button shows its hint at once. A click, a key press or
leaving the button hides it. The same text is the control's VoiceOver help.

Copy text can also be found from the island: type **OCR**, **распознать**,
**copy text**, **recognize text** or **text from screen** in **Search all
tools**. The result reads **Shot — Copy text**: it opens Shot; select an area,
then click Copy text.

Hold Shift while drawing with Pen to draw one straight line from the point
where the drag started. It snaps to the nearest 45 degrees (horizontal,
vertical or diagonal) and stops at the crop edge without bending. Releasing
Shift mid-drag continues freehand. Shift does not change other tools.
Color, width, shape and redaction mode appear in a **separate adjacent settings
panel** for the current tool; color/width are remembered per tool. Choose Text,
click anywhere inside the crop and type directly there. Click an existing label
to place the caret and edit; native selection, clipboard commands and text undo
stay in the label. From a new empty label, press an arrow assigned to another
tool to switch immediately. Shift-Return adds a line. Hover shows an outlined
label and a separate move handle; drag that handle to reposition it without moving
the crop. The selected label keeps its handle visible. Tab can focus the handle;
arrows move its label one point (Shift: ten), and Return edits it. Empty labels
are discarded. Escape restores the text before this edit or discards a new label;
a second Escape cancels capture. Finishing an edit or move creates one screenshot
undo step. Handles, editing outlines and the caret never enter exported pixels. Click the
active tool again to stop drawing, then move annotations or move/resize the
selection by its corners. The toolbar stays above the screenshot when you
release the mouse. A click outside the selection or a drag that leaves it
less than two points wide or high keeps the previous selection and toolbar.
Shift plus arrows moves it. Option plus arrows resizes it (bare arrows run their assigned tools). Black masks
can be deleted or undone. They stay anchored to the redacted area.

## Redact

**Redact → Entire area** is the default. Drag over a secret to cover the
entire rectangle with solid black. The editable original remains in this
session for Undo. Copy, Copy text and Download see the flattened selection.

**Text and numbers** uses local Vision to cover detected lines and individual
characters. Check for missed details such as faint digits. Use Entire area
to cover anything sensitive. A failed detection leaves the image unchanged.

## Scrolling screenshot

1. Select the scrolling part of a page, list or conversation. Avoid unrelated
   video and animated panels. Click **Scroll** before adding annotations.
2. Move the pointer into the outline. Scroll slowly up or down for a long
   page, or left or right for a wide table. The first matching movement
   sets the axis for that image. Start in the middle if needed. You can
   reverse direction and extend either end without duplicating content.
   The panel shows the captured width and height in pixels. If overlap is
   lost, move back slowly until matching resumes. Repeated or changing
   content can prevent a reliable match.
3. Click **Done** to review the joined image. Scroll to inspect the joins,
   redact details or annotate it. **Enter** copies the whole selection,
   including the parts outside the viewport. Cancel returns to the original
   frozen selection without changing the clipboard.

Capture uses on-demand stills. The image can grow to 32,768 pixels along
the scroll axis or 48 million pixels in total to bound memory.
The editor keeps all accepted rows. Screen layout and Space changes end
the session. A capture error returns to the original selection.

## Keep a reference on screen

Select the instructions you want to follow, then click the pushpin next to Download.
Shot closes the editor and keeps the edited selection above your other windows
as you switch apps or desktops. Drag the image to move it. Move the pointer to
an edge or corner until a short grip appears, then drag to resize. A regular
image keeps its proportions. A stitched capture stays at its original scale
so you can scroll through the instructions. Use the window’s close button
when you finish. Pin leaves your clipboard alone and saves no file. Closing
the window or quitting Whytap discards that pin.

## Editing and export

Numbered steps places consecutive numbers.

**Copy text** (the text viewfinder) recognizes text and numbers
from the selected, edited area on this Mac, copies plain text and closes the
editor. It reads the same flattened pixels as image export, including redactions and
placed labels; text outside the crop is excluded. Accurate system recognition
supports English and Russian and keeps language correction off for numbers and
codes. Whytap prepares recognition in the background when it opens. If you
copy text before preparation finishes, the first request can still take
longer. Progress stays visible and Escape cancels without copying a late result. If no
readable text is found or recognition fails, the editor stays open for retry or
image copy. A clipboard write failure restores the previous readable contents
while the operation still owns the clipboard; it never restores over a newer
copy from another app. No provider key, model download or network request is needed.

Copy writes flattened PNG pixels to the clipboard and finishes. **Return /
numeric Enter** does the same after selection. Release the mouse before
copying or saving. While a gesture is in progress, Shot ignores export commands.
Once text detection starts, Return waits for the finished redaction before copying.
Return during Download waits for the file and copies the same PNG. If copying
fails, the editor stays open and the downloaded file is still available. A failed redaction keeps the editor open. In the
inline annotation editor, Return commits the current text, then copies/closes.
**Download** (or ⌘S) writes PNG directly into Downloads, using a readable local
timestamp such as `Screenshot 2026-10-20 at 20.30.15.png`. Existing files are never
overwritten; a fully written temporary file is published by an exclusive atomic
rename, with staging removed on success or failure. A collision adds `(2)`, `(3)`, and so on. The editor stays open and
shows “Downloaded to Downloads as …” with the actual filename, also announced to
accessibility. Folder/write failures leave the editor open for retry.
Capture uses the full pixel resolution supplied by ScreenCaptureKit, including
Retina scale. Copy and Download preserve those pixels without resizing. PNG encoding itself is lossless. Retina PNG stores its logical point size as
well as its pixel dimensions, so apps respecting PNG resolution do not paste it
at double size. Captures/history stay in memory until an
explicit
export; no screenshot files are written automatically. Copies may enter the
ordinary clipboard history. Exports carry no editable original layers.
There is no provider setup, account, app-managed model download or API request.

Editor shortcuts, also listed in Help: A Arrow, R Rectangle,
O Oval, P Pen, T Text, B Redact, N Numbered steps, ⌘C Copy,
⌘S Download, ⌘Z Undo, ⇧⌘Z Redo. Undo/redo also work with Russian input.
Bare arrows default to ↑ Redact, ← Shape, → Pen, ↓ Text. Four shortcut buttons sit directly on the screenshot toolbar. Each encloses its tool icon and arrow-key hint inside one shared border, with wider gaps between pairs.
Drag a toolbar tool/action onto one to replace its function, or drag one arrow's
assignment onto another; the source remains. Click anywhere in a pair for the native
menu of every tool/command and Reset this arrow. Assignments save immediately,
without leaving the editor, copying the screenshot or cancelling capture. The
physical arrow keys execute those assignments; Tab and Space reach the menus.
You can assign Pin or Copy text from the menu or drag either onto an arrow. If you assigned
Share in an earlier version, that arrow returns to its default. Other assignments stay in place.
Shift-arrows move the crop 10 points; Option-arrows resize it. Move crop can
also be assigned to a bare arrow for 1-point movement. Screenshot owns arrows
before Agent; text fields keep native cursor movement. Closing Screenshot
restores Agent’s current arrow actions. Delete removes the selected annotation. Escape cancels the
current drawing first, then capture. Return requires a selected area, then copies that area and closes. These are local editor commands.

Opening Screenshot again while capturing or editing keeps the current editor
and edits instead of toggling it closed. A stalled capture times out after ten
seconds with a retry message, releases its activity flag and permits a new
shortcut attempt. This deadline does not apply while editing. An unchanged screen-parameters notification
is ignored; actual display-layout or Space changes cancel stale captures.
Unassigned keys are consumed locally, preventing responder recursion. Tab and
Shift-Tab traverse enabled toolbar/accessory controls; both bars avoid a notch's
top safe area. Local
lifecycle diagnostics contain only static events and cancellation reasons. App-initiated update
restarts wait for the editor, local processing, dialogs and unsaved edits to
finish. Returning to idle alone never restarts Whytap.

Implementation: `Sources/Sidekey/Screenshots/`. Tests use generated images and
unshown windows. Real capture, permissions, multi-display compositing, clipboard
delivery and Downloads access require verification in the installed app.
