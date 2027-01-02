#!/usr/bin/env python3
"""Generate the Plugins examples and grouped, copyable client setups for the README."""
# WHY: .project-docs/decisions/2026-10-21-app-control-plugin.md
import html, math, pathlib, re, sys
from readme_panels import disclosure, emit, ink_picture, label, picture_summary, svg as panel_svg

REPO = pathlib.Path(__file__).resolve().parent.parent
README = REPO / "README.md"
OUT = REPO / "docs/assets/readme"
A = "docs/assets/readme"
HEADING = "## Plugins"
HELPER = "/Applications/Whytap.app/Contents/Helpers/whytap"

# Fictional requests and results. Notify and Dash are set up by the coding
# agent. Case compares variable names in a connected project, never values.
CARDS = [
    ("meetings", "Meetings", ("What price did we", "quote Atlas?"), "$24 per seat · 12:08"),
    ("todo", "To Do", ("Save my follow-ups", "from the Atlas call"), "Send revised quote"),
    ("notify", "Notify", ("Ping me when a PR", "needs my review"), "#42 · Fix checkout"),
    ("monitor", "Dash", ("Chart weekly sales", "from orders.csv"), "$8,420 this week"),
    ("models", "Models", ("Set up dictation", "for my flight"), "Drop Fast · Offline"),
    ("case", "Case", ("Check Case against", ".env.example"), "Missing STRIPE_KEY"),
]

# Small visual samples of the output, aligned with the result's first line.
RESULTS = {
    "meetings": "M1 6v4M4 3v10M7 5v6M10 1v14M13 5v6M16 7v2",
    "todo": "M4 1.5H12.5Q15 1.5 15 4V12Q15 14.5 12.5 14.5H4Q1.5 14.5 1.5 12V4Q1.5 1.5 4 1.5Z",
    "notify": "M3 5V15M3 1a2 2 0 1 0 .01 0M9 3h2q2 0 2 2v6M10 1 8 3l2 2M13 11a2 2 0 1 0 .01 0",
    "monitor": "M0 13 6 9 10 11 17 5 22 7 29 1",
    "models": "M1 8 6 13 15 3",
    "case": "M8 2a6.5 6.5 0 1 0 .01 0M8 5v4M8 11.8v.1",
}

# Miniatures in a 40-unit square. Diagonal hatching follows the setup drawings.
MARKS = {
    "meetings": """
        <g transform="rotate(-7 20 20)">
          <path fill="url(#etch)" d="M7 4H25L33 12V36H7Z"/>
          <path d="M7 4H25L33 12V36H7Z M25 4V12H33"/>
          <path class="foil" d="M11 13C19 5 9 15 15 12S16 14 21 11 M11 20Q17 14 15 19T20 18Q22 21 28 18 M11 25Q14 21 15 24T20 23Q22 26 28 23 M17 31C27 24 19 32 24 30L28 29"/>
        </g>""",
    "todo": """
        <g transform="rotate(8 20 20)">
          <rect x="7" y="6" width="26" height="30" rx="3" fill="url(#etch)"/>
          <rect class="paper" x="14" y="3" width="12" height="6" rx="2"/>
          <path d="M22 16H29 M22 23H29 M22 30H27"/>
          <path class="foil" d="M11 15L13 17L17 13 M11 22L13 24L17 20 M11 29L13 31L17 27"/>
        </g>""",
    "notify": """
        <g transform="rotate(16 20 20)">
          <path fill="url(#etch)" d="M6 28Q10 24 10 17C10 3 30 3 30 17Q30 24 34 28Q20 32 6 28Z"/>
          <path d="M17 32Q20 39 23 32 M18 7Q20 1 22 7"/>
          <path class="foil" d="M14 17Q14 13 18 12 M9 25Q20 28 31 25 M4 16Q4 10 8 7 M32 7Q36 10 36 16"/>
        </g>""",
    "monitor": """
        <path d="M5 7V34H36 M9 18L18 12L25 14L34 5"/>
        <path class="foil" d="M9 34V25H13V34 M16 34V20H20V34 M23 34V22H27V34 M30 34V15H34V34" fill="url(#etch)"/>
        <path d="M28 5H34V11"/>""",
    "models": """
        <g transform="rotate(-7 20 20)">
          <path d="M8 9H32 M8 20H32 M8 31H32"/>
          <g class="paper">
            <circle cx="15" cy="9" r="5"/><circle cx="26" cy="20" r="5"/><circle cx="17" cy="31" r="5"/>
          </g>
          <path class="foil" d="M12 9A3 3 0 0 0 18 9 M23 20A3 3 0 0 0 29 20 M14 31A3 3 0 0 0 20 31"/>
        </g>""",
    "case": """
        <g transform="rotate(7 20 20)">
          <rect x="4" y="11" width="32" height="23" rx="3" fill="url(#etch)"/>
          <path d="M13 11V8Q13 5 16 5H24Q27 5 27 8V11 M4 18H36"/>
          <circle cx="20" cy="22" r="8" class="paper"/>
          <g class="foil"><circle cx="20" cy="20.5" r="2.4"/><path d="M20 23V26"/></g>
        </g>""",
}

# One in-place disclosure per provider or family of clients.
GROUPS = (
    ("Anthropic", ("Claude Code", "Claude Desktop")),
    ("OpenAI", ("Codex CLI", "Codex App")),
    ("Google", ("Gemini CLI", "Antigravity")),
    ("GitHub", ("Copilot CLI", "VS Code")),
    ("Cognition", ("Devin CLI", "Windsurf")),
    ("Editors", ("Cursor", "Cline", "Kiro", "Zed")),
    ("Coding agents", ("Kimi Code", "Muse Code", "OpenCode", "Qwen Code")),
    ("Terminal", ("Factory Droid", "Grok Build CLI", "Hermes Agent", "Pi")),
    ("Custom", ("Other MCP clients",)),
)
CLIENT_GUIDE = "docs/customization/mcp-clients.md"
ICONS = REPO / "Resources/UsefulLinkIcons"
COMMANDS = {
    "Claude Code": f"claude mcp add --scope user whytap -- {HELPER} mcp",
    "Codex CLI": f"codex mcp add whytap -- {HELPER} mcp",
}
# The full examples live in the client guide. Supply just the destination
# and any caveat needed to paste each individual block in the right place.
HINTS = {
    "Claude Desktop": ("Settings → Developer → Edit Config · Restart Claude after saving",),
    "Codex App": ("<code>$HOME/.codex/config.toml</code> · Skip if you used the CLI",),
    "Gemini CLI": ("Use a trusted folder.",),
    "Devin CLI": ("User scope",),
    "Windsurf": ("Cascade → MCP → Open MCP config file",),
    "Cursor": ("<code>$HOME/.cursor/mcp.json</code>",),
    "Cline": ("Confirm the prefilled fields.", "Extension → MCP Servers → Configure → Configure MCP Servers"),
    "Kiro": ("<code>$HOME/.kiro/settings/mcp.json</code>",),
    "Zed": ("Command palette → <code>zed: open settings file</code>",),
    "Kimi Code": ("<code>$HOME/.kimi-code/mcp.json</code> or <code>$KIMI_CODE_HOME/mcp.json</code>",),
    "Muse Code": ("<code>$HOME/.config/muse/settings.json</code> or <code>$XDG_CONFIG_HOME/muse/settings.json</code>",),
    "OpenCode": ("", "<code>$HOME/.config/opencode/opencode.json</code> or <code>opencode.jsonc</code>"),
    "Antigravity": ("Shared with the app and IDE.", "Without <code>agy</code> · <code>$HOME/.gemini/config/mcp_config.json</code>"),
    "Grok Build CLI": ("Skip if Whytap is already listed.",),
    "Hermes Agent": ("Choose which tools to enable.",),
    "Pi": ("Run <code>/reload</code> in open sessions.",),
    "Other MCP clients": ("Name <code>whytap</code> · Full command",),
}


THEMES = {
    "dark": dict(bg="#161720", border="#2b2d3e", ink="#f0f4f8", sub="#b5bfcd", accent="#bba8f6"),
    "light": dict(bg="#faf9fc", border="#e0dfe8", ink="#1f2328", sub="#535e6d", accent="#7153a9"),
}
FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Arial, sans-serif"
# The GitHub sidebar narrows the README again at 768px.
COMPACT = ("(max-width: 639px)", "(min-width: 768px) and (max-width: 903px)")
GRID = {
    "wide": dict(cols=3, gap=10, w=228, h=138, pad=16, icon=41, title=17, body=15, note=13),
    "phone": dict(cols=2, gap=7, w=158, h=126, pad=11, icon=33, title=14, body=12.8, note=11.5),
}


def grid(theme, layout):
    c, g = THEMES[theme], GRID[layout]
    cols, gap, w, h = g["cols"], g["gap"], g["w"], g["h"]
    rows = math.ceil(len(CARDS) / cols)
    width, height = cols * (w + gap) - gap, rows * (h + gap) - gap
    p, size = g["pad"], g["icon"]
    out = [f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">
  <style>
    svg {{ font-family:{FONT}; fill:{c['ink']}; letter-spacing:-.15px }}
    .paper {{ fill:{c['bg']} }}
    .mark {{ fill:none; stroke:{c['ink']}; stroke-width:1.5; stroke-linecap:round; stroke-linejoin:round }}
    .foil {{ stroke:{c['accent']} }}
  </style>
  <defs>
    <pattern id="etch" width="3" height="3" patternUnits="userSpaceOnUse" patternTransform="rotate(29)">
      <path class="foil" stroke-width=".8" opacity=".47" d="M.5 0V3"/>
    </pattern>
  </defs>"""]
    for i, (slug, title, lines, result) in enumerate(CARDS):
        x, y = i % cols * (w + gap), i // cols * (h + gap)
        scale = g["note"] / 14
        result_x = p + (37 if slug == "monitor" else 23) * scale
        result_y = h - p - 1
        out.append(f"""  <g transform="translate({x} {y})">
    <rect x=".5" y=".5" width="{w - 1}" height="{h - 1}" rx="12" class="paper" stroke="{c['border']}"/>
    <g class="mark" transform="translate({w - size - p + 3} {p - 2}) scale({size / 40:g})">{MARKS[slug]}
    </g>
    <text x="{p}" y="{p + g['title']}" font-weight="600" font-size="{g['title']}">{html.escape(title)}</text>
    <text font-size="{g['body']}" fill="{c['sub']}">
      <tspan x="{p}" y="{h - 72}">“{html.escape(lines[0])}</tspan>
      <tspan x="{p}" y="{h - 68 + g['body']}">{html.escape(lines[1])}”</tspan>
    </text>
    <path d="M{p} {result_y-21}H{w-p}" stroke="{c['border']}"/>
    <path class="mark foil" d="{RESULTS[slug]}" transform="translate({p} {result_y-13*scale:.2f}) scale({scale:.3f})"/>
    <text x="{result_x:.2f}" y="{result_y}" font-size="{g['note']}" font-weight="500" fill="{c['accent']}">{html.escape(result)}</text>
  </g>""")
    return "\n".join(out) + "\n</svg>\n"


def client_blocks():
    """Use the guide's tested commands verbatim, including both OpenCode versions."""
    source = (REPO / CLIENT_GUIDE).read_text()
    sections = re.split(r"^## (.+)$", source, flags=re.M)[1:]
    blocks = {name: re.findall(r"^```\w+\n.*?^```$", body, re.M | re.S)
              for name, body in zip(sections[::2], sections[1::2])}
    blocks.update({name: [f"```bash\n{command}\n```"] for name, command in COMMANDS.items()})
    # A client with two installation methods needs a separate Copy for each.
    for name in ("Antigravity", "Cline"):
        blocks[name].extend(blocks["Claude Desktop"])
    expected = [name for _, names in GROUPS for name in names]
    if sorted(blocks) != sorted(expected):
        raise ValueError(f"Client list and {CLIENT_GUIDE} disagree")
    return blocks


def provider_mark(provider):
    logos = {"Anthropic": "claude-code", "OpenAI": "codex", "Google": "google", "GitHub": "github"}
    if provider in logos:
        mark = (ICONS / f"{logos[provider]}.svg").read_text()
        mark = re.sub(r"<title>.*?</title>", "", mark, flags=re.S)
        color = "#da7049" if provider == "Anthropic" else "var(--title)"
        mark = re.sub(r"#(?:111111|000000)", color, mark)
        return mark.replace("<svg ", f'<svg x="-10" y="-10" width="20" height="20" style="fill:{color}" ', 1)
    symbols = {
        "Cognition": "M-1-6H-4A6 6 0 0 0-4 6H-1M1-6H4A6 6 0 0 1 4 6H1M-4 0H4",
        "Editors": "M-8-3H8M-3-3V7M0 0H5M0 3H3",
        "Coding agents": "M-4-4L-8 0L-4 4M4-4L8 0L4 4M2-7L-2 7",
        "Terminal": "M-5-3L-2 0L-5 3M0 3H4",
        "Custom": "M-3-3V-8M3-3V-8M-6-3H6V-1A6 6 0 0 1-6-1ZM0 5V9",
    }
    frame = ('<rect class="wash" x="-9" y="-7.5" width="18" height="15" rx="3"/>'
             if provider in ("Editors", "Terminal") else "")
    return f'<g class="ink violet">{frame}<path d="{symbols[provider]}" stroke-width="1.55"/></g>'


def provider_bar(provider, names, phone):
    width = 288 if phone else 678
    height = 64 if phone and len(names) == 4 else 42
    mid = height // 2
    out = [f'<rect class="paper" x=".5" y=".5" width="{width-1}" height="{height-1}" '
           'rx="10" stroke="var(--line)"/>',
           f'<g transform="translate({20 if phone else 24} {mid})">{provider_mark(provider)}</g>']
    if not phone:
        out.append(label(43, mid+5, provider, 14.5, "title"))
        out.append(f'<path d="M166 10V{height-10}" stroke="var(--line)"/>')
    left = 36 if phone else 180
    cols = min(2, len(names)) if phone else len(names)
    step = (width - left - 8) / cols
    for i, name in enumerate(names):
        y = mid + (4.5 if phone else 5)
        if phone and len(names) == 4:
            y += -12 if i < 2 else 12
        out.append(label(left + (i % cols)*step, y, name, 13.4 if phone else 14,
                         "title" if phone else "note"))
    return panel_svg(width, height, "\n".join(out))


def provider_header(provider, names):
    key = "setup-mcp-" + provider.lower().replace(" ", "-")
    for layout in ("wide", "phone"):
        emit(f"{key}-{layout}", provider_bar(provider, names, layout == "phone"))
    return picture_summary(key, " · ".join((provider, *names)))


def install_note():
    title = "Keep Whytap open."
    lines = ("Pick your client and copy the snippet.", "Or send it with your client’s name",
             "to an agent with access to your Mac.")
    for layout in ("phone", "wide"):
        phone = layout == "phone"
        width, height = (320, 110) if phone else (700, 92)
        x = 43 if phone else 66
        copy = lines if phone else (lines[0], " ".join(lines[1:]))
        mark = f"""<g class="ink" transform="translate({20 if phone else 32} 24) scale({.8 if phone else 1})">
  <rect x="-16" y="-10" width="25" height="30" rx="3" transform="rotate(-10)" class="wash"/>
  <rect x="-9" y="-15" width="25" height="30" rx="3" class="paper"/>
  <path d="M-3-6H10M-3-1H7M-3 4H5" class="violet"/>
  <path d="M13 0Q13 8 21 8Q13 8 13 16Q13 8 5 8Q13 8 13 0Z" class="wash violet"/>
</g>"""
        words = [label(x, 24, title, 17 if phone else 19, "title")]
        words.extend(label(x, 48+i*20, line, 14 if phone else 15) for i, line in enumerate(copy))
        emit(f"setup-mcp-note-{layout}", panel_svg(width, height, mark + "\n".join(words)))
    return ink_picture("setup-mcp-note-wide", " ".join((title, *lines)), "100%",
                       ((", ".join(COMPACT), "setup-mcp-note-phone", "100%"),))


def paste_labels():
    # Fixed-size ink labels let the native client names and selectable paths
    # wrap independently, without a separate image for each client and width.
    marks = {
        "Terminal": '<rect x="1" y="5" width="22" height="17" rx="3" class="wash"/>'
                    '<path d="M6 10L10 13.5 6 17M13 17H18" class="violet" stroke-width="1.6"/>',
        "Settings": '<path class="wash" d="M4 3H15L21 9V24H4Z"/>'
                    '<path d="M15 3V9H21M8 13H17M8 17H14" class="violet"/>',
        "Local stdio": '<path class="wash" d="M5 9H19V12A7 7 0 0 1 5 12Z"/>'
                       '<path d="M9 4V9M15 4V9M12 19V24M8 12H16" class="violet"/>',
    }
    tags = {}
    for title, mark in marks.items():
        slug = "setup-mcp-in-" + title.lower().replace(" ", "-")
        emit(slug, panel_svg(114, 28, f"""<g class="ink">{mark}</g>
<text x="31" y="19" font-size="15" fill="var(--accent)"
      style="font-family:Georgia,'Times New Roman',serif;font-style:italic">{title}</text>
<path d="M111 5V23" stroke="var(--line)"/>"""))
        tags[title] = ink_picture(slug, title, 114)
    return tags


def client_directory(*, plain=False):
    blocks = client_blocks()
    tags = {} if plain else paste_labels()
    rows = []
    for provider, names in GROUPS:
        content = []
        for name in names:
            hints = HINTS.get(name, ("",))
            if len(hints) != len(blocks[name]):
                raise ValueError(f"Missing paste destination for {name}")
            for hint, block in zip(hints, blocks[name]):
                settings = block.startswith(("```json", "```toml"))
                target = "Settings" if settings else "Local stdio" if name == "Other MCP clients" else "Terminal"
                title = name
                if name == "OpenCode":
                    title += " v1" if settings else " v2"
                if plain:
                    heading = f"**{title}** · {target}"
                    if settings:
                        heading += " · Merge with existing settings"
                    if hint:
                        heading += "\n\n" + hint.replace("<code>", "`").replace("</code>", "`")
                    content += [heading, block]
                    continue
                heading = f'{tags[target]} &nbsp;<b>{html.escape(title)}</b>'
                if settings:
                    heading += " &ensp;<em>Merge&nbsp;with&nbsp;existing&nbsp;settings</em>"
                if hint:
                    heading += f"<br>{hint}" if settings else f"<br><em>{hint}</em>"
                content += [f"<p>{heading}</p>", block]
        # Independent rows avoid shifting a later header when a previous
        # snippet closes. Each code fence gets GitHub's own copy action.
        if plain:
            rows.append("\n\n".join([f"##### {provider}", *content]))
            continue
        header = provider_header(provider, names)
        rows.append("\n\n".join([f"<details>\n{header}", *content, "</details>"]))
    return "\n\n".join(rows)



def section():
    for lay in GRID:
        for t in THEMES:
            emit(f"plugin-grid-{lay}-{t}", grid(t, lay), OUT)
    alt = html.escape("Example requests and results. " + " ".join(
        f"{title} — “{' '.join(lines)}” → {result}." for _, title, lines, result in CARDS))
    src = lambda lay, t: f"{A}/plugin-grid-{lay}-{t}.svg"
    compact = ", ".join(COMPACT)
    compact_dark = ", ".join(f"{query} and (prefers-color-scheme: dark)" for query in COMPACT)
    cards = ("<picture>"
             f'<source media="{compact_dark}" srcset="{src("phone", "dark")}">'
             f'<source media="{compact}" srcset="{src("phone", "light")}">'
             f'<source media="(prefers-color-scheme: dark)" srcset="{src("wide", "dark")}">'
             f'<source media="(prefers-color-scheme: light)" srcset="{src("wide", "light")}">'
             f'<img alt="{alt}" src="{src("wide", "dark")}" width="100%"></picture>')
    return "\n".join([
        HEADING,
        "",
        '<details>',
        disclosure("agent-control", "Control Whytap with your AI agent", "Local MCP · stdio",
                   phone_labels=("Control Whytap", "with your AI agent via MCP")),
        "",
        f'<p align="center">{cards}</p>',
        "",
        "## Installation",
        "",
        install_note(),
        "",
        client_directory(),
        "",
        "</details>",
    ]).rstrip("\n") + "\n"


def updated(readme):
    new = section()
    if HEADING in readme:
        start = readme.index(HEADING)
    else:  # right after the Features section
        features = readme.index("## Features")
        nxt = re.search(r"^## ", readme[features + 3:], re.M)
        start = features + 3 + nxt.start() if nxt else len(readme)
        if not nxt:
            return readme.rstrip("\n") + "\n\n" + new
        return readme[:start] + new + "\n" + readme[start:]
    # Installation is a subsection inside Plugins, even with nested disclosures.
    offset = start + len(HEADING)
    nxt = re.search(r"^## (?!Installation$)", readme[offset:], re.M)
    end = offset + nxt.start() if nxt else len(readme)
    return readme[:start] + new + ("\n" + readme[end:] if nxt else "")


if __name__ == "__main__":
    current = README.read_text()
    result = updated(current)
    if "--check" in sys.argv:
        if result != current:
            sys.exit("README.md Plugins section is out of date: run scripts/readme-plugin-cards.py")
        print("README.md Plugins section is current")
    else:
        from readme_text import with_text_readme
        README.write_text(with_text_readme(result))
        print("ok")
