#!/usr/bin/env python3
"""Build the inline examples and linked tool cards in README.md."""
# WHY: .project-docs/decisions/2026-11-20-readme-tool-accordion.md#edge-release
import argparse
import html
from pathlib import Path

from readme_figures import figure
from readme_panels import picture_summary

ROOT = Path(__file__).resolve().parents[1]
ASSETS = Path("docs/assets/readme/edge")
# GitHub's repository sidebar narrows the README again at 768 and 1012 px.
COMPACT = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"

# The scene previews are local stills. Only the picture inside an open
# disclosure links to the corresponding chapter on the Edge landing page.
STORIES = {
    "agent": ("Agent", "Fill out an expense report from a hotel receipt", "agent/form",
              "Agent fills in Harbor Inn, April 5–7, booking HI-4827 and $486 from the Gmail receipt for review."),
    "meetings": ("Meeting Notes", "See who agreed to do what and by when", "notes/save",
                 "Meeting Notes saves Alex’s task to send the timetable to riders by April 8 in To Do."),
    "drop": ("Drop", "Correct yourself mid-sentence", "drop/correction",
             "Say “Check slide twelve, actually slide fourteen.” Drop Smart writes “Check slide fourteen.”"),
    "translate": ("Translate", "Dictate in English and write in German", "outputLang/german",
                  "Ask for the final deck in English. Drop Smart writes the request in German in the email draft."),
    "notify": ("Notify", "Open a build preview straight from the alert", "notifs/preview",
               "A build notification in Edge opens the Pacific Rail preview after 212 tests pass."),
}

# Plugins demonstrates giving an agent access to one project in Case.
TOOLS = [
    ("edit", "Edit", ("Revise by voice",), "https://whytap.ai/#edit"),
    ("type-helper", "Type Helper", ("Fix typos and", "layouts"), "https://whytap.ai/#layoutSwitch"),
    ("calendar", "Calendar", ("See today’s events",), "https://whytap.ai/#calendar"),
    ("notes", "To Do", ("Save meeting", "tasks"), "https://whytap.ai/#tasks"),
    ("shot", "Shot", ("Mark up screenshots",), "https://whytap.ai/#screenshot/mark"),
    ("subtitles", "Subtitles", ("Translate Mac audio",), "https://whytap.ai/#subtitles"),
    ("history", "History", ("Reuse text and", "replies"), "https://whytap.ai/#history"),
    ("case", "Case", ("Protect API keys",), "https://whytap.ai/#caseVault/protect"),
    ("dash", "Dash", ("Track live metrics",), "https://whytap.ai/#monitor"),
    ("plugins", "Plugins", ("For your agents",), "https://whytap.ai/#caseVault/project"),
]

# Hand-drawn marks share a 36-unit square and two ink colors.
ICONS = {
    "edit": (
        '<path d="M4 32 C7 25 16 16 24 11 M9.5 23 C10 10 22 5 32 4 C31 9 30 12 27 15 L21 17 L25 17.7 C21 22 16 24 9.5 23 Z"/>'
        '<path class="accent" stroke-width="1.7" d="M10 28 Q16 25 20 28 T32 28"/>'
    ),
    "translate": (
        '<path class="accent" stroke-width="1.8" d="M3 9 H21 M12 5 V9 M17 9 Q15.5 19 4 24 M7 13 Q9 18 15 20"/>'
        '<path stroke-linejoin="miter" stroke-width="1.6" d="M15 30 L23.5 12 H24 L31 30 M18 24 H28 M12.5 30 H18 M27 30 H33"/>'
        '<path d="M23 14 L29.4 29.8"/>'
    ),
    "type-helper": (
        '<path stroke-linejoin="miter" d="M4 12 L4.5 7 H22 L22.5 12 M12 7 V28 M14.4 7V28 M8.5 28 H18.5"/>'
        '<path class="accent" stroke-width="1.65" d="M25 5 Q28 5 28 8 V28 Q28 31 25 31 M31 5 Q28 5 28 8 M31 31 Q28 31 28 28 M25 18H31"/>'
    ),
    "calendar": (
        '<path d="M7 7 H29 Q32 7 32 10 V27 Q32 30 29 30 H7 Q4 30 4 27 V10 Q4 7 7 7 Z M4 13 H32 M11 4 V10 M25 4 V10"/>'
        '<path class="accent" stroke-width="1.95" d="M14 19 V17 H22 L17.5 26"/>'
    ),
    "notes": (
        '<path d="M31 17 A13 13 0 1 1 23 6 M6.7 24.2 Q11 32 20 31"/>'
        '<path class="accent" stroke-width="2.1" d="M11.5 16.5 L17.5 23 L31 8"/>'
    ),
    "notify": (
        '<g transform="translate(18 18) rotate(13.18)">'
        '<path d="M-12 7 Q-9 4 -9 -2 C-9 -15 9 -15 9 -2 Q9 4 12 7 Q0 9 -12 7Z M-3 11 Q0 16 3 11 M0 -12V-14"/>'
        '<path class="accent" stroke-width="1.4" d="M-6 -3 Q-6 -7 -2 -8 M11 -10 Q14 -7 14 -3 M-14 -3 Q-14 -7 -11 -10"/></g>'
    ),
    "shot": (
        '<path d="M4 12 V5 H11 M25 5 H32 V12 M4 24 V31 H11 M25 31 H32 V24"/>'
        '<g class="accent" transform="translate(18 18)" stroke-width="1.4"><circle r="9"/>'
        + ''.join(f'<path transform="rotate({angle})" d="M-9 0 L-1 -4.62"/>' for angle in range(0, 360, 60))
        + '</g>'
    ),
    "subtitles": (
        '<path d="M8 6H28 Q32 6 32 10 V23 Q32 27 28 27 H17 L10 32 V27 H8 Q4 27 4 23 V10 Q4 6 8 6Z"/>'
        '<path class="accent" stroke-width="1.85" d="M9 15 H15 M19 15H26 M9 20H21 M25 20H26"/>'
    ),
    "history": (
        '<path d="M5 6 V13 H12 M5 13 A13 13 0 1 1 9 27 M5 18h.1 M6.6 23h.1"/>'
        '<path class="accent" stroke-width="1.8" d="M18 10 V18 L24 22"/>'
    ),
    "case": (
        '<rect x="5" y="10" width="26" height="20" rx="3"/><path d="M12 10V7 Q12 5 14 5 H22 Q24 5 24 7 V10"/>'
        '<g class="accent"><circle cx="18" cy="18.5" r="3"/><path stroke-width="2" d="M18 21.5 V25"/></g>'
    ),
    "dash": (
        '<path stroke-width="1.95" d="M5 29 H32 M8 25 V20 M14.7 25 V15 M21.3 25V17 M28 25V10"/>'
        '<path class="accent" stroke-width="1.65" d="M5 14 L14 9 L21 11 L30 4"/>'
    ),
    "plugins": (
        '<g transform="translate(18 18) rotate(41.25)"><path d="M-5 -7 V-14 M5 -7 V-14 M-9 -7 H9 V-3 Q9 6 0 6 Q-9 6 -9 -3 Z M0 6 V15"/>'
        '<path class="accent" stroke-width="1.4" d="M-6 -3 H6 M-5 0 H5"/></g>'
    ),
}


STYLE = """<style>
  svg { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif }
  .panel { fill:#faf9fc; stroke:#e0dfe8 }
  .name { fill:#1f2328; font-weight:600; letter-spacing:-.3px }
  .desc { fill:#535e6d; letter-spacing:-.1px }
  .arrow { stroke:#707987 }
  .mark { stroke:#38304f }
  .accent { stroke:#8168b9 }
  .beta { fill:#eee8fb }
  .badge { fill:#6543ce }
  @media (prefers-color-scheme:dark) {
    .panel { fill:#161720; stroke:#2b2d3e }
    .name { fill:#f0f4f8 }
    .desc { fill:#afb9c8 }
    .arrow { stroke:#8994a4 }
    .mark { stroke:#e7e2fa }
    .accent { stroke:#aea5dc }
    .beta { fill:#2d2941 }
    .badge { fill:#c6b4fb }
  }
</style>"""


def card(slug, title, lines, compact):
    if compact:
        w, h = 153, 116
        x, y, size, body = 14, 65, 14, 12.2
        arrow = 130, 24
        origin = 13, 11
    else:
        w, h = 312, 70
        x, y, size, body = 64, 31, 16, 13.5
        arrow = 287, 26
        origin = 15, 17
        lines = [" ".join(lines)]
    drawing = (f'<g transform="translate({origin[0]} {origin[1]})" class="mark" fill="none" '
               f'stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">{ICONS[slug]}</g>')
    badge = ""
    if slug == "type-helper":
        left = x + (84 if compact else 90)
        badge = (f'<g transform="translate({left} {y-11})"><rect class="beta" width="28" height="14" rx="4"/>'
                 '<text class="badge" font-size="9" font-weight="600" text-anchor="middle" x="14" y="10.5">beta</text></g>')
    baseline = y + 20
    subtitle = "".join(f'<tspan x="{x}" y="{baseline + i * 17}">{html.escape(line)}</tspan>'
                       for i, line in enumerate(lines))
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
{STYLE}
  <rect class="panel" x="2.5" y="2.5" width="{w-5}" height="{h-5}" rx="12"/>
  {drawing}
  <text class="name" font-size="{size}" x="{x}" y="{y}">{html.escape(title)}</text>{badge}
  <text class="desc" font-size="{body}">{subtitle}</text>
  <path transform="translate({arrow[0]} {arrow[1]})" class="arrow" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round" fill="none" d="M-4 4L4 -4 M-3.5 -4H4V3.5"/>
</svg>
'''


def story_label(slug, title, description, phone):
    w, h = (318, 58) if phone else (678, 48)
    if slug in ICONS:
        mark = (f'<g transform="translate(5 {h/2-14}) scale(.78)" class="mark" fill="none" '
                f'stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">{ICONS[slug]}</g>')
    else:
        mark = (f'<svg x="3" y="{h/2-16}" width="32" height="32" viewBox="64 0 128 128">'
                f'{figure(slug)}</svg>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
{STYLE}
  {mark}
  <text class="name" font-size="{15 if phone else 16}" x="45" y="{24 if phone else 30}">{html.escape(title)}</text>
  <text class="desc" font-size="{12 if phone else 14}" x="{45 if phone else 190}" y="{43 if phone else 29}">{html.escape(description)}</text>
  <path d="M1 {h-.5}H{w}" class="panel" fill="none"/>
</svg>
'''


def generate():
    sections = ["## Features"]
    for slug, (title, description, chapter, alt) in STORIES.items():
        name = f"story-{slug}"
        for layout in ("wide", "phone"):
            path = ASSETS / f"{name}-{layout}"
            if not (ROOT / path.with_suffix(".webp")).is_file():
                raise SystemExit(f"Missing feature still: {path}.webp")
            yield ROOT / path.with_suffix(".svg"), story_label(slug, title, description, layout == "phone")
        summary = picture_summary(name, f"{title} — {description}")
        opened = " open" if slug == "agent" else ""
        sections.append(
            f'<details{opened}>\n{summary}\n\n'
            f'<p align="center"><a href="https://whytap.ai/#{chapter}"><picture>'
            f'<source media="{COMPACT}" srcset="{ASSETS}/{name}-phone.webp">'
            f'<img src="{ASSETS}/{name}-wide.webp" width="100%" alt="{html.escape(alt)}">'
            '</picture></a></p>\n</details>'
        )

    links = []
    for slug, title, lines, target in TOOLS:
        path = ASSETS / slug
        for layout in ("wide", "small"):
            yield ROOT / f"{path}-{layout}.svg", card(slug, title, lines, layout == "small")
        name = title + (" (beta)" if slug == "type-helper" else "")
        alt = html.escape(f"{name} — {' '.join(lines)}")
        links.append(f'<a href="{target}"><picture>'
                     f'<source media="{COMPACT}" srcset="{path}-small.svg" width="48.8%">'
                     f'<img src="{path}-wide.svg" width="48.8%" alt="{alt}"></picture></a>')

    path = ROOT / "README.md"
    text = path.read_text()
    start = text.index("## Features\n")
    end = text.index("\n## ", start)
    sections.append('<p align="center">\n' + "\n".join(links) + "\n</p>")
    yield path, text[:start] + "\n\n".join(sections) + "\n" + text[end:]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Report stale files without rewriting them.")
    args = parser.parse_args()
    for file, content in generate():
        if args.check:
            if not file.exists() or file.read_text() != content:
                raise SystemExit(f"{file.relative_to(ROOT)} is stale. Run python3 scripts/readme-tool-cards.py.")
        else:
            file.write_text(content)
