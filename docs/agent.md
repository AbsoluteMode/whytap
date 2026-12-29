# Whytap Agent

Tap **Right Command** to ask by text or hold it to ask by voice. The answer
appears in the island. Choose **Whytap Agent** to send requests directly
to OpenAI, Anthropic or OpenRouter with your own API key. The provider bills
your account. You can also use **Claude Code** or **Codex** with your own
sign-in, plan, MCP servers and hooks.

Opening the Agent with a CLI selected starts that tool on your Mac. Whytap
sends your request when you submit it. A follow-up can reuse the conversation
for 15 minutes. Escape during a request stops it. Check the service before
repeating an interrupted action.

Whytap asks Codex to skip its personal memory summary and memory generation
for Agent turns. The first question after this change starts a fresh Codex
conversation. Your usual login and global Codex instructions still apply.
The Agent folder’s own AGENTS.md is used.

## Quick commands

Use `/words` or `/chars` to count selected text locally. Simple calculations
such as `160 × 120` and `/calc 42/7` also work without a model request.
These local answers stay out of the tool’s conversation. Whytap’s custom
skill commands are unavailable in 2.3.0. Whytap discards their arguments
locally before sending a request or naming a history entry.

## Connect

Choose a harness in **Settings → Features → Agent → Harness** or
**Settings → Keys & models → Models → Harness**.

- For **Whytap Agent**, add your provider key in **Keys & models → API keys**.
  Pick a model that supports tools under **Harness**. You can reuse a saved
  Agent model or pin an OpenRouter provider. Choosing a harness checks the
  local setup. Selecting a new model can send a test request to the provider.
  **Reasoning → Auto** asks for the least reasoning the model supports.
  Pick a level to use it throughout each request, including tool calls.
  Where available, **Speed → Priority** requests faster processing at a
  higher price. Speed starts on **Auto**. Whytap remembers these choices
  for each provider and model on this Mac. OpenRouter offers this menu
  with **Provider → Auto** when it lists a working Priority endpoint.
  An explicit provider selection takes precedence. Direct Anthropic
  accounts use their provider's automatic service tier.
- For **Claude Code** or **Codex**, install the tool and sign in once in
  Terminal (`claude` or `codex login`). Whytap checks the installation and
  sign-in. Choose a model and reasoning level or keep the tool's defaults.
  Codex offers the **Speed** tiers supported by the model.

A failed check leaves your previous harness active. The Agent is off by
default. Turn it on in **Settings → Features → Agent**. For spoken requests,
choose a Speech model. **Advanced → Agent voice** gives the Agent its own.

**Allow file edits and commands** is on by default. Turn it off in
**Settings → Features → Agent** to limit the Agent to reading, searching and
answering. It can still see the screen when your question requires it.

## Whytap plugin and screen

Whytap Agent, Claude Code and Codex share the built-in Whytap plugin
and its commands for To-do, meetings, settings, models, island tools, hotkeys,
vocabulary, fillers and Case projects. No separate plugin setup is needed.
The usual app access controls still apply.

Press **Right Command** and ask “What is on my screen?” or type
`/screen What does this message say?` for a specific question. The Agent takes
one current image of the display with the island and sends it to your selected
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
  keeps scrolling. Ask “Hello, are you there?” and keep talking. The reply
  appears beside your words as soon as it arrives.
- Release the key or press again in Toggle. Whytap closes the microphone and
  passes on any remaining words once. The Agent finishes outstanding work
  and ends the session. Use the shortcut again to resume the conversation.
- Tap **Right Command** to type. Return submits and Escape cancels.
  Opening the field during a task interrupts pending work.

Pause between thoughts. Whytap ignores common hesitation sounds. The
Agent can wait for the rest of a sentence or stay quiet for an aside.
If you pause while the Agent opens the screen for a task, you can finish
the sentence in the same app. The Agent considers both parts together.
It can answer, show a plan or ask for details while you speak. Review an action
while speaking. Answer shortcuts become available when voice input ends. Verified
actions with no further result finish quietly. You still see questions,
details and warnings. Ask for a link to your latest meeting. Once you release
the voice key, **Open** (default **→**) shows the note in Whytap. **Insert**
(default **←**) pastes the same link into the previous field.
Each text reply shows the words you spoke or typed above it. A long
request takes up to three lines. Hover over it to read the full text.
A new answer replaces the previous text, even while you keep talking. A
screenshot, a draft, links or a card you clicked stays beside the next
answer. Say “Hide the first answer” or “Hide both cards” to clear them.
If you finish a sentence while the answer is already on its way, the Agent
answers again only if your last words change something. Whytap handles these explicit card
requests locally. A corrected answer can replace an earlier one. Closing
a card leaves its saved answer in local Agent history.

With actions allowed, try “Open my browser” or “Открой браузер”. Whytap can
open the default browser locally. Ask for Safari by name to open Safari.
You can also name a registered browser, as in “Открой браузер Dia”.
Whytap checks that the requested app came to the front and tells you if it
opened in the background.

### Computer Use

Turn on **Allow file edits and commands** and **Computer Use** in
**Settings → Features → Agent**. Computer Use starts off on a new Mac.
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

**Confirm by voice.** Ordinary clicks, form entry and local edits proceed
immediately. Whytap asks before sending, publishing, paying, deleting or
making another irreversible change. Click the top row to check the details.
For a message the Agent can ask “I opened the chat. Send this to Alex?”
Check the destination and the draft. When the rim lights up, answer in a
separate phrase like “Yes, send it”, “Да, подтверждаю” or “Отмена”.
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
2. The Agent ring turns blue when the Agent takes control of the Mac.
   The Agent can click either mouse button, scroll, read visible controls
   and type into a focused field. Try “Scroll down in the chat on the
   right” or “Scroll up in the invoice”. The reply stays in Whytap.
3. Keep holding to add “Use the December invoice” or ask to submit the form.
   Say “Wait” to interrupt pending work. An action already performed cannot
   be undone this way.
4. Computer Use stays on for your next request in the same app. The ring
   stays blue, also after you release the key, and each phrase includes a
   current picture of the display. It ends when you say “stop”, switch to
   another app, open the text field or say nothing for 60 seconds.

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
Outside **Computer Use**, each control action requires review, even with Bypass
enabled. The direct mode covers only its Mac tools. Connector and other
tool approvals keep their own rules.

If the app or its controls changed, ask the Agent to check again. A control
may be unavailable to Accessibility. Password entry and changing macOS
permissions are outside these actions. The Agent can find an embedded app
and open a privacy pane so you can grant access yourself. After a submission,
the Agent checks the visible result. A button press alone cannot establish
that a message reached its destination.

## Approval buttons for typed requests

Whytap normally lets the Agent read files, web pages and messages without
asking. For an action that needs your approval, the island shows a card.
Check the details before you decide.

- **A message or a file to someone** — who gets it and the whole text.
- **Another action in a service** — the service and action, with the supplied
  recipients, permissions, schedule or other options. New tools show their
  argument names and values. Scroll to inspect long or unfamiliar fields.
- **A file** — its path and change, including individual deletions in a batch.
- **A command** — the command, arguments and working directory when supplied.

Press **⌥Y** to let it happen once or **⌥N** to refuse; both work from any
app, and the card does not take your keyboard. Clicking the keycaps does the
same. Hold Option to see both Option keys light up. Your decision goes through
immediately. The card fades away. The right side of the island shows a check
for allow or a cross for decline for 3.25 seconds. You can still press Escape.
This confirms your choice. The Agent reports the outcome separately.
Gmail cards show the recipients, subject, body, link destinations and attachments.
A refusal applies to that action. Closing
the answer refuses what is waiting and stops the request.

For Telegram, Whytap matches the destination against chat listings from the
current session. If the match is missing or ambiguous, check the literal
destination on the card.

Whytap treats the Agent folder as a place for drafts and memory. It excludes
project permission rules and hooks from that folder when starting the harness.
When the harness asks about editing its configuration, Whytap shows a card.

### What can happen without a card

The Agent can write ordinary drafts and memory in its folder, fetch a public
page, list pull requests and update To-do, Vocab or Filler. Codex can run
commands confined to its workspace. Changes to Whytap settings normally ask.
Whytap can ask about an unfamiliar tool even if you expect it only to read.
The tools and rules you allow in Claude Code or Codex also affect when you
see a card.

### Bypass mode

**Settings → Features → Agent → Bypass mode** is off by default. The switch
appears when **Allow file edits and commands** is on. Turning on Bypass lets
the Agent send messages, edit files and run commands without showing its
usual action cards. Claude Code or Codex still applies its own safeguards.
Bypass does not grant Case access or approve deleting Case projects.

## Integrations

With Claude Code or Codex, **Settings → Features → Agent → Integrations** lists the MCP servers your
harness already has: its plugins' servers, your claude.ai connectors (Claude
Code) and the ones you added yourself. The section is closed until you open
it; the closed line says how many are on. Opened, it shows the servers that
work, and the ones that do not (no sign-in, no connection, off in the tool)
wait behind **Show**. Whytap's own tools, Case key names among them, are part of
Whytap, so they are not in the list.

- Everything is on, as in your terminal. Switch one off to keep it away from
  the Agent; your Claude Code or Codex itself is not changed. A Codex plugin's
  server cannot be switched off here.
- Add, remove or sign in through Claude Code or Codex, then press
  **Refresh**.
- An integration can act for you (send a message, create a task). With
  **Allow file edits and commands** on, Whytap normally shows a card first
  unless Bypass mode is on. Turning off **Allow file edits and commands**
  also turns off these integrations for Agent requests.
- **Write your own integration** copies a prompt for your coding agent: it
  writes a small MCP server for the service you name and adds it to the
  harness. It then appears in the list.

What an integration returns goes to your harness's model provider, like the
rest of the turn.

Whytap Agent uses its own tools. To use your connected integrations, select
Claude Code or Codex. Switching back preserves that tool's settings.

## Answers and actions

For a request like “Open Downloads” or “Convert 5 miles to kilometres and
copy the result”, the Agent can finish with just a green check in the right
wing. It disappears after 1.6 seconds. History keeps the check beside your
request. Ask to see the result as well and the Agent shows the answer.
Questions, requests for permission and errors still appear in the island.

When you ask to add a Case key, the form itself is the result. Enter the
value and choose **Add Key** in Case to save it.

Links and returned file or folder paths appear as action cards with keyboard
shortcuts to select, insert and open them, even when the model returns them as
ordinary text. Those shortcuts are changed on Settings → Features → Agent (and in
Hotkeys). These cards wait for you to activate them. **Escape** closes
the answer.

## Web search

Whytap Agent uses the model provider's web search when supported. Search
may incur additional costs. Claude Code and Codex use the tools in your
selected session. Search queries and results can go to the services you use
with that tool. Check its settings and plan for availability and cost.

## How Case works with the Agent

The [Whytap plugin](customization/app-control.md#which-client-can-use-what)
lets coding tools use Whytap. Allowing an app connection with **Y** does
not grant access to secrets. Press **N** or **Escape** to decline a
connection.

For the built-in harness, select **Case → Connect → Whytap Agent** and choose
which projects it may use. Claude Code and Codex have separate registrations. A registered client sees names and descriptions. The helper
passes secret values to an authorized command through its environment.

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
your chosen provider. Starting a fresh session does not erase the
history kept by your coding tool or provider.

See [Privacy](privacy.md) for what leaves your Mac.
