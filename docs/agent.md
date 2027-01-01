# Whytap Agent

Tap **Right Command** to ask by text or hold it to ask by voice. The answer
appears beside Edge. Whytap Agent sends your request directly to the
provider or custom server you select. Your provider may charge for requests.
Press **Escape** to stop a request. Check the result before repeating an
interrupted action.

## Attachments

Paste an image, drop files on the Agent field or choose **Attach File…**
in its context menu. To remove an item, hover over its preview and click
**×**. Press **Return** to send. With no question, the Agent describes the
attachments without searching or taking actions. A typed instruction uses
your regular Agent permissions, including Bypass if enabled.

Choose a still image, UTF-8 text, UTF-16 text with a byte order mark, simple
RTF or an unlocked PDF. Text pages go as text. Scans and pages with graphics,
visible form fields or markup go as images and require a model that can read images. Documents with
embedded RTF objects, Word files and animations are unsupported.

Each input file can be up to 80 MB. Photos can be up to 40 megapixels.
Whytap prepares JPEG images up to 1920 pixels on the long side, with an
80 MB total after compression. The number of pages that fit depends on
the text, images, conversation and selected model. If the request is too
large, choose fewer pages or a smaller file. Whytap never drops pages or
switches models to make a request fit.

## Quick commands

With no attachments, use `/words` or `/chars` to count selected text locally. Simple calculations
such as `160 × 120` and `/calc 42/7` also work without a model request.
These local answers stay out of the tool’s conversation. Whytap’s custom
skill commands are unavailable in 2.3.0. Whytap discards their arguments
locally before sending a request or naming a history entry.

Whytap can also handle short standalone requests in English or Russian
without a model call. Try “Show my Whytap tasks”, “What's the hotkey for
Shot?”, “Show keys in project General” or “Add a key to project Demo”.
Case lists visible names only. The usual setup and access checks apply.
Selections, attached tasks and more complex requests use your model.
These app commands stay in the conversation and a later model request
can include them. Voice still uses your selected speech model.

## Connect

1. In **Settings → Models & keys → API keys**, add your OpenAI, Anthropic or
   OpenRouter key, or add an **LLM** under **Custom server**. If your model
   is already there, go straight to step 2.
2. In **Settings → Models & keys → Models → Advanced → Agent LLM**, pick
   a provider and a model that supports tools. You can also edit this choice
   in **Overview → Ask Whytap**. Selecting a model can send a test request to the provider.
3. Turn on **Agent** in **Settings → Overview → Ask Whytap**. It is off by default.
   For spoken requests, choose a **Speech** model. Use **Advanced → Agent voice**
   to choose a separate speech model for the Agent.

**Using your own server?** The model must support tool calls through
OpenAI-compatible Chat Completions. When you first pick the model, Whytap
asks it to call a test function. If the check fails, the previous selection
stays in place. The Agent uses the server's saved address
and optional key. Choosing the model here leaves Drop and other features
unchanged. Whytap leaves reasoning and speed to the server and does not
request built-in web search.

If the model returns an invalid structured answer, the error card identifies
the failed check. For example, `finish_answer.sources[0].url` refers to the
first source link. Whytap keeps the whole answer out of history and does
not retry automatically. Check any earlier actions before trying again.

**Upgrading from Claude Code or Codex?** Whytap waits for you to set up
an Agent model before sending a request. Click **Use model** to confirm
a saved model or choose another one. If Whytap Agent was already active,
it keeps your model and settings.

**Reasoning → Auto** asks for the least reasoning the model supports.
Pick a level to use it throughout each request, including tool calls.
Where available, the **Priority** switch in Agent LLM controls the same
setting as **Speed → Priority** in Overview → Ask Whytap. It requests faster
processing at a higher price and starts off. Whytap remembers these choices
for each provider and model on this Mac. OpenRouter offers this menu
with **Provider → Auto** when it lists a working Priority endpoint.
You can also pin an OpenRouter provider. A pin takes precedence over
Priority. Direct Anthropic accounts use their provider's automatic service tier.

**Allow file edits and commands** is on by default. Turn it off in
**Settings → Overview → Ask Whytap** to limit the Agent to reading, searching and
answering. It can still see the screen when your question requires it.

## Connectors

Open **Settings → Integrations → Connectors** to see what the Agent can
search. Choose **Add connector** and select a service. Whytap needs its
own access even if you are signed in elsewhere. **Back** returns one level.
**Cancel** closes the service list. Escape follows the visible button.

If your account is in another browser, choose it in **Browser** before
connecting. Setup links and sign-in use that browser until you close the
sheet. Your Mac keeps its default browser. Click Whytap in the Dock to
return to the same step, including the Google file picker.

| Service | How to connect | What you can ask for |
| --- | --- | --- |
| Gmail | Click **Connect**, choose your Google Desktop client JSON and sign in with the Google account that created the client | Search threads, read mail and send plain-text email with explicit recipients |
| Google Calendar | Click **Connect**, choose your Google Desktop client JSON and sign in separately | Read events and check availability |
| Slack | Copy the manifest, create an internal app from it in your workspace, paste its public Client ID and sign in | Search, read threads and send a message to an existing conversation |
| Telegram | Use **Copy prompt** with Claude Code or Codex, or choose **Set up manually** | Read chats and send messages or files if the server supports them |
| Notion | Click **Connect** and choose your workspace in the browser | Search, read and create a single page in a parent page or data source |
| Linear | Click **Connect** and authorize Linear in your browser | Find issues, projects and teams, or create an issue |
| Jira Cloud | Sign in with Atlassian | Search and create issues. The separate API-token option remains read-only |
| GitHub | Use your GitHub CLI login or a fine-grained token | Read issues, pull requests and code |

If you need a Google client, click **Get JSON from Google** in the file
picker. In [Personal mode](https://developers.google.com/workspace/guides/configure-mcp-servers),
create a Desktop app for an AI-powered agent. Download the JSON and select
it in the picker. When Google asks, choose the account that created this
client. A different account can cause a `client_user_mismatch` error.
Keep the file private.

If you signed in to Gmail or Google Calendar but the Agent has no tools
for that account, click **Check again** beside its status or in the **…** menu.
Whytap reuses the saved sign-in and requests the tool list without reading
messages or events.

Slack requires permission to install an internal app in your workspace.
**Details** shows the redirect address, permissions and optional account
label. Before sending, Whytap shows the Slack destination name and ID.
For Notion or Linear, right-click the service and choose **Connect with
account label** to name the connection. The Agent can see these labels.

The Google Calendar connector lets the Agent look up events. To show a
calendar in Edge, use [Integrations → Calendars](planner.md#unified-calendar).
The GitHub connector reads repositories. Connect a [backup account](backup.md)
separately under **Integrations → Backup**.

Choose **Custom MCP server** to enter a command or server address.
Local commands run with your Mac permissions. Check the command before
connecting. Existing connections keep their settings.
Review the [data sent to your model](privacy.md) before connecting.

Your browser may request permission to send or create items. Whytap starts
with read access even when the service grants more. To change accounts,
remove the connection and sign in again.

For a custom connector, choose **Add connector → Copy prompt** and paste it into Claude Code
or Codex. If the [Whytap plugin](customization/app-control.md#propose-an-agent-connector)
is already available there, you can ask directly.

> Connect Whytap Agent to our release chat in Telegram. Find or build an MCP
> server that can search and read that chat. Keep credentials out of chat.

In **Connectors**, click **Review**. Check which data the Agent will reach
and review the command, address or folder before choosing **Connect**.
A local command runs with your Mac account's permissions. Enter any required
credentials in Whytap.

Choose access on each connector's row.

- **Off** keeps the setup but stops the Agent using it.
- **Read only** lets the Agent search and read without asking each time.
  New connections start here. Previously enabled connectors also start
  here, and disabled ones stay off.
- **Ask before sending** allows one outgoing action per request on
  supported connectors. Review the destination and exact content. Press
  **⌥Y** to approve it once or **⌥N** to decline. Google may ask again.
  In [Bypass mode](#bypass-mode) this choice reads **Read and send**.
  Already enabled actions run immediately, including the Google follow-up.
  Telegram media downloads are also available in this mode. When the
  connector can list chats, Whytap checks the name before sending.
  If several chats match, give an @username or chat ID.
  Turning off **Allow file edits and commands** limits the Agent to reads.

If an action is unconfirmed, check the service before repeating it.
For example, ask “Create an issue in Linear for the Mobile team titled
Fix the sign-in button.” Verify the team and title before approving.

Whytap applies your choice when the server changes its tools. Use the
**…** menu on the row to check the connection, change saved credentials
or remove the connector.

Once both Telegram and GitHub are connected, press **Right Command** and ask
“Which fixes did we announce in the release chat, and which ones merged on
GitHub?” The Agent can compare results from several services in one answer.
It can also use Whytap, web search and other enabled tools after a lookup.
Your selected model receives the results. Details from one service can reach
another service or a web search as part of your request.

For example, ask “Send the latest meeting summary to the Release chat in
Telegram.” If the Agent finds two matches and asks which one, reply with the
chat’s @username. The Agent keeps the request and its question in
[recent conversation](#memory). Your usual send settings still apply.

## Whytap plugin and screen

Whytap Agent uses the built-in Whytap plugin
and its commands for To-do, meetings, settings, models, Edge tools, hotkeys,
vocabulary, fillers and Case projects. No separate plugin setup is needed.
The usual app access controls still apply. The Agent uses its own tools.
In **Settings → Integrations**, [To Do](planner.md#checking-your-services)
checks services for tasks and [Plugins](customization/app-control.md#meetings-and-access)
controls which apps can use Whytap. Both have their own access settings.

With **Allow file edits and commands** enabled, ask “Open Edge”, “Open Case”,
“Open History”, “Open Tasks”, “Open Display” or “Open Settings”. You can also
name a section such as “Open Agent settings” or “Open Keys & models”.
Whytap handles these standalone commands locally after any voice transcription.
A green check confirms that the requested panel opened.
Opening a panel keeps its contents private from the Agent. Case may ask you to
unlock it. Repeating “Open Edge” keeps the search open.

Press **Right Command** and ask “What is on my screen?” or type
`/screen What does this message say?` for a specific question. The Agent takes
one current image of the display selected for Edge and sends it to your selected
model, without a card. Whytap may ask for **Screen Recording** permission. Screen
questions work with file edits and commands off. Background To-do checks cannot
take images.

## Live conversation

Choose **Whytap Agent**. Set up speech recognition in **Keys & models**.
The **Agent voice** choice under **Advanced** controls speech recognition.

- Hold **Right Command** to speak by default. If your voice shortcut uses
  **Toggle**, press once to start and again to stop. In either mode a
  short pause lets Whytap Agent act while you keep speaking. You can
  give another command, correct the current task or ask about the result.
  The Agent replies in text and keeps the conversation and working object.
- While the microphone is open, the Orb moves with your voice and the transcript
  keeps scrolling, and other sound on your Mac stays quiet. The reply appears
  beside your words. If you are in the middle of a phrase, the Agent lets you
  finish it, for up to three seconds, and answers everything you said.
- You can click, scroll or use a shortcut in another app while you talk. The
  Agent keeps listening until you release the key. **Escape** cancels.
- Release the key or press again in Toggle. Whytap closes the microphone and
  passes on any remaining words once. The Orb folds into the Edge light.
  Blue indicates active Computer Use. Violet and pink show other
  work. During a meeting, one half stays red and the other shows the Agent. You can
  dictate, open tools or carry on in another app, and the result appears when
  it is ready.
  Edge then rests at the side of the screen, next to the **×** of the answer. You can close an
  earlier reply with **⌥Q** by default and let the next task finish.
  When the task finishes, the Agent is done and no longer sees the screen.
  Use the voice shortcut again to speak.
- Tap **Right Command** to type. Return submits and Escape cancels.
  Opening the field during a task interrupts pending work.

Pause between thoughts. Whytap ignores common hesitation sounds. The
Agent can wait for the rest of a sentence or stay quiet for an aside.
If you pause while the Agent opens the screen for a task, you can finish
the sentence in the same app. The Agent considers both parts together.
It can answer, show a plan or ask for details while you speak. Review an action
while speaking. Answer shortcuts become available when voice input ends. Verified
actions with no further result get a green check when voice input ends.
If a checklist is visible, the check appears on the completed step.
You still see questions, details and warnings. Ask for a link to your latest meeting. Once you release
the voice key, **Open** (default **→**) shows the note in Whytap. **Insert**
(default **←**) pastes the same link into the previous field.
Each text reply shows the words you spoke or typed above it. A long
request takes up to three lines. Hover over it to read the full text.
With each reply the Agent also looks at the answers still on screen and
decides whether you need them. An outdated answer goes. One you may still
want, such as a route to compare, stays beside the new one. If two answers
are too long to fit, rest the pointer on one to open it. Hover over a completed
answer and click **×** beside its top corner to close just that card. The other card, microphone and current task
keep their state. You can also say “Hide the first answer” or “Hide both cards”.
Whytap handles these explicit card
requests locally. A corrected answer can replace an earlier one. Closing
a card leaves its saved answer in local Agent history.

To copy part of a reply, drag over the text and press **⌘C**. Double-click
an inline code value such as an IP address to select it with its punctuation.
**⌘A** selects the current text block. This works while you keep talking.

With actions allowed, try “Open my browser” or “Открой браузер”. Whytap can
open the default browser locally. Ask for Safari by name to open Safari.
You can also name a registered browser, as in “Открой браузер Dia”.
Whytap checks that the requested app came to the front and tells you if it
opened in the background.

### Computer Use

Turn on **Allow file edits and commands** and **Computer Use** in
**Settings → Overview → Ask Whytap**. Computer Use starts off on a new Mac.
Pick a model in **Computer Use model** below the switch. The list shows only
models that can see the screen and use tools, from providers whose key you
added. It also shows the models you added on your own server: Whytap can't
check whether they see images. The Agent uses the same model for its answers.
If the current model can't see the screen, the row says so and Computer Use
won't start.

Allow Whytap to use Accessibility and Screen Recording in macOS. If macOS
asks for access during a request, grant it and try the request again.

**Say it briefly.** You can ask “Check my remaining storage in the drive app”
using the app's name. The Agent can bring it forward and check its window in
one step. Simply asking to open an app does not start screen sharing.
If you say “Use Computer Use and open the browser”, Whytap can open
and check its window locally. A completed checklist row shows the verified
app, for example **Computer Use · Dia**. Keep holding to say what to do there.
The Agent knows which app is in front when you speak.
With instructions open in one app, say “Help me do this in the browser”. It
keeps the text of the window it leaves and works through the steps. It asks
only when it can't find the answer itself. Name apps the way you say
them: “Codex” opens the app even if its file has another name. Say “stop” if it
starts the wrong thing.

If an app cannot complete a step, the Agent can switch to another app for
the same task. For example, it can try the browser's own **Make Default**
control when the setting is unavailable in System Settings. Handle system
permission and authentication requests yourself.

A violet ring and pointer briefly mark the Agent's click. Your mouse stays
where you left it. The Agent sees the mark on its next image. It checks
the control and the area around the click. If a point is unavailable, it can
use a named control instead. A click by itself never proves a message arrived.

Try “Fill in the empty Amount field”. Whytap can focus that field, enter
the text and check it in one step. For an existing draft, say whether to
insert text or replace it. Entering text leaves the form open.
If a placeholder covers the editor, Whytap checks for a single empty
field under that point. It stops if the target is unclear.

**Message someone in one phrase.** “Ask Lena in Telegram when she will join”
or “Write to Lena when she will join” sends Lena that question. You don't have
to dictate the exact text. The Agent can't wait for an event. For “write hi to
Lena as soon as she is online” it sends nothing and offers to send now. With
[Bypass mode](#bypass-mode) on, the message goes without a card.

**Confirm by voice.** Ordinary clicks, form entry and local edits proceed
immediately. With Bypass off, Whytap asks before sending, publishing, paying,
deleting or making another irreversible change. The **×** above the question
is on the side nearest your Edge. Click the top row to check the details.
For a message the Agent can ask “I opened the chat. Send this to Alex?”
Check the destination and the draft. When the rim lights up, answer once
in a separate phrase like “Yes, send it”, “Отправляй” or “Отмена”.
Whytap applies your answer directly to that proposal. If the chat or
draft changes, Whytap checks the target again before any input.
“Confirm” and “Cancel” work for other actions too. The same voice check
applies to messages sent through a connected service.
If you released the voice shortcut, use it again to answer the same request.
The key alone and a casual “yes” cannot approve it. You can still cancel with **⌥N**.
When the Agent can see the empty message field, it can focus it and ask
in one step. One confirmation covers the text and Return. A correction
cancels the pending send. If interrupted after typing, check the draft before continuing.
Buttons without a label can be misidentified.
Stay at your Mac. Close private windows on the display where Whytap
appears. A speech recognition error or misleading page can affect a step.

1. Open a page on that display. Hold **Right Command**, say “Take the
   total from the last invoice and put it in Amount on the form”, then pause.
2. The Agent takes control of the Mac.
   It can click either mouse button, scroll, read visible controls
   and type into a focused field. Try “Scroll down in the chat on the
   right” or “Scroll up in the invoice”. The reply stays in Whytap.
3. Keep holding to add “Use the December invoice” or ask to submit the form.
   Say “Wait” to interrupt pending work. An action already performed cannot
   be undone this way.
4. While you hold the key, Computer Use stays on for your next request in the
   same app. Each phrase includes a current picture of the display. Release
   the key and the Agent finishes the task, then stops seeing the screen.
   “Stop”, another app, the text field or 60 seconds of silence end it earlier.

The Agent can show a short checklist under the request. A blue circle
marks the current step. Completed steps keep their names and get a check
mark. If work stops, the checklist shows where it stopped. Individual
clicks and window reads stay out of the answer.

Without Bypass mode, clicking or typing in a terminal or script editor asks
first. The Agent never reads password managers.

Saying “stop” or “стоп” alone ends the conversation once recognized.
Saying “no” stops running work. If nothing is running, it is your answer to
the Agent's question.
If a follow-up isn't recognized, the answer in progress continues and Whytap
asks you to say it again. During Computer Use an unrecognized phrase stops
the task, because it could have been “stop”. Holding the shortcut again starts
a new take. Switching providers, lock and sleep also stop the session.

You can dictate into a text field with Drop while the Agent works. Its answer
keeps coming, and the dictated words are not sent to it. Drop takes over the
microphone, so finish your phrase to the Agent first. Computer Use pauses
until the dictated text is in the field, then checks the screen again.
See [privacy](privacy.md#live-conversations-and-editable-results) for
details about what goes to a provider.

## Keep working on a result

Use the built-in Agent with **Allow file edits and commands** enabled. Ask “Take a screenshot and
circle the sentence about Opus”, then “Move that circle to the last line”
and “Save it in Downloads”. The same screenshot stays in use. Click its
preview to enlarge it. Undo, redo, copy and save are also available on the card.

Ask for “the screenshot on my clipboard” to read what is there now, or “the
last image in clipboard history” to find a saved image after copying something
else. These requests have different sources. An image that was never saved
and is no longer on the clipboard cannot be recovered from a closed window.

You can also revise a draft, translate it, open a meeting note and save its
revised text back to that meeting. Other actions include local calendar
edits, inspecting dashboards and opening a Whytap tool or settings page.
Connected calendar events are read-only here. A catalog entry may only open
the relevant page. Privacy grants, credentials and quitting stay manual.
Opening an app, taking a screenshot and working on the in-memory copy can
happen without an approval card. Check a preview before exporting it.

## Work in an app on the Mac

Ask “Open Notes”, then “Find the New Note button in Notes and press it”.
The Agent can open an installed app by its name. For other steps, it can inspect
the front window using macOS Accessibility. It can press or focus supported
controls, change a value or replace the text of an editable field. Check
the app, window, control and any replacement text on the approval card.
Outside **Computer Use**, each control action requires review unless
[Bypass mode](#bypass-mode) is on.

If the app or its controls changed, ask the Agent to check again. A control
may be unavailable to Accessibility. Password entry and changing macOS
permissions are outside these actions. The Agent can find an embedded app
and open a privacy pane so you can grant access yourself. After a submission,
the Agent checks the visible result. A button press alone cannot establish
that a message reached its destination.

## Approval buttons for typed requests

Whytap Agent can read files and web pages without asking. When an action
needs approval, a card beside Edge shows the file and proposed change,
the command and working directory, the Whytap setting to change, or the
destination and content of a message, file, page or issue.

To change the keys shown on these cards, open **Settings → Shortcuts → Main →
Confirmations**. Choose a new shortcut and click **Save**. The examples use
the defaults. Voice approval still requires saying “Confirm”.

Click the name to review the details. Choose **Allow** (**⌥Y**) for this
action or **Deny** (**⌥N**) to refuse. Both shortcuts work from any app.
The card gives way to the next answer. Outside Live, Edge
shows a check or cross for your decision. You can still press Escape.
This confirms your choice. The Agent reports the outcome separately.
A refusal applies to that action. Closing the answer refuses what is
waiting and stops the request.

### What can happen without a card

The Agent can write ordinary drafts and memory in its folder, fetch a public
page, list pull requests and update To-do, Vocab or Filler. Changes to Whytap
settings normally ask.

### Bypass mode

**Settings → Overview → Ask Whytap → Bypass mode** is off by default. The switch
appears when **Allow file edits and commands** is on. With Bypass enabled,
the Agent acts without asking for confirmation. This includes submitting forms,
sending messages, publishing, paying, deleting, editing files and running
commands. Ask explicitly for a draft if you want to review it yourself.

Bypass keeps **Off** and **Read only** connectors restricted. The Agent may
still need a missing detail such as which chat you mean. macOS permissions,
sign-in and Case access rules, including project deletion, are separate.

## Answers and actions

For a request like “Open Downloads” or “Convert 5 miles to kilometres and
copy the result”, the Agent can finish with just a green check
on Edge. It disappears after 1.6 seconds. History keeps the check beside your
request. Ask to see the result as well and the Agent shows the answer.
Questions, requests for permission and errors still appear beside Edge.

When you ask to add a Case key, the form itself is the result. Enter the
name and value in Case and choose **Add Key**. For several keys, the project
stays open. Click **+ Key in General** (or your project's name) for the next
key. Each key needs its own **Add Key**. Case stores credentials you already
have. It cannot issue a new provider credential.

Links and returned file or folder paths appear as action cards with keyboard
shortcuts to select, insert and open them, even when the model returns them as
ordinary text. Change these shortcuts in **Settings → Overview → Ask Whytap**
or **Settings → Shortcuts**. These cards wait for you to activate them.
**Escape** closes the answer.

## Web search

Whytap Agent uses the model provider's web search when supported. Search
may incur additional costs.

## How Case works with the Agent

The [Whytap plugin](customization/app-control.md#which-client-can-use-what)
lets coding tools use Whytap. Allowing an app connection with **Y** does
not grant access to secrets. Press **N** or **Escape** to decline a
connection.

Choose **Case → Connect → Whytap Agent** and select the projects it may use.
Claude Code and Codex have separate registrations. A registered client sees
names and descriptions. The helper passes secret values to an authorized
command through its environment.

- **Use a key.** In Case **Accept** mode, press **⌥Y** to allow one use or
  **⌥N** to decline. For temporary access, edit the duration (1–240 minutes,
  initially 15), press Return to finish editing, then **⌥A** to grant access
  when offered. Case **Bypass** skips key-use prompts for the app and project.
  This setting is independent of Agent Bypass mode.
- **Add a key.** Ask “Open the Add Key form for DEPLOY_TOKEN in my Demo project”
  or click **+** on the project row. The Agent can fill in the name and a public
  description. Opening the form leaves the key unsaved. Enter the value directly in Case and click
  **Add Key**. The form stays open while you switch apps. **Esc** or **×**
  closes the pinned project.
- **Delete projects.** The [plugin](customization/app-control.md#case-projects-and-keys)
  shows the selected local projects and key counts in one card. **⌥Y**
  permanently deletes those projects and keys on this Mac. **⌥N** or **Esc**
  cancels. Neither Bypass mode nor temporary access skips this confirmation.

## Memory

Whytap keeps the Agent’s memory file, `AGENTS.md`, and session IDs in
`~/Library/Application Support/whytap/agent`. A follow-up within 15 minutes
can reuse the conversation. Whytap Agent keeps recent questions and answers
in `native-conversation.json` and sends relevant context and Agent memory to
your chosen provider. A fresh session leaves any history your provider
keeps intact.

See [Privacy](privacy.md) for what leaves your Mac.
