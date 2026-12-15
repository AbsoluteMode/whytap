# Whytap Agent

Tap **Right Command** to ask by text, hold it to ask by voice. The answer
appears in the island. The Agent runs on the coding tool you already use,
**Claude Code** or **Codex**, with your own sign-in, plan, MCP servers, hooks
and skills. In normal mode opening the Agent starts the selected tool on your Mac. Whytap
sends your request when you submit it and shows incoming text as a preview.
A follow-up can reuse the process for 15 minutes. Escape during a request
stops it. Check the service before repeating an interrupted action.

> The sections after "Integrations" still describe the earlier built-in agent and
> its web search and costs. They are being removed together with that
> agent; Right Command no longer uses them.

Whytap asks Codex to skip its personal memory summary and memory generation
for Agent turns. The first question after this change starts a fresh Codex
conversation. Your usual login and global Codex instructions still apply.
Normal mode can use the Agent folder’s own AGENTS.md.

## Quick commands

Type `/skills` in the Agent to see available commands and saved names.
For example, type `/save-skill brief Summarize the selection in three bullet points`.
Select some text, open the Agent and type `/skill brief`. Repeat with a new
selection. Add details after the name for this request only. Use
`/forget-skill brief` to remove it. Saving and deleting require text input.

Instructions are stored in local preferences in plain text. Keep secrets
out of them. Running a skill sends its instructions and the usual context
to your selected tool, subject to your current settings and Accept mode.

Use `/words` or `/chars` to count selected text locally. Simple calculations
such as `160 × 120` and `/calc 42/7` also work without a model request.
These local answers stay out of the tool’s conversation.

## Connect

1. Install Claude Code or Codex and sign in once in Terminal (`claude`, or
   `codex login`).
2. In **Settings → Keys & models → Models**, open **Harness** and choose
   Claude Code or Codex. Whytap checks that it is installed and signed in;
   a pick that fails the check changes nothing and says what to do. The row
   also sets the model and reasoning from the tool's own list, and Codex's
   **Speed** (Standard, Fast, Ultrafast: the ones the model offers, on your
   Codex plan). No model chosen means the tool's own default. The same
   controls are in **Settings → Features → Agent → Harness**.
3. In **Settings → Features → Agent**, turn on **Agent**. For spoken
   requests, choose a Speech model (Advanced → **Agent voice** gives the Agent
   its own).

**Allow file edits and commands** (Settings → Agent) is passed to the tool as
its own permission settings: On lets it edit and run commands under its own
review, Off limits it to reading, searching and answering. Whytap never turns
on a blanket bypass.

## Whytap plugin and screen

The built-in Whytap plugin teaches Claude Code and Codex which commands
are available for To-do, meetings, settings, models, island tools, hotkeys,
vocabulary, fillers and Case discovery. No separate plugin setup is needed.
In Accept mode, Whytap shows the exact plugin operation for your approval.
The usual app access controls still apply.

Press **Right Command** and ask “What is on my screen?” or type
`/screen What does this message say?` for a specific question. In Accept
mode, Whytap recognizes common direct screen questions in English and
Russian. Use `/screen` for other wording. Each such request shares one
current image of the display with the island with your selected model.
Whytap may ask for **Screen Recording** permission. Screen questions work
with file edits and commands off. Background To-do checks cannot take images.

## Accept mode

Turn on **Settings → Features → Agent → Accept mode** to review one operation
per request. Keep **Allow file edits and commands** on for integrations. In
Accept mode the harness drafts with its shell and file edits disabled.
An ordinary question skips the integration list. An operation or a request
to list services checks the current connections and permissions. This mode
waits for the complete draft before showing an answer or approval card.
Turning Accept mode off restores normal harness behavior.

Ask by voice or text. Whytap looks up recent Telegram chats and shows the
name and handle when available. If several names match, use the exact handle.

- **Message** — scroll through the full draft. Whytap rejects drafts longer
  than 4,096 UTF-16 units without splitting them.
- **File** — include one absolute path available to the Telegram server and
  an optional caption. The card shows the file name, server folder and caption.
  A remote server cannot automatically access files on your Mac.
- **Read chat** — check the requested number of recent messages (default 20,
  up to 200). Whytap displays the messages locally after approval.

Press **⌥Y** or click its keycaps to confirm once. **⌥N** or closing the card declines the
pending request. If the result is unknown, check the service before repeating it.

Other tools show their name and arguments. Only directly reachable MCP servers
are available. A connector signed in solely inside the harness cannot be used.
Each request starts fresh. This mode is off by default.

## Integrations

**Settings → Features → Agent → Integrations** lists the MCP servers your
harness already has: its plugins' servers, your claude.ai connectors (Claude
Code) and the ones you added yourself. The section is closed until you open
it; the closed line says how many are on. Opened, it shows the servers that
work, and the ones that do not (no sign-in, no connection, off in the tool)
wait behind **Show**. Whytap's own tools, Case key names among them, are part of
Whytap in normal mode, so they are not in the list.

- Everything is on, as in your terminal. Switch one off to keep it away from
  the Agent; your Claude Code or Codex itself is not changed. A Codex plugin's
  server cannot be switched off here.
- Whytap keeps direct connection details in memory for Accept mode and
  To-do. Add, remove or sign in through Claude Code or Codex, then press
  **Refresh**.
- Outside Accept mode an integration can act for you (send a message, create a task). With
  **Allow file edits and commands** on, the harness decides each action
  itself and the island does not ask you first. Switch off what the Agent
  should not touch. With it off, the Agent uses no integration.
- **Write your own integration** copies a prompt for your coding agent: it
  writes a small MCP server for the service you name and adds it to the
  harness. It then appears in the list.

What an integration returns goes to your harness's model provider, like the
rest of the turn.

If this Mac used the earlier built-in agent, Harness asks once to choose
Claude Code or Codex. Nothing connects by itself; your keys, routes and data
stay as they were.

## Speed

The Agent asks its model for the least reasoning the model accepts, so a
simple question is answered without long thinking; tool use stays. On
**OpenAI** that is `none`, `minimal` or `low` depending on the model; on
**Anthropic** low effort, with thinking turned off on Claude Haiku 5.5 and
Claude Sonnet 5, and on Claude Sonnet 5.5 its lowest setting, `between_tools`
(no thinking before answering), also with Anthropic's web search; on **OpenRouter** reasoning off where the model makes it optional,
else its lowest level. Models that do not take the setting keep their own
default. If a provider refuses the setting on a turn's first request, the
request is sent once more: on OpenAI at `low`, elsewhere without the setting.
Whytap does not read the error text, so any HTTP 400 on that first request
is sent once more, the same way; an error unrelated to the setting then
fails again with the same message. It is repeated only once, only for the turn's first request
(not after the search fallback), and a 400 is not billed and runs no tool. On Anthropic and OpenAI an answer can be up to 16,384 tokens;
a longer one says it reached the model's output limit.

A simple factual question with a web search, such as the weather in a city,
is meant to take one request: the provider searches once and the model writes
1-3 sentences, without a table or callout. After a search,
citation tags Claude copies into its answer text are removed; Insert and Copy
cards keep their text as written. Once a step of a task was answered, direct
Anthropic requests mark the tools and instructions for Anthropic's prompt
cache, so the following steps read them instead of processing them again; a
single question pays no cache write.

## Answers and actions

Links and returned file or folder paths appear as action cards with keyboard
shortcuts to select, insert and open them, even when the model returns them as
ordinary text. Those shortcuts are changed on Settings → Features → Agent (and in
Hotkeys). Nothing opens or is inserted until you act. **Escape** closes
the answer.

## Web search

When the Agent model is on **Anthropic**, **OpenAI** or **OpenRouter**, it
searches with that provider's own web search tool: no extra key, billed by
the same provider (at most two searches per request).

| Agent route | Search | Price (checked 2026-11-22) |
| --- | --- | --- |
| Anthropic | Claude web search (`web_search_20250305`) | $10 per 1,000 searches plus the results as input tokens; failed searches are not billed. Included in the Agent's estimated cost |
| OpenAI | Responses `web_search` | $10 per 1,000 calls plus search content tokens. OpenAI reports no charge, so the cost stays unknown |
| OpenRouter | `openrouter:web_search` | Exa at about $7 per 1,000 searches; `anthropic/` models use Anthropic's own search (about $10 per 1,000). Exa is chosen because OpenRouter caps it before a search runs, while other native engines ignore the cap. A workspace that locks out Exa refuses with 403; the Agent then retries once without OpenRouter's search and answers in text, because other engines cannot be capped. An error never switches the Agent to Tavily; pick Tavily in Search for that. Included in the cost OpenRouter reports |

The provider runs the search and sends its results to the model; Whytap
never sees a separate search request. "Searching the web" appears once the
provider's response reports a search, not while it runs. At most two built-in
searches (OpenAI: web calls) per request you make, across all of the Agent's
model calls for it; each provider enforces it before a search runs, and the
app stops offering the tool once two are spent. The pages the model cites appear as
source cards. If the model lists none itself, Whytap shows the provider's
citations (up to five).

**Settings → Keys & models → Models → Search** (under Speech and LLM) shows
what the Agent searches with now: *Anthropic · built-in*, *OpenAI · built-in*,
*OpenRouter · web*, *Tavily* or *Off — add a Tavily key*, with the price
below. Its menu works like the Speech and LLM menus: the built-in search of
the Agent model (the default) or Tavily.

**Tavily** serves a model without web search of its own (the Anthropic catalog
says so, or a few old OpenAI models such as `gpt-4.1-nano`) and anyone who
picks it in Search. If the provider refuses its own search on the first
request, the Agent answers without search on the same provider and says so;
it never switches to Tavily after an error. (The Agent runs only on Anthropic, OpenAI and OpenRouter today; Tavily
would also serve your own servers if they become Agent routes.) A saved Tavily
key alone never replaces built-in search.
Add the key in **Settings → Keys & models → API keys** (saving checks the key
without running a search). Only the search query goes to Tavily; the returned
excerpts and links go to your selected model. With neither, the
Agent has no search tool; asked to search, it answers in one line that web
search is off for this model and that a Tavily key in API keys turns it on.

## Off by default; what it can do once on

The Agent is off until you turn it on in **Settings → Features → Agent**. Turning
it on keeps **Allow file edits and commands** (in the same place) at its
default, on, so from the first request the model you chose can use these
tools:

| Tool | With "Allow file edits and commands" on (default) | Off |
| --- | --- | --- |
| `list_directory`, `read_file`, `search_files` | yes | yes |
| `capture_screen` (when your request needs the screen) | yes | yes |
| web search (the provider's own, or a Tavily key), `fetch_url` (public HTTPS) | yes | yes |
| `write_file`: create or replace a file | yes | removed and refused |
| `run_command`: run a shell command | yes | removed and refused |
| `case_list_keys`: Case key names, never values | only after you connect the Whytap agent in Case | same |
| `whytap`: change Whytap's own settings, island tools and hotkeys, add Vocab and Filler words, To-do (next version after 2.2.26) | yes | yes |

Paths can be absolute or start with `~`; relative paths are inside the
agent's folder. Nothing confines the agent to that folder: it acts with your
macOS user's rights on any file you can read or write, and commands run as
you, with a 30-second limit and bounded output. **This is an action policy,
not a sandbox.** Turning the switch off removes writing and commands but
keeps reading files, searching, web access and screen capture. There is no
per-action approval yet; file contents, web pages and screenshots it reads
go to your model provider. Leave the switch off unless you want the Agent to
act on your Mac.

## Agent, coding tools and Case are three different things

- **Whytap Agent** (this page): Whytap's own model loop behind Right Command,
  with the tools above. It does not ask before a file edit or a command.
- **The Whytap MCP server** for coding tools you already use (Claude Code,
  Codex, Cursor): it lets them read and change Whytap settings and To-do,
  and Claude Code and Codex, after a one-time Yes in Whytap, read meeting
  notes. Your coding tool's
  own permission prompts and sandbox apply to everything else it does.
  [Which client can use what](customization/app-control.md#which-client-can-use-what).
- **Case**: a local secrets vault. A registered client sees key names, never
  values, and `whytap case run` puts values only into the command it starts.
  In **Accept** mode the island asks you before each such command (the
  approval shown in the README demo); **Bypass** does not. That approval
  covers only commands that use Case secrets through `whytap case run`, not
  the Agent's other actions.

## Memory

The agent's folder is `~/Library/Application Support/whytap/agent` (the
Whytap plugin's `whytap_get_state` names it as `agentWorkspace`, so Claude Code
or Codex can open it for you):

- `AGENTS.md` is long-term memory that you or the agent can edit.
- Recent text context resumes for 15 minutes, limited to six question/answer
  pairs and 12,000 characters, for the same provider, model and endpoint.
- Screenshots, tool output and reasoning are not written into that history.

What the agent sends and where: [Privacy](privacy.md).
