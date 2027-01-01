# Whytap documentation

## Using Whytap

- [Install and update](install.md): download, verifying the download, first launch, what it costs, updates
- [Privacy](privacy.md): what stays on your Mac and what goes to the providers you choose
- [Set up Whytap Agent](agent.md), review actions and manage Case access
- [Translation and subtitles](translation.md)
- [Screenshots](screenshots.md): Shot editor, Blur and Copy text
- [To Do and Calendar](planner.md)
- [Backup and recovery](backup.md): encrypted backups to your own GitHub repository
- [Troubleshooting](troubleshooting.md): ask on whytap.ai, and the most common problems

## Settings → Integrations

| Section | What you can do |
| --- | --- |
| [Connectors](agent.md#connectors) | Connect services to Whytap Agent and review setup requests. |
| [Plugins](customization/app-control.md#meetings-and-access) | Let Claude Code or Codex use Whytap and review access for other apps. |
| [Calendars](planner.md#unified-calendar) | Choose which calendars from your Mac appear in Edge. |
| [To Do](planner.md#checking-your-services) | Choose the services to check for new tasks and how often to check. |
| [GitHub Backup](backup.md) | Connect the GitHub account that stores encrypted backups. |

To manage access to saved keys, choose **Plugins → Case → Open Case**, then
[Connect](customization/app-control.md#which-client-can-use-what).

## Customizing and building

- [Architecture and contracts](architecture.md): how every feature works, commands and invariants
- [Customize Whytap with your coding agent](customization/README.md)
- [Custom notifications](customization/notifications.md) and
  [dashboards](customization/dashboards.md)
- [App control for agents](customization/app-control.md): the MCP server and which client can use what
- [Local builds and community releases](build-and-release.md)
- [Hotkey display standard](hotkey.md)
- [Product spec](SPEC.md) and [design notes](DESIGN.md)
- [Decisions](decisions/): why things work the way they do
- [Bug notes](bugs/): non-obvious root causes found while debugging
