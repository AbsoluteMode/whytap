"""Illustrated examples for the Edge feature list. Art uses a 300 × 170 view."""
from html import escape
from math import cos, exp, sin, tau
from random import Random

PAPER = "#fffaf3"
LILAC = "#d1c6ff"
GOLD = "#ffdaa3"
MINT = "#9becda"


def text(x, y, content, size=16, color=PAPER, face="", anchor="start"):
    return (f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" '
            f'class="{face}" text-anchor="{anchor}">{escape(content)}</text>')


def centered(y, content, size=21, color=PAPER, face="serif"):
    return text(150, y, content, size, color, face, "middle")


def line(d, color=LILAC, weight=1.5, opacity=1):
    return f'<path d="{d}" stroke="{color}" stroke-width="{weight}" opacity="{opacity}" fill="none"/>'


def light(x, y, color=GOLD, r=3):
    return (f'<g fill="{color}"><circle cx="{x}" cy="{y}" r="{r*3}" opacity=".1"/>'
            f'<circle cx="{x}" cy="{y}" r="{r*1.8}" opacity=".16"/>'
            f'<circle cx="{x}" cy="{y}" r="{r}"/></g>')


def wave(cx, cy, width, height):
    ribbons = []
    for j in range(11):
        phase = j / 10
        points = []
        for i in range(81):
            t = i / 40 - 1
            y = height * exp(-4*t*t) * sin(t * 8.3 + phase * 3.4 - 1.7)
            points.append(f"{cx + width * t / 2:g},{cy + y:.1f}")
        ribbons.append(line("M" + " ".join(points), LILAC, .85, .46 + .5 * sin(phase*3.14)))
    return ''.join(ribbons)


def agent_orbit(phone):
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


REQUEST_ICONS = {
    "question": "M10 15H7Q3 15 3 11V7Q3 3 7 3H17Q21 3 21 7V12Q21 16 16 16H14L9 21L10 15 M10 8a2.2 2.2 0 1 1 3.5 1.7L12 11 M12 13h.1",
    "code": "M7 6L1.8 12 7 18 M17 6l5.2 6-5.2 6 M14.5 3L9.5 21",
    "folder": "M3 17V6Q3 4 5 4H10L12.5 7H20Q22 7 22 9V11 M3 17Q3 20 6 20H18Q20 20 20.5 18L23 11H6Z",
    "pointer": "M4 2L20 12L13.7 13L18 20L15 22L10.5 15L6 20Z M12 2L11 4 M18 4L16 6 M3 11L1 12",
    "database": "M3 6a9 3.5 0 1 0 18 0a9 3.5 0 1 0-18 0V18a9 3.5 0 0 0 18 0V6 M3 12a9 3.5 0 0 0 18 0",
    "mail": "M2 6Q2 4 4 4H20Q22 4 22 6V18Q22 20 20 20H4Q2 20 2 18Z M2 6L12 14 22 6 M2 18L8 11 M22 18L16 11",
}


def agent_overview(story, phone):
    w, x = (372, 20) if phone else (750, 31)
    top, step = (118, 64) if phone else (126, 41)
    height = top + len(story.example)*step + 64
    copy = text(x, 41 if phone else 45, story.headline, 23 if phone else 30, PAPER, "serif")
    for i, intro in enumerate(story.lines):
        copy += text(x, (71 if phone else 75) + 22*i, intro, 15 if phone else 16, "#e1dbf6")
    for i, (symbol, topic, prompt) in enumerate(story.example):
        y = top + step*i
        copy += line(f"M{x} {y}H{w-x}", LILAC, .8, .19)
        icon = line(REQUEST_ICONS[symbol], GOLD, 1.65)
        copy += f'<g transform="translate({x} {y+11}) scale(.82)">{icon}</g>'
        copy += text(x+32, y+26, topic, 15 if phone else 16, LILAC, "medium")
        copy += text(x if phone else 232, y+(49 if phone else 26), f"“{prompt}”", 15 if phone else 17)
    copy += (line(f"M{x} {height-31}l10 -10m-9 0h9v9", GOLD, 1.7)
             + text(x+20, height-31, story.link, 15, GOLD, "medium"))
    return frame(story, w, height, copy, agent_orbit(phone))


def meetings():
    return (wave(150, 27, 138, 15)
            + centered(71, "“I’ll send the brief by Friday.”", 20, PAPER, "italic")
            + line("M113 92H187", LILAC, 1, .42)
            + centered(122, "Send the brief", 20, GOLD, "medium")
            + centered(148, "Maya   ·   Friday", 16, LILAC, "medium"))


def drop():
    return (wave(150, 36, 270, 30)
            + centered(96, "“Check slide twelve, actually fourteen.”", 16, LILAC, "")
            + centered(136, "Check slide fourteen.", 26, PAPER)
            + line("M158 145Q196 140 262 143", GOLD, 1.6))


def edit():
    return (centered(31, "Tuesday at 3 PM", 22, LILAC)
            + line("M59 26Q106 22 146 23", GOLD, 1.8)
            + wave(150, 63, 110, 12)
            + centered(100, "“Move it to Friday.”", 19, PAPER, "italic")
            + centered(145, "Friday at 3 PM", 29, GOLD))


def translate():
    return (centered(46, "See you tomorrow.", 25)
            + wave(150, 84, 205, 18)
            + centered(146, "Bis morgen.", 32, GOLD, "italic"))


def type_helper():
    # The same fragment resolves differently once the next word arrives.
    rows = []
    for y, replacement, tail in ((65, "the", "money."), (144, "this", "one.")):
        rows.extend([
            text(29, y, "I need", 26, PAPER, "serif"),
            text(128, y, "thi", 26, LILAC, "serif", "middle"),
            text(157, y, tail, 26, PAPER, "serif"),
            line(f"M108 {y-6}q18 -3 40 -5", GOLD, 1.4),
            f'<g transform="translate(128 {y-27}) rotate(-6)">'
            + text(0, 0, replacement, 26, GOLD, "italic", "middle") + '</g>',
        ])
    return ''.join(rows)


def subtitles():
    return ('''<defs><radialGradient id="moon" cx=".88" cy=".26" r=".86">
      <stop stop-color="#fff9d8"/><stop offset=".49" stop-color="#ffd9a9"/>
      <stop offset=".8" stop-color="#d8898c"/><stop offset="1" stop-color="#995392"/>
    </radialGradient></defs>
    <circle cx="150" cy="48" r="40" fill="url(#moon)"/>
    <path d="M170 13.36 A40 40 0 0 0 130 82.64 A55 55 0 0 1 170 13.36" fill="#302648"/>
    <circle cx="150" cy="48" r="40" stroke="#ffddb4" fill="none" opacity=".5" stroke-width=".7"/>'''
            + light(201, 21, PAPER, 1.3) + light(103, 62, PAPER, .8)
            + centered(122, "That’s Earth’s shadow.", 17, LILAC, "")
            + centered(151, "C’est l’ombre de la Terre.", 22, PAPER, "italic"))


def calendar():
    events = (
        ("09:00", "Team sync", "Google", "#99dbff"),
        ("11:30", "Design review", "Outlook", "#c9afff"),
        ("16:00", "Dentist", "iCloud", GOLD),
    )
    schedule = [line("M72 1V169", LILAC, 1, .32)]
    for i, (hour, title, account, color) in enumerate(events):
        y = 29 + i * 56
        schedule += [
            text(53, y+5, hour, 15, LILAC, "time", "end"), light(72, y, color, 4),
            text(94, y-1, title, 19, PAPER, "medium"), text(94, y+19, account, 14, color),
        ]
    return '<g transform="translate(24 0)">' + "".join(schedule) + '</g>'


def notes():
    rows = []
    for i, label in enumerate(("Send the brief", "Book the studio", "Confirm the shoot")):
        y = 41 + 48*i
        rows += [f'<circle cx="39" cy="{y-6}" r="10" stroke="{LILAC}" fill="none" stroke-width="1.4"/>',
                 text(64, y, label, 20, PAPER if i else LILAC, "medium")]
    return (''.join(rows) + line("M34 35l5 5Q46 29 55 22", MINT, 2.3)
            + line("M62 36Q129 33 201 34", MINT, 1.7))


def history():
    clips = [("1", "Friday at 6 PM"), ("2", "Gallery West"), ("3", "24 Park Street")]
    rows = []
    for i, (n, label) in enumerate(clips):
        y = 43 + i*50
        rows += [text(11, y, n, 17, GOLD, "italic"), text(41, y, label, 20, PAPER, "serif")]
    return (''.join(rows)
            + line("M192 22c21 0 19 18 19 41q0 23 17 23q-17 1-17 22c0 29 1 43-19 43", LILAC, 1.3)
            + line("M248 66h25l12 12v29h-37z M273 66v12h12 M256 85h21m-21 7h21m-21 7h14", GOLD, 1.7))


def shot():
    return (line("M19 41V13h27m207 0h28v28m0 88v28h-28m-207 0H19v-28", LILAC, 1.8)
            + centered(59, "London  →  Paris", 24)
            + text(56, 116, "09:24", 24, PAPER, "medium")
            + line("M118 84C49 71 14 129 85 133S158 70 77 85", GOLD, 1.7)
            + ''.join(f'<rect x="{162+13*i}" y="94" width="13" height="24" fill="{LILAC}" opacity="{(.54,.84,.38)[i%3]}"/>'
                      for i in range(7)))


def notify():
    return (line("M41 49H259", LILAC, 1, .39)
            + "".join(light(x, 49, MINT, 3) for x in (41, 95, 150, 205))
            + line("M250 49l7 7 15-18", MINT, 2.8)
            + centered(108, "212 tests passed.", 28)
            + centered(139, "Preview ready", 17, MINT, "medium"))


def dash():
    trace = "M6 125l11-6 9 3 12-4 10 8 9-5 8-2 9-16 8 11 10-69 8 30 6-5 9 35 8-11 7 13 9-8 13 16 14-6 9 6 14-3 9 9 8-4 14 2 18-4 13 5 17-4 14 3 8-2"
    return (f'<defs><linearGradient id="area" x2="0" y2="1"><stop stop-color="{GOLD}" stop-opacity=".38"/>'
            f'<stop offset="1" stop-color="{GOLD}" stop-opacity="0"/></linearGradient></defs>'
            + ''.join(line(f"M6 {y}h285", LILAC, .65, .28) for y in (45, 82, 119, 156))
            + f'<path d="{trace}V156H6Z" fill="url(#area)"/>'
            + line(trace, GOLD, 2) + light(92, 45) + light(290, 118, MINT)
            + text(290, 26, "API latency", 15, LILAC, "", "end")
            + text(92, 26, "642 ms", 16, GOLD, "medium", "middle")
            + text(290, 101, "124 ms", 18, MINT, "medium", "end"))


def case():
    grooves = "".join(f'<circle cx="111" cy="59" r="{i}"/>' for i in range(18, 39, 4))
    return (f'<g stroke="{LILAC}" stroke-width=".9" fill="none">{grooves}</g>'
            + line("M149 52h96v14h-11v14h-15V66h-16v9h-12v-9h-42M162 59h74", GOLD, 1.8)
            + centered(136, "BOOKINGS_READ", 19, PAPER, "mono"))


def plugins():
    return (centered(40, "“Switch Drop to Smart.”", 24, PAPER, "italic")
            + line("M19 102H125 M175 102H281", LILAC, 1.4, .8)
            + light(57, 102, GOLD, 2.5) + light(246, 102, GOLD, 2.5)
            + line("M125 102h8v-14h13v28h-13v-14m13-7h12m-12 14h12M157 87q26 15 0 30", GOLD, 2)
            + text(16, 145, "Your agent", 16, PAPER, "medium")
            + text(282, 145, "Whytap", 16, PAPER, "medium", "end"))


ILLUSTRATIONS = {
    "meetings": meetings, "drop": drop, "edit": edit, "translate": translate,
    "type-helper": type_helper, "subtitles": subtitles, "calendar": calendar, "notes": notes,
    "history": history, "shot": shot, "notify": notify, "dash": dash, "case": case, "plugins": plugins,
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
    if story.key == "agent":
        return agent_overview(story, phone)
    compact = len(story.lines) == 3
    w, h = (372, 371 if compact else 392) if phone else (750, 232)
    x = 23 if phone else 30
    art_x, art_y = (36, h - 228) if phone else (411, 29)
    title_size = 25 if phone else 28
    copy = text(x, 43 if phone else (58 if compact else 51), story.headline, title_size, PAPER, "serif")
    for index, row in enumerate(story.lines):
        y = (75 if phone else (94 if compact else 86)) + (21 if phone else 22) * index
        copy += text(x, y, row, 15 if phone else 16, "#edeaf8")
    down = story.chapter.startswith("#")
    y = h - 31 if phone else (187 if compact else 197)
    arrow = "M5 0V11M0 6l5 5 5-5" if down else "M0 10L10 0M1 0h9v9"
    copy += (f'<g transform="translate({x} {y-10})">{line(arrow, GOLD, 1.7)}</g>'
             + text(x+20, y, story.link, 15, GOLD, "medium"))
    art = f'<g id="art" transform="translate({art_x} {art_y})">{ILLUSTRATIONS[story.key]()}</g>'
    return frame(story, w, h, copy, art)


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
