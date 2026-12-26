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

Choose **Whytap Agent** and configure speech recognition in **Keys & models**.
The optional **Agent voice** choice under **Advanced** controls recognition.
Tap **Right Command** (the default Agent text shortcut) in the app you want
to use. In the empty field choose **Live** for conversation or **Use Mac**
to speak, share the selected display and give the Agent direct control.
In either mode, the Agent listens while it works and replies only in text.

With actions enabled, try “Open my browser” or “Открой браузер”. The built-in
Agent can open the default browser directly. Say “Open Safari” to request
Safari specifically. Whytap checks which app came to the front. If you also
need a click, start with **Use Mac**. Point out the target by name, for
example “Click the Form tab”. For a clear target the Agent can click from
the first screen view. The panel shows the action, the click coordinates
in points from the top left of that display, or why a step was skipped.

**Use Mac can press Send, Save or Publish without a second prompt.** Stay
at your Mac. Nearby speech or a recognition error could cause an unintended
action. Close private windows on that display before starting.

1. Enable **Allow file edits and commands** for Whytap Agent. Choose a model
   that supports tools and images. Allow Whytap to use the microphone,
   Accessibility and Screen Recording in macOS. If asked for screen access,
   grant it and retry from the panel. Some clicks also need event posting.
2. With the page on the display that hosts Whytap, choose **Use Mac**.
   Wait for **Using Mac** and **Listening**. Say “Take the total from the
   last invoice and open the form.” Pause briefly. The Agent can read
   and navigate while you continue “Put it in Amount and send this form.”
3. Add details whenever you need to. A short pause finishes each phrase.
   The Agent can carry an exact field value across pages. It can press a
   supported control, fill a field, scroll or click on the current view.
   If the recipient is unclear it should ask. Check the result on screen.
4. Say “Wait” to interrupt pending work and keep listening. Use **Stop**
   for an immediate stop. A completed action cannot be cancelled this way.

- Click the keyboard button or tap your Agent text shortcut to type or paste
  a command in this conversation. The microphone pauses while you type.
  Return submits and Escape cancels. If you muted first, the mic stays off.
- New speech can extend the current request. Opening the text field, saying
  “Wait” or speaking over a pending approval interrupts it. A new instruction
  cannot approve a previous card.
- In ordinary **Live**, **Share screen** shares the display where the panel
  sits. The standard review rules for app controls still apply.
  Grant Screen Recording access if macOS asks, then choose **Share screen**
  again. The panel shows **Sharing** and the Agent provider. Protect private
  windows first. Images count toward your provider's usage.
- Ask “What changed?” while you switch views. Or say “Take a screenshot”
  and type “Circle the last line.” The Agent can mark the same Shot after
  the screen changes. A model with image input is required to see the screen.
- Click **Sharing** or **Using Mac** to end the share, revoke direct control
  and cancel the request using those frames. Muting the microphone alone
  leaves the screen and any running actions active.
- Click **Stop** to end both inputs and cancel pending work. Saying “stop”
  or “стоп” alone also ends Live once recognized. Use the button if recognition
  is unreliable. A lost speech connection stops Live before an unconfirmed
  fragment can become a command. Use **Try again** to start a new session.

Drop, a separate hold-to-talk Agent request, a provider switch, lock and
sleep end Live. Nearby speech can trigger a request while the mic is on.
[Privacy](privacy.md#live-conversations-and-editable-results) explains which
frames leave the Mac and when.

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
The Agent can open an installed app by name. For other steps, it can inspect
the front window using macOS Accessibility. It can press or focus supported
controls, change a value or replace the text of an editable field. Check
the app, window, control and any replacement text on the approval card.
Outside **Use Mac**, each control action requires review, even with Bypass
enabled. The direct mode covers only its Mac tools. Connector and other
tool approvals keep their own rules.

If the app or its controls changed, ask the Agent to check again. A control
may be unavailable to Accessibility. Password entry and changing macOS
permissions are outside these actions. The Agent can find an embedded app
and open a privacy pane so you can grant access yourself. After a submission,
the Agent checks the visible result. A button press alone cannot establish
that a message reached its destination.

## The Agent asks before it acts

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
