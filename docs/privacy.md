# Privacy

Whytap has no accounts, no Whytap-operated servers and no telemetry. This
document lists every way data can leave the Mac, so that "no Whytap servers"
is a verifiable claim rather than a slogan.

## What stays on the device

- Audio captured for dictation (Drop) and for meetings is processed in memory
  and, for meetings, staged as WAV chunks under `~/Library/Application
  Support/` only while the meeting is recorded and its note is created. If
  processing fails, the recording is kept for retries for at most 24 hours
  after it ended and then deleted; the meeting stays listed as failed. A
  transcript that was already made stays on this Mac with the meeting, so the
  notes can be written again later without the recording.
  Packaged builds keep no research recordings.
- An audio or video file you drag onto the island to make a meeting is only
  read. Its sound is decoded on this Mac into the same staged WAV chunks,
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
  language settings. It does not read or send the text of that app's window.
  To pick a destination format (Markdown, Slack, Telegram) it reads, on
  the Mac, only the focused field's Accessibility role and the document's
  address; these are not sent with the request or logged.
  Rich clipboard conversion for recognized chat apps runs on the Mac, using
  the same clipboard suppression and restore as ordinary dictation.
- Logs go to the unified system log (`os_log`, subsystem
  `com.rootwise.sidekey`). They never contain transcripts, prompts, replies
  or keys; `Tests/SidekeyTests/LLM/LocalPathLoggingInvariantTests.swift`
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

The Projects feature has been removed. The app does not open the old project
catalog or index, scan registered folders, or attach saved project notes and
source excerpts to agent requests. Existing project-library files and separate
project-agent workspaces are left on disk, unused; they are not migrated into
the regular agent workspace.

Monitor dashboard snapshots and server connection references also stay locally.
The app runs a fixed read-only Linux metrics collector through SSH; dashboards
cannot embed commands or executable HTML. UT/Sferyx configuration belongs to
the user’s local files and is absent from the source repository.

The Display tool reads and sets the display backlight through macOS DisplayServices
while its hover strip is open (each Brightness keys press opens it), and reads the
level once when hover opens with Display pinned and when Settings -> Toolbox ->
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
colors and logo names, locally under Application Support. User-configured scripts
can access the external sources required by their integration with the user's
authorized credentials. They run with ordinary user permissions while the app is
open and stop on quit; Whytap does not send notification content to a model or an
Whytap server. Script output is not logged and stderr is discarded. History and
source controls are in Notify. [Script contract](customization/notifications.md).

## What can leave the device, and only when you choose it

| Route | Where data goes | When |
|---|---|---|
| Meeting detector (FluidAudio Silero VAD) | nowhere; a one-time download from Hugging Face fetches the model | the first time the detector checks for speech |
| Voice translation's speech detector (the same Silero VAD) | nowhere: it decides on the Mac whether you are speaking; the same one-time model download | the first time Voice translation or its Test runs |
| On this Mac speech (Parakeet, optional) | nowhere: audio is recognized on the Mac. A one-time download from Hugging Face fetches the model | the download when you click Download in Keys & models; recognition while a feature set to On this Mac is in use |
| Your key: speech (Soniox, Deepgram, ElevenLabs, OpenAI, or a self-hosted endpoint speaking the OpenAI Realtime protocol) and text (OpenRouter, OpenAI, Anthropic or a custom OpenAI-compatible endpoint) | the provider or endpoint chosen for that feature in Keys & models, with your key (a custom endpoint may need none). Each feature's data goes only to its own provider, including its recovery path; nothing moves to another provider | while the feature's route is in use |
| Agent (native, off by default) | the provider chosen for the Agent row (OpenRouter, OpenAI or Anthropic) and its selected model, using your API key: your request, its recent context, and whatever its tools read for it (file contents, web pages, a screenshot). Tool actions may access destinations needed by your request; with Allow file edits and commands on (the default once the Agent is on) it can also write files and run commands as your user ([Whytap Agent](agent.md)) | when you submit an agent request |
| To-do check of your services (off by default) | your own Claude Code or Codex (the one chosen for the check), on your plan: the rules you wrote, the titles, sources and refs of open tasks that came from services, and whatever the chosen services return to its read-only tools (mail subjects and text, messages, issues, events). Whytap sends nothing itself and the check cannot send, change or delete anything in a service | every 5–60 minutes while Check my services is on in Settings → Features → To-do, and on Check now; not while the screen is locked, a meeting is recorded or Low Power Mode is on |
| To-do asks a service itself (part of the check above) | the service's own MCP server, started or reached exactly as your harness does it: one read-only tool call asking for new items. To do that Whytap reads the server's command, environment and headers from the harness; they may hold a token and are kept in memory only, never written or logged. Nothing goes to a model until an item is new or changed | at the service's pace (1–60 minutes) while Check my services is on |
| Agent model mark | public image files on OpenRouter for the displayed model author; no API key, cookies, audio, prompt or reply. Bundled marks appear immediately; a small local cache is disposable | asynchronously when the voice mark is shown, at most weekly per cached author; failures retain usable artwork |
| Key checks | the provider of the key: a free request (model list, key or account endpoint) that sends only the key. A restricted ElevenLabs key may need a minimal paid speech request, made only when you save the key or press Check now. The Google key is checked with Google's model list (`generativelanguage.googleapis.com/v1beta/models`), the key in a request header, never in the URL | when you save a key, press Check now, or open Keys & models and the last result is a day old |
| Google key (Google AI Studio) | key only: stored in the Keychain and used by Voice translation alone, which sends your microphone audio to Google's Gemini Live API with this key while you speak. No Speech, LLM or other feature can be set to Google, so nothing else is sent to Google | when you save the key (its check) and while Voice translation's connection is open |
| Model catalogs | the public model lists of OpenRouter and Deepgram (no key), and the model lists of Soniox and Anthropic (your key); a custom server's `/models` list. Only the request itself is sent, no audio or text | when you open Keys & models and the cache is a day old, save a key, or press Refresh models |
| OpenRouter providers | OpenRouter, with your key: the list of providers serving the model selected for an OpenRouter feature, with their latency and throughput. Only the request itself is sent, no audio or text. A pinned provider then receives that feature's requests alone, with no fallback | when an OpenRouter row is shown in Keys & models (reused for 5 minutes) |
| Model probes | the provider of the feature you are choosing a model for: 1 second of digital silence for speech models, the prompt "Reply with OK." (plus one fictitious tool for agent models) for text models. Never your audio, transcripts, prompts or notes. Costs a fraction of a cent | only when you pick a model that is not in the built-in list, or press Check now |
| Encrypted backup | your private GitHub repository or the folder/sync service you selected; only authenticated ciphertext leaves Whytap | after you explicitly configure and enable Backup |
| Calendars connected directly by an earlier build (Calendar shows Soon in the published 2.2.26 build; since 2026-11-23 new connections use the calendars of this Mac, which send nothing) | the Google, Microsoft or Zoom account provider of that connection; token refresh and event queries for the displayed date range | while the calendar view is visible or refreshing; local tasks/events are not uploaded |
| Agent web search (built-in) | nothing extra from Whytap: the Agent's model provider (Anthropic, OpenAI or OpenRouter) runs the search the model asks for, with your key, inside the same request. Through OpenRouter the query goes to Exa (to Anthropic's own search for Claude models) | only when the model decides a request needs current web facts; Tavily is used instead when the model has no search of its own or Tavily is picked in Keys & models → Models → Search |
| Tavily search | the tool’s search query goes to Tavily; returned excerpts and URLs go to the selected agent model | only when the agent calls web_search with Tavily; a free /usage check runs when saving the Tavily key |
| Monitor | the SSH targets configured locally by the user; optionally Doppler to resolve credential references | while Monitor is open; custom collectors run separately under the user’s control |
| Google search hotkey | a `google.com/search` URL opened in your browser | when you press Right Option |
| Help links (Settings footer, Help window, Help tool) | `whytap.ai` and the Help Center `whytap.ai/help/` open in your browser; Whytap sends nothing itself | only when you click a link |
| Sparkle updates | GitHub Releases (`appcast.xml` and the DMG) | hourly check, download only on your click |

OpenAI speech uses the same OpenAI key as its language models. A dictation on
an OpenAI route streams the microphone audio to `wss://api.openai.com/v1/realtime`
while you record, and a take the live stream could not finish (or Retry) is
sent once as a WAV file to `https://api.openai.com/v1/audio/transcriptions`.
Meeting audio, recorded or from an audio or video file dropped on the island, uses its own configured provider. OpenAI speech is available
for dictation, Agent voice and Voice search. A self-hosted server is never sent to api.openai.com, even when it names
an OpenAI model. An older saved OpenAI choice from the former Models tab stays
OpenAI and runs only when that OpenAI key is stored; it is never moved to
Soniox and never brings back the separate OpenAI speech key of older builds.

Each provider has its own data-use terms; check them before pasting a key.
Data-use policies depend on the selected provider and its account settings.

## Permissions

- Accessibility: Switch, only when it is switched on (reading the keys of the
  word being typed and retyping it); global hotkeys (hold Space, Right Command), detecting an
  editable text field before recording, the focused field's role and
  document address for Smart formatting (never the window's text) and, only
  when Brightness keys is switched on in Settings → Toolbox → Display, the
  Mac's brightness keys.
- Microphone: dictation and meetings.
- System Audio Recording: the other side of a call, only while a meeting is
  being recorded. The audio tap is created at recording start and torn down
  at stop.
- Post Event (part of Accessibility on current macOS): the synthetic
  Command-V used to paste.
- Calendars: only after **Allow access to calendars** in Calendar or Settings ->
  Features -> Calendar (the published 2.2.26 build shows Calendar as Soon and asks for
  nothing). macOS requires full event access to read the Mac's calendars;
  Whytap only reads events. Google, Outlook and other accounts come from System
  Settings -> Internet Accounts; Whytap no longer offers direct provider sign-in.

Switch (Settings → Features → Switch, off by default) needs to know which
keys you press to notice a word typed in the wrong keyboard layout. While it
is on, it keeps the keys of the last few words in memory, compares them with
word lists inside the app, and forgets them when you click, use a shortcut or
change app. A word you took back with Backspace is remembered, in memory only,
until then too, so it is not changed again. Nothing you type is written to a
file or a log or sent anywhere; only the words you add to "Always replace" and
"Never replace" are saved, in Whytap's settings. The setting that turns Switch
on stays on this Mac and is not part of settings sync.
Switch stays out of password fields, terminals, code editors and password
managers.

The hold-Space detector reads keyboard events only to recognise the trigger
key and Escape. The Brightness keys tap receives only system-defined events,
such as the brightness, volume and media keys, and acts only on the
brightness keys. Key contents are never logged or stored.

## Voice translation

Voice translation is the one feature that sends your microphone to a
translation provider. While Voice is on for a call (or its Test runs), Whytap
captures the physical microphone, and a speech detector on the Mac decides
whether you are speaking. The connection to Google's Gemini Live API
(`gemini-4-live-translate`, your Google key in a request header, never in the
URL) opens when you speak and closes after 30 seconds of silence; while it is
closed, nothing is sent and only the last 1.5 seconds stay in memory, to be
sent first when you speak again. The translated speech is played into
Whytap Microphone, the local virtual microphone your call app reads; the
call app, not Whytap, sends it to the other people in the call. The model
speaks the translation in one of Google's prebuilt voices (Male by default,
or Female), or, if you choose **Like mine**, in a replica of your voice built
on the fly from the audio it hears. Google marks that speech with an
inaudible SynthID watermark. No audio or transcript is saved; a call's text is
never shown, and Test keeps its latest few lines in memory on Voice's screen. Without translation, Whytap Microphone carries your own
microphone straight through to the call app that reads it; that audio stays
on the Mac and goes to no provider. Subtitles still never open the microphone.

## Case and AI assistants

Case adds no network traffic. AI clients you register talk to Whytap through a
local Unix socket in Application Support (owner-only); only the bundled
`whytap` helper, verified by its code hash, is served. An AI sees project names,
key names and your descriptions, never values: `whytap case run` puts values
only in the environment of the command it starts and masks them in its output.
Values never appear in command arguments, MCP responses, client config files or
logs. Masking is best effort: an AI that deliberately transforms a value can
still read it, so register only assistants you trust. Approve mode asks you
before each run; Bypass does not.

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
Subtitles do not start. This is
the next version after 2.2.26; in 2.2.26 Subtitles send system audio to the
speech route chosen for them (or recognize it On this Mac) and the finished
phrases to their own language-model route. A session ends by itself after one hour, like Stop. It never opens the microphone or creates a
recording/meeting note. Forty recent lines stay in memory, with no automatic
history saved. Copy writes translations only after a click. Window close,
Cancel and sleep stop capture and cancel requests. See [translation](translation.md).

## Screenshots

Screenshot capture is explicit. Screen Recording access can be requested from
the Screenshot tool or its Allow button in Settings → Permissions; refreshing
the displayed status never requests access. Screenshot capture requests permission
on invocation. Captures and edit history remain in memory until the user
copies, saves, pins or chooses a system share destination. Text-and-number
blur and Copy text use on-device Vision; no provider receives the screenshot.
Exports contain flattened edited pixels. Clipboard copies may enter ordinary
clipboard history. OCR and blur do not guarantee irreversible anonymization;
check the visible result. See [screenshots](screenshots.md).

The built-in agent has a requested screen tool. The signed Whytap app captures
one display under its Screen Recording permission and sends the bounded JPEG
to the selected model in the current tool loop. Capture creates no file or
clipboard copy, and the native conversation file stores no pixels, tool output
or provider reasoning. Providers may retain supplied content under their own
policies. OpenAI agent requests explicitly use `store: false`.

The dedicated `Application Support/whytap/agent` folder retains AGENTS.md memory,
session IDs and at most six completed text pairs (12,000 characters) in
`native-conversation.json`. Context older than 15 minutes is not reused; the file
is replaced after a successful later turn, rather than deleted by a timer.
Old OpenCode runtime/history files remain on disk unused and can contain earlier
content, including screenshots; the migration does not erase them. Tavily’s key
uses a separate Keychain item, included in the existing encrypted provider-key
backup contract. Only tool search queries are sent to Tavily, never the whole
conversation, selection or screenshot automatically.
