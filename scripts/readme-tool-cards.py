#!/usr/bin/env python3
"""Build the Edge gallery in README.md from the demo pairs in docs/assets/readme/edge.

Run python3 scripts/readme-tool-cards.py package/icons after unpacking
lucide-static@0.460.0 (ISC, see docs/assets/readme/tool-icons.LICENSE.txt).
Each summary has a wide and compact layout. Its SVG follows the reader's theme.
"""
# WHY: .project-docs/decisions/2026-11-20-readme-tool-accordion.md
import html
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
ASSETS = Path("docs/assets/readme/edge")
# Clip, icon, accent, title, caption, example, accessible description of the clip.
FEATURED = [
    ("drop", "audio-lines", "violet", "Drop", "Hold Space to dictate. Release to paste.",
     "Fast · Smart", "Whytap types a spoken reply into Mail."),
    ("edit", "pencil-line", "blue", "Edit", "Hold Space again within 10 seconds to edit by voice.",
     "Tuesday → Friday", "A second dictation turns a sentence into a question and changes the meeting day."),
    ("agent", "sparkles", "pink", "Agent", "Tap Right Command to type. Hold it to talk.",
     "“Show my tasks”", "The Agent lists tasks and key names in two replies beside Edge."),
    ("meetings", "notebook-pen", "orange", "Meeting Notes", "Turn a call into a transcript, decisions and action items.",
     "⌥ M", "Whytap offers to take notes on a call and opens the summary afterwards."),
    ("type-helper", "keyboard", "mint", "Type Helper (beta)", "Fix keyboard layouts, typos and punctuation as you type.",
     "teh → the", "Type Helper corrects a keyboard layout and a typo. Backspace restores a name."),
    ("case", "key-round", "amber", "Case", "Store API keys and spot leaks in supported AI chats.",
     "••••••••••••", "Case Protect flags a saved key in a local Codex chat while the vault is unlocked."),
    ("dash", "chart-spline", "violet", "Dash", "Track live metrics on custom dashboards.",
     "124 ms", "A sample dashboard traces a spike in API latency to the slowest route."),
]
MORE = [
    ("shot", "scan-text", "blue", "Shot", "Capture, annotate and redact screenshots.",
     "Scroll capture", "The screenshot editor highlights details on a train ticket."),
    ("subtitles", "captions", "orange", "Subtitles", "Translate audio playing on your Mac in real time.",
     "EN → FR", "English narration appears alongside French subtitles."),
    ("history", "history", "mint", "History", "Reuse clipboard items, dictations and Agent replies.",
     "Return", "A saved address goes from clipboard history into Messages."),
    ("notes", "list-checks", "pink", "To Do", "Turn a follow-up from a meeting into a task.",
     "✓ Added", "A task from Meeting Notes appears in To Do."),
    ("calendar", "calendar-days", "blue", "Calendar", "See today’s events across your Mac calendars.",
     "10:30 AM", "One day includes events from Google, Outlook and iCloud."),
]
# Each pair uses the same hue for the icon, its background and the small example.
ACCENTS = {
    "violet": ("#6543ce", "#baa2ff"), "blue": ("#1e61b5", "#87bcff"),
    "pink": ("#a82b75", "#ef9adc"), "orange": ("#a63d1c", "#ff9d80"),
    "mint": ("#08715a", "#69dac3"), "amber": ("#8a560d", "#eec079"),
}
# Account for the native disclosure marker and GitHub's repository sidebar.
WIDTHS = [
    ("(max-width: 400px)", "small", "92%"),
    ("(max-width: 640px)", "small", "94%"),
    ("(max-width: 767px)", "wide", "96%"),
    ("(max-width: 930px)", "small", "95%"),
    ("(max-width: 1011px)", "wide", "95%"),
    ("(max-width: 1279px)", "wide", "96.5%"),
    ("(min-width: 1280px)", "wide", "97.5%"),
]


def card(icon, accent, title, caption, example, small):
    light, dark = ACCENTS[accent]
    width, height = (338, 80) if small else (830, 76)
    center = height // 2
    play = width - (23 if small else 39)
    x = 50 if small else 78
    # Compact cards use the same words, split at a word boundary when necessary.
    lines = [caption]
    if small and len(caption) > 32:
        sentence = caption.find(". ")
        split = sentence + 1 if sentence > 0 else min(
            (i for i, ch in enumerate(caption) if ch == " "), key=lambda i: abs(2*i - len(caption))
        )
        lines = [caption[:split], caption[split+1:]]
    y = center - 1 - len(lines) * (9 if small else 8)
    body = ''.join(f'<tspan x="{x}" dy="{18 if small else 22}">{html.escape(line)}</tspan>' for line in lines)
    label = "" if small else f'    <text x="734" y="44" font-size="16" font-weight="550" text-anchor="end" fill="currentColor">{html.escape(example)}</text>'
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}">
  <style>
    svg {{ color: {light} }} .panel {{ fill: #f7f8fb; stroke: #dfe2eb }} .title {{ fill: #161923 }} .caption {{ fill: #515967 }}
    @media (prefers-color-scheme: dark) {{
      svg {{ color: {dark} }} .panel {{ fill: #151922; stroke: #2c313e }} .title {{ fill: #f4f5fa }} .caption {{ fill: #b6bdcb }}
    }}
  </style>
  <rect class="panel" x=".5" y=".5" width="{width-1}" height="{height-1}" rx="15"/>
  <g transform="translate({12 if small else 17} {center}) scale({.69 if small else 1})">
    <rect y="-22" width="44" height="44" rx="14" fill="currentColor" fill-opacity=".12"/>
    <g transform="translate(10 -12)" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">{icon}</g>
  </g>
  <g font-family="-apple-system,BlinkMacSystemFont,Segoe UI,Arial,sans-serif">
    <text class="title" x="{x}" y="{y+2}" font-weight="650" font-size="{17 if small else 19}">{html.escape(title)}</text>
    <text class="caption" y="{y+3}" font-size="15">{body}</text>
{label}
  </g>
  <g transform="translate({play} {center}) scale({.81 if small else 1})" fill="currentColor">
    <circle r="16" fill-opacity=".11"/><path d="M-4 -5.7 Q-4 -7.6 -2.4 -6.7 L6.6 -1 Q8 0 6.6 1 L-2.4 6.7 Q-4 7.6 -4 5.7Z"/>
  </g>
</svg>
'''


def demo(row, icons):
    slug, symbol, accent, title, caption, example, description = row
    icon = (icons / f"{symbol}.svg").read_text().split("<svg", 1)[1].split(">", 1)[1].split("</svg>")[0].strip()
    base = ASSETS / slug
    for suffix in (".webp", "-still.webp"):
        if not (ROOT / f"{base}{suffix}").is_file():
            raise FileNotFoundError(f"{base}{suffix}")
    for size in ("wide", "small"):
        (ROOT / f"{base}-{size}.svg").write_text(card(icon, accent, title, caption, example, size == "small"))
    sources = "\n".join(f'<source media="{query}" srcset="{base}-{size}.svg" width="{width}">' for query, size, width in WIDTHS)
    alt = html.escape(f"{title} — {caption}")
    return f'''<details name="tool-demo">
<summary><picture>
{sources}
<img alt="{alt}" src="{base}-wide.svg" width="92%" align="absmiddle"></picture></summary>

<p></p>
<p align="center"><picture><source media="(prefers-reduced-motion: reduce)" srcset="{base}-still.webp"><img src="{base}.webp" loading="lazy" width="96%" alt="{html.escape(description)}"></picture></p>

</details>'''


def main(icons):
    readme = ROOT / "README.md"
    text = readme.read_text()
    start = text.index("## Tools\n")
    end = text.index("\n## ", start)
    sections = [
        "## Tools",
        "Hover over the light to open **Edge**. Search for a tool or drag it into place.",
        *(demo(row, icons) for row in FEATURED),
        "<details>\n<summary><b>5 more demos</b></summary>",
        *(demo(row, icons) for row in MORE),
        "</details>",
    ]
    readme.write_text(text[:start] + "\n\n".join(sections) + "\n" + text[end:])


if __name__ == "__main__":
    main(Path(sys.argv[1]))
