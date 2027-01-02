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

DARK_COLORS = """--bg:#161720;--line:#2b2d3e;--ink:#e5dffa;--accent:#b7a2fb;--wash:#2b2945;
         --title:#f0f4f8;--body:#b5bfcd"""

STYLE = """
<style>
  svg {font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif;
       --bg:#faf9fc;--line:#e0dfe8;--ink:#413660;--accent:#7152b6;--wash:#eee9fa;
       --title:#1f2328;--body:#555e6d}
  @media (prefers-color-scheme:dark) {
    svg {""" + DARK_COLORS + """}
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
    "agent-control": """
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


def svg(w, h, body, *, header=False):
    # WebKit can paint some images on a cold page with the system palette.
    # The dark <picture> source explicitly targets this rule in the header.
    mode = ' id="dark"' if header else ''
    palette = f'<style>svg:target {{{DARK_COLORS}}}</style>\n' if header else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
            f'viewBox="0 0 {w} {h}"{mode}>\n{STYLE}\n{palette}{body}\n</svg>\n')


def label(x, y, text, size, style="note", align="start"):
    return (f'<text x="{x}" y="{y}" font-size="{size}" text-anchor="{align}" '
            f'class="{style}">{escape(text)}</text>')


def ink_link(x, baseline, caption, width, size=18):
    """Keep the tapered underline aligned even when Georgia falls back to another serif."""
    return f'''<g transform="translate({x} {baseline})">
  <text class="action" font-size="{size}" textLength="{width}" lengthAdjust="spacingAndGlyphs"
        style="font-family:Georgia,'Times New Roman',serif;font-style:italic;fill:var(--accent)">{escape(caption)}</text>
  <path transform="translate(-1 6) scale({width/100:g} 1)" fill="var(--accent)"
        d="M0 1.5Q32-2 98 .4Q103 .8 98 1.1Q46 .2 5 3Q-2 3 0 1.5Z"/>
</g>'''


def bar(key, title, detail, compact):
    w, h = (284, 60) if compact else (678, 64)
    x = 60 if compact else 78
    text = (label(x, 26, title, 15.5, "title") + label(x, 44, detail, 12.5) if compact else
            label(x, 38, title, 17, "title") + label(w-21, 37, detail, 14, align="end"))
    return svg(w, h, f"""{DEFS}
<rect class="paper" x=".5" y=".5" width="{w-1}" height="{h-1}" rx="12" stroke="var(--line)"/>
<g transform="translate({32 if compact else 40} {h//2})">
  <g mask="url(#mist)"><rect x="-30" y="-28" width="90" height="56" fill="url(#dots)" opacity=".6"/>
    <rect x="-30" y="-28" width="90" height="56" fill="var(--accent)" opacity=".14"/></g>
  <g transform="scale({.8 if compact else 1})">{ICONS[key]}</g>
</g>
{text}""")


def emit(name, content, directory=ROOT / ART):
    path = directory / f"{name}.svg"
    if "--check" in sys.argv:
        if not path.exists() or path.read_text() != content:
            raise SystemExit(f"{path.name} is stale. Run {sys.argv[0]} without --check.")
    else:
        path.write_text(content)


def ink_picture(name, alt, width=None, sizes=(), *, header=False):
    """Use separate image cache entries so WebKit repaints transparent text on theme changes."""
    def width_attr(value):
        return f' width="{value}"' if value else ""

    sources = []
    suffix = "?theme=dark#dark" if header else "?theme=dark"
    for media, asset, size in (*sizes, ("", name, width)):
        queries = media.split(", ") if media else ()
        dark = ", ".join(f"{q} and (prefers-color-scheme: dark)" for q in queries)
        dark = dark or "(prefers-color-scheme: dark)"
        attr = width_attr(size)
        sources.append(f'<source media="{dark}" srcset="{ART}/{asset}.svg{suffix}"{attr}>')
        if media:
            sources.append(f'<source media="{media}" srcset="{ART}/{asset}.svg"{attr}>')
    return (f'<picture>{"".join(sources)}<img src="{ART}/{name}.svg" alt="{escape(alt)}"'
            f'{width_attr(width)} align="absmiddle"></picture>')


def ink_row(items, *, header=False):
    """Keep each caption independently clickable and fit the row on phones."""
    total = sum(width + 20 for _, _, _, width in items)
    links = []
    for name, url, title, width in items:
        asset = f"link-{name}"
        emit(asset, svg(width+20, 35, ink_link(10, 21, title, width, 16), header=header))
        # GitHub narrows the content column to 254 px at a 320 px viewport.
        narrow = int((width+20) * 252 / total)
        small = min(width+20, int((width+20) * 302 / total))
        sizes = (("(max-width: 369px)", asset, narrow), ("(max-width: 449px)", asset, small))
        picture = ink_picture(asset, title, sizes=sizes, header=header)
        links.append(f'<a href="{escape(url)}">{picture}</a>')
    return "".join(links)


def disclosure(key, title, detail, *, phone_labels=None):
    name = f"panel-{key}"
    emit(f"{name}-wide", bar(key, title, detail, compact=False))
    phone_title, phone_detail = phone_labels or (title, detail)
    emit(f"{name}-phone", bar(key, phone_title, phone_detail, compact=True))
    return picture_summary(name, f"{title} · {detail}")


def dark_rules(rules, *, target_dark=False):
    """Keep the system palette and the explicit #dark source in sync."""
    lines = [rule.strip() for rule in rules.splitlines() if rule.strip()]
    css = ["  @media (prefers-color-scheme:dark) {", *("    " + rule for rule in lines), "  }"]
    if target_dark:
        css.extend("  svg:target " + rule for rule in lines)
    return "\n".join(css)


def picture_summary(name, alt, *, target_dark=False):
    # A bare image becomes a link on GitHub. Keep the whole picture inside
    # summary so pointer and keyboard activation toggle the native details.
    sources = []
    for media, layout, width in WIDTHS:
        asset = f"{ART}/{name}-{layout}.svg"
        if target_dark:
            sources.append(f'  <source media="{media} and (prefers-color-scheme: dark)" '
                           f'srcset="{asset}?theme=dark#dark" width="{width}%">')
        sources.append(f'  <source media="{media}" srcset="{asset}" width="{width}%">')
    sources = "\n".join(sources)
    return (f'<summary><picture>\n{sources}\n'
            f'  <img src="{ART}/{name}-wide.svg" width="92%" align="absmiddle" '
            f'alt="{escape(alt)}">\n</picture></summary>\n<p></p>')


def usage():
    items = (
        ("No Whytap account", "M3 20C3 12 16 11 18 19M11 3a4 4 0 1 0 .1 0M18 9l4-4M18 5l4 4"),
        ("No telemetry", "M5 20v-6m5 6V9m5 11v-5m5 5v-1M3 3l18 18M15 8V5m5 8V3"),
    )
    for compact in (True, False):
        marks = []
        positions = (10, 185) if compact else (172, 404)
        for x, (text, shape) in zip(positions, items):
            marks.append(f'<path class="ink violet" transform="translate({x} 6) scale(.86)" d="{shape}"/>')
            marks.append(label(x+28, 21, text, 13.2 if compact else 15))
        emit("usage-phone" if compact else "usage-wide",
             svg(310 if compact else 700, 34, "".join(marks)))
    alt = ". ".join(text for text, _ in items) + "."
    return (f'<picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" '
            f'srcset="{ART}/usage-phone.svg"><img src="{ART}/usage-wide.svg" width="100%" alt="{alt}"></picture>')


def star(*, still, dark):
    # Outlines keep the gradient wordmark sharp on Retina screens in WebKit.
    # Offset the stops by a quarter cycle so the highlight travels across the word.
    motion = "" if still else """
  @keyframes shimmer {
    0%,100% {stop-color:var(--iris)}
    25% {stop-color:var(--blue)}
    50% {stop-color:var(--rose)}
    75% {stop-color:var(--lilac)}
  }
  stop {animation:shimmer 4s linear infinite}
  stop:nth-child(2) {animation-delay:-3s}
  stop:nth-child(3) {animation-delay:-2s}
  stop:nth-child(4) {animation-delay:-1s}"""
    artwork = svg(322, 34, """
<style>
  svg {--iris:#5948cc;--lilac:#8637ba;--rose:#bc357e;--blue:#1961b9}
  @media (prefers-color-scheme:dark) {
    svg {--iris:#a49aff;--lilac:#dbadff;--rose:#ffb4d2;--blue:#82d8ff}
  }""" + motion + """
</style>
<defs>
  <linearGradient id="spectrum" gradientUnits="userSpaceOnUse" x1="-7" x2="65" spreadMethod="repeat">
    <stop stop-color="var(--iris)"/>
    <stop offset=".25" stop-color="var(--lilac)"/>
    <stop offset=".5" stop-color="var(--rose)"/>
    <stop offset=".75" stop-color="var(--blue)"/>
    <stop offset="1" stop-color="var(--iris)"/>
  </linearGradient>
</defs>
<g class="ink" transform="translate(15 16) rotate(-11)">
  <path class="wash" d="M0-10 3-3 10-3 5 2 6 9 0 5-6 9-5 2-10-3-3-3Z"/>
  <path class="violet" stroke-width=".75" d="M0 0V-9M0 0-6 8M0 0 6 8M0 0-9-3M0 0 9-3"/>
  <path class="violet" d="M10-8H14M12-10V-6M-13 3H-10M-11.5 1.5V4.5"/>
</g>
<text x="36" y="22" font-size="14" class="title" textLength="85" lengthAdjust="spacingAndGlyphs">Star this repo</text>
<text x="242" y="22" font-size="14" class="note" textLength="117" lengthAdjust="spacingAndGlyphs" text-anchor="end">to help others find</text>
<g transform="translate(246 12)" fill="url(#spectrum)" fill-rule="evenodd" aria-label="Whytap">
  <path d="M0 0H2.26L4.01 7.46H4.1L6 0H8.02L9.92 7.46H10L11.76 0H14.01L11.29 10H9.03L7.06 3H6.97L5 10H2.74Z"/>
  <path d="M14.85 0H16.9V3.78H16.96C17.37 2.78 18.16 2.26 19.38 2.26C21.1 2.26 21.99 3.33 21.99 5.09V10H19.93V5.51C19.93 4.47 19.41 3.89 18.49 3.89C17.52 3.89 16.9 4.6 16.9 5.62V10H14.85Z"/>
  <path d="M22.66 2.42H24.9L26.64 8.33H26.72L28.43 2.42H30.62L27.88 10.17C27.21 12.07 26.31 12.77 24.39 12.77H23.54V11.19H24.25C25.02 11.19 25.44 10.96 25.62 10.21L25.66 10Z"/>
  <path d="M32.12 .53H34.18V2.42H35.75V3.99H34.18V7.5Q34.18 8.48 35.17 8.48H35.75V10Q35.32 10.1 34.65 10.1Q32.12 10.1 32.12 7.88V3.99H30.92V2.42H32.12Z"/>
  <path d="M36.77 4.71C36.87 3.18 38.2 2.26 40.1 2.26Q43.34 2.26 43.34 4.99V10H41.35V8.89H41.29Q40.61 10.14 39 10.14C37.51 10.14 36.49 9.2 36.49 7.82Q36.49 5.71 39.45 5.54L41.31 5.43V4.92Q41.31 3.8 39.98 3.8Q38.92 3.8 38.74 4.71ZM41.31 6.64L39.77 6.75Q38.52 6.83 38.52 7.7Q38.52 8.64 39.73 8.64C40.62 8.64 41.31 8.05 41.31 7.23Z"/>
  <path d="M44.7 2.42H46.72V3.7H46.78Q47.48 2.26 49.11 2.26C51.08 2.26 52.27 3.76 52.27 6.21S51.08 10.13 49.16 10.13Q47.53 10.13 46.82 8.77H46.75V12.65H44.7ZM46.72 6.2C46.72 7.57 47.39 8.47 48.44 8.47S50.17 7.59 50.17 6.2S49.5 3.93 48.44 3.93S46.72 4.81 46.72 6.2Z"/>
</g>
<text x="299" y="22" font-size="14" class="note">.</text>""")
    # Animated SVG images can lose the page's color scheme in WebKit.
    # Let <picture> select the palette and freeze it inside the image.
    return artwork.replace("@media (prefers-color-scheme:dark)", "@media all" if dark else "@media not all")


def star_picture():
    for still in (False, True):
        for dark in (False, True):
            name = "star" + ("-still" if still else "") + ("-dark" if dark else "")
            emit(name, star(still=still, dark=dark))
    return f'''<picture>
  <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="{ART}/star-still-dark.svg">
  <source media="(prefers-reduced-motion: reduce)" srcset="{ART}/star-still.svg">
  <source media="(prefers-color-scheme: dark)" srcset="{ART}/star-dark.svg">
  <img src="{ART}/star.svg" alt="Star this repo to help others find Whytap." align="absmiddle">
</picture>'''


def header_notes():
    info = "macOS 14.2+ · Notarized"
    emit("platform", svg(242, 33, f"""
<g class="ink" transform="translate(3 6)">
  <rect x="2" y="1" width="22" height="15" rx="2" class="wash"/>
  <path d="M2 16L0 19Q0 20 2 20H24Q26 20 26 19L24 16Z"/>
  <path class="violet" d="M10 17H16M5 4H7"/>
</g>
{label(38, 21, "macOS 14.2+", 14, "title")}
<g class="ink violet" transform="translate(149 16)">
  <circle r="8.5" class="wash"/><path d="M-4 0L-1 3L4-3" stroke-width="1.65"/>
</g>
{ink_link(166, 21, "Notarized", 72, 16)}""", header=True))
    links = ink_row((
        ("brew", "#get-started", "Homebrew", 80),
        ("help", "https://whytap.ai/help/", "Help", 34),
        ("privacy", "docs/privacy.md", "Privacy", 56),
        ("license", "LICENSE", "Apache 2.0", 80),
    ), header=True)
    return f'''<p align="center">
  <a href="docs/install.md#download-and-open">{ink_picture("platform", info, header=True)}</a><br>
  {links}
</p>

<p align="center">{star_picture()}</p>'''


def license_notes():
    from readme_examples import linked_note

    current = linked_note("terms-current", "LICENSE", "book", "Apache 2.0", 95, (
        "Whytap’s open-source core covers the",
        "code in this repository. It excludes",
        "third-party material and separately",
        "distributed modules.",
    ), "Since 2.3.1")
    earlier = linked_note("terms-original", "docs/licenses/Whytap-through-2.3.0.txt", "timeglass",
                          "Original terms", 126, (
        "Earlier releases keep their original",
        "terms. Material carried forward from",
        "those releases is also available under",
        "those terms.",
    ), "Through 2.3.0")
    links = ink_row((
        ("notice", "NOTICE", "NOTICE", 61),
        ("third-party", "THIRD_PARTY_LICENSES.md", "Third-party licenses", 145),
        ("trademarks", "TRADEMARK.md", "Trademarks", 89),
    ))
    return f'<p align="center">{current}{earlier}</p>\n\n<p align="center">{links}</p>'


SIGNOFF = ("I hope Whytap makes", "your workday better <3")


def horizon(compact=False):
    """Keep the sign-off above the setting ring, with two lines on phones."""
    rng = Random(72)
    w, h = (360, 158) if compact else (840, 152)
    center = w // 2
    sky = f"""
<defs>
  <linearGradient id="twilight" x2="0" y2="1">
    <stop stop-color="#14112e"/><stop offset=".31" stop-color="#332858"/>
    <stop offset=".63" stop-color="#7463a2"/><stop offset=".85" stop-color="#e6a7ac"/>
    <stop offset="1" stop-color="#fddecd"/>
  </linearGradient>
  <radialGradient id="light">
    <stop stop-color="#ffe4d7" stop-opacity=".83"/><stop offset="1" stop-color="#ffc1d9" stop-opacity="0"/>
  </radialGradient>
  <radialGradient id="ring">
    <stop stop-color="#bf94ff" stop-opacity="0"/><stop offset=".47" stop-color="#c5abff" stop-opacity=".36"/>
    <stop offset=".58" stop-color="#f3dfff"/><stop offset=".69" stop-color="#a985fc" stop-opacity=".55"/>
    <stop offset="1" stop-color="#ad93fe" stop-opacity="0"/>
  </radialGradient>
  <clipPath id="corners"><rect width="{w}" height="{h}" rx="13"/></clipPath>
</defs>
<g clip-path="url(#corners)">
<rect width="{w}" height="{h}" fill="url(#twilight)"/>
<ellipse cx="{center}" cy="{h-12}" rx="{w*.46:.0f}" ry="68" fill="url(#light)"/>
<circle cx="{center}" cy="{h-70}" r="24" fill="url(#ring)"/>
<circle cx="{center}" cy="{h-70}" r="14" stroke="#fff7ff" stroke-width="1.5" fill="none"/>"""
    parts = [sky]
    for size in (.4, .65, .8):
        stars = [(rng.randrange(w), rng.randrange(h-46)) for _ in range(int(w/21/size))]
        points = "".join(f"M{x} {y}h.01" for x, y in stars
                         if y < 13 or y > 60 or abs(x-center) > (134 if compact else 286))
        parts.append(f'<path stroke="white" stroke-width="{2*size}" stroke-linecap="round" opacity=".62" d="{points}"/>')
    lines = SIGNOFF if compact else (" ".join(SIGNOFF),)
    for i, line in enumerate(lines):
        parts.append(f'<text x="{center}" y="{32+24*i if compact else 43}" text-anchor="middle" '
                     f'font-family="Georgia, Times New Roman, serif" font-style="italic" '
                     f'font-size="{20 if compact else 26}" fill="#fff9ee">{escape(line)}</text>')
    # Midpoint displacement gives each ridge a different contour at every scale.
    def ridge(a, b, amplitude, depth):
        if not depth:
            return [a]
        mid = (a+b)/2 + rng.uniform(-amplitude, amplitude)
        return ridge(a, mid, amplitude*.61, depth-1) + ridge(mid, b, amplitude*.61, depth-1)

    for layer, color in enumerate(("#b1839d", "#896993", "#59467e", "#382d5c", "#211d40", "#100f21")):
        profile = ridge(0, 0, 12 if compact else 18, 8 if compact else 9)
        points = []
        for i, offset in enumerate(profile):
            x = w*i/len(profile)
            valley = abs(1-2*x/w)
            y = h-39+layer*8 - (33+6*layer)*valley**1.4 + offset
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
    emit("text-readme", svg(256, 36, """
<rect class="paper" x=".5" y=".5" width="255" height="35" rx="17.5" stroke="var(--line)"/>
<g class="ink" transform="translate(14 9)">
  <path d="M1 1H10L14 5V17H1Z M10 1V5H14"/>
  <path class="violet" d="M4 8H11M4 11H11M4 14H8"/>
</g>
<text x="36" y="23" font-size="13.5" textLength="205" lengthAdjust="spacingAndGlyphs"
      class="note"><tspan class="title">Text README</tspan> for agents and search</text>""", header=True))
    emit("horizon-wide", horizon())
    emit("horizon-phone", horizon(compact=True))
    license_bar = disclosure("license", "Apache 2.0", "Whytap core since 2.3.1")
    path = ROOT / "README.md"
    text = path.read_text()
    start = text.index("</p>", text.index(f"{ART}/author.svg")) + len("</p>")
    end = text.index("## Get started\n", start)
    updated = text[:start] + "\n\n" + header_notes() + "\n\n" + text[end:]
    start = updated.index("<summary>", updated.index("## License\n"))
    end = updated.index("</details>", start)
    updated = updated[:start] + license_bar + "\n\n" + license_notes() + "\n\n" + updated[end:]
    footer = f"""<p align="center"><picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="{ART}/horizon-phone.svg">
  <img src="{ART}/horizon-wide.svg" alt="{escape(' '.join(SIGNOFF))}" width="100%">
</picture></p>"""
    art = updated.index(f"{ART}/horizon", start)
    start = updated.rindex('<p align="center">', start, art)
    end = updated.index("</p>", art) + len("</p>")
    updated = updated[:start] + footer + updated[end:]
    if "--check" in sys.argv:
        if updated != text:
            raise SystemExit("The header, license or footer is stale. Run python3 scripts/readme_panels.py.")
    else:
        from readme_text import with_text_readme
        path.write_text(with_text_readme(updated))
