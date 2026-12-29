#!/usr/bin/env python3
"""Draw the responsive first-launch guide and keep its accessible text in sync."""
import argparse
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ART = Path("docs/assets/readme/edge")
# GitHub adds a sidebar at 768px, leaving a narrower column for the README.
COMPACT = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"

INSTALL = (
    ("dmg", "https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg",
     "Download the DMG. Open it and drag Whytap to Applications."),
    ("brew", "docs/install.md#install-with-homebrew", "Homebrew installation command"),
)

STEPS = (
    ("Set up speech", ("Choose *API keys* for a provider", "or *On this Mac* to work offline", "on Apple Silicon.")),
    ("Allow access", ("Enable *Keyboard control* to", "insert text and *Microphone*", "to record your voice.")),
    ("Try Drop", ("Click a text field. Hold *Space*", "while you speak, then release", "to insert your words.")),
)

DEFS = """
<style>
  svg {font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif}
  .paper {fill:#faf9fc;stroke:#e0dfe8}
  .plate {fill:#faf9fc}
  .ink {stroke:#413660;stroke-width:1.15;stroke-linecap:round;stroke-linejoin:round;fill:none}
  .foil {stroke:#7254b5}
  .wash {fill:#eee9fa}
  .tint {fill:#7c62bf}
  .label {fill:#413660;font-weight:500}
  .title {fill:#1f2328;font-weight:600;letter-spacing:-.45px}
  .body {fill:#535e6d;letter-spacing:-.1px}
  .strong {fill:#302749;font-weight:600}
  .thread {stroke:#937fc1}
  @media (prefers-color-scheme:dark) {
    .paper {fill:#161720;stroke:#2b2d3e}
    .plate {fill:#161720}
    .ink {stroke:#e5dffa}
    .foil {stroke:#b7a2fb}
    .wash {fill:#2b2945}
    .tint {fill:#a890f2}
    .label {fill:#f0eaff}
    .title {fill:#f0f4f8}
    .body {fill:#b5bfcd}
    .strong {fill:#e4ddf9}
    .thread {stroke:#9886c7}
  }
</style>
<defs>
  <pattern id="dots" width="9" height="9" patternUnits="userSpaceOnUse">
    <circle cx="1" cy="1" r=".57" class="tint" opacity=".35"/>
  </pattern>
  <pattern id="hatch" width="2.4" height="3" patternUnits="userSpaceOnUse" patternTransform="rotate(29)">
    <path class="foil" stroke-width=".67" d="M.3 0V3"/>
  </pattern>
  <radialGradient id="fade"><stop stop-color="white"/><stop offset="1" stop-color="white" stop-opacity="0"/></radialGradient>
  <mask id="mist"><ellipse cx="0" cy="0" rx="119" ry="62" fill="url(#fade)"/></mask>
  <g id="sky" mask="url(#mist)">
    <ellipse cx="0" cy="0" rx="118" ry="61" class="tint" opacity=".13"/>
    <rect fill="url(#dots)" x="-119" y="-62" width="238" height="124"/>
  </g>
</defs>"""

# The laptop and the microphone echo the wire figures in first-launch setup.
def laptop():
    keys = "".join(f'<rect x="{x}" y="{y}" width="5.1" height="2" rx=".55"/>'
                   for y in (1, 4.5, 8) for x in range(2, 76, 7))
    return f"""
<g class="ink" transform="translate(0 -1) rotate(-7)">
  <path class="wash" d="M-28 -36H46Q50 -36 49 -31L42 20H-40L-33 -32Q-32 -36 -28 -36Z"/>
  <path class="plate" d="M-29 -36H43Q47 -36 46 -31L39 20H-42L-35 -31Q-34 -36 -29 -36Z"/>
  <g transform="matrix(1 0 -.145 1 -31 -32)">
    <rect class="wash" width="74" height="47" rx="1.7" stroke-width=".85"/>
    <rect width="74" height="47" rx="1.7" fill="url(#hatch)" opacity=".28"/>
    <circle cx="37" cy="22.5" r="12.8" class="foil" opacity=".28" stroke-width="5"/>
    <circle cx="37" cy="22.5" r="12.8" stroke-width="1.8"/>
    <path class="foil" d="M26 20A11.3 11.3 0 0 1 39 11.4M48 25A11.3 11.3 0 0 1 37 34" stroke-width=".8"/>
  </g>
  <path d="M-42 20H42L23 35Q21 37 18 37H-56Q-60 37 -59 33Z" class="wash"/>
  <path d="M-59 33H20Q22 33 24 31L42 20" stroke-width=".95"/>
  <g transform="matrix(1 0 -1.2 .72 -39 21)" class="foil" stroke-width=".7">{keys}</g>
  <path d="M-27 29H-8L-12 32H-31Z" class="foil" stroke-width=".7"/>
  <path d="M-21 34H-9" opacity=".65" stroke-width="1.2"/>
</g>"""


def microphone():
    mesh = "".join(f'<path d="M0 -42C{x} -42 {x} -30 {x} -24V-10"/>'
                   for x in range(-14, 15, 2))
    return f"""
<g class="ink" transform="translate(0 1)">
  <ellipse cx="0" cy="39" rx="19" ry="4.8" class="wash"/>
  <ellipse cx="0" cy="36" rx="19" ry="4.8" class="plate"/>
  <path class="wash" d="M-3 21V36Q0 38 3 36V21Z"/>
  <path class="foil" d="M1 25V35" stroke-width=".72"/>
  <path class="plate" d="M-24 -8V0A24 24 0 0 0 24 0V-8H20V0A20 20 0 0 1 -20 0V-8Z"/>
  <path class="foil" d="M-22 0A22 22 0 0 0 22 0" stroke-width=".6"/>
  <path d="M-25 -5H25" stroke-width="2"/>
  <g transform="rotate(-14 0 -5)">
    <rect x="-16" y="-42" width="32" height="57" rx="16" class="wash"/>
    <g class="foil" stroke-width=".64">{mesh}
      <path d="M-16 -15H16M-16 -19H16M-16 -23H16M-15 -27H15M-15 -31H15M-13 -35H13M-9 -39H9"/>
    </g>
    <path class="plate" d="M-16 -10H16V-1A16 16 0 0 1 -16 -1Z"/>
    <path d="M-16 -7H16M-16 -2H16" stroke-width=".82"/>
    <circle cx="0" cy="5.7" r="3.1" class="foil"/>
    <path d="M-13 0Q-13 6 -7 10M13 0Q13 6 7 10" stroke-width=".68"/>
  </g>
  <path d="M-26 -8V-2M26 -8V-2" stroke-width="2.3"/>
</g>"""


def spacebar():
    wave = "".join(f'<path d="M-86 0C-44 0 -43 {i} -25 {i}S-6 {-2*i} 11 {-2*i}S32 0 79 0"/>'
                   for i in range(-7, 11, 2))
    return f"""
<g class="ink">
  <g transform="translate(3 -22) rotate(-7) scale(.79 1)" class="foil" stroke-width=".85">{wave}</g>
  <g transform="translate(0 14) rotate(-8)">
    <path class="plate" d="M-50 -16H48Q52 -16 53 -12L58 10Q59 17 53 17H-55Q-60 17 -59 11L-55 -12Q-54 -16 -50 -16Z"/>
    <path fill="url(#hatch)" d="M-54 -10L-59 11Q-60 17 -55 17H53Q59 17 58 10L53 -12Z"/>
    <path class="wash" d="M-49 -17H48Q53 -17 53 -13L54 0Q54 5 49 5H-50Q-55 5 -55 0L-54 -12Q-54 -17 -49 -17Z"/>
    <path d="M-54 -1Q-54 3 -49 3H47Q52 3 53 0M-49 6L-54 16M49 6L53 16" stroke-width=".65"/>
    <text class="label" text-anchor="middle" x="0" y="-2.6" font-size="11.3" stroke="none">Space</text>
  </g>
</g>"""


def guide(compact):
    w, h = (315, 339) if compact else (690, 211)
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">',
             DEFS, f'<rect class="paper" x=".5" y=".5" width="{w-1}" height="{h-1}" rx="14"/>']
    if compact:
        parts.append('<path class="thread" d="M16 113H299M16 226H299" opacity=".26"/>')
    else:
        for x in (177, 396):
            parts.append(f'<g transform="translate({x} 59)" class="ink thread">'
                         '<path d="M0 0Q40 -22 85 0" stroke-dasharray="1 4"/>'
                         '<path d="M78 2L86 .5L82 -6"/></g>')
    for i, ((title, lines), draw) in enumerate(zip(STEPS, (laptop, microphone, spacebar))):
        cx, cy = (54, 57 + i * 113) if compact else (115 + i * 230, 61)
        x, y = (108, cy - 23) if compact else (cx, 135)
        align = "start" if compact else "middle"
        scale = .68 if compact else 1
        parts.append(f'<g transform="translate({cx} {cy}) scale({scale})"><use href="#sky"/>{draw()}</g>')
        parts.append(f'<g text-anchor="{align}"><text x="{x}" y="{y}" class="title" '
                     f'font-size="{16 if compact else 17.5}">{title}</text>')
        for j, line in enumerate(lines):
            t = "".join(f'<tspan class="strong">{escape(word)}</tspan>' if n % 2 else escape(word)
                        for n, word in enumerate(line.split("*")))
            parts.append(f'<text x="{x}" y="{y+23+j*17}" class="body" '
                         f'font-size="{12.7 if compact else 13.5}">{t}</text>')
        parts.append('</g>')
    return "\n".join(parts) + "\n</svg>\n"


def install_button(method, compact):
    """The DMG shows the drag gesture. Homebrew opens the copyable command."""
    dmg = method == "dmg"
    w, h = (160, 58) if compact else (340, 64)
    # Each link occupies half a line. Inset only the edges facing each other.
    gap = 4 if compact else 5
    label = ("DMG" if compact else "Download DMG") if dmg else "Homebrew"
    arrow = ("M0 -8V3M-5 -2L0 3L5 -2M-8 4V7Q-8 9 -6 9H6Q8 9 8 7V4"
             if dmg else "M-6 6L6 -6M-5 -6H6V5")
    if dmg:
        left = """
  <rect x="-42" y="-15" width="30" height="30" rx="7.5" class="ink"/>
  <circle cx="-27" r="9.2" stroke-width="4" opacity=".23"/>
  <circle cx="-27" r="9.2" stroke-width="1.8" class="bright"/>
  <path d="M-6 0H6" stroke-dasharray="1 3"/><path d="M3 -3L6 0L3 3"/>"""
        symbol = """
  <path class="ink" d="M-17 11V-11Q-17 -14 -14 -14H-6L-2 -10H13Q16 -10 16 -7V11Z"/>
  <path fill="url(#lines)" d="M-17 11L-14 -4Q-14 -6 -11 -6H16Q19 -6 18 -3L16 11Q16 13 13 13H-14Q-17 13 -17 11Z"/>
  <path class="bright" stroke-width="1.8" d="M-4 8L2 -2M0 -2L6 8M-6 5H7"/>"""
    else:
        left = """
  <rect x="-37" y="-16" width="44" height="33" rx="5" class="ink"/>
  <path d="M-37 -7H7M-32 -11.5H-31M-27 -11.5H-26M-22 -11.5H-21"/>
  <path class="bright" d="M-28 -1L-23 4L-28 9M-18 9H-11" stroke-width="1.7"/>"""
        symbol = """
  <path stroke-width="2" d="M8 -6H14Q18 -6 17 -2L16 5Q15 9 9 9"/>
  <path class="ink" d="M-13 -8H10L9 12Q9 15 6 15H-9Q-12 15 -12 12Z"/>
  <path fill="url(#lines)" d="M-12 -4H9V11H-12Z"/>
  <path class="bright" d="M-7 0V8M-2 -1V8M3 0V8"/>
  <path class="ink bright" d="M-14 -6Q-18 -12 -11 -13Q-9 -20 -2 -16Q4 -20 7 -14Q15 -14 11 -6Q8 -3 5 -6Q3 -8 0 -6Q-3 -4 -6 -6L-7 -3Q-10 1 -11 -4Z"/>"""
    art_x = (32 if dmg else 23) if compact else 62
    label_x = (63 if dmg else 46) if compact else 123
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{w+gap}" height="{h+4}" viewBox="{0 if dmg else -gap} 0 {w+gap} {h+4}">
<style>
  svg {{color:#7052ae}}
  .face {{fill:{"#f0ebff" if dmg else "#faf9fc"};stroke:{"#cfc2f2" if dmg else "#e0dfe8"}}}
  .ink {{fill:{"#ece5ff" if dmg else "#f0ecfa"}}}
  .bright {{stroke:#492988}}
  text {{fill:#28203e;font:600 {14 if compact else 17}px -apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif;letter-spacing:-.3px}}
  @media (prefers-color-scheme:dark) {{
    svg {{color:#b9a7f4}}
    .face {{fill:{"#26213f" if dmg else "#1b1a29"};stroke:{"#54457e" if dmg else "#39364e"}}}
    .ink {{fill:#292440}}
    .bright {{stroke:#f0eaff}}
    text {{fill:#f4f0ff}}
  }}
</style>
<defs><pattern id="lines" width="3" height="3" patternUnits="userSpaceOnUse" patternTransform="rotate(28)">
  <rect width="3" height="3" class="ink"/><path d="M1 0V3" stroke="currentColor" stroke-width=".65" opacity=".68"/>
</pattern></defs>
<rect x=".5" y=".5" width="{w-1}" height="{h-1}" rx="12" class="face"/>
<g fill="none" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" stroke-linecap="round">
  <g transform="translate({art_x} {h//2}) scale({.81 if compact else 1})">{"" if compact else left}
    <g transform="translate({0 if compact else 28} 0)">{symbol}
    </g>
  </g>
  <path transform="translate({w-(17 if compact else 27)} {h//2}) scale({.73 if compact else .9})" d="{arrow}" stroke-width="1.9"/>
</g>
<text x="{label_x}" y="{h//2+(5 if compact else 6)}">{label}</text>
</svg>
"""


def files():
    links = []
    for method, target, name in INSTALL:
        for layout in ("wide", "phone"):
            yield ART / f"install-{method}-{layout}.svg", install_button(method, layout == "phone")
        links.append(f'<a href="{target}"><picture>'
                     f'<source media="{COMPACT}" srcset="{ART}/install-{method}-phone.svg">'
                     f'<img src="{ART}/install-{method}-wide.svg" width="50%" alt="{name}"></picture></a>')
    for layout in ("wide", "phone"):
        yield ART / f"start-{layout}.svg", guide(layout == "phone")
    alt = " ".join(f"{title}. {' '.join(lines)}" for title, lines in STEPS).replace("*", "")
    image = f"""<picture>
  <source media="{COMPACT}" srcset="{ART}/start-phone.svg">
  <img src="{ART}/start-wide.svg" width="100%" alt="{escape(alt)}">
</picture>"""
    path = Path("README.md")
    text = (ROOT / path).read_text()
    heading = text.index("## Get started\n")
    boundary = text.index("\n## ", heading)
    start = text.index("\n\n", heading, boundary) + 2
    end = text.index("<details>", start, boundary)
    buttons = '<p align="center">\n' + "".join(links) + "\n</p>"
    command = "```sh\nbrew install absolutemode/tap/whytap\n```"
    block = "\n\n".join((buttons, command, image))
    yield path, text[:start] + block + "\n\n" + text[end:]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    for path, content in files():
        target = ROOT / path
        if args.check:
            if not target.exists() or target.read_text() != content:
                raise SystemExit(f"{path} is stale. Run python3 scripts/readme-get-started.py.")
        else:
            target.write_text(content)
