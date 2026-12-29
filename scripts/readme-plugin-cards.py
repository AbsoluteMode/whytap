#!/usr/bin/env python3
"""Write the README "Plugins" section with example requests and installation.

Six cards in one image as wide as the README column, three columns on wide
screens and two on phones (docs/assets/readme/plugin-grid-*.svg, dark and
light), show one request per thing a coding agent can do with Whytap: the
bundled plugin's meetings, To Do, models and Case key names, and the
agent-installed Notify sources and Dash dashboards
(docs/customization/notifications.md, dashboards.md). Claude Code and Codex
appear as logos; each has its own code block that adds Whytap's one MCP
server (application tools and Case key names), so each copies on its own. Details and limits
stay in docs/customization/app-control.md. Other clients link to their
setup instructions in docs/customization/mcp-clients.md.

Usage: python3 scripts/readme-plugin-cards.py [--check]
"""
# WHY: .project-docs/decisions/2026-10-21-app-control-plugin.md
import html, math, pathlib, re, sys
from readme_panels import ART, disclosure, emit, label, svg as panel_svg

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

# Logo asset, name, label width, theme colours, one copyable MCP command.
HARNESSES = [
    ("claude-code", "Claude Code", 96.9, {"dark": "#d97757", "light": "#d97757"},
     f"claude mcp add --scope user whytap -- {HELPER} mcp"),
    ("codex", "Codex", 48.3, {"dark": None, "light": None},
     f"codex mcp add whytap -- {HELPER} mcp"),
]
CLIENT_GUIDE = "docs/customization/mcp-clients.md"
CLIENTS = (
    "Antigravity", "Claude Desktop", "Cline", "Codex App",
    "Copilot CLI", "Cursor", "Devin CLI", "Factory Droid",
    "Gemini CLI", "Grok Build CLI", "Hermes Agent", "Kimi Code",
    "Kiro", "Muse Code", "OpenCode", "Pi",
    "Qwen Code", "VS Code", "Windsurf", "Zed",
)
ICONS = REPO / "Resources/UsefulLinkIcons"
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


def lockup(asset, name, tw, colors, theme):
    """Brand lockup next to the corresponding command, at native text size."""
    c = THEMES[theme]
    w = math.ceil(29 + tw)
    color = colors[theme] or c["ink"]
    svg = (ICONS / f"{asset}.svg").read_text()
    svg = re.sub(r"<title>.*?</title>", "", svg, flags=re.S)
    svg = re.sub(r"#(?:111111|000000)", color, svg)
    if 'fill="' not in svg.split(">", 1)[0]:
        svg = svg.replace("<svg ", f'<svg fill="{color}" ', 1)
    svg = svg.replace("<svg ", '<svg x="0" y="2" width="21" height="21" ', 1)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="25" viewBox="0 0 {w} 25">
  {svg}
  <text x="29" y="18" textLength="{tw}" lengthAdjust="spacingAndGlyphs" font-family="{FONT}" font-size="16" font-weight="600" fill="{c['ink']}">{html.escape(name)}</text>
</svg>
'''


def themed(path, alt, width, extra=""):
    return ("<picture>"
            f'<source media="(prefers-color-scheme: dark)" srcset="{path("dark")}">'
            f'<source media="(prefers-color-scheme: light)" srcset="{path("light")}">'
            f'<img alt="{alt}" src="{path("dark")}" width="{width}"{extra}></picture>')


def client_directory():
    links = []
    compact = ", ".join(COMPACT)
    for name in CLIENTS:
        slug = name.lower().replace(" ", "-")
        asset = f"client-{slug}"
        emit(asset, panel_svg(160, 40, f"""
<rect class="paper" x=".5" y=".5" width="159" height="39" rx="10" stroke="var(--line)"/>
{label(12, 25, name, 14, "title")}
<path class="ink violet" d="M138 24L146 16M138 16H146V24"/>"""))
        path = f"{ART}/{asset}.svg"
        links.append(f'<a href="{CLIENT_GUIDE}#{slug}"><picture>'
                     f'<source media="{compact}" srcset="{path}" width="48.8%">'
                     f'<img src="{path}" width="24.2%" alt="{html.escape(name)}"></picture></a>')
    return "\n".join(['<p align="center">', *links, '</p>', '',
                      f'<p align="center"><a href="{CLIENT_GUIDE}#other-mcp-clients">Other MCP clients</a></p>'])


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
    install = []
    for asset, name, width, colors, command in HARNESSES:
        for t in THEMES:
            svg = lockup(asset, name, width, colors, t)
            emit(f"plugin-harness-{asset}-{t}", svg, OUT)
        w = re.search(r'width="(\d+)"', svg).group(1)
        logo = themed(lambda t: f"{A}/plugin-harness-{asset}-{t}.svg", name, w, ' align="absmiddle"')
        install += [f"<p>{logo}</p>", "", "```bash", command, "```", ""]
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
        *install,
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
    # Skip headings inside the disclosure, including Installation.
    offset = start + len(HEADING)
    details = re.match(r"\s*<details>.*?</details>", readme[offset:], re.S)
    if details:
        offset += details.end()
    nxt = re.search(r"^## ", readme[offset:], re.M)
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
        README.write_text(result)
        print("ok")
