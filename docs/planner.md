# Whytap Planner

**Settings → Features → Tasks** shows its shortcut and opens it in the island.

Open **Search all tools → Tasks** for a compact list inside hover.
Your projects, history and shortcuts stay in place. The command line still uses `whytap todo`, and the MCP tools keep their `whytap_todo_*` names.
**Calendar** opens today inside Hover as an hour grid. After you connect, a calendar icon replaces **Connect**.
Calendar shows the calendars of this Mac: allow access once, and every account
in **System Settings → Internet Accounts** (iCloud, Google, Outlook/Exchange and
others) appears, with a tick per calendar.
Events are blocks from start to end, all one colour, each with the small logo
of its service (Google, Outlook, Calendar on this Mac, Zoom or Whytap), the time
range and the calendar name. A Google or Outlook account synced through Calendar
on this Mac shows the Google or Outlook logo. Taller blocks also show the
description and attendees as they fit; hovering a block that cuts anything shows
a bubble beside Hover with every detail (time, calendar, location, meeting link,
description, attendees). Every ticked calendar is shown. Clicking one joins its meeting link, or opens it in its
own calendar (Calendar on this Mac; Google or Outlook on the web for an account connected directly by an earlier build).
The tools can also be added from Settings → Features → Hover; adding this
feature does not change existing saved tool layouts or positional shortcuts.

## Tasks and Whytap events

Use the filter button next to **History** in either Tasks panel. Choose
**All projects**, a project, or **No project**. You can combine that choice
with **Needs your action**, **Ready for review** or **In progress**.
A filled filter means a selection is active. Open it to see the checkmarks
or choose **Reset filters** to see everything again. **History** follows
the project selection.

To create a project, choose **New project…**, type a name and press Return.
**Cancel** takes you back. New tasks go into the selected project.
**No project** includes earlier tasks and
new tasks captured without a project, including tasks added from Meeting Notes.

To move an existing task, click its title and choose **Move to project**,
or right-click it and choose **Move to Project…**. Pick a destination or
enter a new name. The task keeps its steps, completed history and source.
Choose **No project** to remove the assignment.

In Meeting Notes, choose **Add to Tasks** on a task to save it locally. The
task becomes the title. Its assignee, deadline and comment appear in the
summary when present, up to 1,000 characters in total. **✓ Added** stays
visible when you reopen the meeting, even if you completed or renamed the
task. Clicking **Add to Tasks** twice on the same card creates just one task,
even across two windows. Nothing else from the meeting is added automatically.

In Edge or the floating Tasks panel, start typing to filter task and subtask
titles. A matching step appears under its parent. Clear the field to restore
the list with your project and status filters. Press Return to create a new
task from the text, even if it matches an existing title. A successful save
clears the field. History and compact counts ignore the search.

Click a task’s circle to complete or
reopen it. Click a task from a service to see its details and the original
link. **Ask agent** is no longer in the task row or menu. **Check my
services** is still available in [Connectors](#checking-your-services).
Completed rows move below active tasks for this opening; reopening Tasks hides
them from the active list. **History** shows completed tasks with their local
completion date and time; click one to reopen it. Older completed tasks show
“Completion time unknown”. Hover a task to preview its project, source, full text and recent update without moving the list. Click the title to keep the details and actions open.
A title brightens under the pointer. A solid underline marks keyboard
focus when the pointer is elsewhere.
The draft survives closing the panel. Whitespace-only input does not block restore
or update restart. Escape or a click outside dismisses it;
Back returns to tools. Like other inline tools, Tasks follows Hover visibility and
meeting/agent priority: temporarily unavailable Hover does not open a second window,
and interrupted input is retained for the next opening. Existing local tasks and
Whytap events retain their archive format. This change does not delete local
content or existing calendar connections. The former Planner editor remains an
internal compatibility surface; normal Calendar entry points no longer open it.

## Keep Tasks above windows

Drag the title or any empty space to pull the list out of the island.
The same areas move the detached panel.
With Keyboard Navigation enabled, focus the title and press Return or Space.
Drag the title again to move the panel between displays. Move the pointer
to an edge or corner. A short white handle lights up where you can drag to
resize the panel. Resizing keeps the cursor and selection in your current
editor. The panel fits the list as you add tasks, expand details
or switch to History. Longer lists scroll at the height you chose.
Checking a task, opening details, choosing a filter or collapsing the panel
keeps keyboard input in your other app. Click a field to type in Tasks.
Saving the edit returns keyboard input to the other app. You can still
use Tab and collapse the list from the keyboard while working in Tasks.
The list stays on that display across desktops and ordinary full-screen apps.
Opening Tasks again brings the same panel forward.

Pulling out the list closes Hover. Hover over the island again to use another
tool. Click × to close the panel without opening the island or dismissing a
different tool. Next time you open Tasks, it resumes inside the island.
The draft, expanded task, edits and History view stay with
the list. The panel remembers its width, height limit and location on this Mac.

### Collapse Tasks

In the floating window, click − beside × in the header. The outlined
bubble counts tasks that need your action, the checkmark counts tasks
ready for review, and the progress arc counts tasks in progress. When
a task moves into a group, that counter briefly fills and drains.
Orange means action, green means review and blue means work.

Drag anywhere on the strip to move it. The list opens there at its
previous size and stays within the screen.

While Tasks is collapsed, a status change shows one Notify banner at
the island or Edge for three seconds. The new status appears above the
task title. Changes appear in order while the counts update immediately.
Click the banner to open Tasks with the new group first. Notify → History
keeps the original and new statuses.

Use a status such as `Needs you`, `Ready for review` or `In progress`.
You can add a colon and a short explanation. The counters cover active
top-level tasks with a recognized status. A checkmark here means review
is pending. Completing a task removes it from the counters.

The counters cover your selected project across all statuses. Click a count
to clear the status filter and put that group first. This keeps the draft
and pauses the search until you edit the text again. Click the arrow to
restore the previous filters in the usual order. Both actions keep your
draft and saved window size.

## Adding tasks from agents and scripts

Coding agents and scripts add tasks with the helper inside the installed app,
without restarting Whytap:

```sh
/Applications/Whytap.app/Contents/Helpers/whytap todo add "Send the deck to Anna" "Book the review"
printf '%s\n' "First task" "Second task" | /Applications/Whytap.app/Contents/Helpers/whytap todo add -
/Applications/Whytap.app/Contents/Helpers/whytap todo list          # active tasks
/Applications/Whytap.app/Contents/Helpers/whytap todo list --all    # with completed
```

Each call prints one JSON object. Exit code 0 means the tasks are saved:
`delivery` is `app` when the running Whytap saved them (they appear in Tasks at
once) or `file` when Whytap was closed and the helper wrote the planner file
(they appear on the next launch). `tasks` lists each title with its ID and
`added` or `existing`. An active sibling with the same title in the same project is reused,
so retrying is safe. One batch takes 1–100 tasks of 1–500 characters each;
line breaks inside a task become spaces, and one invalid task rejects the whole
batch (exit 2). Exit 1 reports `code`/`message`: `unconfirmed` (check with
`todo list`, then retry), `planner_unreadable` (the file is left unchanged),
`unknown_operation` (the running Whytap predates this command; update it).
The helper never launches Whytap. `open whytap://tool/tasks` shows the list.
It also works while the screen is locked, once the Mac has been unlocked
since startup.

### Projects in Codex and scripts

Use the optional `project` name with `whytap_todo_add` or `whytap_todo_update`.
The first write creates the named project. `whytap_todo_list` returns the
`projects` array including empty projects, plus each task's `project`.
An update without `project` preserves the assignment. Send `project: null`
to remove it. Project names match without regard to case. Subtasks inherit
their parent's project. Use `parentID: null` as well to move a subtask out
of its tree. The helper accepts the same changes.

```sh
W=/Applications/Whytap.app/Contents/Helpers/whytap
$W todo add --project Whytap "Check export"
$W todo set 1A2B3C4D --project Whytap --status "Testing"
$W todo set 1A2B3C4D --no-project
```

### Task files

An agent can [attach a file](customization/dashboards.md) straight to a
task. **Open file** opens the interactive document and any review notes
on one page. Tick checks as you go. They reset when you reopen the file.
The file stays with the task in History. Use **Remove File…** from the
task menu to clear it.

Select up to 500 characters in the file and open **Comments** to comment
on that passage. Leave the selection empty for a comment on the whole
file. Choose **Add** for each note, then **Send** to send them together
to the author of this version. Without an address, notes stay local.
A copied link never includes private drafts.

Any agent can use a [private inbox](customization/app-control.md#private-feedback-inbox).
Queued comments wait for the agent to check its inbox. For direct
delivery to an offline session you may need to send again when it is
running. If delivery is uncertain, check the conversation before retrying.
Whytap does not retry automatically. Earlier feedback stays with its
version in the same task. **Approve** accepts the current version and
leaves task completion to you. An author's reply grants no permission.

Separately, expand a task and choose **Attach Dash…** to select a personal
board. **Open Dash** goes to that board. The adjacent menu changes or
detaches the link. Both attachments can coexist. Each has its own chain
icon to drag the local link into a chat or click to copy. Add feedback
before sending. Neither action sends a message automatically.

### Subtasks and statuses

You can nest subtasks up to five levels deep in Tasks,
and each task can carry a one-line status (up to 300 characters) shown under its
title. Completing a task completes all its open subtasks; reopening it restores
the ones completed with it.

```sh
W=/Applications/Whytap.app/Contents/Helpers/whytap
$W todo add --json '[{"title": "Research the cleaner", "children": [
  {"title": "Run the check on the last 30 cards", "status": "done, results sent to Sveta",
   "children": [{"title": "Agree the plan with Sveta", "status": "waiting for feedback from Sveta"}]}]}]'
$W todo add --parent 1A2B3C4D --status "in progress" "Compare with last week"
$W todo set 1A2B3C4D --title "New title" --status "done"   # --no-status clears, --top / --parent moves
$W todo done 1A2B3C4D       # closes the task and its open subtasks
$W todo reopen 1A2B3C4D
```

IDs come from `todo list` (`id`, `parentID`, `depth`, `status`, `children`);
a unique prefix of at least 8 characters works too. Repeating the same tree adds
nothing new and refreshes the statuses it gives. Errors (`not_found`,
`invalid_parent`, `too_deep`, `parent_completed`, `status_too_long`) change
nothing. Each task shows its title and a short status, or a step count if
it has steps but no status. “На приёмке · Проверь переносы” appears as
“Готово · Проверь переносы” in the list. Clicking the circle confirms the task.
Until then it stays in Ready for review. Click the title to read longer
instructions and see the steps. **Add a step** and **Move to project** follow the steps.
Click the circle to complete a task. Use “+” on a subtask to add a deeper one.
Right-click a row to edit its full status or title.

### Tasks from your services

An agent can record where a task came from, so the row shows the service's mark
and who it is from, and the opened task shows the gist, a short history and a
link to the original:

```sh
$W todo add --json '[{"title": "Answer Sveta about invoice 214", "status": "Draft ready, waits for your OK",
  "source": "Gmail", "from": "Sveta", "link": "https://mail.google.com/mail/u/0/#inbox/18c2",
  "ref": "thread-18c2", "summary": "Sveta asks whether invoice 214 is paid.",
  "note": "Asks whether invoice 214 is paid."}]'
$W todo log 1A2B3C4D "Found payment order 4471" --source Drive    # --from WHO for a person
```

`source` is the service's name (up to 60 characters), `from` a person (120),
`link` an https address, `ref` the service's own id for the thread or issue
(200), `summary` up to 1000 characters, `note` the first history line. A task
with the same `source` and `ref` is never added twice, even after you closed
it. The history holds at most 12 lines of up to 300 characters; `log_full`
means the thread has grown into another task. What the task waits for belongs
in its status. Errors `invalid_link`, `details_too_long` and `log_full` change
nothing. `todo list` returns these fields under `details`.

### Checking your services

Settings → Features → Tasks → **Connectors** lets Tasks look into your services
by itself. It is off until you switch on **Check my services**. The list shows
the integrations of Claude Code or Codex, whichever you choose under **Checking**.
Switch on the ones To-do should read. You can write a
rule for each in plain words, for example "mail that asks me to answer or
decide; skip receipts". A service added to the harness later is not read until
you switch it on here. Each harness keeps its own list and model.

Under **Checking** you choose how often it runs (5, 15, 30 or 60 minutes) and
the coding tool and its model, independently of Whytap Agent. One check is one
request to that harness for all the chosen services. It reads only what arrived
since the last check that worked (the first one, the last 24 hours; never more
than 72 hours back), adds a task with the service's mark, sender, link and gist,
and adds a history line to a task that already exists instead of making a
second one. **Check now** runs it at once; the line beside it says when the last
check ran and what it did.

A check can only read. It may call the tools a service marks as read-only and
the four Tasks tools; sending, answering, changing, deleting, files, shell
commands and the web are refused by the harness itself, and it never closes a
task. A service with no read-only tools, one that needs sign-in or one that
does not connect cannot be switched on (they sit behind "can’t be checked").
Nothing runs while the screen is locked, a meeting is being recorded, the
Agent or a dictation is busy or the Mac is in Low Power Mode; the check waits
for the next minute. The text a check reads goes to the harness you chose, on
your own plan, and nowhere else.

On Codex a check runs without Codex's plugins, apps, shell and web search, so
only servers written in your Codex configuration (`[mcp_servers.<name>]`) can be
read; the ones you did not choose are switched off for that run. Codex does not
say in advance which tools a server marks read-only: it refuses the others at
the moment of the call.

**Watching without a model.** Where Whytap can reach a service the same way
your harness does (a local MCP server, or a remote one with its own headers),
it asks the service itself. The first time, the harness works out once which
read-only tool lists new items and with which arguments; after that Whytap
calls that one tool at the service's own pace (every 1, 5, 15, 30 or 60
minutes, set in its row), compares the answer with what it saw before, and
runs a model check only when an item is new or changed, for that service
alone, handing the model what it found. The row says which tool is used; its
menu also has "Learn again how to ask it". A service only the harness can
reach (a claude.ai connector, or one the harness signs in to) says so in its
row and is checked with a model at the "Check every" interval. To ask a
service itself Whytap reads how the harness starts it (command, environment,
headers, which may hold a token); it keeps that in memory only, never in its
settings or logs. Whytap calls no tool that the server does not mark
read-only.

**Add your own** copies a prompt for your coding agent. It either connects one
more service to your harness, so it appears in the list, or writes a script that
adds tasks on its own schedule with `whytap todo add --json` and needs no model.

MCP hosts get the same operations as `whytap_todo_add` / `whytap_todo_update` / `whytap_todo_list` / `whytap_todo_log`
from `whytap mcp` (see `docs/customization/app-control.md`), so an agent can
split a meeting note into tasks on any Mac with Whytap installed. Meeting notes
are local Markdown files in Application Support/Sidekey/Meetings.

The local planner is stored privately in Application Support/Sidekey/Planner.
Changes persist atomically before appearing in the interface. A newer file
saved by the helper or another local writer is adopted before every save and
shown as soon as the folder changes; it is never overwritten. Unreadable or
unsupported archives block writes and retain the original file; Retry loads a
restored file. A failed save keeps the editor/draft and reports an error.
The file (tasks and local events) uses the system's default data protection
class, so it stays readable while the screen is locked; a file saved by Whytap 2.2.22 or earlier
moves to that class on its first read.
Local tasks and events are not uploaded by calendar connections.
Encrypted backups include the Planner archive, calendar account settings and saved
OAuth credentials. The local content has its own Tasks & Calendar archive section;
connection metadata travels with settings and sign-in travels with credentials.
Token rotation alone does not create settings versions or full archive uploads;
the next ordinary or manual backup captures the current refresh token. A restored
calendar connection can ask you to sign in again if its saved token has expired
or been replaced by the provider.
Restore keeps the previous local archive for rollback. Archives from before
Planner support preserve connections already configured on the target Mac.

## Unified calendar

Calendar opens on **today** inside Hover. Use **Connect** or, once connected,
the calendar icon at the top right to open the Calendars page. The same choice is in
Settings → Features → Calendar → Calendars. It does not create a Whytap account. Previous/next day and Today stay in the panel;
opening Calendar again always returns to today. Hover an event whose block cuts
something for its full details; clicking it joins the meeting or opens the
original. A meeting/original link opens only when explicitly clicked.
Attendees come from Calendar on this Mac and Microsoft, stay in memory and are
never saved; direct Google connections do not read them.

**The Calendars page** has four states: not connected (one **Allow access to
calendars** button), access off (what to turn on in System Settings and **Open
Privacy Settings**), no calendars on this Mac (add an account in Internet
Accounts), and the calendars grouped by account with a tick each. Unticked
calendars leave the day; the choice is saved. Whytap's own events have no tick.
**Open Internet Accounts** is on the page and in Settings. Event times use the Mac’s current time zone. Matching
external iCalendar UIDs with identical occurrence bounds collapse into one agenda
item; unrelated events are never merged by title. Events spanning midnight and
all-day events appear on each applicable day with an exclusive end boundary.

Events are read-only in Hover. Whytap fetches the selected day on opening, day
changes, account changes and every minute while visible; there is no Refresh
button. Native calendar-change notifications update EventKit feeds at once.
How fast Google or Outlook events reach this Mac is up to macOS (iCloud and
Exchange push changes; Google over CalDAV is fetched every few minutes). Accounts
connected directly by an earlier build are polled every minute. Errors retain the last loaded data and are listed on Connect. Closing Hover stops
polling; there is no background sync or persistent external-event cache.

The explicitly opened panel survives pointer exit; Escape/outside click closes
it. During provider authorization the panel stays open so clicking the browser
or macOS prompt does not cancel the connection. Meeting/agent priority may
hide Hover, while the connection continues. Opening Calendar again resumes the
active connection; completion activates Hover only if it is visible. Failures
retain a retry path. Connections begun in Settings do not pin Hover.
Explicit Cancel/Back cancels the operation.
A visible Calendar defers restore and update restart; ordinary backups still run.
Disconnect removes local credentials/events, keeping the original provider data.

**Calendar on this Mac** (the only way to connect since 2026-11-23):
**Allow access to calendars** requests the macOS calendar permission. It shows
the calendars available through EventKit: iCloud, On My Mac, and every account
added in System Settings → Internet Accounts (Google, Outlook/Exchange, other
CalDAV). A Google or Exchange account shows its own logo. Meeting links come from
the event's URL, location and description (Google adds the Meet link there, Teams
invitations carry it in the body). What this does not give compared with the
former direct connections: Zoom Calendar Service calendars, structured
conference fields (a link only in Google's `conferenceData` or Graph's
`onlineMeeting` and not in the text is not found), opening an event on the web,
per-account permission (macOS grants all calendars at once), and update timing,
which macOS decides.
macOS requires full event permission even for reading; Whytap only reads.
macOS asks only when you press **Allow access to calendars** (the same words in
Hover and Settings), never when Whytap starts or Calendar opens. It asks once.
After **Don't Allow** nothing is connected: Settings and the Calendars page say
to turn on Whytap in **System Settings → Privacy & Security → Calendars** (Full
Access), with an **Open Privacy Settings** button; then choose **Allow access to
calendars** again, which needs no second prompt. If access of a connected
Calendar on this Mac is later turned off or limited to "Add Events Only", its
events leave the day, Settings shows **Open Privacy Settings** next to
**Disconnect**, and the connection is kept: allowing access brings the events
back. Calendar and Settings check the current permission when they open and when
you return to Whytap; Settings then reads the calendar list itself, without
opening Calendar. Accounts are told apart by macOS's account identifier, so two
accounts with the same name stay separate (the name gets its service).
This connection does not require a Whytap backend or a new Apple OAuth client.
An account connected directly by an earlier build and also added to macOS shows
each event once when the providers return the same iCalendar UID; copies with
unrelated identifiers cannot be matched.

**Direct connections (earlier builds, no longer offered).** Google, Outlook and
Zoom sign-in stays in the code but has no button: Google requires OAuth
verification and Microsoft shows an unverified publisher. Accounts already
connected keep working, are listed in Settings → Features → Calendar under **Connected
directly** with Disconnect, and an expired sign-in points to Internet Accounts.

**Google:** connected directly to Google Calendar API using a Desktop OAuth
client, `https://www.googleapis.com/auth/calendar.calendarlist.readonly` and
`https://www.googleapis.com/auth/calendar.events.readonly`. These only allow
listing subscribed calendars and reading events; calendar settings and sharing
permissions are not requested.

**Outlook and Teams:** connected directly to Microsoft Graph calendars using
delegated `Calendars.Read` and `offline_access`. Teams meeting links come from
the Outlook event's `onlineMeeting.joinUrl`; this is not a separate Teams chat or
meeting-bot integration. Organizational policies can require administrator consent.

**Zoom:** connected directly to **Zoom Calendar Service**, using
`calendar:read:list_calendar_lists` and `calendar:read:list_events`. This requires
that service and API permissions on the account. It is not a replacement for the
Zoom Meetings API: a Zoom client merely displaying a linked Google or Microsoft
calendar should connect that calendar's provider here. Zoom links on events from
any supported source remain joinable.

## OAuth app registration

Not used by the interface since 2026-11-23: Settings → **Integrations** shows
**Calendars on this Mac** and, only when such accounts exist, **Connected
directly**. The registration below is kept for those accounts and for a
possible return of direct sign-in. Repeated accounts received distinct
provider-based names automatically.

Use **Whytap** as the application name and public consent-screen brand.

The application owner registers native OAuth clients once. Packaged client
configuration is loaded from WhytapCalendarOAuthClients in the app Info.plist;
ordinary users choose an account in the provider browser and sign in. Source
users supply their own client at build time. A build without a registered client
shows an inline unavailable reason; it does not open an app-setup form or pretend
to have a working shared sign-in.
Live consent, organizational restrictions and provider-account compatibility
require acceptance with real accounts. Fixture tests do not prove live sign-in.
Provider registration and public verification remain separate external steps.
For shared Google and Zoom clients, `publicAccessApproved` must be the string
`"true"` in the private native-client packaging configuration after actual
approval. An absent, false or malformed value keeps new sign-in blocked in both
Integrations and Hover. Microsoft does not use this Google/Zoom review gate;
its organizational restrictions still apply. Source users can supply an
independent native client at build time.

Public integration information is available at
[whytap.ai/planner](https://whytap.ai/planner/), with a separate
[calendar privacy notice](https://whytap.ai/calendar-privacy/) linked from the
Integrations settings. The pages describe the feature as being prepared and do not
claim provider approval or a generally available release.

1. **Google Cloud:** enable Calendar API, configure the consent screen and create
   a **Desktop app** OAuth client. Add the account as a test user while the app is
   in testing. Enter the client ID and generated desktop client secret when
   required by Google. The desktop client uses a dynamically assigned
   `http://127.0.0.1:<port>/callback` redirect. Public distribution may require
   Google's OAuth verification. The shared Whytap registration is intended for
   public use: testing is a preparation stage, not a personal-only integration.
   Before submitting for verification, publish an accurate app homepage and
   calendar privacy notice on a verified domain, declare the two read scopes,
   and record the real browser-consent and in-app calendar flow for reviewers.
   A client ID alone does not mean that public access has been approved.
2. **Microsoft Entra:** register a public native app with the appropriate account
   audience and delegated `Calendars.Read` and `offline_access`. Register
   **Mobile and desktop applications → http://localhost/callback**. Whytap uses
   an ephemeral port; Microsoft's documented localhost exception ignores it.
   Leave **Allow public client flows** disabled: this browser-based authorization
   code flow uses PKCE and the native redirect type. The additional toggle is for
   flows such as device code and direct username/password authentication, which
   Whytap does not use.
   No client secret is embedded or required.
3. **Zoom Marketplace:** create a user-managed General app and enable **Use public
   client OAuth**. Set **PKCE OAuth Redirect URL** and **OAuth allow lists** to
   `http://127.0.0.1/callback`. This is separate from the ordinary confidential
   **OAuth redirect URL**, which rejects loopback URLs. Enable the two granular
   read scopes above and use the **Public client ID**, not the confidential
   Client ID or client secret. Development and Production have separate public
   IDs and PKCE configuration; configure the intended environment. Explain that
   the native app uses S256 PKCE and a temporary loopback listener with an
   ephemeral port. A public distribution requires Zoom's review. No confidential
   client secret is embedded or required.

Authorization opens the default browser; a temporary receiver binds only
127.0.0.1. Microsoft uses a localhost redirect, with that same numeric listener.
State validation, S256 PKCE, a three-minute timeout, cancellation, bounded request
sizes and listener cleanup apply. Account tokens and the configuration used for each connected account are
stored in the login Keychain under the existing channel's service. Short-lived
access tokens stay in memory and are excluded from backup. An access-only refresh
does not create a settings version or request a full backup; rotated refresh
tokens are persisted before an API call resumes. Disconnect cancels pending
refreshes so they cannot restore a deleted credential. Private responses use an
ephemeral URLSession without cookies/cache; requests reject redirects, and API
pagination rejects foreign hosts before sending authorization. No account
passwords, tokens or event content are logged.

## Verification

Tests use temporary archives, isolated defaults, an in-memory credential store,
fake provider responses and loopback callbacks; they never connect real accounts.
Offscreen fixtures use synthetic content and never show or register an app.
Native macOS compositor effects and real pointer/keyboard behavior still need
acceptance in the one shared installed application.

```sh
swift test --filter 'Planner|CalendarProviderTests|CalendarConnectionTests'
EXODIA_PLANNER_RENDER_DIR=/tmp/exodia-planner-preview swift test --filter PlannerRenderTests
```

Implementation entry points: `Sources/Sidekey/Planner/PlannerStore.swift`,
`PlannerWindowController.swift`, `PlannerView.swift`, `PlannerCalendarView.swift`,
`CalendarConnectView.swift`, `CalendarConnections.swift`, `CalendarRemoteClient.swift`,
`CalendarOAuth.swift`, `CalendarProvider.swift` and `CalendarHTTP.swift`.

Provider contracts checked on 2026-10-19:
[Apple event access](https://developer.apple.com/documentation/eventkit/accessing-the-event-store),
[Google desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app),
[Google Calendar scopes](https://developers.google.com/workspace/calendar/api/auth),
[Microsoft native OAuth](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow),
[Microsoft redirect rules](https://learn.microsoft.com/en-us/entra/identity-platform/reply-url),
[Microsoft public-client settings](https://learn.microsoft.com/en-us/entra/identity-platform/msal-client-applications),
[Microsoft publisher verification](https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview),
[Graph calendarView](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0),
[Teams meeting links](https://learn.microsoft.com/en-us/graph/outlook-calendar-online-meetings),
[Zoom OAuth and loopback](https://developers.zoom.us/docs/integrations/oauth/),
[Zoom Calendar API](https://developers.zoom.us/docs/api/calendar/).

## Packaging registered clients

Keep the owner's native-client configuration in the Git common directory as
`whytap-calendar-clients.plist`, outside version control. It is a plist dictionary
keyed by `google`, `microsoft` and `zoom`; each entry contains `clientID`. Only
Google's public Desktop client may include `clientSecret`; confidential web-app
secrets, access tokens and refresh tokens are refused.

Both packaging scripts run `scripts/configure-calendar-clients.py` before signing.
`WHYTAP_CALENDAR_CLIENTS_PLIST` can select another local configuration file. Use
`--require-all` on that helper to verify a candidate intended for all three direct
connections. Its output names providers only. Registration values never belong
in logs, public PRs or source documentation.
Discovery is relative to the helper's source checkout, independent of the shell's
current directory. A source ZIP without Git metadata can build with custom client
setup or an explicit configuration; `--require-all` still fails without registration.

Closing Planner stops calendar polling. Reopening refreshes the visible range.
EventKit change notifications are debounced and refresh only Apple calendars;
they do not restart remote-account requests. Disconnecting an account or removing
a calendar prunes its hidden-feed IDs. Hover no longer reads them; the saved
list stays for backups and older builds, with up to 256 hidden calendars and
the same bound in settings backup validation.
An open editor keeps its draft when another tool hotkey brings Planner forward.
An active calendar connection flow also defers Sparkle restart and backup restore,
even if its Settings window closes. Planner or inline Tasks being visible, or a retained new-task draft, defers Sparkle
restart and backup restore. Ordinary backups continue to capture saved content while Planner is open.
Backup work, a staged restore and pending backup maintenance also block new
calendar connection changes with an explanation until that work finishes.

## Public verification preparation

As checked on 2026-10-21, the shared Google Desktop registration exists, Calendar
API is enabled, and the two narrow read scopes are declared. Its public native
configuration is saved privately for packaging. The Whytap logo, homepage and
calendar privacy URL are saved in Google Auth Platform. Ownership of whytap.ai is
verified as a DNS-level Domain property in Google Search Console. Google publishing
status is **In production**, with an **External** audience. Branding has been
verified and published. Calendar data access is not yet verified: until approved,
Google retains its unverified-app warning and lifetime cap of 100 users for the
requested sensitive scope. Production status and verified branding do not approve
access to calendar events. The calendar data-access review has not been submitted:
a real demonstration video is still missing. A live check on 2026-10-21 reached
the warning and was cancelled without granting access after the user rejected it
for public use. New shared Google sign-in is gated in the candidate implementation.
The form text and recording storyboard are prepared in
[Google verification](google-calendar-verification.md).
The shared Microsoft native registration has been created in the separate owner
directory for personal Microsoft accounts and accounts in any Entra tenant. Its
Mobile and desktop callback is `http://localhost/callback`; only delegated
`Calendars.Read` and `offline_access` are configured. The unused default
`User.Read` permission was removed. The browser flow uses PKCE; additional public
client flows remain disabled. No client secret or tenant-wide admin consent was
created. The public native client ID is saved privately for packaging, preserving
the Google configuration. The Whytap logo, Planner homepage and calendar privacy
URL are saved. After explicit approval, the Microsoft association file was
published on whytap.ai and Azure confirmed whytap.ai as the publisher domain.
The owner chose to keep this registration under their own account and proceed
without Partner Center business verification for now. Publisher-domain
association does not establish a verified publisher. A future verified-publisher
application requires its separate business/domain/account prerequisites.
Live consent remains untested. Organizational policies, including risk-based
consent restrictions for unverified publishers, can block users in other tenants;
registration alone does not establish general public availability.
The working app has not been updated by registration or website changes.

The Zoom user-managed General app has been created. Development and Production
each have public-client OAuth enabled, the numeric loopback PKCE callback and
allow list saved, and separate public client IDs retained privately. The two
calendar read scopes, production PKCE justification, privacy notice and Planner
support links are saved. The IDs are staged separately from the active packaging
configuration; neither live consent nor public approval has been established.

Zoom submission remains incomplete. Its current console requires an ordinary
confidential redirect URL even with the separate PKCE callback configured. Resolve
that native-only submission requirement before claiming readiness. App listing
metadata, a current native-app terms page, Zoom-specific add/use/remove
instructions, EU/discoverability information and technical-design review also
remain. Public and unlisted distributions both require Zoom review; choosing an
unlisted app does not waive those requirements. Do not fill placeholder endpoints
or certify unverified security or legal claims to pass the form.

For Google's verification form, justify each requested scope from the actual UI:

| Scope | Required behavior |
| --- | --- |
| `calendar.calendarlist.readonly` | List subscribed calendars by name so Whytap can read their events and label each event with its calendar. |
| `calendar.events.readonly` | Read events for the selected day, show them on the day grid, and open an event's meeting/original link on click. |

The review video must show the real app and browser flow in English: open the
calendar, choose Google, show the consent screen and requested permissions,
finish sign-in, display a calendar containing synthetic example events, change
visible feeds, and disconnect. Use a dedicated test calendar/account without
private events. Offscreen fixtures and a client-creation screenshot do not replace
this evidence. Submit the real unlisted video and only confirm statements that
have been verified. A public registration does not imply organizational admin
approval or Zoom Calendar Service availability for every account.

Provider review requirements:
[Google sensitive-scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification),
[Google domain verification](https://support.google.com/cloud/answer/13804266?hl=en),
[Zoom app review](https://developers.zoom.us/docs/distribute/app-review-process/),
[Zoom listing and discoverability](https://developers.zoom.us/docs/build-flow/before-you-build/).
