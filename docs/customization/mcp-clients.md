# Connect your agent to Whytap

Open `/Applications/Whytap.app` and keep it running on the same Mac as your agent.
For [Claude Code and Codex CLI](../../README.md#plugins), use the commands in the README.

Choose your client below. Run its command in Terminal or edit its user settings.
For existing files, merge the `whytap` entry into the matching section and keep your other settings.
If `whytap` is already connected, skip setup.

**Check the connection** · Start a new local chat and ask “Use `whytap_get_settings` to check my Drop mode.”

**[Permissions](app-control.md#which-client-can-use-what)** · Local agents can manage settings and tasks.
Meetings, Vocab and Filler require Claude Code or Codex and a one-time approval in Whytap.
Manage key access separately in **Case → Connect**.

## Antigravity

The [Antigravity CLI](https://antigravity.google/docs/mcp/?tab=cli) shares its MCP settings with the app and IDE.

```sh
agy mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

Without `agy`, add the [same JSON as Claude Desktop](#claude-desktop) to `$HOME/.gemini/config/mcp_config.json`.

## Claude Desktop

Open [Settings → Developer → Edit Config](https://modelcontextprotocol.io/docs/develop/connect-local-servers).
Save the file, then quit and reopen Claude.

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

## Cline

In the [CLI setup wizard](https://docs.cline.bot/mcp/mcp-overview), confirm the prefilled fields.

```sh
cline mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

For the editor extension, open **MCP Servers → Configure → Configure MCP Servers** and add the [same JSON as Claude Desktop](#claude-desktop).

## Codex App

Codex App and the CLI [share settings](https://developers.openai.com/codex/mcp/).
If you skipped the CLI command, add this section to `$HOME/.codex/config.toml`.

```toml
[mcp_servers.whytap]
command = "/Applications/Whytap.app/Contents/Helpers/whytap"
args = ["mcp"]
```

## Copilot CLI

[GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-mcp-servers) saves this in `$HOME/.copilot/mcp-config.json`.

```sh
copilot mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## Cursor

Edit [Cursor’s user configuration](https://cursor.com/docs/context/mcp) in `$HOME/.cursor/mcp.json`.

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

## Devin CLI

Use [user scope](https://docs.devin.ai/cli/extensibility/mcp/configuration) to connect across projects.

```sh
devin mcp add -s user whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## Factory Droid

Keep the command and its argument [inside the same quotes](https://docs.factory.com/harness/mcp).

```sh
droid mcp add whytap "/Applications/Whytap.app/Contents/Helpers/whytap mcp" --type stdio
```

## Gemini CLI

[Gemini CLI](https://geminicli.com/docs/tools/mcp-server/) runs local servers in trusted folders.

```sh
gemini mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## Grok Build CLI

[Grok Build](https://docs.grok.com/build/features/mcp-servers) can pick up Cursor’s configuration. Run this only if Whytap is missing.

```sh
grok mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## Hermes Agent

[Hermes](https://hermesagent.com/docs/user-guide/features/mcp) will ask which tools to enable. Include `whytap_get_settings` for the connection check.

```sh
hermes mcp add whytap --command /Applications/Whytap.app/Contents/Helpers/whytap --args mcp
```

## Kimi Code

Edit [Kimi Code’s user configuration](https://moonshotai.github.io/kimi-code/en/customization/mcp) in `$HOME/.kimi-code/mcp.json` or `$KIMI_CODE_HOME/mcp.json` if set.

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

## Kiro

Edit [Kiro’s user configuration](https://kiro.dev/docs/mcp/configuration/) in `$HOME/.kiro/settings/mcp.json`.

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

## Muse Code

Edit `$HOME/.config/muse/settings.json` or `$XDG_CONFIG_HOME/muse/settings.json` if set.
[Muse Code](https://meta-models.github.io/muse-code-sdk/1.5/guides/extend/mcp-servers/) requires `schema_version` at the top level.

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

## OpenCode

**[OpenCode v2](https://opencode.ai/docs/mcp-servers)** · Add Whytap across projects.

```sh
opencode mcp add whytap --global -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

**[OpenCode v1](https://opencode.ai/v1/docs/mcp-servers/)** · Edit `$HOME/.config/opencode/opencode.json` or your existing `opencode.jsonc`.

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

## Pi

Use a version of Pi with [built-in MCP support](https://docs.earendil.com/pi/latest/mcp). Run `/reload` in any open Pi session afterward.

```sh
pi mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## Qwen Code

Use [user scope](https://qwenlm.github.io/qwen-code-docs/en/users/features/mcp/) to connect across projects.

```sh
qwen mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

## VS Code

The [`code` command](https://code.visualstudio.com/docs/agents/reference/mcp-configuration) adds Whytap to your VS Code user profile.

```sh
code --add-mcp '{"name":"whytap","type":"stdio","command":"/Applications/Whytap.app/Contents/Helpers/whytap","args":["mcp"]}'
```

## Windsurf

In [Cascade’s MCP menu](https://docs.devin.ai/windsurf/plugins/cascade/mcp), choose **Open MCP config file**.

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

## Zed

Run [`zed: open settings file`](https://zed.dev/docs/ai/mcp) in the command palette.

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

## Other MCP clients

Add a [local MCP server](https://modelcontextprotocol.io/docs/develop/connect-local-servers) with these fields.

| Field | Value |
| --- | --- |
| Name | `whytap` |
| Transport | `stdio` |
| Command | `/Applications/Whytap.app/Contents/Helpers/whytap` |
| Arguments | `mcp` |

If the client has a single command field, paste the full command.

```sh
/Applications/Whytap.app/Contents/Helpers/whytap mcp
```
