# Privacy

Whytap has no accounts, no Whytap-operated servers and no telemetry. This
document lists every way data can leave the Mac, so that "no Whytap servers"
is a verifiable claim rather than a slogan.

## Recovering a failed model request

A pending recovery card can hold audio, text and an incomplete answer in
memory on this Mac until you finish, discard it or quit Whytap. Minimizing
a card or starting another dictation keeps it available. To keep a copy
outside Whytap, use Save audio or Copy. Recovery cards add no disk archive.
A retry uses the retained input for the failed step. If Smart has already
received a transcript, retrying Smart does not upload the recording again.

Meetings use their existing on-disk transcript and temporary recording.
When the recording is available, the failed meeting shows its cleanup time
and lets you save a WAV to a location you choose. This copy is yours to
remove. Reconnecting subtitles resumes live capture from that point.

## Edit with a second Drop

**Settings → Features → Drop → Edit** is off by default. When enabled,
starting another Drop within ten seconds in the same supported field sends
the new transcript and the last verified Drop to the text model selected in
**Keys & models → Models → Advanced → Edit**, even in Fast. The model also
receives the normal app name, mode and language hints. On upgrade, Edit
keeps the previous Smart model and provider. You can change them independently.
Each successful revision or addition starts a new ten-second window and
the next request includes the updated chain of dictated words. Earlier
text in the field stays out of the request. The Agent is independent.
Your usual Drop history setting applies. A pending Retry keeps its original
target and transcript in memory until retried or discarded.

A follow-up Edit can also send the three most recent short Edit
transcripts for the same verified draft to the same Edit model. These
can include words the model left out of the draft. A final wait or
unchanged answer gives you another ten seconds to clarify. Whytap keeps
these hints in memory. A new draft, a change to the editable fragment or
the end of the offer clears them. Edit never looks up earlier attempts
in History. [How clarification works](decisions/2026-12-30-edit-clarifications.md).

An Edit recording can send several requests while you speak, including
in Fast. When words stabilize, Whytap can send a partial transcript,
the verified draft and earlier phrases from the same recording, including
acknowledgements. This can happen as you start the next sentence. A correction to
earlier recognized words can send the original draft with the revised
transcript. When you stop, Whytap settles any pending change and, for
a valid final transcript and verified field, asks the selected Edit model
to check what remains. It sends the full instruction, earlier handled
speech, the original dictated text and the latest verified draft, even
when the draft looks complete. If a typed separator limited editing to a
new dictated fragment, only that fragment's versions are shared. If a reply
has an invalid format or an unexpected addition, Whytap can resend the
request to the same model once per recording, during dictation or at Stop.
Additional requests can increase provider charges. Escape cancels the edit and can
restore the draft locally. It cannot retract data already sent.

With Edit enabled, the local macOS log records whether a take used Edit,
the action the model proposed, whether Whytap accepted it and whether the
editor confirmed the change. Entries can include a random turn ID, timings,
text and response sizes, caret and range offsets, and fixed labels for waits,
retries, local repairs and rejection reasons. They omit the draft, dictation,
model response text and keys.

Local arm64 builds with build composition metadata also cache timestamped
Edit diagnostics in `~/Library/Caches/<bundle ID>/DropEdit/`, separately
from History. The daily file stops growing at 512 KiB. On the first write
of a UTC day or after relaunch, Whytap removes files outside the current
and two preceding UTC dates. Older files can remain until the next write.

Whytap verifies the field, text, length and caret locally using Accessibility.
It may check up to two trailing characters, text markers and the placeholder
length to identify a blank field or paragraph before insertion. These
checks stay on your Mac. Secure fields are excluded.
The underline uses local positions and font metrics without screenshots.
For wrapped paragraphs, Whytap can reuse the last line's measurements in
the same field for up to 90 seconds. These measurements contain no words.

## Vocab in Smart and Edit

Smart cleanup and Drop Edit (including Edit in Fast) send your Vocab list
as spelling hints to the text model you chose for that feature. Its provider
may differ from your speech provider and receives the list even if speech
recognition runs on your Mac. Whytap omits the list when it is empty.
Ordinary Fast dictation makes no request to a text model.

## What stays on the device

The local macOS log records Drop mode changes with a timestamp, the previous
and new modes, and a source (hotkey, island, settings, app control or external).
External means Whytap first observed a different preference on a read.
The entry includes no keystrokes, text or audio.

- Audio captured for dictation (Drop) and for meetings is processed in memory
  and, for meetings, staged as WAV chunks under `~/Library/Application
  Support/` only while the meeting is recorded and its note is created.
  After an interruption, Whytap can process the saved chunks on the next
  launch with Meeting Notes on, even after 24 hours. If processing fails,
  retries end 24 hours after the last chunk. Whytap deletes the audio at
  expiry or immediately if the first attempt was already overdue. A
  transcript that was already made stays on this Mac with the meeting, so the
  notes can be written again later without the recording.
  Packaged builds keep no research recordings.
- Adaptive Dictation (Settings → Features → Drop, on by default) compares
  what Whytap pasted with your edits in that field for up to 2 minutes.
  It counts a correction only when you press Return or Enter or click a
  recognized Send button and Whytap sees the same field empty twice.
  It checks the clicked button's English or Russian accessibility label.
  If the button takes focus, Whytap checks only the original field's
  character count. If you delete a one-word dictation, you can start
  retyping it in the same field within 1.5 seconds. A clear alone never
  counts as a submission. Switching away or dictating again discards the
  observation. Adaptive Dictation never saves, logs or
  sends field text, keystrokes, click locations or button labels. It skips
  password fields, terminals, password managers and Whytap's own windows.
  To count repeats, Whytap keeps salted hashes of short phrases with day
  numbers for 30 days in its settings on this Mac, outside backup and sync.
  A word is saved to Vocab, Replace or Filler only when you say yes.
- Whytap only reads the original audio or video file you drop into
  Transcribe or Note beside Edge. Its sound is decoded on this Mac into the same staged WAV chunks,
  which follow the rules above; that audio then goes to the provider chosen
  for Meetings. A file put in the "Note" box also sends its transcript to
  the Meeting notes model, exactly like a recorded meeting; a file put in
  the "Transcribe" box sends nothing to the Meeting notes model (until you
  click Make notes on that meeting). A video's picture is never decoded, copied or sent: only
  its sound is used. With Meetings set to On this Mac the audio does not
  leave the Mac. Nothing is sent for a file Whytap refuses (not a recording,
  unreadable, a video without sound). To show its drop area only for
  recordings, Whytap looks at the names of files being dragged anywhere on
  the Mac; they are not stored, logged or sent.
- Whytap saves custom note instructions on this Mac and sends them with the
  transcript to the provider you chose for Meeting notes when it writes a
  note. Preview and Download run on this Mac. The files contain the note
  without the separate transcript, instructions or internal task identifiers.
- Transcripts, agent history, clipboard history and meeting notes live in
  SQLite databases under `~/Library/Application Support/`. Delete them from
  Settings, History, or by removing the files.
  Clipboard keeps up to 50 recent text, image and file-path entries across
  restarts, with image attachments stored beside the database. New copies
  evict the oldest excess entries and their images. It does not import the
  existing pasteboard payload on launch. Copies that the source app marks
  concealed, transient or auto-generated (password managers, text expanders,
  Whytap's recovery code) are never recorded.
  History → Clipboard displays the latest 20 retained copies with scrolling.
  Single entries cannot be deleted: an entry leaves the history when 50 newer
  copies push it out, together with its saved image.
  Every removal from the History database also overwrites the removed bytes:
  copies pushed out by the 50-entry limit and older dictations and agent
  chats. Earlier versions removed entries without overwriting them, so
  pieces of old copies could stay readable in the database's unused space.
  Whytap therefore rewrites each History database once (SQLite `VACUUM`),
  in the background after launch. Every entry is kept. When the disk lacks
  room for its temporary copy (about twice the size of the kept entries), it
  waits for a later launch. This cleans the files themselves; it is not a
  forensic wipe of the SSD, snapshots or backups.
- A coding tool with the Whytap plugin (Claude Code, Codex) reads your meeting
  notes and transcripts only after you answer Yes to Whytap's question for
  that tool, once per Mac. What it reads goes to that tool's model provider
  under its own policy. Turning the tool's switch on in Settings ->
  Integrations -> Coding tools is the same Yes (it also adds Whytap's MCP
  server to the tool); off is No. The files themselves are ordinary files in your user account.
- Whycode (only a build signed with its Developer ID) can read the words of a
  Drop take while you dictate into Whycode itself, to show them in its own
  field, after you answer Yes to Whytap's question once. It never gets words
  dictated into other apps, meetings or Case. The words stay on this Mac
  between the two apps; turn it off in Settings -> Integrations -> Coding tools.
- API keys you enter in Settings → Keys & models ("Your key") are stored in the
  macOS Keychain under the app's own service name (`com.rootwise.sidekey`).
  Key values are never shown again after saving and are never written to
  UserDefaults, plaintext files or logs. UserDefaults holds only which provider
  and model each feature uses, plus the names and addresses of your own servers.
  Encrypted local history, optional recovery archives and settings sync can
  also contain the provider keys you saved (speech, language-model, Tavily and
  your servers' keys), protected by the independent backup key. No plaintext key export file is created.
- Cached model catalogs (a file in the app's Caches folder) and the results of
  key and model checks (provider, model, status, time; never a key, audio or
  text) stay on the Mac.
- Smart sends the cleanup model you chose the transcript of your dictation,
  the name of the app you dictate into, Whytap's own instructions and your
  language settings. Switching to Smart while recording sends the entire
  transcript for processing if Smart is still selected at Stop. The audio
  stays with the speech provider that started the recording.
  Only an opted-in Edit repeat includes a previous Drop.
  Whytap checks short additions typed at the end of that Drop locally.
  Spaces and line breaks stay on the Mac. For other additions, Whytap
  keeps a temporary digest in memory to verify the insertion point.
  The model receives no manually typed text from this check.
  To pick a destination format (Markdown, Slack, Telegram) it reads, on
  the Mac, only the focused field's Accessibility role and the document's
  address; these are not sent with the request or logged.
  Rich clipboard conversion for recognized chat apps runs on the Mac, using
  the same clipboard suppression and restore as ordinary dictation.
- Diagnostics use the unified system log (`os_log`, subsystem
  `com.rootwise.sidekey`) and, in the local builds described above, the
  [Edit cache](#edit-with-a-second-drop). They never contain transcripts,
  prompts, replies or keys. `Tests/SidekeyTests/LLM/LocalPathLoggingInvariantTests.swift`
  enforces that for the provider paths that carry this content.
- Planner tasks and local Whytap events stay in a private atomic JSON archive
  under Application Support/Sidekey/Planner. External calendar events are held
  in memory while using the unified calendar, without a persistent event cache.
  Their attendees (names, addresses, responses), read from Calendar on this Mac
  and Microsoft only, are never written to the archive, backups or logs.
  Calendars of this Mac are read locally through macOS (EventKit): Whytap holds
  no credentials for them and sends no request for them. Accounts connected
  directly by an earlier build keep their credentials in Keychain, never logged.
  Public native OAuth client configuration can be bundled for normal sign-in.
  Planner content, calendar settings and saved account credentials are included
  inside encrypted backups; external events are fetched again after recovery.

The old Projects catalog, index and workspaces stay unused. Previously
connected folders keep their access settings in [Agent connectors](agent.md#connectors).

Whytap keeps each connector's access mode, settings and tool definitions in
`Application Support/whytap/assistant/sources.json`. Credentials stay in
Keychain and go to the connector's process environment or its HTTPS headers.
For custom servers and older presets the Agent model may receive tool descriptions to
classify tools and suggest a read check. This can incur an API charge.
Opening the connector catalog does not scan other apps’ MCP settings. A
proposal from a coding client stays in memory until you review it or quit. Approved Claude
Code and Codex clients can see connector names and status. The setup tools
provide no access to connector content or credentials. Review each local
command carefully because it runs with your account's permissions.

Browser sign-in for Gmail, Calendar, Slack, Linear, Jira Cloud and Notion
goes directly to the provider. Whytap listens temporarily on this Mac for
the browser response. It stores the resulting credentials in Keychain and
uses them only with that service. A downloaded Google Desktop client file
stays where you saved it. Removing the connector deletes Whytap’s local
credentials. To withdraw the underlying grant, also revoke it at the service.

These connectors check the available tools without reading personal content
at setup. On request, the Agent can send results including email, calendar
details, private messages and work items to the model provider you selected.
Choose a provider that does not train on those results. Slack search also
requires a provider that does not retain them. Whytap omits answers derived
from Slack real-time search from saved conversation and chat history. Other
answers can remain locally. Your organization’s policies may restrict access.

New connections start in **Read only**. Previously enabled connectors also
use **Read only** and disabled ones stay **Off**. Whytap applies your choice
to the server's current tools, including new ones. Limit access at the
service to the data you want the Agent to use.

On compatible Telegram connectors, **Ask before sending** lets the Agent
look up chats, search, read messages and download media without a prompt.
To resolve a Telegram name, Whytap can look up matching chats
through that same connector. It keeps this lookup local to the send and
uses the resolved ID. Chat previews from this lookup stay out of the
model request.
For an outgoing Slack message, Whytap asks Slack for the conversation
name or user handle. By default Whytap asks you to approve each message,
email, file, page or issue. [Bypass mode](agent.md#bypass-mode) skips
Agent approval and one-time Google prompts for enabled operations.
It preserves connector access settings.

The Agent can use information from one service in another tool during the
same request or a follow-up. For example, a project name from a private
message can become part of a web search or a query to another connector.
These lookups can run without a prompt, even when sending requires approval.

Dash uses the existing local Monitor folder for snapshots and server references.
The network table calls the built-in server collector Monitor.
The app renders board HTML and CSS in a nonpersistent view with page scripts
and external resources disabled. Custom dashboards read local snapshots. Server status
uses the existing fixed read-only Linux metrics collector. UT/Sferyx configuration belongs to
the user’s local files and is absent from the source repository.

The Display tool reads and sets the display backlight through macOS DisplayServices
while its hover strip is open (each Brightness keys press opens it), and reads the
level once when hover opens with Display pinned and when Settings -> Features ->
Display appears. While Extra or Hold brightness is on, it also reads the selected
display's level every half second with the strip closed. External changes keep
Extra enabled. Optional Hold restores the chosen backlight level, including
changes made through native macOS controls; Whytap adjustments update its target.
Sleep and inactive-session notifications pause Hold, and heat or unavailable
hardware ends it. Hold's target and state remain in memory only.
The tool does not read battery charge or load and keeps no battery history.
While Extra is on, it scales the display's
transfer table through Quartz; macOS gives the display its own table back when
Whytap quits, crashes included. Only the Brightness keys switch is saved. The
tool requests no macOS permissions; Brightness keys use Accessibility (below).

Notify stores notification history (up to 500 events), including text, links,
colors and logo names, locally under Application Support.

While Tasks is collapsed, its built-in Notify source saves the task title
and both status labels in that same local history. Turn it off
in Settings → Features → Notify to stop new entries and cards. To delete
existing entries, open Notify → History and click Clear beside Tasks.

User-configured scripts
can access the external sources required by their integration with the user's
authorized credentials. They run with ordinary user permissions while the app is
open and stop on quit; Whytap does not send notification content to a model or an
Whytap server. Script output is not logged and stderr is discarded. History and
source controls are in Notify. [Script contract](customization/notifications.md).

<a id="what-can-leave-the-device-and-only-when-you-choose-it"></a>

## What can leave the device and when

| Route | Where data goes | When |
|---|---|---|
| Meeting detector (FluidAudio Silero VAD) | nowhere; a one-time download from Hugging Face fetches the model | the first time the detector checks for speech |
| On this Mac speech (Parakeet, optional) | Audio stays on the Mac for recognition. Hugging Face receives requests for model files without your audio or transcripts. | On Apple Silicon, choose **On this Mac** during setup or click **Download** in Settings for the first install. If Parakeet v3 is installed, Whytap automatically downloads Ultra (about 630 MB) in the background at launch. If the update fails, Whytap retries at the next launch. |
| Your key: speech (Soniox, Deepgram, ElevenLabs, OpenAI, or a self-hosted endpoint speaking the OpenAI Realtime protocol) and text (OpenRouter, OpenAI, Anthropic or a custom OpenAI-compatible endpoint) | the provider or endpoint chosen for that feature in Keys & models, with your key (a custom endpoint may need none). Each feature's data goes only to its own provider, including its recovery path; nothing moves to another provider | while the feature's route is in use |
| Agent (off by default) | Whytap Agent sends your request, Agent memory, recent conversation and tool results (including file contents, web pages or a requested screenshot) directly to your selected provider (OpenAI, Anthropic or OpenRouter) or custom server. A custom server receives only its own key, if configured. Whytap normally asks before file edits and commands. Reading, requested screen captures and some local changes such as adding a to-do can run without a card. [Bypass mode](agent.md#bypass-mode) skips the usual Agent cards. Calculations and counts without attachments make no model request. | When you submit a request |
| [Agent attachments](agent.md#attachments) | The selected Agent provider or custom server receives extracted text and prepared images. The file name and path stay local. The same request may need several model calls. The attachment itself stays out of conversation history and diagnostics. The saved answer can quote the attachment. | Only after you submit the Agent request. Removing a preview or closing the field discards the local draft. |
| To-do check of your services (off by default) | your own Claude Code or Codex (the one chosen for the check), on your plan: the rules you wrote, the titles, sources and refs of open tasks that came from services, and whatever the chosen services return to its read-only tools (mail subjects and text, messages, issues, events). Whytap sends nothing itself and the check cannot send, change or delete anything in a service | every 5–60 minutes while Check my services is on in Settings → Features → To-do, and on Check now; not while the screen is locked, a meeting is recorded or Low Power Mode is on |
| To-do asks a service itself (part of the check above) | the service's own MCP server, started or reached exactly as your harness does it: one read-only tool call asking for new items. To do that Whytap reads the server's command, environment and headers from the harness; they may hold a token and are kept in memory only, never written or logged. Nothing goes to a model until an item is new or changed | at the service's pace (1–60 minutes) while Check my services is on |
| Agent connectors | A query to a server or search provider can include details from other services. Enabled actions send their destination and content to that connector, without a review in Bypass mode. The selected model provider can receive connector names, tool descriptions and parameters, and results including excerpts from connected folders. A local server may contact its service. | On setup or recheck for tool classification and test reads, when asking the Agent, and when performing an action |
| Agent model mark | public image files on OpenRouter for the displayed model author; no API key, cookies, audio, prompt or reply. Bundled marks appear immediately; a small local cache is disposable | asynchronously when the voice mark is shown, at most weekly per cached author; failures retain usable artwork |
| Key checks | the provider of the key: a free request (model list, key or account endpoint) that sends only the key. A restricted ElevenLabs key may need a minimal paid speech request, made only when you save the key or press Check now | when you save a key, press Check now, or open Keys & models and the last result is a day old |
| Model catalogs | the public model lists of OpenRouter and Deepgram (no key), and the model lists of Soniox and Anthropic (your key); a custom server's `/models` list. Only the request itself is sent, no audio or text | when you open Keys & models and the cache is a day old, save a key, or press Refresh models |
| OpenRouter providers | OpenRouter, with your key: the list of providers serving the model selected for an OpenRouter feature, with their latency and throughput. Only the request itself is sent, no audio or text. A pinned provider then receives that feature's requests alone, with no fallback | when an OpenRouter row is shown in Keys & models (reused for 5 minutes) |
| Model probes | The selected provider receives one second of digital silence for speech models or a short test prompt for text models. For Agent on a custom server, Whytap asks the model to call a test function. No tool runs. The check never includes your audio, transcripts, prompts or notes. Your provider may charge for it. | only when you pick a model that is not in the built-in list, or press Check now |
| Encrypted backup | your private GitHub repository or the folder/sync service you selected; only authenticated ciphertext leaves Whytap | after you explicitly configure and enable Backup |
| Calendars connected directly by an earlier build (new connections use the calendars of this Mac) | the Google, Microsoft or Zoom account provider of that connection; token refresh and event queries for the displayed date range | while the calendar view is visible or refreshing; local tasks/events are not uploaded |
| Agent web search | Whytap Agent uses the selected model provider's search when available. | When a request uses search |
| Monitor | the SSH targets configured locally by the user; optionally Doppler to resolve credential references | while Monitor is open; custom collectors run separately under the user’s control |
| Google search hotkey | a `google.com/search` URL opened in your browser | when you press Right Option |
| Help links (Settings footer, Help window, Help tool) | `whytap.ai` and the Help Center `whytap.ai/help/` open in your browser; Whytap sends nothing itself | only when you click a link |
| Sparkle updates | GitHub Releases (`appcast.xml` and the DMG) | hourly check, download only on your click |

OpenAI speech uses the same OpenAI key as its language models. A dictation on
an OpenAI route streams the microphone audio to `wss://api.openai.com/v1/realtime`
while you record, and a take the live stream could not finish (or Retry) is
sent once as a WAV file to `https://api.openai.com/v1/audio/transcriptions`.
Meeting audio, recorded or from an audio or video file dropped into Transcribe or Note, uses its own configured provider. OpenAI speech is available
for dictation, Agent voice and Voice search. A self-hosted server is never sent to api.openai.com, even when it names
an OpenAI model. An older saved OpenAI choice from the former Models tab stays
OpenAI and runs only when that OpenAI key is stored; it is never moved to
Soniox and never brings back the separate OpenAI speech key of older builds.

Each provider has its own data-use terms; check them before pasting a key.
Data-use policies depend on the selected provider and its account settings.

## Permissions

- Accessibility: Type Helper, only when enabled (reading the keys of the
  word being typed and correcting it), global hotkeys (hold Space, Right Command), detecting an
  editable text field before recording, the focused field's role and
  document address for Smart formatting, verification of the dictated range
  and its position for Edit and, only
  when Brightness keys is switched on in Settings → Features → Display, the
  Mac's brightness keys.
- Microphone: dictation and meetings.
- System Audio Recording: the other side of a call, only while a meeting is
  being recorded. The audio tap is created at recording start and torn down
  at stop.
- Post Event (part of Accessibility on current macOS): the synthetic
  Command-V used to paste.
- Calendars: only after **Allow access to calendars** in Calendar or Settings ->
  Features -> Calendar. macOS requires full event access to read the Mac's calendars;
  Whytap only reads events. Google, Outlook and other accounts come from System
  Settings -> Internet Accounts; Whytap no longer offers direct provider sign-in.

Type Helper (Settings → Features → Type Helper, off by default) uses the
keys you press to correct keyboard layouts, common typos and punctuation.
Choose any combination. All three run on this Mac. Upgrading from Switch
keeps layout switching as the only selected option until you choose more.
For English and Russian spelling, Type Helper can consider the current
word and the two preceding words in the same field. The app includes
dictionaries, counts for pairs, triples and phrase endings, and two
small spelling models. **Fix typos** compares possible spellings on
your Mac. The models never learn from your typing. Type Helper can remove
a space before punctuation and correct a word before Return.

If you install the optional writing model on an Apple Silicon Mac, it can
check up to four completed words at a time. It runs inside Whytap and
clears its temporary word lookups after each prediction. The model files
are separate from the app. Whytap never downloads them or sends your
typing to a service.

For a correction in another app, Type Helper uses Accessibility to check
the selection and request just the expected text immediately before the
caret. It skips the correction if the text has changed. When the field
does not support this check, it skips changes to earlier words and all
corrections on Return. It can still correct a single word at a space or
remove the space you just typed. It never copies the field to the clipboard.

While Type Helper is on, it keeps the keys of the last few words in memory, compares them with
word lists inside the app, and forgets them when you click, use a shortcut or
change app. A word you took back with Backspace is remembered, in memory only,
until then too, so it is not changed again. Nothing you type is written to a
file or a log or sent anywhere; only the words you add to "Always replace" and
"Never replace" are saved, in Whytap's settings. The Type Helper switch and
all three correction choices stay on this Mac and are excluded from settings sync.
They are included in a settings backup.
Type Helper stays out of password fields, terminals, code editors and password
managers.
Inside Whytap only specific ordinary editors such as Agent Text, Google,
Translate and Tasks participate. Type Helper checks the text immediately before
the caret against the word it is about to replace. It skips Case, provider
keys, shortcut recording and its own word lists.

The hold-Space detector reads keyboard events only to recognise the trigger
key and Escape. The Brightness keys tap receives only system-defined events,
such as the brightness, volume and media keys, and acts only on the
brightness keys. Key contents are never logged or stored.

## Case and AI assistants

Whytap Agent calls Case inside the app using its own registration. Names,
counts and public descriptions returned by Case may be sent to your selected
model. Enter secret values only in the Case form. External clients talk to Whytap through a
local Unix socket in Application Support (owner-only); only the bundled
`whytap` helper, verified by its code hash, is served. An AI sees project names,
key names and your descriptions, never values: `whytap case run` puts values
only in the environment of the command it starts and masks them in its output.
Values never appear in command arguments, MCP responses, client config files or
logs. Masking is best effort: an AI that deliberately transforms a value can
still read it, so register only assistants you trust. Case **Accept** mode asks before use unless a
temporary grant is active for this app and project. Case **Bypass** skips
that prompt. Both are separate from Agent Bypass mode.

**Case → Allow** lets you pick keys from several projects and give
connected agents Bypass for those keys. Agents can request access through
the plugin. Whytap shows the requesting agent and lets you add others.
**Allow Bypass** lets each selected agent use all listed keys in future
commands without asking. A key granted separately does not expose its
siblings. The encrypted vault and its backups include these permissions.
To remove one, open the agent in Case and choose **Allowed keys → Remove →
Save**. Project-wide Bypass may still apply.

A connected client with access to all projects can create an empty project.
To add a key, the client can open a form with its public name and description.
You enter the secret in Case. The plugin can delete selected local projects
and keys only after you confirm the list in Whytap. Deleting a local copy
does not revoke the key at its provider.

Case Protect is on by default. While Case is unlocked, Whytap checks
messages and tool output in supported local histories for complete saved
values. One switch in Settings → Features → Case controls all checks on
this Mac. You can turn it off even while locked. This stops checks and
dismisses the banner. Existing Notify entries stay available.

No client connection, plugin or sign-in is required. Checking a chat
grants the client no access to Case. Whytap looks in these default locations
under your home folder.

| Client | Local history |
| --- | --- |
| Codex | `.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` |
| Claude Code | `.claude/projects/<project>/*.jsonl` |
| Cursor | JSONL in `.cursor/projects/<project>/agent-transcripts` or one folder below |
| Antigravity | `transcript.jsonl` and `transcript_full.jsonl` in `brain/<chat>/.system_generated/logs` under `.gemini/antigravity`, `.gemini/antigravity-ide` and `.gemini/antigravity-cli` |
| OpenCode | `.local/share/opencode/opencode.db`, read-only, including committed WAL changes |
| Gemini CLI | `.gemini/tmp/<project>/chats/session-*` in JSON or JSONL |
| GitHub Copilot CLI | `.copilot/session-state/<session>/events.jsonl` |
| VS Code | `workspaceStorage/<workspace>/chatSessions` and `globalStorage/emptyWindowChatSessions` in the default Code user folder |
| Cline and Roo Code | `tasks/<task>/api_conversation_history.json` in each extension's VS Code global storage, also under `.cline/data` for Cline |
| Pi | `.pi/agent/sessions/<project>/*.jsonl` |

Dated events count from Whytap launch or the last time you turned
Case Protect back on, whichever is later. Unlocking can catch up on
events written during a lock. VS Code responses use the request time.
For Cursor records without timestamps, Whytap checks new files created
during this period and lines appended to previously observed files.
Earlier undated lines in an existing file are skipped. A newly copied
transcript can appear new. Other records without readable dates are skipped.

A five-second banner beside Edge shows the source logo, project and
key name. With Screenshot Protection off, screenshots can include those
details. The banner follows Whytap's capture setting immediately, and
Shot excludes the protected banner.

A match only establishes that the value appeared in local history.
It cannot tell whether a provider received it. Checking never changes a
chat, intercepts input, contacts a model, blocks a command or revokes a key.

Whytap skips links and network volumes. Each pass considers up to 64
recent files per client, with a 24-hour window, 4 MiB per file or row
and 8 MiB of payload per client. OpenCode checks the most recent 4,096
row IDs per supported table. Whytap can miss older or oversized records,
partial writes, custom locations, unrecognized formats, short or common
values, encoded values and output a client leaves out of its history.

The first match for each saved key adds one Notify entry with the project,
key name and source. If several keys match at once, they share one banner.
Notify entries stay in memory until cleared or Whytap quits. Locking Case
hides them immediately. They are excluded from the Notify archive and copy
actions.

While Case is unlocked, a faint iridescent outline highlights the entire key
row. The key name shows “Detected in AI chat” on hover and exposes it to
VoiceOver. The highlight survives clearing Notify, restarting Whytap,
renaming or moving the key, and switching Case Protect off and on.
Further matches for that key stay quiet across chats and tools. Saving a
different value clears the highlight and allows one new warning. Deleting
the key removes its mark.

Local preferences store the switch, the opaque IDs of marked keys and
numeric file metadata (identity, size, offset and modification time). These stay
outside Whytap backup and settings sync. The check never writes names,
key values, key fingerprints, file paths or matching text to disk.

## Encrypted recovery copies

Backup is optional. Whytap encrypts the portable workspace before copying or
uploading it, including provider keys and independently recoverable Case data.
The recovery code is saved once outside Whytap; a local Keychain copy allows
routine backups without repeatedly requesting it. GitHub authentication is not
the decryption key. The code is excluded from Whytap's clipboard history when
copied through its recovery-code button, marked private for other clipboard
applications, and cleared after two minutes if the clipboard has not changed.
Other applications decide how they handle private clipboard markers.

Restore verifies a whole archive before applying selected groups on the next
normal launch. Imported jobs and executable configurations do not run on their
own. External clipboard file originals, SSH keys and credentials managed by
other applications are not silently copied. [Coverage and recovery](backup.md).

## Translation and subtitles

Translate sends submitted text to the chosen Translation LLM route. Subtitles
send system audio to the engine chosen in Keys & models -> Models -> Subtitles:
Soniox (`stt-rt-v6` live translation) with the Soniox key, or OpenAI
(`gpt-realtime-translate`) with the OpenAI key; the provider returns the
translation and the transcript of what it heard. Without a choice they use
OpenAI, or Soniox when only a Soniox key exists, and the engine that first
runs is remembered, so adding the other key later does not move the audio.
If the chosen engine's key is missing or unreadable, Subtitles do not start
and are never sent to the other provider instead. Without either key
Subtitles do not start. A session ends by itself after one hour, like Stop. It never opens the microphone or creates a
recording/meeting note. Forty recent lines stay in memory, with no automatic
history saved. Copy writes translations only after a click. Window close,
Cancel and sleep stop capture and cancel requests. See [translation](translation.md).

## Live conversations and editable results

Hold the built-in Agent voice shortcut to speak. A pause can trigger
a request and an action while the microphone is still open. Releasing
the shortcut closes the microphone and finishes the last phrase.
Tapping the text shortcut opens the field without starting the microphone.
Whytap detects speech on the Mac. The selected speech route processes the
detected segments, including a short lead-in. With your key the speech
provider receives that audio. Local recognition runs on the Mac.
The Agent receives final requests and replies in text. Whytap saves no
continuous Live recording.

Dictating with Drop closes the Agent microphone. The dictated words go to the
Drop speech route, not to the Agent. During Computer Use the Agent sends no new
screen while you dictate. Text you insert on the shared display can appear in
its next view.

A confirmed phrase can reach the Agent model even if the Agent decides to
stay quiet. Whytap skips common hesitation sounds before this request.
It keeps an unfinished thought in memory within the same hold and context.
Silent decisions create no Agent history entry. Completed answers use the
existing local history, including after a card closes.

Whytap keeps up to two result cards in memory. Spoken requests can include
their temporary IDs, order, type, distance from the latest reply, whether
each card is on screen and whether you clicked, scrolled within it or used
a result shortcut. Whytap checks its own panel. It sends no pointer position
for this purpose and cannot tell whether you read the answer. No camera,
eye tracking or additional screen capture is involved.

**Computer Use** is off on a new installation. If enabled with Agent actions,
a spoken or typed task can start screen sharing and immediate control.
Whytap shows no separate sign while the Agent has control. While the voice
input is open, sharing stays on between requests in the same app, and each
phrase you say to the Agent includes the current view of the display. After
you release the key, sharing continues only until the current task is done.
It ends earlier when you say “stop”, switch to another app, open the
text field or say nothing for 60 seconds. Lock, sleep and password fields
end it at once. A single screenshot does not keep it on.

ScreenCaptureKit captures one display locally at up to 10 frames per
second during control. Manual sharing includes your pointer. Computer
Use hides it from the capture and marks the Agent's last click on the
next picture it sends to the model. The mark stays out of Shot and
the original frames. The filter excludes this Whytap process.
Other apps, notifications and private content can appear. The
stream includes no camera or audio. The model gets the current view at
each step. A requested Shot or other tool can supply an additional image.
There are no model requests just to watch an idle screen.

The built-in Agent can handle a simple Live request to open an app
locally without sending an Agent model request. The selected speech
recognizer still processes spoken input. The command and reply can appear
in history and in model context on later turns.

**Computer Use** grants direct control of the front window on that display for
this share. Ordinary clicks and typing can run immediately. Recognized
send, publish, payment and delete actions require confirmation. Unlabeled
controls rely on the Agent identifying their purpose. Voice decisions use the configured
speech provider. Whytap checks the final phrase locally. The Agent
provider can receive the window title,
visible control labels, requested values and the results of actions.
If a field lacks focus or a click cannot reach the window, the Agent can
receive fresh control labels from that window to find the target. The
readback after typing reports whether the field matches, without
copying its value into the action receipt.

When Computer Use is allowed, each Live request names the app that was in
front when you spoke. Before the Agent opens another app, it reads the visible
text of the window it leaves, without field contents, and sends it to the
same Agent provider with the next step. The text is kept in memory for later
phrases of this share. It is not saved. If an app name is not found, the Agent
gets the names of your open apps. Password managers are left out of all three.

The local action log records the type of action and its outcome. It omits
labels, coordinates and text. A request to read a page can include nearby fields. Whytap keeps full
values for exact transfers in memory during this share. This does not
require the general clipboard. Page content and speech recognition can
mislead a model. Use this mode only while you can watch the result.
Separate permissions for service connectors continue to apply.

Whytap does not send the screen to a model known to lack image input. The
Agent never reads password managers during Computer Use. Without Bypass mode,
clicking or typing in a terminal or script editor asks first. The names of a
task's steps come from the Agent model and are not saved in history.

Turning off Computer Use in Agent settings stops automatic control.
A display or model change ends the share.
Screen contents already sent cannot be recalled. Stream frames are held in
memory and omitted from the saved conversation and logs. A requested Shot
becomes an editable working copy. Descriptions of what the Agent saw may
remain in replies and history. Provider retention and charges apply.

For prompt caching Whytap can send a random conversation ID to OpenAI or
OpenRouter and mark reusable instructions for compatible routes. The ID
contains no key, file path or prompt. A cache can still contain provider
input under that provider's terms. Automatic caching, duration and charges
depend on the model and service. Whytap does not request extended retention.
Local diagnostics can record provider-reported cache counts.

Outside Live, screen capture is on demand. A screenshot request can send
recognized text, selected image previews or both to the model.
Vision runs on the Mac. Reading clipboard or History items, a meeting,
a window's labels or a field can put that content into the model request.
Check the requested source on the approval card. Bypass can skip prompts
for reads. Outside **Computer Use**, an Accessibility action gets a review card.
Protect private content before requesting a capture, including before
asking for redaction. A later edit cannot retract an earlier model request.

Editable working copies live in app memory, scoped to the conversation,
route and workspace. Lock, sleep and inactivity clear them. Replies, copied
items, exports, saved notes and existing histories have their own lifetimes.

## Screenshots

Screenshot capture is explicit. Screen Recording access can be requested from
the Screenshot tool or its Allow button in Settings → Permissions; refreshing
the displayed status never requests access. Screenshot capture requests permission
on invocation. Shot keeps the capture and edit history in memory. Copy & exit
puts the edited selection on the clipboard, Copy text copies the recognized
text, and Download saves a PNG in Downloads. Entire area covers the selected rectangle with opaque black.
Automatic text redaction and Copy text use on-device Vision. Scroll collects
overlapping stills of the selected area as you scroll. The assembled image
stays in memory until you choose an export action. No provider receives a Shot.
With Screenshot protection off, Shot adds visible Edit decoration locally.
Both Shot and Agent screen capture exclude protected Case banners. Agent
capture always excludes the Edit decoration. This leaves the underlying text
in the original application visible. Crop out secrets before sharing a Shot.
Exports contain flattened edited pixels. Clipboard copies may enter ordinary
clipboard history. Automatic detection can miss sensitive details.
Inspect the image and cover missed text using Entire area. See [screenshots](screenshots.md).

When a Right Command request needs screen context, Whytap Agent can
capture a single frame of one display. Whytap uses its Screen Recording
permission and returns a JPEG to the selected model. Whytap saves no screenshot
file and leaves the clipboard alone. Your provider may retain the
image according to its policy. Typing `/screen` asks for such a frame directly.
Looking at the screen shows no approval card. The capture tool stays out of
background To-do checks and the shared MCP server for external clients.

The dedicated `Application Support/whytap/agent` folder keeps `AGENTS.md`
memory and session IDs. Whytap Agent stores bounded conversation text and card
references in `native-conversation.json`. The Agent can resume a conversation within 15 minutes.
Recent replies can include details from connected services. After a successful
send, Whytap keeps a short confirmation with your request. Raw tool responses
and answers based on Slack real-time search stay out of this file.
The file stays on this Mac until replaced. Your provider sets its own retention policy.
Older local conversation files may still contain previous requests and images.
