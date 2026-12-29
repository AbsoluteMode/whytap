#!/usr/bin/env python3
"""Draw the responsive first-launch guide and keep its accessible text in sync."""
import argparse
from html import escape
from pathlib import Path
from readme_panels import disclosure

ROOT = Path(__file__).resolve().parents[1]
ART = Path("docs/assets/readme/edge")
# GitHub adds a sidebar at 768px, leaving a narrower column for the README.
COMPACT = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"

DMG_URL = "https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"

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


# Each diagram shows the part of the first-launch screen that the reader uses.
# WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md
# Titles and captions are shared with the accessible description in the README.
WALKTHROUGH = (
    ("Pick a language", ("Type a language or click a country", "on the globe."),
     "If available, Auto-detect any language lets Whytap choose for you."),
    ("Set up speech", ("Pick one speech source. On Intel,", "you start at the key field."),
     "Choose API keys, paste your speech key and press Return. For your own server, choose "
     "Self-hosted under the key field, enter the base URL, optional key and transcription model. "
     "On Apple Silicon, On this Mac downloads the model for offline speech."),
    ("Allow access", ("Follow the macOS prompts. Enable", "Input Monitoring only if asked."),
     "Allow Keyboard Control and Microphone."),
    ("Try Drop", ("Click the test field. Hold Space to", "dictate, then release to insert text."),
     "Once the text appears, choose Continue."),
    ("Language model", ("For Smart, Edit, Translate and", "meeting summaries."),
     "Select Drop Smart or Edit, then Add a model. Paste your API key and press Return. "
     "Select Next to keep the recommended model or Choose model to pick another. "
     "For basic dictation, select Drop Fast and Continue. To set up Agent separately, "
     "open Settings → Features → Agent, choose a model that supports tools and turn on Agent."),
    ("Open Edge", ("Hover over the light at the edge", "of your screen."),
     "Choose Finish."),
)

WALK_STYLE = """
<style>
  .pane {fill:#fff;stroke:#e0dce9}
  .chrome {fill:#a393c3}
  .cap {fill:#282239;stroke:#403560}
  .captext {fill:#fff;font-weight:600}
  .cue {fill:#6443bc;font-weight:600}
  .input {fill:#fff;stroke:#dcd7ec}
  .pointer {fill:#282239;stroke:#fff;stroke-width:1.3;stroke-linejoin:round}
  .number {fill:#6544bb;font:600 13px ui-monospace,Menlo,monospace}
  @media (prefers-color-scheme:dark) {
    .pane {fill:#1d1d2a;stroke:#353448}
    .chrome {fill:#b39fef}
    .cap {fill:#e8e1ff;stroke:#f2efff}
    .captext {fill:#26203d}
    .cue,.number {fill:#c7b6ff}
    .input {fill:#101118;stroke:#383549}
    .pointer {fill:#fff;stroke:#19142a}
  }
</style>
<defs>
  <path id="cursor" class="pointer" d="M0 0L3 19L7 14L11 21L15 19L11 12L18 11Z"/>
  <path id="right" d="M-6 0H5M0 -5L5 0L0 5" stroke-width="1.6" stroke-linecap="round"
        stroke-linejoin="round" fill="none"/>
</defs>"""


def label(x, y, value, style="body", size=14, anchor="start", *, caret=False):
    cursor = '<tspan class="cue" font-weight="400" dx="1">│</tspan>' if caret else ""
    return (f'<text x="{x}" y="{y}" class="{style}" text-anchor="{anchor}" '
            f'font-size="{size}">{escape(value)}{cursor}</text>')


def pill(x, y, w, value, primary=False):
    bg, ink = ("cap", "captext") if primary else ("input", "strong")
    return (f'<rect class="{bg}" x="{x}" y="{y}" width="{w}" height="28" rx="14"/>'
            + label(x+w/2, y+19, value, ink, 13.5, "middle"))


def language_scene():
    meridians = "".join(f'<ellipse rx="{r}" ry="35"/>' for r in (9, 17, 25, 31))
    parallels = "".join(f'<ellipse rx="{(35**2-y**2)**.5:.1f}" ry="4.5" cy="{y}"/>'
                        for y in range(-28, 29, 7))
    return f"""
<g transform="translate(49 44)">
  <use href="#sky" transform="scale(.65 .78)"/>
  <g class="ink" transform="rotate(-22)">
    <circle r="35" class="wash"/>
    <g class="foil" stroke-width=".68">{meridians}{parallels}</g>
    <path d="M0 -39V39M-35 0H35" stroke-width=".85"/>
    <path class="foil" d="M-34 -12C-76 9 53 28 47 3Q46 -3 33 -6" stroke-dasharray="2 3"/>
  </g>
  <circle cx="15" cy="-10" r="8" class="tint" opacity=".35"/>
  <circle cx="15" cy="-10" r="4" class="tint" stroke="#fff"/>
  <use href="#cursor" transform="translate(18 -7)"/>
</g>
<rect x="113" y="10" width="208" height="39" rx="19.5" class="input"/>
{label(129, 35, 'English', 'strong', 15, caret=True)}
<circle cx="301" cy="29.5" r="13" class="wash"/>
<use href="#right" x="301" y="29.5" class="foil"/>
{label(217, 72, 'Auto-detect any language →', 'cue', 13.5, 'middle')}"""


def speech_scene():
    return f"""
<g class="ink" transform="translate(27 29) rotate(-37)">
  <path class="wash" d="M-2 -4H22V5H17V1H13V4H8V1H-2A11 11 0 1 1 -2 -4Z"/>
  <circle cx="-14" cy="-2" r="3.7"/>
  <path class="foil" d="M-1 -1.5H19M-18 5A9 9 0 0 0 -6 5"/>
</g>
{label(63, 14, 'API keys', 'strong', 15)}
<rect x="63" y="22" width="258" height="31" rx="15.5" class="input"/>
{label(76, 42, 'Paste your speech key', 'body', 13.5)}
{pill(248, 23.5, 71, 'Return', True)}
<path class="thread" opacity=".28" d="M1 65H324M1 132H324"/>
<g class="ink" transform="translate(13 79)">
  <rect width="30" height="13" rx="4" class="wash"/>
  <rect width="30" height="13" y="17" rx="4" class="wash"/>
  <path class="foil" d="M5 6.5H12M5 23.5H12M24 6.5H25M24 23.5H25" stroke-width="2"/>
  <use href="#cursor" transform="translate(21 21) scale(.8)"/>
</g>
{label(63, 86, 'API keys  →  Self-hosted', 'strong', 15)}
{label(63, 105, 'Click the server icon below the key field.', 'body', 13.5)}
{label(63, 122, 'Enter the base URL and model name.', 'body', 13.5)}
<g transform="translate(30 163) scale(.49)">{laptop()}</g>
{label(63, 155, 'On this Mac', 'strong', 15)}
{label(161, 155, 'Apple Silicon', 'cue', 12.5)}
{label(63, 175, 'One download enables offline dictation.', 'body', 13.5)}"""


def model_scene():
    # Onboarding sets the shared text model. Agent has its own model picker in Features.
    orbit = "".join(f'<ellipse cx="10" rx="7.3" ry="3" transform="rotate({angle}) rotate(30 10 0)"/>'
                    for angle in range(0, 360, 18))
    return f"""
{pill(2, 1, 91, 'Drop Smart')}
{label(106, 20, 'or', 'body', 13, 'middle')}
{pill(119, 1, 42, 'Edit')}
<use href="#right" class="foil" x="176" y="15"/>
{pill(191, 1, 132, 'Add a model', True)}
<g transform="translate(0 38)">
<rect x="2" y="6" width="159" height="34" rx="17" class="input"/>
{label(18, 28, 'Paste API key', 'body', 13.5)}
<g class="ink" transform="translate(136 23)">
  <rect x="-12" y="-10" width="24" height="20" rx="5" class="wash" stroke="none"/>
  <path d="M6 -4V0Q6 2 4 2H-6M-3 -1L-6 2L-3 5" stroke-width="1.45"/>
</g>
<use href="#right" class="foil" x="176" y="23"/>
<rect x="191" y="6" width="132" height="34" rx="17" class="wash foil" stroke-width="1.25"/>
{label(203, 28, 'Choose model', 'strong', 13)}
<path d="M302 21L306 25L310 21" fill="none" class="foil" stroke-width="1.8"
      stroke-linecap="round" stroke-linejoin="round"/>
<use href="#cursor" transform="translate(284 32) scale(.83)"/>
<path class="thread" opacity=".28" d="M1 56H324"/>
<g class="ink" transform="translate(21 85)">
  <circle r="17" class="wash" stroke="none"/>
  <g class="foil" stroke-width=".9">{orbit}</g>
</g>
{label(50, 80, 'Settings', 'strong', 14)}
{label(129, 80, 'Features', 'strong', 14)}
{label(210, 80, 'Agent', 'cue', 14)}
<path d="M114 71L118 75L114 79M195 71L199 75L195 79" class="ink foil" stroke-width="1.5"/>
<rect x="289" y="66" width="32" height="18" rx="9" class="tint"/>
<circle cx="312" cy="75" r="7" fill="#fff"/>
{label(50, 100, 'Choose a model that supports tools.', 'body', 13.5)}
</g>"""


def access_scene():
    return f"""
<g class="ink" transform="translate(5 7)">
  <rect x="0" y="1" width="30" height="20" rx="4" class="wash"/>
  <path d="M5 7H26M5 11H26" stroke-dasharray="1 4" stroke-width="1.8"/>
  <path class="foil" d="M10 16H20" stroke-width="1.8"/>
</g>
{pill(57, 4, 212, 'Allow Keyboard Control', True)}
<g transform="translate(20 58) scale(.35)">{microphone()}</g>
{pill(57, 44, 212, 'Allow Microphone', True)}"""


def drop_scene():
    wave = "".join(f'<path d="M230 22C247 22 250 {22+n} 263 {22+n}S283 {22-2*n} 295 {22-2*n}S303 22 313 22"/>'
                   for n in range(-4, 6, 2))
    return f"""
<rect class="input" x="1" y="1" width="323" height="91" rx="13"/>
{label(15, 27, 'Hold')}
<rect x="52" y="11" width="59" height="23" rx="5" class="wash"/>
<path d="M54 33H109" class="foil"/>
{label(81, 27, 'Space', 'strong', 13.5, 'middle')}
{label(119, 27, 'and speak')}
<g fill="none" stroke-width=".94" class="foil">{wave}</g>
<path class="thread" opacity=".27" d="M1 44H324"/>
{label(15, 74, 'Let’s meet at three.', 'label', 16, caret=True)}
{pill(208, 54, 105, 'Continue  →', True)}"""


def finish_scene():
    return f"""
<g class="ink" transform="translate(8 7)">
  <rect class="wash" x="6" width="116" height="73" rx="7"/>
  <rect class="plate" x="10" y="4" width="108" height="65" rx="4"/>
  <path class="wash" d="M55 4H73V6Q73 8 71 8H57Q55 8 55 6Z"/>
  <path class="wash" d="M0 73H128L124 77H4Z"/>
  <path class="foil" opacity=".42" d="M10 52Q40 12 70 43T118 34M10 56Q40 16 70 47T118 38"/>
  <rect x="105" y="15" width="26" height="42" rx="13" class="tint" opacity=".13" stroke="none"/>
  <path class="foil" stroke-width="4" d="M116 23V47"/>
  <use href="#cursor" transform="translate(111 36) scale(.88)"/>
</g>
{label(235, 32, 'You’re all set.', 'strong', 16, 'middle')}
{pill(177, 46, 116, 'Finish  ✓', True)}"""


def walkthrough(compact):
    # On phones the controls follow the instruction. On desktop they sit beside it.
    width = 315 if compact else 690
    x, rail = (38, 19) if compact else (58, 30)
    scenes = [(language_scene, 88), (speech_scene, 188), (access_scene, 76),
              (drop_scene, 94), (model_scene, 145), (finish_scene, 92)]
    pieces = []
    top = 10
    last = None
    for i, ((title, lines, _), (scene, h)) in enumerate(zip(WALKTHROUGH, scenes), 1):
        # The compact layout takes the full width below the caption, leaving
        # room for key labels. The desktop timeline runs between the captions.
        scale = .81 if compact else 1
        left, span = (14, 287) if compact else (315, 357)
        window_top = top + (74 if compact else 6)
        window_h = round((h + 40) * scale)
        origin = top + 18 if compact else window_top + window_h//2 - 21
        if last is not None:
            if compact:
                pieces.append(f'<path class="thread" opacity=".28" stroke-dasharray="2 3" '
                              f'd="M{rail} {top+1}V{origin-12}"/>')
            else:
                pieces.append(f'<path class="thread" stroke-dasharray="2 4" opacity=".7" '
                              f'd="M{rail} {last+15}V{origin-15}"/>')
        pieces.append(f'<circle cx="{rail}" cy="{origin}" r="{11 if compact else 14}" class="wash"/>')
        pieces.append(label(rail, origin+4.5, str(i), "number", 13, "middle"))
        pieces.append(label(x, origin+5.5, title, "title", 16 if compact else 18))
        for n, line in enumerate(lines):
            pieces.append(label(x, origin+27+n*18, line, "body", 13 if compact else 14))
        # A softly lit inset for each part of the app. The window controls
        # stay subdued so the actual action is the highest-contrast element.
        dots = "".join(f'<circle cx="{cx}" cy="13" r="3" class="chrome" opacity="{o}"/>'
                       for cx, o in [(16, .85), (26, .57), (36, .35)])
        inset = (span - 325 * scale) / 2
        pieces.append(f'''<g transform="translate({left} {window_top})">
  <rect width="{span}" height="{window_h}" class="pane" rx="12"/>
  <g transform="scale({scale})">{dots}</g>
  <g transform="translate({inset:.1f} {25*scale}) scale({scale})">{scene()}</g>
</g>''')
        last = origin
        top = window_top + window_h + (7 if compact else 6)
    height = top + 9
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
             f'viewBox="0 0 {width} {height}">', DEFS, WALK_STYLE,
             f'<rect x=".5" y=".5" width="{width-1}" height="{height-1}" class="paper" rx="14"/>',
             *pieces, "</svg>"]
    return "\n".join(parts) + "\n"


def picture(name, alt):
    return f"""<picture>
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


def help_card(compact):
    # Match the adjacent demo window on wide screens. Stack on narrow ones.
    w, h = (328, 211) if compact else (400, 338)
    x, top = (21, 30) if compact else (30, 53)
    title_y, copy_y, button_y = (73, 99, 155) if compact else (124, 163, 251)
    copy = "".join(f'<text x="{x}" y="{copy_y+i*(18 if compact else 24)}" class="body" '
                   f'font-size="{14 if compact else 17}">{escape(line)}</text>'
                   for i, line in enumerate(HELP_LINES))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
{DEFS}
<defs>
  <linearGradient id="violet" x2="1" y2="1">
    <stop stop-color="#7753ea"/><stop offset="1" stop-color="#5732da"/>
  </linearGradient>
</defs>
<rect x=".5" y=".5" width="{w-1}" height="{h-1}" class="paper" rx="14"/>
<use href="#sky" transform="translate({x+18} {top})"/>
<g transform="translate({x+16} {top}) rotate(-8)" class="ink">
  <path class="foil" fill="url(#hatch)" d="M-2-5H7Q13-5 13 1V6Q13 10 9 11V15L3 11H-2Q-7 11-7 6V1Q-7-5-2-5Z"/>
  <path class="wash" d="M-7-12H1Q8-12 8-5V0Q8 6 1 6H-4L-11 11V5Q-14 4-14 0V-6Q-14-12-7-12Z"/>
  <path class="foil" stroke-width="1.65" d="M-6-6C-6-10 1-10 0-6Q0-5-2-4Q-3-3-3-2M-3 1V1.3"/>
</g>
<text x="{x+41}" y="{top+5}" class="strong" font-size="{15 if compact else 17}">Help Center</text>
<text x="{x}" y="{title_y}" class="title" font-size="{22 if compact else 27}">{HELP_TITLE}</text>
{copy}
<g transform="translate({x} {button_y}) scale({.92 if compact else 1})">
  <rect width="192" height="44" rx="22" fill="url(#violet)"/>
  <text x="19" y="28" fill="white" font-size="16" font-weight="600">{HELP_ACTION}</text>
  <path d="M160 27L170 17M160 17H170V27" stroke="white" stroke-linecap="round"
        stroke-linejoin="round" stroke-width="1.8" fill="none"/>
</g>
</svg>
"""


def help_link():
    alt = escape(" ".join(("Help Center.", HELP_TITLE, *HELP_LINES, HELP_ACTION + ".")))
    demo = ART.parent / "demo-ask"
    still = f"{demo}-still.webp"
    reduced = ", ".join(f"(prefers-reduced-motion: reduce) and {q}" for q in COMPACT.split(", "))
    # GitHub underlines even a single space between images inside a link.
    card = (f'<picture><source media="{COMPACT}" srcset="{ART}/help-card-phone.svg" width="100%">'
            f'<img src="{ART}/help-card-wide.svg" alt="{alt}" width="49.5%" align="absmiddle"></picture>')
    preview = (f'<picture><source media="{reduced}" srcset="{still}" width="100%">'
               f'<source media="(prefers-reduced-motion: reduce)" srcset="{still}">'
               f'<source media="{COMPACT}" srcset="{demo}.webp" width="100%">'
               f'<img src="{demo}.webp" width="49.5%" align="absmiddle" loading="lazy" '
               'alt="Demo of the Help Center agent drafting a GitHub feature request for a Qwen provider."></picture>')
    return f'<p align="center">\n  <a href="https://whytap.ai/help/">{card}{preview}</a>\n</p>'


def files():
    for layout in ("wide", "phone"):
        compact = layout == "phone"
        yield ART / f"download-dmg-{layout}.svg", install_row(dmg=True, compact=compact)
        yield ART / f"homebrew-label-{layout}.svg", install_row(dmg=False, compact=compact)
        yield ART / f"start-{layout}.svg", guide(compact)
        yield ART / f"setup-steps-{layout}.svg", walkthrough(compact)
        yield ART / f"help-card-{layout}.svg", help_card(compact)
    caption = " ".join(f"{i}. {title}. {' '.join(lines)} {description}"
                       for i, (title, lines, description) in enumerate(WALKTHROUGH, 1))
    alt = " ".join(f"{title}. {' '.join(lines)}" for title, lines in STEPS).replace("*", "")
    path = Path("README.md")
    text = (ROOT / path).read_text()
    heading = text.index("## Get started\n")
    boundary = text.index("\n## ", heading)
    start = text.index("\n\n", heading, boundary) + 2
    end = text.index("</p>", text.index('href="https://whytap.ai/help/"', start, boundary), boundary) + len("</p>")
    dmg = picture("download-dmg", "Download the DMG. Open it and drag Whytap to Applications.")
    button = f'<p align="center">\n<a href="{DMG_URL}">{dmg}</a>\n</p>'
    command = "```sh\nbrew install absolutemode/tap/whytap\n```"
    header = disclosure("setup", "Step-by-step setup", f"{len(WALKTHROUGH)} steps")
    details = f'<details>\n{header}\n\n{picture("setup-steps", caption)}\n\n</details>'
    block = "\n\n".join((button, picture("homebrew-label", "Homebrew"), command,
                         picture("start", alt), details, help_link()))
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
