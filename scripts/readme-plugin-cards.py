#!/usr/bin/env python3
"""Write the README "Plugins" section: what to ask a coding agent, and the install line.

Six cards in one image as wide as the README column, three columns on wide
screens and two on phones (docs/assets/readme/plugin-grid-*.svg, dark and
light), show one request per thing a coding agent can do with Whytap: the
bundled plugin's meetings, To Do, models and Case key names, and the
agent-installed Notify sources and Dash dashboards
(docs/customization/notifications.md, dashboards.md). Claude Code and Codex
appear as logos; each has its own code block that adds Whytap's one MCP
server (application tools and Case key names), so each copies on its own. Details and limits
stay in docs/customization/app-control.md.

Usage: python3 scripts/readme-plugin-cards.py [--check]
"""
# WHY: .project-docs/decisions/2026-10-21-app-control-plugin.md
import html, math, pathlib, re, sys
from readme_panels import disclosure, emit

REPO = pathlib.Path(__file__).resolve().parent.parent
README = REPO / "README.md"
OUT = REPO / "docs/assets/readme"
A = "docs/assets/readme"
HEADING = "## Plugins"
HELPER = "/Applications/Whytap.app/Contents/Helpers/whytap"

# Two-line requests and their scope. Notify and Dash use local integrations.
CARDS = [
    ("meetings", "Meetings", ("Where did we", "discuss pricing?"), "One-time approval"),
    ("todo", "To Do", ("Turn my last call", "into tasks"), "Saved to To Do"),
    ("notify", "Notify", ("Tell me when", "CI fails"), "Local script"),
    ("monitor", "Dash", ("Build a dashboard", "for my server"), "Shown in Dash"),
    ("models", "Models", ("Switch Drop Smart", "to a faster model"), "Validated by Whytap"),
    ("case", "Case", ("Deploy with", "my API key"), "Key names only"),
]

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
ICONS = REPO / "Resources/UsefulLinkIcons"
THEMES = {
    "dark": dict(bg="#161720", border="#2b2d3e", ink="#f0f4f8", sub="#b5bfcd", accent="#bba8f6"),
    "light": dict(bg="#faf9fc", border="#e0dfe8", ink="#1f2328", sub="#535e6d", accent="#7153a9"),
}
FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Arial, sans-serif"
# The GitHub sidebar narrows the README again at 768px.
COMPACT = ("(max-width: 639px)", "(min-width: 768px) and (max-width: 903px)")
GRID = {
    "wide": dict(cols=3, gap=10, w=228, h=129, pad=16, icon=41, title=17, body=15, note=12.5),
    "phone": dict(cols=2, gap=7, w=153, h=122, pad=11, icon=33, title=14, body=12.8, note=11.5),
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
    for i, (slug, title, lines, tag) in enumerate(CARDS):
        x, y = i % cols * (w + gap), i // cols * (h + gap)
        out.append(f"""  <g transform="translate({x} {y})">
    <rect x=".5" y=".5" width="{w - 1}" height="{h - 1}" rx="12" class="paper" stroke="{c['border']}"/>
    <g class="mark" transform="translate({w - size - p + 3} {p - 2}) scale({size / 40:g})">{MARKS[slug]}
    </g>
    <text x="{p}" y="{p + g['title']}" font-weight="600" font-size="{g['title']}">{html.escape(title)}</text>
    <text font-size="{g['body']}" fill="{c['sub']}">
      <tspan x="{p}" y="{h - 65}">“{html.escape(lines[0])}</tspan>
      <tspan x="{p}" y="{h - 61 + g['body']}">{html.escape(lines[1])}”</tspan>
    </text>
    <text x="{p}" y="{h - p}" font-size="{g['note']}" font-weight="500" fill="{c['accent']}">{html.escape(tag)}</text>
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


def section():
    for lay in GRID:
        for t in THEMES:
            emit(f"plugin-grid-{lay}-{t}", grid(t, lay), OUT)
    alt = html.escape("; ".join(f"{title}: “{' '.join(lines)}” ({tag})" for _, title, lines, tag in CARDS))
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
        disclosure("plugins", "Connect your agent", "MCP setup"),
        "",
        f'<p align="center">{cards}</p>',
        "",
        *install,
        "[Connect Codex to saved keys](docs/customization/app-control.md#connect-codex-to-saved-keys) · "
        "[Allow specific keys per agent](docs/customization/app-control.md#case-projects-and-keys)",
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
    nxt = re.search(r"^## ", readme[start + len(HEADING):], re.M)
    end = start + len(HEADING) + nxt.start() if nxt else len(readme)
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
