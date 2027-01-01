"""Render the English README cards as standalone, theme-aware SVG images."""
from html import escape
from pathlib import Path
from xml.etree import ElementTree as ET

from readme_ink_art import illustration
from readme_panels import emit, ink_link, ink_picture

# Inline only the seven drawings each GitHub image needs. A README image can't
# depend on external <use> references, fonts, scripts or the page's theme CSS.
ET.register_namespace("", "http://www.w3.org/2000/svg")
ART = Path(__file__).with_name("readme_ink.svg")
MARKS = {mark.attrib["id"]: mark for mark in ET.parse(ART).getroot()}
HEADERS = {
    "translate": "globe", "type-helper": "keys", "subtitles": "chat",
    "calendar": "week", "notes": "notepad", "history": "timeglass",
    "shot": "photo", "notify": "chime", "dash": "dial", "case": "satchel",
    "plugins": "plug",
}

STYLE = """<style>
  :root {
    --paper:#fdfbf7; --edge:#e4dbce; --text:#241a35; --copy:#524b5e;
    --accent:#644096; --pen:#785497; --ink:#322348; --page:#fffdf7;
    --wash:#e6d9fa; --violet:#9975ce; --spot:#7748b1; --hatch:#7954a4;
  }
  @media (prefers-color-scheme:dark) {
    :root {
      --paper:#211e2b; --edge:#473d52; --text:#fffaf0; --copy:#e2dbe8;
      --accent:#d4b6ff; --pen:#ceaff4; --ink:#f0e7ff; --page:#272032;
      --wash:#4a3860; --violet:#9979cd; --spot:#d5acff; --hatch:#c9a8ee;
    }
  }
  text { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif; fill:var(--text) }
  .title,.quote { font-family:Georgia,"Times New Roman",serif; letter-spacing:-.025em }
  .quote { font-style:italic }
  .intro { fill:var(--copy) }
  .label,.result { font-weight:600; fill:var(--accent) }
  .mark { fill:none; stroke:var(--ink); stroke-width:1.8 }
  .hero { color:var(--pen); stroke-width:1.33 }
  .p { fill:var(--page) }
  .w { fill:var(--wash) }
  .v { fill:var(--violet) }
  .i { fill:var(--ink); stroke:none }
  .a { stroke:var(--spot); stroke-width:2; fill:none }
  .h { stroke:var(--hatch); stroke-width:.95; fill:none }
  .f { stroke:var(--ink); stroke-width:1.2; fill:none }
  .s { fill:var(--spot); stroke:none }
  .r { fill:var(--page); stroke:none }
</style>"""


def drawing(key, x, y, w, h, *, hero=False):
    # Edit's large quill and the small pencil for editing are separate drawings.
    if hero and key not in HEADERS:
        view_box, content = illustration(key)
        return (f'<svg class="hero" x="{x}" y="{y}" width="{w}" height="{h}" '
                f'viewBox="{view_box}">{content}</svg>')

    symbol = MARKS[HEADERS[key] if hero else key]
    image = ET.Element("svg", {
        "class": "hero mark" if hero else "mark", "viewBox": symbol.attrib["viewBox"],
        "x": str(x), "y": str(y), "width": str(w), "height": str(h),
    })
    image.extend(symbol)
    return ET.tostring(image, encoding="unicode")


def text(x, y, value, size, style=""):
    return f'<text class="{style}" x="{x}" y="{y}" font-size="{size}">{escape(value)}</text>'


def linked_note(key, href, symbol, title, title_width, lines, period=""):
    """Give each half its own GitHub link. Stack the pair in narrow columns."""
    w, h = (340, 163) if period else (340, 80)
    mark = drawing(symbol, 13, 12 if period else 15, 44 if period else 50,
                   44 if period else 50, hero=symbol == "agent")
    x, y = (66, 39) if period else (76, 31)
    parts = [mark, ink_link(x, y, title, title_width, 19)]
    if period:
        parts.append(f'<text x="325" y="38" class="intro" font-size="13" text-anchor="end">{escape(period)}</text>')
    for index, line in enumerate(lines):
        parts.append(text(16 if period else x, (78 if period else 62)+index*22, line, 15, "intro"))
    emit(key, f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"
     stroke-linecap="round" stroke-linejoin="round">
{STYLE}
{''.join(parts)}
</svg>
''')
    alt = ". ".join(filter(None, (title, period, " ".join(lines))))
    narrow = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"
    picture = ink_picture(key, alt, "49.5%", ((narrow, key, "100%"),))
    return f'<a href="{escape(href)}">{picture}</a>'


def balanced(value, count):
    """Break short phone headings and instructions without leaving an orphan word."""
    lines = []
    for remaining in range(count, 1, -1):
        target = len(value) / remaining
        spaces = [i for i, char in enumerate(value) if char == ' ']
        if not spaces:
            break
        split = min(spaces, key=lambda i: abs(i - target))
        lines.append(value[:split])
        value = value[split+1:]
    return [*lines, value]


def header(story, phone, w, x):
    edit = story.key == "edit"
    width = (100 if phone else 182) if story.key in ("edit", "drop") else (88 if phone else 148)
    art = drawing(story.key, w-x-width+5, 16 if phone else 21,
                  width, 84 if phone else 140, hero=True)
    y = 33 if phone else 42
    title = story.title + ("  ·  beta" if story.key == "type-helper" else "")
    parts = [
        art,
        f'<path d="M{x} {y-4}q13-3 23-1q-14 2-23 1" fill="var(--accent)"/>',
        text(x+31, y, title, 15, "label"),
    ]
    if phone:
        for i, line in enumerate(balanced(story.headline, 2)):
            parts.append(text(x, 65 + i*33, line, 27, "title"))
    else:
        parts.append(text(x, 91, story.headline, 38, "title"))

    if edit:
        lead, quote, instruction = story.lines
        parts.append(text(x, 128, lead, 15 if phone else 16.5, "intro"))
        parts.append(text(x, 157 if phone else 161, quote, 20 if phone else 25, "quote"))
        # Ink underline under “Tuesday” in the sample dictation.
        pos = "translate(140 160) scale(.82)" if phone else "translate(185 164)"
        parts.append(f'<path transform="{pos}" d="M0 5Q34 0 90 3Q48 3 7 7" '
                     f'stroke="var(--pen)" stroke-width="1.6" fill="none"/>')
        intro = balanced(instruction, 2) if phone else [instruction]
        start = 190 if phone else 201
    else:
        intro = balanced(" ".join(story.lines), 3) if phone else story.lines
        start = 128 if phone else 127
    leading = 21 if phone else 24
    for i, line in enumerate(intro):
        parts.append(text(x, start + i*leading, line, 15 if phone else 16.5, "intro"))
    divider = start + (len(intro)-1)*leading + (23 if phone else 31)
    parts.append(f'<path d="M{x} {divider}H{w-x}" stroke="var(--pen)" stroke-opacity=".26"/>')
    return parts, divider


def example_card(story, phone):
    w, x, cols = (360, 19, 1) if phone else (720, 33, 2)
    parts, divider = header(story, phone, w, x)
    y = divider + (21 if phone else 28)
    for i, (symbol, topic, example) in enumerate(story.cases):
        left = x + (i % cols)*343
        tx = left + (49 if phone else 54)
        size = 39 if phone else 43
        lines = example.splitlines()
        parts.append('<g class="case">')
        parts.append(drawing(symbol, left-1, y-3, size, size))
        parts.append(text(tx, y+13, topic, 15 if phone else 16, "label"))
        for j, value in enumerate(lines):
            style = "result" if value.startswith("→") else "example"
            parts.append(text(tx, y+36+j*(20 if phone else 22), value, 15 if phone else 16, style))
        parts.append('</g>')
        if phone:
            y += 55 + (len(lines)-1)*20
        elif i % 2:
            y += 88

    if story.settings:
        parts.append(f'<path d="M{x} {y}H{w-x}" stroke="var(--pen)" stroke-opacity=".26"/>')
        y += 26
        for i in range(0, len(story.settings), cols):
            row = story.settings[i:i+cols]
            for col, (title, lines) in enumerate(row):
                left = x + col*343
                parts.append(text(left, y, title, 14 if phone else 15, "label"))
                for j, value in enumerate(lines, 1):
                    parts.append(text(left, y+j*20, value, 14 if phone else 15, "intro"))
            y += max(len(lines) for _, lines in row)*20 + 30

    baseline = y + (14 if phone else 9)
    h = baseline + (24 if phone else 30)
    parts.append(ink_link(x, baseline, story.link, story.link_width))
    copy = "\n".join(parts)
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"
     stroke-linecap="round" stroke-linejoin="round">
<title>{escape(story.title)} — {escape(story.headline)}</title>
<desc>{escape(' '.join(story.lines))} {escape(story.description)}</desc>
{STYLE}
<defs>
  <radialGradient id="tint" cx=".92" cy=".01" r=".5">
    <stop stop-color="var(--pen)" stop-opacity=".1"/>
    <stop offset="1" stop-color="var(--pen)" stop-opacity="0"/>
  </radialGradient>
</defs>
<rect x=".5" y=".5" width="{w-1}" height="{h-1}" rx="16" fill="var(--paper)"/>
<rect x=".5" y=".5" width="{w-1}" height="{h-1}" rx="16" fill="url(#tint)" stroke="var(--edge)"/>
<g id="copy">
{copy}
</g>
</svg>
'''
