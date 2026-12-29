<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (max-width: 639px), (prefers-reduced-motion: reduce) and (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/summit-phone-still.webp">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/edge/summit-still.webp">
    <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/summit-phone.webp">
    <img src="docs/assets/readme/edge/summit.webp" width="100%" alt="Whytap — Space to think. Hold Right Command to ask Agent to find a document on your Mac and send it to Sasha on Slack. Agent finds Brief.pdf and asks for voice confirmation before sending. Computer Use fills out a form from an email. Hold Space to dictate with Drop and hold it again to edit. Take notes records a meeting and captures decisions and tasks.">
  </picture>
</p>

<p align="center">
  <a href="https://whytap.ai/"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/website-phone.svg" width="66"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/website-phone.svg"><img src="docs/assets/readme/edge/website.svg" alt="Whytap website"></picture></a>&nbsp;
  <a href="https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/download-phone.svg" width="99"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/download-phone.svg"><img src="docs/assets/readme/edge/download.svg" alt="Download Whytap for Mac"></picture></a>&nbsp;
  <a href="https://maxbutorin.dev/"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/author-phone.svg" width="66"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/author-phone.svg"><img src="docs/assets/readme/edge/author.svg" alt="Max Butorin, author of Whytap"></picture></a>
</p>

<p align="center">
  <sub><b>macOS 14.2+</b> · Apple Silicon &amp; Intel · <a href="docs/install.md#download-and-open">Notarized</a></sub><br>
  <sub><a href="#get-started">Homebrew</a> · <a href="https://whytap.ai/help/"><b>Help</b></a> · <a href="docs/privacy.md">Privacy</a> · <a href="LICENSE">Apache&nbsp;2.0</a></sub>
</p>

<p align="center"><picture><img src="docs/assets/readme/edge/star.svg" alt="" width="29" align="absmiddle"></picture> <sub><b>Star this repo</b> to help others find Whytap.</sub></p>

## Get started

<p align="center">
<a href="https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"><picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/download-dmg-phone.svg">
  <img src="docs/assets/readme/edge/download-dmg-wide.svg" width="100%" alt="Download the DMG. Open it and drag Whytap to Applications.">
</picture></a>
</p>

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/homebrew-label-phone.svg">
  <img src="docs/assets/readme/edge/homebrew-label-wide.svg" width="100%" alt="Homebrew">
</picture>

```sh
brew install absolutemode/tap/whytap
```

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/start-phone.svg">
  <img src="docs/assets/readme/edge/start-wide.svg" width="100%" alt="Set up speech. Choose API keys for a provider or On this Mac to work offline on Apple Silicon. Allow access. Enable Keyboard control to insert text and Microphone to record your voice. Try Drop. Click a text field. Hold Space while you speak, then release to insert your words.">
</picture>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-setup-wide.svg" width="92%" align="absmiddle" alt="Step-by-step setup · 6 steps">
</picture></summary>
<p></p>

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/setup-steps-phone.svg">
  <img src="docs/assets/readme/edge/setup-steps-wide.svg" width="100%" alt="1. Pick a language. Type a language or click a country on the globe. If available, Auto-detect any language lets Whytap choose for you. 2. Set up speech. Pick one speech source. On Intel, you start at the key field. Choose API keys, paste your speech key and press Return. For your own server, choose Self-hosted under the key field, enter the base URL, optional key and transcription model. On Apple Silicon, On this Mac downloads the model for offline speech. 3. Allow access. Follow the macOS prompts. Enable Input Monitoring only if asked. Allow Keyboard Control and Microphone. 4. Try Drop. Click the test field. Hold Space to dictate, then release to insert text. Once the text appears, choose Continue. 5. Language model. For Smart, Edit, Translate and meeting summaries. Select Drop Smart or Edit, then Add a model. Paste your API key and press Return. Select Next to keep the recommended model or Choose model to pick another. For basic dictation, select Drop Fast and Continue. To set up Agent separately, open Settings → Features → Agent, choose a model that supports tools and turn on Agent. 6. Open Edge. Hover over the light at the edge of your screen. Choose Finish.">
</picture>

</details>

<p align="center">
  <a href="https://whytap.ai/help/"><picture><img src="docs/assets/readme/edge/help-center.svg" alt="Help Center — Questions? Ask here on whytap.ai."></picture></a>
</p>

## Features

<p align="center">
<a href="https://whytap.ai/#drop"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/drop-small.svg" width="100%"><img src="docs/assets/readme/edge/drop-wide.svg" width="32.5%" alt="Drop — Speak and your words appear at the cursor."></picture></a>
<a href="https://whytap.ai/#notes/decisions"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/meetings-small.svg" width="100%"><img src="docs/assets/readme/edge/meetings-wide.svg" width="32.5%" alt="Meeting Notes — Get a transcript, decisions and next steps."></picture></a>
<a href="https://whytap.ai/#agent"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/agent-small.svg" width="100%"><img src="docs/assets/readme/edge/agent-wide.svg" width="32.5%" alt="Agent — Give your agent a task by voice or text."></picture></a>
<a href="https://whytap.ai/#edit"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/edit-small.svg" width="48.8%"><img src="docs/assets/readme/edge/edit-wide.svg" width="32.5%" alt="Edit — Revise by voice"></picture></a>
<a href="https://whytap.ai/#outputLang/german"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/translate-small.svg" width="48.8%"><img src="docs/assets/readme/edge/translate-wide.svg" width="32.5%" alt="Translate — Translate as you dictate"></picture></a>
<a href="https://whytap.ai/#layoutSwitch"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/type-helper-small.svg" width="48.8%"><img src="docs/assets/readme/edge/type-helper-wide.svg" width="32.5%" alt="Type Helper (beta) — Fix typos and layouts"></picture></a>
<a href="https://whytap.ai/#calendar"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/calendar-small.svg" width="48.8%"><img src="docs/assets/readme/edge/calendar-wide.svg" width="32.5%" alt="Calendar — See today’s events"></picture></a>
<a href="https://whytap.ai/#tasks"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/notes-small.svg" width="48.8%"><img src="docs/assets/readme/edge/notes-wide.svg" width="32.5%" alt="To Do — Save meeting tasks"></picture></a>
<a href="https://whytap.ai/#notifs"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/notify-small.svg" width="48.8%"><img src="docs/assets/readme/edge/notify-wide.svg" width="32.5%" alt="Notify — Custom notifications"></picture></a>
<a href="https://whytap.ai/#screenshot/mark"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/shot-small.svg" width="48.8%"><img src="docs/assets/readme/edge/shot-wide.svg" width="32.5%" alt="Shot — Mark up screenshots"></picture></a>
<a href="https://whytap.ai/#subtitles"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/subtitles-small.svg" width="48.8%"><img src="docs/assets/readme/edge/subtitles-wide.svg" width="32.5%" alt="Subtitles — Translate Mac audio"></picture></a>
<a href="https://whytap.ai/#history"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/history-small.svg" width="48.8%"><img src="docs/assets/readme/edge/history-wide.svg" width="32.5%" alt="History — Reuse text and replies"></picture></a>
<a href="https://whytap.ai/#caseVault/protect"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/case-small.svg" width="48.8%"><img src="docs/assets/readme/edge/case-wide.svg" width="32.5%" alt="Case — Protect API keys"></picture></a>
<a href="https://whytap.ai/#monitor"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/dash-small.svg" width="48.8%"><img src="docs/assets/readme/edge/dash-wide.svg" width="32.5%" alt="Dash — Track live metrics"></picture></a>
<a href="https://whytap.ai/#caseVault/project"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/plugins-small.svg" width="48.8%"><img src="docs/assets/readme/edge/plugins-wide.svg" width="32.5%" alt="Plugins — For your agents"></picture></a>
</p>

## Plugins

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-agent-control-wide.svg" width="92%" align="absmiddle" alt="Control Whytap with your AI agent · Local MCP · stdio">
</picture></summary>
<p></p>

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/plugin-grid-phone-dark.svg"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/plugin-grid-phone-light.svg"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/plugin-grid-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/plugin-grid-wide-light.svg"><img alt="Example requests and results. Meetings — “What price did we quote Atlas?” → $24 per seat · 12:08. To Do — “Save my follow-ups from the Atlas call” → Send revised quote. Notify — “Ping me when a PR needs my review” → #42 · Fix checkout. Dash — “Chart weekly sales from orders.csv” → $8,420 this week. Models — “Set up dictation for my flight” → Drop Fast · Offline. Case — “Check Case against .env.example” → Missing STRIPE_KEY." src="docs/assets/readme/plugin-grid-wide-dark.svg" width="100%"></picture></p>

## Installation

<sub>Keep Whytap open. Choose your client below.</sub>

<p align="center">
<a href="#user-content-mcp-claude-code"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-claude-code.svg" width="48.8%"><img src="docs/assets/readme/edge/install-claude-code.svg" width="24.2%" alt="Claude Code"></picture></a>
<a href="#user-content-mcp-claude-desktop"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-claude-desktop.svg" width="48.8%"><img src="docs/assets/readme/edge/install-claude-desktop.svg" width="24.2%" alt="Claude Desktop"></picture></a>
<a href="#user-content-mcp-codex-cli"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-codex-cli.svg" width="48.8%"><img src="docs/assets/readme/edge/install-codex-cli.svg" width="24.2%" alt="Codex CLI"></picture></a>
<a href="#user-content-mcp-codex-app"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-codex-app.svg" width="48.8%"><img src="docs/assets/readme/edge/install-codex-app.svg" width="24.2%" alt="Codex App"></picture></a>
<a href="#user-content-mcp-gemini-cli"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-gemini-cli.svg" width="48.8%"><img src="docs/assets/readme/edge/install-gemini-cli.svg" width="24.2%" alt="Gemini CLI"></picture></a>
<a href="#user-content-mcp-antigravity"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-antigravity.svg" width="48.8%"><img src="docs/assets/readme/edge/install-antigravity.svg" width="24.2%" alt="Antigravity"></picture></a>
<a href="#user-content-mcp-copilot-cli"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-copilot-cli.svg" width="48.8%"><img src="docs/assets/readme/edge/install-copilot-cli.svg" width="24.2%" alt="Copilot CLI"></picture></a>
<a href="#user-content-mcp-vs-code"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-vs-code.svg" width="48.8%"><img src="docs/assets/readme/edge/install-vs-code.svg" width="24.2%" alt="VS Code"></picture></a>
<a href="#user-content-mcp-devin-cli"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-devin-cli.svg" width="48.8%"><img src="docs/assets/readme/edge/install-devin-cli.svg" width="24.2%" alt="Devin CLI"></picture></a>
<a href="#user-content-mcp-windsurf"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-windsurf.svg" width="48.8%"><img src="docs/assets/readme/edge/install-windsurf.svg" width="24.2%" alt="Windsurf"></picture></a>
<a href="#user-content-mcp-cursor"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-cursor.svg" width="48.8%"><img src="docs/assets/readme/edge/install-cursor.svg" width="24.2%" alt="Cursor"></picture></a>
<a href="#user-content-mcp-cline"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-cline.svg" width="48.8%"><img src="docs/assets/readme/edge/install-cline.svg" width="24.2%" alt="Cline"></picture></a>
<a href="#user-content-mcp-kiro"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-kiro.svg" width="48.8%"><img src="docs/assets/readme/edge/install-kiro.svg" width="24.2%" alt="Kiro"></picture></a>
<a href="#user-content-mcp-zed"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-zed.svg" width="48.8%"><img src="docs/assets/readme/edge/install-zed.svg" width="24.2%" alt="Zed"></picture></a>
<a href="#user-content-mcp-kimi-code"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-kimi-code.svg" width="48.8%"><img src="docs/assets/readme/edge/install-kimi-code.svg" width="24.2%" alt="Kimi Code"></picture></a>
<a href="#user-content-mcp-muse-code"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-muse-code.svg" width="48.8%"><img src="docs/assets/readme/edge/install-muse-code.svg" width="24.2%" alt="Muse Code"></picture></a>
<a href="#user-content-mcp-opencode"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-opencode.svg" width="48.8%"><img src="docs/assets/readme/edge/install-opencode.svg" width="24.2%" alt="OpenCode"></picture></a>
<a href="#user-content-mcp-qwen-code"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-qwen-code.svg" width="48.8%"><img src="docs/assets/readme/edge/install-qwen-code.svg" width="24.2%" alt="Qwen Code"></picture></a>
<a href="#user-content-mcp-factory-droid"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-factory-droid.svg" width="48.8%"><img src="docs/assets/readme/edge/install-factory-droid.svg" width="24.2%" alt="Factory Droid"></picture></a>
<a href="#user-content-mcp-grok-build-cli"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-grok-build-cli.svg" width="48.8%"><img src="docs/assets/readme/edge/install-grok-build-cli.svg" width="24.2%" alt="Grok Build CLI"></picture></a>
<a href="#user-content-mcp-hermes-agent"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-hermes-agent.svg" width="48.8%"><img src="docs/assets/readme/edge/install-hermes-agent.svg" width="24.2%" alt="Hermes Agent"></picture></a>
<a href="#user-content-mcp-pi"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-pi.svg" width="48.8%"><img src="docs/assets/readme/edge/install-pi.svg" width="24.2%" alt="Pi"></picture></a>
<a href="#user-content-mcp-other-mcp-clients"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-other-mcp-clients.svg" width="48.8%"><img src="docs/assets/readme/edge/install-other-mcp-clients.svg" width="24.2%" alt="Other MCP clients"></picture></a>
<a href="docs/customization/mcp-clients.md"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/install-setup-guide.svg" width="48.8%"><img src="docs/assets/readme/edge/install-setup-guide.svg" width="24.2%" alt="Setup guide"></picture></a>
</p>

<details>
<summary><b>Commands &amp; configs</b></summary>

<details name="whytap-provider">
<summary><b>Anthropic</b></summary>

<details name="whytap-client">
<summary>Claude Code</summary>

<p id="mcp-claude-code"><b>Claude Code</b> · <a href="#user-content-mcp-claude-desktop">Claude Desktop</a> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```bash
claude mcp add --scope user whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>Claude Desktop</summary>

<p id="mcp-claude-desktop"><a href="#user-content-mcp-claude-code">Claude Code</a> · <b>Claude Desktop</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Settings → Developer → Edit Config · Restart Claude after saving · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

</details>

<details name="whytap-provider">
<summary><b>OpenAI</b></summary>

<details name="whytap-client">
<summary>Codex CLI</summary>

<p id="mcp-codex-cli"><b>Codex CLI</b> · <a href="#user-content-mcp-codex-app">Codex App</a> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```bash
codex mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>Codex App</summary>

<p id="mcp-codex-app"><a href="#user-content-mcp-codex-cli">Codex CLI</a> · <b>Codex App</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub><code>$HOME/.codex/config.toml</code> · Skip if you used the CLI · Merge with existing settings</sub>

```toml
[mcp_servers.whytap]
command = "/Applications/Whytap.app/Contents/Helpers/whytap"
args = ["mcp"]
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Google</b></summary>

<details name="whytap-client">
<summary>Gemini CLI</summary>

<p id="mcp-gemini-cli"><b>Gemini CLI</b> · <a href="#user-content-mcp-antigravity">Antigravity</a> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Use a trusted folder.</sub>

```sh
gemini mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>Antigravity</summary>

<p id="mcp-antigravity"><a href="#user-content-mcp-gemini-cli">Gemini CLI</a> · <b>Antigravity</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Shared with the app and IDE.</sub>

```sh
agy mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<sub>Without agy · <code>$HOME/.gemini/config/mcp_config.json</code> · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

</details>

<details name="whytap-provider">
<summary><b>GitHub</b></summary>

<details name="whytap-client">
<summary>Copilot CLI</summary>

<p id="mcp-copilot-cli"><b>Copilot CLI</b> · <a href="#user-content-mcp-vs-code">VS Code</a> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```sh
copilot mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>VS Code</summary>

<p id="mcp-vs-code"><a href="#user-content-mcp-copilot-cli">Copilot CLI</a> · <b>VS Code</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```sh
code --add-mcp '{"name":"whytap","type":"stdio","command":"/Applications/Whytap.app/Contents/Helpers/whytap","args":["mcp"]}'
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Cognition</b></summary>

<details name="whytap-client">
<summary>Devin CLI</summary>

<p id="mcp-devin-cli"><b>Devin CLI</b> · <a href="#user-content-mcp-windsurf">Windsurf</a> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · User scope</sub>

```sh
devin mcp add -s user whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>Windsurf</summary>

<p id="mcp-windsurf"><a href="#user-content-mcp-devin-cli">Devin CLI</a> · <b>Windsurf</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Cascade → MCP → Open MCP config file · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Editors</b> &nbsp; <sub>Cursor · Cline · Kiro · Zed</sub></summary>

<details name="whytap-client">
<summary>Cursor</summary>

<p id="mcp-cursor"><b>Cursor</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub><code>$HOME/.cursor/mcp.json</code> · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>Cline</summary>

<p id="mcp-cline"><b>Cline</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Confirm the prefilled fields.</sub>

```sh
cline mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<sub>Extension → MCP Servers → Configure → Configure MCP Servers · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>Kiro</summary>

<p id="mcp-kiro"><b>Kiro</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub><code>$HOME/.kiro/settings/mcp.json</code> · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>Zed</summary>

<p id="mcp-zed"><b>Zed</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Command palette → <code>zed: open settings file</code> · Merge with existing settings</sub>

```json
{
  "context_servers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"],
      "env": {}
    }
  }
}
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Coding agents</b> &nbsp; <sub>Kimi Code · Muse Code · OpenCode · Qwen Code</sub></summary>

<details name="whytap-client">
<summary>Kimi Code</summary>

<p id="mcp-kimi-code"><b>Kimi Code</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub><code>$HOME/.kimi-code/mcp.json</code> or <code>$KIMI_CODE_HOME/mcp.json</code> · Merge with existing settings</sub>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>Muse Code</summary>

<p id="mcp-muse-code"><b>Muse Code</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub><code>$HOME/.config/muse/settings.json</code> or <code>$XDG_CONFIG_HOME/muse/settings.json</code> · Merge with existing settings</sub>

```json
{
  "schema_version": 1,
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>OpenCode</summary>

<p id="mcp-opencode"><b>OpenCode</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>v2 · Terminal</sub>

```sh
opencode mcp add whytap --global -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<sub>v1 · <code>$HOME/.config/opencode/opencode.json</code> or <code>opencode.jsonc</code> · Merge with existing settings</sub>

```json
{
  "mcp": {
    "whytap": {
      "type": "local",
      "command": ["/Applications/Whytap.app/Contents/Helpers/whytap", "mcp"],
      "enabled": true
    }
  }
}
```

</details>

<details name="whytap-client">
<summary>Qwen Code</summary>

<p id="mcp-qwen-code"><b>Qwen Code</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```sh
qwen mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Terminal</b> &nbsp; <sub>Factory Droid · Grok Build CLI · Hermes Agent · Pi</sub></summary>

<details name="whytap-client">
<summary>Factory Droid</summary>

<p id="mcp-factory-droid"><b>Factory Droid</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal</sub>

```sh
droid mcp add whytap "/Applications/Whytap.app/Contents/Helpers/whytap mcp" --type stdio
```

</details>

<details name="whytap-client">
<summary>Grok Build CLI</summary>

<p id="mcp-grok-build-cli"><b>Grok Build CLI</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Skip if Whytap is already listed.</sub>

```sh
grok mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details name="whytap-client">
<summary>Hermes Agent</summary>

<p id="mcp-hermes-agent"><b>Hermes Agent</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Choose which tools to enable.</sub>

```sh
hermes mcp add whytap --command /Applications/Whytap.app/Contents/Helpers/whytap --args mcp
```

</details>

<details name="whytap-client">
<summary>Pi</summary>

<p id="mcp-pi"><b>Pi</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Terminal · Run <code>/reload</code> in open sessions.</sub>

```sh
pi mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

</details>

<details name="whytap-provider">
<summary><b>Other</b></summary>

<details name="whytap-client">
<summary>Other MCP clients</summary>

<p id="mcp-other-mcp-clients"><b>Other MCP clients</b> · <a href="#installation"><sub>↑ All clients</sub></a></p>

<sub>Local stdio · Name <code>whytap</code> · Full command</sub>

```sh
/Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

</details>

</details>

</details>

## Free to use

<picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/usage-phone.svg"><img src="docs/assets/readme/edge/usage-wide.svg" width="100%" alt="No Whytap account. No telemetry."></picture>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-credits-wide.svg" width="92%" align="absmiddle" alt="API credits · Checked November 21, 2026">
</picture></summary>
<p></p>

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-summary-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-summary-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-summary-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-summary-wide-light.svg"><img alt="Your own keys (BYOK, billed by the provider); Local speech-to-text (on this Mac, Apple Silicon); Self-hosted (OpenAI-compatible servers). Whytap is free. Your providers bill your own keys. No card needed, Reviewed monthly, Last checked November 21, 2026. Similar paid apps cost about $600 a year; Whytap is $0." src="docs/assets/readme/free-api-summary-wide-dark.svg" width="100%"></picture></p>

<p align="center">
<a href="https://deepgram.com/pricing"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-deepgram-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-deepgram-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-deepgram-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-deepgram-wide-light.svg"><img alt="Deepgram: $200 one-time starter credit (Speech to text)" src="docs/assets/readme/free-api-deepgram-wide-dark.svg" width="32.5%"></picture></a>
<a href="https://elevenlabs.io/pricing"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-elevenlabs-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-elevenlabs-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-elevenlabs-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-elevenlabs-wide-light.svg"><img alt="ElevenLabs: 10,000 free credits each month (Speech to text)" src="docs/assets/readme/free-api-elevenlabs-wide-dark.svg" width="32.5%"></picture></a>
<a href="https://openrouter.ai/models?max_price=0"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-openrouter-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-openrouter-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-openrouter-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-openrouter-wide-light.svg"><img alt="OpenRouter: 50 / day free model requests (Language models)" src="docs/assets/readme/free-api-openrouter-wide-dark.svg" width="32.5%"></picture></a>
</p>

<h3 align="center">API credits with your plan</h3>

<p align="center">
<a href="https://developers.openai.com/api/docs/guides/chatgpt-api-credits"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-wide-light.svg"><img alt="ChatGPT Pro: $100–500 API credit each month" src="docs/assets/readme/free-api-plan-chatgpt-pro-wide-dark.svg" width="49%"></picture></a>
<a href="https://support.claude.com/en/articles/17154008-monthly-api-credits-for-max-ultra-and-team-plans"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-wide-light.svg"><img alt="Claude Max &amp; Ultra: $100–200 API credit each month" src="docs/assets/readme/free-api-plan-claude-max-ultra-wide-dark.svg" width="49%"></picture></a>
</p>

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-archive-wide.svg" width="92%" align="absmiddle" alt="Setup archive · December 17, 2026">
</picture></summary>
<p></p>

The [built-in Agent](docs/agent.md#connect) now uses your chosen model. Connect Codex via the [plugin](#plugins).

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-setup-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-setup-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-setup-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-setup-wide-light.svg"><img alt="Setup archive. Keys: ElevenLabs, OpenAI. Drop Fast: Scribe v3 Live; Drop Smart: Scribe v3 Live + GPT-6.2 Sol; Meetings: Scribe v3 + GPT-6.2 Sol; Agent: Scribe v3 Live + Codex; Google: Scribe v3 Live; Translation: GPT-6.2 Sol; Subtitles: gpt-realtime-translate (speech and translation in one model). Last checked December 17, 2026." src="docs/assets/readme/free-api-setup-wide-dark.svg" width="100%"></picture></p>

</details>

## License

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-license-wide.svg" width="92%" align="absmiddle" alt="Apache 2.0 · Whytap core since 2.3.1">
</picture></summary>
<p></p>

**[Apache 2.0](LICENSE) · Since 2.3.1**<br>
Whytap’s open-source core covers the code in this repository. It excludes third-party material and separately distributed modules.

**[Original terms](docs/licenses/Whytap-through-2.3.0.txt) · Through 2.3.0**<br>
Earlier releases keep their original terms. Material carried forward from those releases is also available under those terms.

<p align="center"><a href="NOTICE">NOTICE</a> &nbsp;·&nbsp; <a href="THIRD_PARTY_LICENSES.md">Third-party licenses</a> &nbsp;·&nbsp; <a href="TRADEMARK.md">Trademarks</a></p>

</details>

<p align="center"><picture><img src="docs/assets/readme/edge/horizon.svg" alt="" width="100%"></picture></p>

<!-- Related projects -->
<p align="center"><sub><a href="https://github.com/AbsoluteMode/session-recall">Session Recall</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/flora">flora</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/harness-link">Harness Link</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/whycode">whycode</a></sub></p>
