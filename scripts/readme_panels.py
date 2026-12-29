#!/usr/bin/env python3
"""Shared artwork for the README's native GitHub disclosures and page edges.

Run this file for the header, license and footer. Each section generator calls
disclosure() with its own labels so dates stay tied to the underlying data.
"""
from html import escape
from pathlib import Path
from random import Random
import sys

ROOT = Path(__file__).resolve().parents[1]
ART = Path("docs/assets/readme/edge")

# Leave room for the native disclosure triangle. GitHub changes the column
# width when it adds the repository sidebar and when it changes page padding.
WIDTHS = (
    ("(max-width: 400px)", "phone", 92),
    ("(max-width: 639px)", "phone", 94),
    ("(max-width: 767px)", "wide", 96),
    ("(max-width: 903px)", "phone", 95),
    ("(max-width: 1011px)", "wide", 96),
    ("(max-width: 1279px)", "wide", 96.5),
    ("(min-width: 1280px)", "wide", 97.5),
)

STYLE = """
<style>
  svg {font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif;
       --bg:#faf9fc;--line:#e0dfe8;--ink:#413660;--accent:#7152b6;--wash:#eee9fa;
       --title:#1f2328;--body:#555e6d}
  @media (prefers-color-scheme:dark) {
    svg {--bg:#161720;--line:#2b2d3e;--ink:#e5dffa;--accent:#b7a2fb;--wash:#2b2945;
         --title:#f0f4f8;--body:#b5bfcd}
  }
  .ink {stroke:var(--ink);stroke-width:1.2;stroke-linecap:round;stroke-linejoin:round;fill:none}
  .violet {stroke:var(--accent)}
  .wash {fill:var(--wash)}
  .paper {fill:var(--bg)}
  .title {fill:var(--title);font-weight:600;letter-spacing:-.35px}
  .note {fill:var(--body);letter-spacing:-.1px}
</style>"""

DEFS = """
<defs>
  <pattern id="hatch" width="2.5" height="3" patternTransform="rotate(29)" patternUnits="userSpaceOnUse">
    <path class="violet" stroke-width=".7" d="M.4 0V3"/>
  </pattern>
  <pattern id="dots" width="7" height="7" patternUnits="userSpaceOnUse">
    <circle cx="1" cy="1" r=".55" fill="var(--accent)"/>
  </pattern>
  <radialGradient id="glow"><stop stop-color="white"/><stop offset="1" stop-color="white" stop-opacity="0"/></radialGradient>
  <mask id="mist"><ellipse rx="31" ry="29" fill="url(#glow)"/></mask>
</defs>"""

# One 48-point copperplate drawing per subject, centred on the origin.
ICONS = {
    "setup": """
<g class="ink" transform="rotate(-9)">
  <path class="paper" d="M-20-12-7-17 7-11 20-16V12L7 17-7 11-20 16Z"/>
  <path class="wash" d="M-7-17 7-11V17L-7 11Z"/>
  <path stroke="none" fill="url(#hatch)" d="M-20 8-7 2V11L-20 16ZM7 9 20 4V12L7 17Z"/>
  <path class="violet" stroke-dasharray="1.5 3.2" stroke-width="1.65"
        d="M-15 3C-15-8-6-7-4-1S7 8 12-2"/>
  <circle cx="-15" cy="3" r="2" class="paper"/>
  <path class="wash" d="M12-2Q5-9 5-13A7 7 0 1 1 19-13Q19-9 12-2Z"/>
  <circle cx="12" cy="-13" r="2.7" class="violet paper"/>
</g>""",
    "plugins": """
<g class="ink" transform="rotate(37)">
  <path d="M-6-7V-19Q-4-22-2-19V-7M6-7V-19Q4-22 2-19V-7" class="wash"/>
  <path d="M-11-5V0A11 11 0 0 0 11 0V-5Z" class="wash"/>
  <path d="M-10-4V0Q-9 10 0 11V-4Z" stroke="none" fill="url(#hatch)"/>
  <rect x="-13.5" y="-9" width="27" height="5.5" rx="2.75" class="paper"/>
  <path d="M-3 11V14H3V11M-1.5 14V17Q-1.5 24-9 24H-18M1.5 14V17Q1.5 27-9 27H-18"/>
  <path class="violet" d="M3 7Q8 5 8 0M5-6.3H10"/>
</g>""",
    "credits": """
<g class="ink" transform="rotate(-7)">
  <g id="coin">
    <path d="M-19 0V5A14 5 0 0 0 9 5V0" class="wash"/>
    <path d="M-19 0V5A14 5 0 0 0 9 5V0" fill="url(#hatch)"/>
    <ellipse cx="-5" cy="0" rx="14" ry="5" class="paper"/>
  </g>
  <use href="#coin" y="7"/><use href="#coin" y=".5"/>
  <g transform="translate(7 -5) rotate(26)">
    <ellipse cy="-2.5" rx="12" ry="14" class="wash"/>
    <ellipse cy="-2.5" rx="12" ry="14" fill="url(#hatch)"/>
    <ellipse cx="-3" cy="-2.5" rx="12" ry="14" class="paper"/>
    <ellipse cx="-3" cy="-2.5" rx="9" ry="11" class="violet"/>
    <path class="violet" d="M-3-9Q-3-3 2-3Q-3-3-3 4Q-3-3-8-3Q-3-3-3-9Z"/>
  </g>
</g>""",
    "archive": """
<g class="ink" transform="rotate(-6)">
  <path class="wash" d="M-19 10V-13Q-19-16-16-16H-6L-2-12H14Q17-12 17-9V12H-19Z"/>
  <path d="M-14 8V-9H13V6ZM-11 4V-6H16V5Z" class="paper"/>
  <path d="M-19 10-16-1Q-16-3-13-3H18Q21-3 20 0L16 14H-16Q-20 14-19 10Z" class="wash"/>
  <path stroke="none" fill="url(#hatch)" d="M-18 9 18 1 16 14H-17Q-19 14-18 9Z"/>
  <path d="M-12 1H-4" class="violet"/>
  <circle cx="11" cy="10" r="10" class="paper"/>
  <path class="violet" d="M11 4V10L15 13M3 10H4M18 10H19M11 17V18"/>
</g>""",
    "license": """
<g class="ink" transform="rotate(-8)">
  <path d="M-16-19H11L17-13V16H-16Z" class="wash"/>
  <path d="M-16-19H11V-13H17M-11-11H5M-11-6H12M-11-1H5" class="violet"/>
  <path d="M-11 11Q-4-1-6 6T-2 7Q-2 11 2 8"/>
  <path class="paper" d="M6 11 4 22 10 18 16 22 14 11Z"/>
  <circle cx="10" cy="8" r="8.5" class="paper"/>
  <circle cx="10" cy="8" r="6" fill="url(#hatch)" class="violet"/>
</g>""",
}


def svg(w, h, body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
            f'viewBox="0 0 {w} {h}">\n{STYLE}\n{body}\n</svg>\n')


def label(x, y, text, size, style="note", align="start"):
    return (f'<text x="{x}" y="{y}" font-size="{size}" text-anchor="{align}" '
            f'class="{style}">{escape(text)}</text>')


def trail():
    # One dot per screen, following a single continuous path.
    points = ((0, 2), (48, -9), (96, 0), (144, 10), (192, 3), (240, -5))
    path = "M0 2C15-5 30-9 48-9S79-6 96 0S127 10 144 10S176 8 192 3S224-5 240-5"
    nodes = ''.join(f'<circle cx="{x}" cy="{y}" r="3.7" class="paper"/>'
                    for x, y in points)
    return f"""<g transform="translate(312 32)" class="ink violet">
  <path stroke-dasharray="1.6 4" d="{path}"/>
  {nodes}<circle cx="240" cy="-5" r="1.8" fill="var(--accent)" stroke="none"/>
</g>"""


def bar(key, title, detail, compact):
    w, h = (284, 60) if compact else (678, 64)
    x = 60 if compact else 78
    art = trail() if key == "setup" and not compact else ""
    text = (label(x, 26, title, 15.5, "title") + label(x, 44, detail, 12.5) if compact else
            label(x, 38, title, 17, "title") + label(w-21, 37, detail, 14, align="end"))
    return svg(w, h, f"""{DEFS}
<rect class="paper" x=".5" y=".5" width="{w-1}" height="{h-1}" rx="12" stroke="var(--line)"/>
<g transform="translate({32 if compact else 40} {h//2})">
  <g mask="url(#mist)"><rect x="-30" y="-28" width="90" height="56" fill="url(#dots)" opacity=".6"/>
    <rect x="-30" y="-28" width="90" height="56" fill="var(--accent)" opacity=".14"/></g>
  <g transform="scale({.8 if compact else 1})">{ICONS[key]}</g>
</g>
{text}{art}""")


def emit(name, content, directory=ROOT / ART):
    path = directory / f"{name}.svg"
    if "--check" in sys.argv:
        if not path.exists() or path.read_text() != content:
            raise SystemExit(f"{path.name} is stale. Run {sys.argv[0]} without --check.")
    else:
        path.write_text(content)


def disclosure(key, title, detail):
    name = f"panel-{key}"
    for layout in ("wide", "phone"):
        emit(f"{name}-{layout}", bar(key, title, detail, layout == "phone"))
    # A bare image becomes a link on GitHub. Keep the whole picture inside
    # summary so pointer and keyboard activation toggle the native details.
    sources = "\n".join(f'  <source media="{media}" srcset="{ART}/{name}-{layout}.svg" width="{width}%">'
                        for media, layout, width in WIDTHS)
    return (f'<summary><picture>\n{sources}\n'
            f'  <img src="{ART}/{name}-wide.svg" width="92%" align="absmiddle" '
            f'alt="{escape(title)} · {escape(detail)}">\n</picture></summary>\n<p></p>')


def usage():
    # Keep the provider cost qualification visible before either panel opens.
    items = (
        ("No Whytap account", "M3 20C3 12 16 11 18 19M11 3a4 4 0 1 0 .1 0M18 9l4-4M18 5l4 4"),
        ("No telemetry", "M5 20v-6m5 6V9m5 11v-5m5 5v-1M3 3l18 18M15 8V5m5 8V3"),
        ("Provider fees may apply", "M2 6Q2 4 4 4H20Q22 4 22 6V18H2ZM2 9H22M6 14H11"),
    )
    for compact in (True, False):
        marks = []
        for i, (text, shape) in enumerate(items):
            x, y = ((6, 5), (177, 5), (55, 38))[i] if compact else ((18, 6), (245, 6), (440, 6))[i]
            marks.append(f'<path class="ink violet" transform="translate({x} {y}) scale(.86)" d="{shape}"/>')
            marks.append(label(x+28, y+15, text, 13.2 if compact else 15))
        emit("usage-phone" if compact else "usage-wide",
             svg(310 if compact else 700, 66 if compact else 34, "".join(marks)))
    alt = ". ".join(text for text, _ in items) + "."
    return (f'<picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" '
            f'srcset="{ART}/usage-phone.svg"><img src="{ART}/usage-wide.svg" width="100%" alt="{alt}"></picture>')


def star():
    return svg(32, 24, """
<g class="ink" transform="translate(15 12) rotate(-11)">
  <path class="wash" d="M0-10 3-3 10-3 5 2 6 9 0 5-6 9-5 2-10-3-3-3Z"/>
  <path class="violet" stroke-width=".75" d="M0 0V-9M0 0-6 8M0 0 6 8M0 0-9-3M0 0 9-3"/>
  <path class="violet" d="M10-8H14M12-10V-6M-13 3H-10M-11.5 1.5V4.5"/>
</g>""")


def horizon():
    """A miniature of the cover's valley, with the ring setting over the ridges."""
    rng = Random(72)
    w, h = 840, 104
    sky = """
<defs>
  <linearGradient id="twilight" x2="0" y2="1">
    <stop stop-color="#171436"/><stop offset=".55" stop-color="#7463a2"/>
    <stop offset=".85" stop-color="#e6a7ac"/><stop offset="1" stop-color="#fddecd"/>
  </linearGradient>
  <radialGradient id="light">
    <stop stop-color="#ffe4d7" stop-opacity=".83"/><stop offset="1" stop-color="#ffc1d9" stop-opacity="0"/>
  </radialGradient>
  <radialGradient id="ring">
    <stop stop-color="#bf94ff" stop-opacity="0"/><stop offset=".47" stop-color="#c5abff" stop-opacity=".36"/>
    <stop offset=".58" stop-color="#f3dfff"/><stop offset=".69" stop-color="#a985fc" stop-opacity=".55"/>
    <stop offset="1" stop-color="#ad93fe" stop-opacity="0"/>
  </radialGradient>
  <clipPath id="corners"><rect width="840" height="104" rx="13"/></clipPath>
</defs>
<g clip-path="url(#corners)">
<rect width="840" height="104" fill="url(#twilight)"/>
<ellipse cx="420" cy="89" rx="375" ry="66" fill="url(#light)"/>
<circle cx="420" cy="34" r="26" fill="url(#ring)"/>
<circle cx="420" cy="34" r="15" stroke="#fff7ff" stroke-width="1.6" fill="none"/>"""
    parts = [sky]
    for size in (.4, .65, .8):
        points = "".join(f"M{rng.randrange(w)} {rng.randrange(58)}h.01" for _ in range(int(30/size)))
        parts.append(f'<path stroke="white" stroke-width="{2*size}" stroke-linecap="round" opacity=".62" d="{points}"/>')
    # Midpoint displacement gives each ridge a different contour at every scale.
    def ridge(a, b, amplitude, depth):
        if not depth:
            return [a]
        mid = (a+b)/2 + rng.uniform(-amplitude, amplitude)
        return ridge(a, mid, amplitude*.61, depth-1) + ridge(mid, b, amplitude*.61, depth-1)

    for layer, color in enumerate(("#b1839d", "#896993", "#59467e", "#382d5c", "#211d40", "#100f21")):
        profile = ridge(0, 0, 18, 9)
        points = []
        for i, offset in enumerate(profile):
            x = w*i/len(profile)
            valley = abs(1-2*x/w)
            y = 65+layer*8 - (33+6*layer)*valley**1.4 + offset
            if layer > 2 and rng.random() < valley*.89:
                tip = rng.uniform(.9, 3.2) * (layer-2)
                points.extend(((x-1.6, y+.6), (x-.6, y-tip*.56),
                               (x, y-tip), (x+.6, y-tip*.56), (x+1.6, y+.6)))
            else:
                points.append((x, y))
        path = " ".join(f"{x:.1f},{y:.1f}" for x, y in points)
        parts.append(f'<path fill="{color}" d="M0 {h}L{path} {w},{y:.1f}V{h}Z"/>')
    return svg(w, h, "\n".join(parts) + "</g>")


if __name__ == "__main__":
    emit("star", star())
    emit("horizon", horizon())
    license_bar = disclosure("license", "Apache 2.0", "Whytap core since 2.3.1")
    path = ROOT / "README.md"
    text = path.read_text()
    start = text.index("<summary>", text.index("## License\n"))
    end = text.index("</summary>", start) + len("</summary>")
    if text.startswith("\n<p></p>", end):
        end += len("\n<p></p>")
    updated = text[:start] + license_bar + text[end:]
    if "--check" in sys.argv:
        if updated != text:
            raise SystemExit("The license panel is stale. Run python3 scripts/readme_panels.py.")
    else:
        path.write_text(updated)
