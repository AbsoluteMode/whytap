# Whytap Agent

Tap **Right Command** to ask by text or hold it to ask by voice. The answer
appears in the island. Whytap Agent sends your request directly to OpenAI,
Anthropic or OpenRouter with your API key. Your provider bills your account.
Press **Escape** to stop a request. Check the result before repeating an
interrupted action.

## Quick commands

Use `/words` or `/chars` to count selected text locally. Simple calculations
such as `160 × 120` and `/calc 42/7` also work without a model request.
These local answers stay out of the tool’s conversation. Whytap’s custom
skill commands are unavailable in 2.3.0. Whytap discards their arguments
locally before sending a request or naming a history entry.

## Connect

1. Add your OpenAI, Anthropic or OpenRouter key in **Settings → Keys & models → API keys**.
2. Pick a model that supports tools in **Settings → Features → Agent** or
   **Settings → Keys & models → Models → Agent**. Selecting a model can
   send a test request to the provider.
3. Turn on **Agent** in **Settings → Features → Agent**. It is off by default.
   For spoken requests, choose a **Speech** model. Use **Advanced → Agent voice**
   to choose a separate speech model for the Agent.

**Upgrading from Claude Code or Codex?** Whytap waits for you to set up
an Agent model before sending a request. Click **Use model** to confirm
a saved model or choose another one. If Whytap Agent was already active,
it keeps your model and settings.

**Reasoning → Auto** asks for the least reasoning the model supports.
Pick a level to use it throughout each request, including tool calls.
Where available, **Speed → Priority** requests faster processing at a
higher price. Speed starts on **Auto**. Whytap remembers these choices
for each provider and model on this Mac. OpenRouter offers this menu
with **Provider → Auto** when it lists a working Priority endpoint.
You can also pin an OpenRouter provider. A pin takes precedence over
Priority. Direct Anthropic accounts use their provider's automatic service tier.

**Allow file edits and commands** is on by default. Turn it off in
**Settings → Features → Agent** to limit the Agent to reading, searching and
answering. It can still see the screen when your question requires it.

## Connectors

Open **Settings → Features → Agent → Connectors** to see what the Agent can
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
for that account, open **…** on its connector row and choose **Check again**.
Whytap reuses the saved sign-in and requests the tool list without reading
messages or events.

Slack requires permission to install an internal app in your workspace.
**Details** shows the redirect address, permissions and optional account
label. Before sending, Whytap shows the Slack destination name and ID.
For Notion or Linear, right-click the service and choose **Connect with
account label** to name the connection. The Agent can see these labels.

Choose **Custom MCP server** to enter a command or server address.
Local commands run with your Mac permissions. Check the command before
connecting. Existing connections keep their settings.
Review the [data sent to your model](privacy.md) before connecting.

Your browser may request permission to send or create items. Whytap starts
with read access even when the service grants more. To change accounts,
remove the connection and sign in again.

For a custom connector, choose **Copy prompt** and paste it into Claude Code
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
  Telegram media downloads are also available in this mode.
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
Results go to your selected model. After reading one service the Agent can
act only through that connector with your approval. A question that
combines sources can only return an answer. After a connector returns
content, the next question starts fresh. Include the topic again in follow-ups.

## Whytap plugin and screen

Whytap Agent uses the built-in Whytap plugin
and its commands for To-do, meetings, settings, models, island tools, hotkeys,
vocabulary, fillers and Case projects. No separate plugin setup is needed.
The usual app access controls still apply. The Agent uses its own tools.
[To-do connectors](planner.md) and [external coding tools](customization/app-control.md)
keep their separate connections.

Press **Right Command** and ask “What is on my screen?” or type
`/screen What does this message say?` for a specific question. The Agent takes
one current image of the display with the island and sends it to your selected
model, without a card. Whytap may ask for **Screen Recording** permission. Screen
questions work with file edits and commands off. Background To-do checks cannot
take images.

## The Agent asks before it acts

Whytap Agent can read files and web pages without asking. When an action
needs approval, a card in the island shows the file and proposed change,
the command and working directory, the Whytap setting to change, or the
destination and content of a message, file, page or issue.

Press **⌥Y** to let it happen once or **⌥N** to refuse; both work from any
app, and the card does not take your keyboard. Clicking the keycaps does the
same. Hold Option to see both Option keys light up. Your decision goes through
immediately. The card fades away. The right side of the island shows a check
for allow or a cross for decline for 3.25 seconds. You can still press Escape.
This confirms your choice. The Agent reports the outcome separately.
A refusal applies to that action. Closing the answer refuses what is
waiting and stops the request.

### What can happen without a card

The Agent can write ordinary drafts and memory in its folder, fetch a public
page, list pull requests and update To-do, Vocab or Filler. Changes to Whytap
settings normally ask.

### Bypass mode

**Settings → Features → Agent → Bypass mode** is off by default. The switch
appears when **Allow file edits and commands** is on. Turning on Bypass lets
the Agent edit files and run commands without showing its usual action
cards. Connectors still ask before each outgoing action. Case keeps its own
access rules and always asks before deleting projects.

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
