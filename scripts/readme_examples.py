"""Shared feature overview for GitHub with wide and stacked layouts."""
from html import escape
from math import cos, sin, tau
from random import Random

PAPER = "#fffaf3"
LILAC = "#d1c6ff"
GOLD = "#ffdaa3"


def text(x, y, content, size, color=PAPER, face=""):
    # Highlight the result of corrections without changing the readable text.
    before, arrow, result = content.partition(" → ")
    label = escape(before)
    if arrow:
        label += f'{arrow}<tspan fill="{GOLD}">{escape(result)}</tspan>'
    return (f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" '
            f'class="{face}" text-anchor="start">{label}</text>')


def line(d, color=LILAC, weight=1.5, opacity=1):
    return f'<path d="{d}" stroke="{color}" stroke-width="{weight}" opacity="{opacity}" fill="none"/>'


def light(x, y, color=GOLD, r=3):
    return (f'<g fill="{color}"><circle cx="{x}" cy="{y}" r="{r*3}" opacity=".1"/>'
            f'<circle cx="{x}" cy="{y}" r="{r*1.8}" opacity=".16"/>'
            f'<circle cx="{x}" cy="{y}" r="{r}"/></g>')


def orbit(phone):
    # Echo the engraved Agent mark in the corner, clear of the requests.
    x, y, scale = (346, 23, .26) if phone else (652, 39, .71)
    rings = ''.join(f'<ellipse rx="50" ry="18" transform="rotate({i*6}) translate(58 0) rotate(42)"/>'
                    for i in range(60))
    return f'''<g clip-path="url(#crop)">
  <g transform="translate({x} {y}) scale({scale})">
    <g fill="none" stroke="{LILAC}" stroke-width=".65" opacity=".52">{rings}</g>
    <ellipse rx="151" ry="23" transform="rotate(-21)" fill="none" stroke="{GOLD}" opacity=".48" stroke-width=".7"/>
    {light(-114, 28, GOLD, 2.2)}{light(0, 0, PAPER, 3.6)}
  </g>
</g>'''


# Icons share a 24-unit viewBox.
CASE_ICONS = {
    "question": "M10 15H7Q3 15 3 11V7Q3 3 7 3H17Q21 3 21 7V12Q21 16 16 16H14L9 21L10 15 M10 8a2.2 2.2 0 1 1 3.5 1.7L12 11 M12 13h.1",
    "code": "M7 6L1.8 12 7 18 M17 6l5.2 6-5.2 6 M14.5 3L9.5 21",
    "folder": "M3 17V6Q3 4 5 4H10L12.5 7H20Q22 7 22 9V11 M3 17Q3 20 6 20H18Q20 20 20.5 18L23 11H6Z",
    "pointer": "M4 2L20 12L13.7 13L18 20L15 22L10.5 15L6 20Z M12 2L11 4 M18 4L16 6 M3 11L1 12",
    "database": "M3 6a9 3.5 0 1 0 18 0a9 3.5 0 1 0-18 0V18a9 3.5 0 0 0 18 0V6 M3 12a9 3.5 0 0 0 18 0",
    "mail": "M2 6Q2 4 4 4H20Q22 4 22 6V18Q22 20 20 20H4Q2 20 2 18Z M2 6L12 14 22 6 M2 18L8 11 M22 18L16 11",
    "quote": "M4 17H9V11H5Q5 7 10 5M4 17V12Q4 7 10 5M14 17H19V11H15Q15 7 20 5M14 17V12Q14 7 20 5",
    "calendar": "M5 5H19Q21 5 21 7V19Q21 21 19 21H5Q3 21 3 19V7Q3 5 5 5 M3 10H21 M8 3V7M16 3V7M8 14H10M14 14H16M8 17H10",
    "person": "M12 3a4 4 0 1 0 .01 0M4 21Q4 14 12 14T20 21",
    "check": "M21 12a9 9 0 1 1-6-8.5 M8 11l4 4 9-10",
    "audio": "M14 2H5V22H20V8L14 2V8H20M8 15h.4M11 12v6M14 13v4M17 14v2",
    "export": "M4 10V21H20V10M12 15V2M7 7l5-5 5 5",
    "chat": "M5 4H19Q22 4 22 7V15Q22 18 19 18H12L6 22V18H5Q2 18 2 15V7Q2 4 5 4M7 9H17M7 13H13",
    "edit": "M4 15L16 3Q17 2 18 3L21 6Q22 7 21 8L9 20L3 21Z M14 5L19 10 M4 15L9 20M14 21H21",
    "wave": "M2 11v2M6 8v8M10 3v18M14 7v10M18 5v14M22 10v4",
    "list": "M4 6h.5M4 12h.5M4 18h.5 M9 6H21M9 12H21M9 18H18",
    "book": "M12 6Q8 3 2 4V19Q8 18 12 21Q16 18 22 19V4Q16 3 12 6V21M6 9l2 .3M16 9.3l2-.3",
    "repeat": "M4 9Q5 4 12 4H20L17 1M20 4L17 7 M20 15Q19 20 12 20H4L7 17M4 20l3 3",
    "pin": "M12 22Q4 15 4 10a8 8 0 1 1 16 0Q20 15 12 22M12 7a3 3 0 1 0 .01 0",
    "tack": "M14 2L22 10L19 11L14 16L13 21L3 11L8 10L13 5ZM8 16L2 22",
    "trim": "M3 7H21M7 7L8 21H16L17 7M9 6V3H15V6M12 11V17",
    "globe": "M12 2a10 10 0 1 0 .01 0 M12 2C6 7 6 17 12 22C18 17 18 7 12 2M2 12H22",
    "mic": "M8 6a4 4 0 0 1 8 0V11a4 4 0 0 1-8 0Z M4 10a8 8 0 0 0 16 0M12 18V22M8 22H16",
    "copy": "M8 9H21V22H8Z M4 15H2V3H15V5",
    "text": "M4 8V4H20V8M12 4V20M8 20H16",
    "join": "M3 5V19M21 5V19 M2 12H9L6 9M9 12L6 15M22 12H15L18 9M15 12L18 15",
    "comma": "M5 11a3.5 3.5 0 1 1 7 0Q12 18 5 21Q9 17 8 14Q5 14 5 11M17 7h.5M17 13h.5",
    "keyboard": "M2 5H22V19H2Z M6 9h.3M10 9h.3M14 9h.3M18 9h.3M6 12h.3M10 12h.3M14 12h.3M18 12h.3M8 15H16",
    "call": "M5 3H9L11 8L8.5 10Q10 14 14 15.5L16 13L21 15V19Q21 22 17 21Q5 18 3 7Q2 3 5 3Z",
    "screen": "M2 4H22V17H2Z M12 17V21M7 21H17M10 8L15 10.5 10 13Z",
    "rewind": "M12 12L21 5V19L12 12V5L3 12 12 19Z",
    "clock": "M12 2a10 10 0 1 0 .01 0M12 6V12L16 15",
    "filter": "M2 4H22L14 13V20L10 22V13Z",
    "camera": "M2 6H15V18H2ZM15 10L22 6V18L15 14",
    "eye": "M1 12Q12-4 23 12Q12 28 1 12ZM12 8.5a3.5 3.5 0 1 0 .01 0",
    "undo": "M3 9L9 3M3 9L9 15M3 9H14Q21 9 21 15Q21 21 14 21H10",
    "image": "M3 3H21V21H3ZM3 17L10 10L16 16L19 13L21 15M16 7a1.25 1.25 0 1 0 .01 0",
    "lock": "M4 10H20V21H4ZM7 10V7a5 5 0 0 1 10 0V10M12 14V17",
    "columns": "M2 4H22V20H2ZM2 9H22M8 4V20M16 4V20",
    "bell": "M3 17Q6 15 6 9a6 6 0 1 1 12 0Q18 15 21 17ZM9 20Q12 24 15 20M12 3V1",
    "chart": "M3 3V21H22M8 17V11M13 17V7M18 17V4",
    "pulse": "M1 12H6L10 3L14 21L18 12H23",
    "server": "M3 3H21V10H3ZM3 14H21V21H3ZM6 6.5H7M6 17.5H7M17 6.5h1M17 17.5h1",
    "wallet": "M21 11V7H5Q1 6 5 4L17 2V6M3 5V20H21V16M22 11H16a2.5 2.5 0 1 0 0 5H22Z",
    "key": "M8 6a6 6 0 1 0 5.65 8H18V18H21V14H23V10H13.65A6 6 0 0 0 8 6ZM6 12h1",
    "shield": "M12 2L21 5V10Q21 18 12 22Q3 18 3 10V5ZM8 11L11 14L16 9",
    "grid": "M3 3H10V10H3ZM14 3H21V10H14ZM3 14H10V21H3ZM14 14H21V21H14Z",
}


def sky(width, height, seed):
    """A faint star field with a low horizon. Keep the copy in clear sky."""
    rng = Random(seed)
    stars = []
    for _ in range(80):
        x, y = rng.randrange(0, width), rng.randrange(0, height)
        stars.append(f'M{x} {y}h.01')
    horizon = []
    for i in range(3):
        path = f'M0 {height}'
        for x in range(0, width + 2, 2):
            t = x/width
            v = 6 + 3*cos(4*tau*t+i) + (20 - 3*i)*t*t + 7*sin(9*t+i*.63)
            y = height - v + 7*i + rng.randrange(-2, 3)/2
            path += f'L{x} {y:.1f}'
        horizon.append(f'<path d="{path}V{height}Z" fill="#0d0d21" opacity="{.24+.18*i:.2f}"/>')
    return f'''<defs>
  <linearGradient id="night" x2=".92" y2=".64">
    <stop stop-color="#10101f"/><stop offset="1" stop-color="#26204a"/>
  </linearGradient>
  <radialGradient id="dawn" cx=".84" cy="1.28" r=".8">
    <stop stop-color="#eba196"/><stop offset=".51" stop-color="#8561ac" stop-opacity=".48"/>
    <stop offset="1" stop-color="#5d51ab" stop-opacity="0"/>
  </radialGradient>
  <clipPath id="crop"><rect width="{width}" height="{height}" rx="14"/></clipPath>
</defs>
<g clip-path="url(#crop)">
  <rect width="{width}" height="{height}" fill="url(#night)"/>
  <rect width="{width}" height="{height}" fill="url(#dawn)"/>
  {line("".join(stars), PAPER, 1.1, .35)}
  {"".join(horizon)}
</g>'''


def example_card(story, phone):
    w, x = (372, 20) if phone else (750, 31)
    top, step = (118, 64) if phone else (126, 41)
    height = top + len(story.cases)*step + 64
    copy = text(x, 41 if phone else 45, story.headline, 23 if phone else 30, PAPER, "serif")
    for i, intro in enumerate(story.lines):
        copy += text(x, (71 if phone else 75) + 22*i, intro, 15 if phone else 16, "#e1dbf6")
    for i, (symbol, topic, example) in enumerate(story.cases):
        y = top + step*i
        copy += line(f"M{x} {y}H{w-x}", LILAC, .8, .19)
        icon = line(CASE_ICONS[symbol], GOLD, 1.65)
        copy += f'<g transform="translate({x} {y+11}) scale(.82)">{icon}</g>'
        copy += text(x+32, y+26, topic, 15 if phone else 16, LILAC, "medium")
        copy += text(x if phone else 232, y+(49 if phone else 26), example, 15 if phone else 17)
    arrow = f"M{x+5} {height-41}v11m-5-5l5 5 5-5" if story.chapter.startswith("#") else f"M{x} {height-31}l10 -10m-9 0h9v9"
    copy += (line(arrow, GOLD, 1.7)
             + text(x+20, height-31, story.link, 15, GOLD, "medium"))
    return frame(story, w, height, copy, orbit(phone))


def frame(story, w, h, copy, art):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"
     stroke-linecap="round" stroke-linejoin="round">
<title>{escape(story.title)} — {escape(story.headline)}</title>
<desc>{escape(' '.join(story.lines))} {escape(story.description)}</desc>
<style>
  text {{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif}}
  .serif,.italic {{font-family:Georgia,"Times New Roman",serif}}
  .italic {{font-style:italic}}
  .medium {{font-weight:600}}
  .time {{font-variant-numeric:tabular-nums}}
  .mono {{font-family:Menlo,Consolas,monospace}}
</style>
{sky(w, h, story.key)}
<g id="copy">{copy}</g>
{art}
</svg>
'''
