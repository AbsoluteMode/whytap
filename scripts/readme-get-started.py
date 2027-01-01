#!/usr/bin/env python3
"""Draw the responsive first-launch guide and keep its accessible text in sync."""
import argparse
from html import escape
from pathlib import Path
from readme_figures import figure
from readme_panels import dark_rules, ink_link, ink_picture, svg

ROOT = Path(__file__).resolve().parents[1]
ART = Path("docs/assets/readme/edge")
# GitHub adds a sidebar at 768px, leaving a narrower column for the README.
COMPACT = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"

DMG_URL = "https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"

# Match the order in the first-run tour. Asterisks highlight actions in the UI.
TOUR = ("Use *Continue* to browse the tour.", "Set up only the tools you want.")
TOOLS = (
    ("drop", "Drop",
     ("Hold *Space* in a text field.",
      "Dictate a reply, a long note,",
      "or a prompt for your agent.",
      "Release to insert the text.")),
    ("meetings", "Meeting Notes",
     ("When a call starts, choose",
      "*Take notes* to record it.",
      "Open *Notes* for the transcript",
      "or a recap with next steps.")),
    ("agent", "Agent",
     ("Tap *Right Command* to type",
      "or hold it to speak. Ask a",
      "quick question or give Agent",
      "a task across several apps.")),
)

# Match the guide order. Each mode has its own speech and LLM requirements.
MODELS = (
    ("Drop Fast", True, False),
    ("Drop Smart", True, True),
    ("Edit", True, True),
    ("Meeting Transcribe", True, False),
    ("Meeting Notes", True, True),
    ("Agent Text", False, True),
    ("Agent Voice", True, True),
)
# The version badge identifies the first release with on-device text processing.
LOCAL_LLM_VERSION = "3.0"
MODEL_SOURCES = (
    ("BYOK", True, True, "Your provider’s API key"),
    ("On this Mac", True, LOCAL_LLM_VERSION, "Speech on Apple Silicon"),
    ("Self-hosted", True, True, "OpenAI-compatible server"),
)

MODEL_GUIDES = (
    ("On-device processing", (
        (f"*Whytap {LOCAL_LLM_VERSION}* supports a local LLM for", "*Drop Smart* and *Edit* on compatible Macs."),
        ("For offline speech, choose *On this Mac*", "to download Parakeet Ultra."),
    )),
    ("Prefer your own server?", (
        ("Run Ollama or LM Studio.", "Open *Settings → Models & keys*."),
        ("Add it under *API keys → Custom server*.",),
        ("In *Models → Advanced*, choose it for", "*Drop Smart → Text* and for *Edit*."),
    )),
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
""" + dark_rules("""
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
""", target_dark=True) + """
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


def line(x, y, text, size, style="note", align="start"):
    content = "".join(f'<tspan class="strong">{escape(part)}</tspan>' if n % 2 else escape(part)
                      for n, part in enumerate(text.split("*")))
    return (f'<text x="{x}" y="{y}" text-anchor="{align}" font-size="{size}" '
            f'class="{style}">{content}</text>')


def guide(compact):
    w, h = (315, 451) if compact else (690, 270)
    parts = ["<style>.strong {fill:var(--ink);font-weight:600}</style>", frame(w, h)]
    for i, text in enumerate(TOUR if compact else [" ".join(TOUR)]):
        parts.append(line(w/2, (28+i*19 if compact else 34), text, 13.5 if compact else 15,
                          "note", "middle"))
    for i, (slug, title, action) in enumerate(TOOLS):
        if compact:
            cx, cy = 50, 131+i*128
            scale = .29 if slug == "drop" else .55
            x, y, align = 96, cy-34, "start"
            parts.append(rule(18, cy-64, 279))
        else:
            cx, cy, scale = 115+i*230, 102, .71
            x, y, align = cx, 166, "middle"
        parts.append(f'<g transform="translate({cx} {cy}) scale({scale}) translate(-128 -64)">'
                     f'{figure(slug, target_dark=True)}</g>')
        parts.append(line(x, y, title, 17 if compact else 18, "title", align))
        for j, text in enumerate(action):
            parts.append(line(x, y+23+j*18, text, 13.5 if compact else 14, "note", align))
    return svg(w, h, "\n".join(parts), header=True)


def frame(w, h):
    return f'<rect class="paper" x=".5" y=".5" width="{w-1}" height="{h-1}" stroke="var(--line)" rx="14"/>'


def rule(x, y, width):
    return f'<path stroke="var(--line)" d="M{x} {y}h{width}"/>'


def requirement_mark(x, y, needed):
    if isinstance(needed, str):
        return (f'<rect x="{x-21}" y="{y-10}" width="42" height="20" rx="6" class="wash"/>'
                + line(x, y+4, f"v{needed}", 12.5, "strong", "middle"))
    if not needed:
        return f'<path d="M{x-5} {y}h10" class="ink" opacity=".45"/>'
    return (f'<g transform="translate({x} {y})"><circle r="10" class="wash"/>'
            '<path class="ink violet" stroke-width="2" d="M-4 0l3 3 5.5-6"/></g>')


def requirements(compact):
    w = 315 if compact else 690
    columns = (212, 272) if compact else (475, 615)
    parts = ["""<style>
  .strong {fill:var(--ink);font-weight:600}
  .mode {fill:var(--ink);letter-spacing:-.15px;font-weight:500}
</style>"""]

    def section(y, title, rows):
        parts.append(line(20, y+34, title, 17 if compact else 19, "title"))
        for x, label in zip(columns, ("Speech", "LLM")):
            parts.append(line(x, y+33, label, 13 if compact else 14, "strong", "middle"))
        y += 52
        for row in rows:
            y = model_row(y, *row)
        return y

    def model_row(y, label, speech, llm, detail=None):
        stacked = compact and detail is not None
        row_height = (50 if stacked else 34) if compact else 36
        parts.append(rule(20, y, w-40))
        center = y + row_height//2
        parts.append(line(20, center-4 if stacked else center+5, label, 13.5 if compact else 15, "mode"))
        if detail:
            parts.append(line(20 if stacked else 166, center+13 if stacked else center+5,
                              detail, 12 if compact else 14, "note"))
        parts.append(requirement_mark(columns[0], center, speech))
        parts.append(requirement_mark(columns[1], center, llm))
        return y + row_height

    y = section(0, "What you need", MODELS)
    parts.append(rule(20, y, w-40))
    y = section(y, "Model sources", MODEL_SOURCES)
    parts.append(rule(20, y, w-40))
    for title, steps in MODEL_GUIDES:
        y += 30
        parts.append(line(20, y, title, 15 if compact else 17, "title"))
        for step in steps:
            for phrase in step if compact else [" ".join(step)]:
                y += 18 if compact else 21
                parts.append(line(20, y, phrase, 13 if compact else 14, "note"))
    height = y + 20
    return svg(w, height, "\n".join([frame(w, height), *parts]), header=True)


def requirements_alt():
    sentences = ["What you need."]
    for feature, speech, llm in MODELS:
        models = [name for name, needed in (("a speech model", speech), ("an LLM", llm)) if needed]
        sentences.append(f"For {feature}, use {' and '.join(models)}.")
    sentences.append("Model sources.")
    for label, speech, llm, detail in MODEL_SOURCES:
        if isinstance(llm, str):
            sentences.append(f"{label} — {detail}. Local LLM in Whytap {llm}.")
        else:
            coverage = [name for name, available in (("Speech", speech), ("LLM", llm)) if available]
            sentences.append(f"{label} — {' and '.join(coverage)}. {detail}.")
    for title, steps in MODEL_GUIDES:
        sentences.append(title if title.endswith("?") else title + ".")
        sentences.extend(" ".join(step).replace("*", "") for step in steps)
    return " ".join(sentences)


def install_row(dmg, compact):
    """Only the DMG is a button. The Homebrew label introduces GitHub's copyable code block."""
    w = 315 if compact else 690
    if dmg:
        h = 54 if compact else 64
        label = "Download DMG"
        backdrop = f'<rect x=".5" y=".5" width="{w-1}" height="{h-1}" rx="12" class="face"/>'
        arrow = (f'<path transform="translate({w-26} {h//2})" stroke-width="1.8" '
                 'd="M0 -8V3M-5 -2L0 3L5 -2M-8 4V7Q-8 9 -6 9H6Q8 9 8 7V4"/>')
        if not compact:
            backdrop += '<g stroke="currentColor" fill="none" opacity=".28" stroke-width=".8">' + "".join(
                f'<path d="M285 32C360 32 370 {32+k} 418 {32+k}S473 {32-k*2} 514 {32-k*2}S555 32 624 32"/>'
                for k in range(-8, 11, 2)) + '</g>'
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
        h = 30 if compact else 34
        label = "Homebrew"
        backdrop = (f'<path stroke="currentColor" opacity=".32" '
                    f'd="M{186 if compact else 226} {h//2}H{w}"/>')
        arrow = ""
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
    art_x, label_x = (46, 96) if compact else (62, 123)
    scale = (.74 if compact else 1) if dmg else (.64 if compact else .8)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
<style>
  svg {{color:#7052ae}}
  .face {{fill:#f0ebff;stroke:#cfc2f2}}
  .ink {{fill:{"#ece5ff" if dmg else "#f0ecfa"}}}
  .bright {{stroke:#492988}}
  text {{fill:#28203e;font:600 {15 if compact else 17}px -apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif;letter-spacing:-.3px}}
  @media (prefers-color-scheme:dark) {{
    svg {{color:#b9a7f4}}
    .face {{fill:#26213f;stroke:#54457e}}
    .ink {{fill:#292440}}
    .bright {{stroke:#f0eaff}}
    text {{fill:#f4f0ff}}
  }}
</style>
<defs><pattern id="lines" width="3" height="3" patternUnits="userSpaceOnUse" patternTransform="rotate(28)">
  <rect width="3" height="3" class="ink"/><path d="M1 0V3" stroke="currentColor" stroke-width=".65" opacity=".68"/>
</pattern></defs>
{backdrop}
<g fill="none" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" stroke-linecap="round">
  <g transform="translate({art_x} {h//2}) scale({scale})">{left}
    <g transform="translate(28 0)">{symbol}
    </g>
  </g>
{arrow}
</g>
<text x="{label_x}" y="{h//2+(5 if compact else 6)}">{label}</text>
</svg>
"""


def picture(name, alt, *, target_dark=False):
    # Use the header's explicit dark palette when WebKit loads a new SVG on resize.
    dark = ""
    if target_dark:
        media = ", ".join(f"{q} and (prefers-color-scheme: dark)" for q in COMPACT.split(", "))
        dark = f"""
  <source media="{media}" srcset="{ART}/{name}-phone.svg?theme=dark#dark">
  <source media="(prefers-color-scheme: dark)" srcset="{ART}/{name}-wide.svg?theme=dark#dark">"""
    return f"""<picture>{dark}
  <source media="{COMPACT}" srcset="{ART}/{name}-phone.svg">
  <img src="{ART}/{name}-wide.svg" width="100%" alt="{escape(alt)}">
</picture>"""


HELP_TITLE = "Something not working?"
HELP_LINES = (
    "Tell us what went wrong, anytime.",
    "Share a screenshot, report a bug,",
    "or suggest a feature.",
)
HELP_ACTION = "Talk to the agent"
# GitHub drops CSS margins. The card carries the gutter inside its SVG so
# both visible panels fill the same share of the row and sit flush outside.
HELP_PANEL_PERCENT = 49


def help_card(compact):
    if compact:
        w, h, scale = 318, 211, 1
        width, height = w, h + 6
        x, label_y, title_y, copy_y, link_y = 21, 30, 73, 99, 178
    else:
        # Match the 1008×844 browser window at half scale.
        w, h, scale = 504, 422, 1.3
        width = round(w * (100 - HELP_PANEL_PERCENT) / HELP_PANEL_PERCENT, 3)
        height = h
        x, label_y, title_y, copy_y, link_y = 29, 50, 118, 157, 269
    copy = "".join(f'<text x="{x}" y="{copy_y+i*(18 if compact else 24)}" class="body" '
                   f'font-size="{14 if compact else 17}">{escape(line)}</text>'
                   for i, line in enumerate(HELP_LINES))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="0 0 {width} {height}" id="dark">
{DEFS}
<style>
  :root {{ --accent:#6648b1 }}
  @media (prefers-color-scheme:dark) {{ :root {{ --accent:#c7aff9 }} }}
  svg:target {{ --accent:#c7aff9 }}
</style>
<defs>
  <clipPath id="card"><rect width="{w}" height="{h}" rx="8"/></clipPath>
</defs>
<rect x=".5" y=".5" width="{w-1}" height="{h-1}" class="paper" rx="8"/>
<g clip-path="url(#card)">
<g transform="scale({scale})">
<use href="#sky" transform="translate({x+18} {label_y})"/>
<g transform="translate({x+16} {label_y}) rotate(-8)" class="ink">
  <path class="foil" fill="url(#hatch)" d="M-2-5H7Q13-5 13 1V6Q13 10 9 11V15L3 11H-2Q-7 11-7 6V1Q-7-5-2-5Z"/>
  <path class="wash" d="M-7-12H1Q8-12 8-5V0Q8 6 1 6H-4L-11 11V5Q-14 4-14 0V-6Q-14-12-7-12Z"/>
  <path class="foil" stroke-width="1.65" d="M-6-6C-6-10 1-10 0-6Q0-5-2-4Q-3-3-3-2M-3 1V1.3"/>
</g>
<text x="{x+41}" y="{label_y+5}" class="strong" font-size="{15 if compact else 17}">Help Center</text>
<text x="{x}" y="{title_y}" class="title" font-size="{22 if compact else 27}">{HELP_TITLE}</text>
{copy}
{ink_link(x, link_y, HELP_ACTION, 136 if compact else 159, 18 if compact else 21)}
</g>
</g>
</svg>
"""


def help_link():
    alt = " ".join(("Help Center.", HELP_TITLE, *HELP_LINES, HELP_ACTION + "."))
    demo = ART.parent / "demo-ask"
    still = f"{demo}-still.webp"
    reduced = ", ".join(f"(prefers-reduced-motion: reduce) and {q}" for q in COMPACT.split(", "))
    # GitHub underlines even a single space between images inside a link.
    card = ink_picture("help-card-wide", alt, f"{100-HELP_PANEL_PERCENT}%",
                       sizes=((COMPACT, "help-card-phone", "100%"),), header=True)
    preview = (f'<picture><source media="{reduced}" srcset="{still}" width="100%">'
               f'<source media="(prefers-reduced-motion: reduce)" srcset="{still}">'
               f'<source media="{COMPACT}" srcset="{demo}.webp" width="100%">'
               f'<img src="{demo}.webp" width="{HELP_PANEL_PERCENT}%" align="absmiddle" loading="lazy" '
               'alt="Demo of the Help Center agent drafting a GitHub feature request for a Qwen provider."></picture>')
    return f'<p align="center">\n  <a href="https://whytap.ai/help/">{card}{preview}</a>\n</p>'


def files():
    for layout in ("wide", "phone"):
        compact = layout == "phone"
        yield ART / f"download-dmg-{layout}.svg", install_row(dmg=True, compact=compact)
        yield ART / f"homebrew-label-{layout}.svg", install_row(dmg=False, compact=compact)
        yield ART / f"start-{layout}.svg", guide(compact)
        yield ART / f"models-{layout}.svg", requirements(compact)
        yield ART / f"help-card-{layout}.svg", help_card(compact)
    guide_text = list(TOUR)
    for _, title, action in TOOLS:
        guide_text.extend([title + ".", *action])
    alt = " ".join(guide_text).replace("*", "")
    path = Path("README.md")
    text = (ROOT / path).read_text()
    heading = text.index("## Get started\n")
    boundary = text.index("\n## ", heading)
    start = text.index("\n\n", heading, boundary) + 2
    end = text.index("</p>", text.index('href="https://whytap.ai/help/"', start, boundary), boundary) + len("</p>")
    dmg = picture("download-dmg", "Download the DMG. Open it and drag Whytap to Applications.")
    button = f'<p align="center">\n<a href="{DMG_URL}">{dmg}</a>\n</p>'
    command = "```sh\nbrew install absolutemode/tap/whytap\n```"
    block = "\n\n".join((button, picture("homebrew-label", "Homebrew"), command,
                         picture("start", alt, target_dark=True),
                         picture("models", requirements_alt(), target_dark=True), help_link()))
    yield path, text[:start] + block + text[end:]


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
