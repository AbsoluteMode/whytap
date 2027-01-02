#!/usr/bin/env python3
"""Write the README "Free to use" section from the app's API hints.

Fixed offers come from `APIHintsView.hints` in
Sources/Sidekey/Settings/APIAndModels/APIHintsView.swift, which Settings ->
Models & keys -> API hints shows. This script turns the offers that need no
card (`access: .noCard`) into small linked cards (docs/assets/readme/
free-api-*.svg, dark and light, logos from Resources/UsefulLinkIcons) at the
end of README.md, under one line with the newest check date. Only the
provider, allowance, period and purpose appear on each card. Gemini links
to the project dashboard because Google assigns limits by model and project.

Usage:
    python3 scripts/readme-free-apis.py          # rewrite README.md
    python3 scripts/readme-free-apis.py --check  # exit 1 if README.md is stale

The monthly review updates the Swift offers first (amounts, details, `checked`)
and then runs this script, so the app and the README never disagree.
"""
# WHY: .project-docs/decisions/2026-11-21-free-api-report.md
import datetime, html, pathlib, re, sys

REPO = pathlib.Path(__file__).resolve().parent.parent
SWIFT = REPO / "Sources/Sidekey/Settings/APIAndModels/APIHintsView.swift"
README = REPO / "README.md"
HEADING = "## Free to use"
OLD_HEADINGS = ["## Free to run", "## Free API keys"]  # renamed 2026-11-21; replaced in place
CATEGORY = {"speech": "Speech to text", "models": "Language models", "search": "Web search"}
DEFAULT_CHECKED = "2026-10-19"  # Hint.checked default in the Swift struct


def offers():
    src = SWIFT.read_text()
    block = src[src.index("static let hints: [Hint] = ["):]
    block = block[: block.index("\n    ]\n")]
    out = []
    for chunk in block.split("Hint(")[1:]:
        fields = {}
        for key, value in re.findall(r'(\w+):\s*(URL\(string: "[^"]*"\)!|"(?:[^"\\]|\\.)*"|\.\w+)', chunk):
            if value.startswith("URL("):
                value = re.search(r'"([^"]*)"', value).group(1)
            elif value.startswith('"'):
                value = value[1:-1].replace('\\"', '"')
            else:
                value = value[1:]
            fields[key] = value
        missing = {"category", "provider", "allowance", "cadence", "access", "detail", "url"} - fields.keys()
        if missing:
            sys.exit(f"Could not read {sorted(missing)} from an offer in {SWIFT}")
        fields.setdefault("checked", DEFAULT_CHECKED)
        out.append(fields)
    return out


def display(iso):
    d = datetime.date.fromisoformat(iso)
    return f"{d:%B} {d.day}, {d.year}"


THEMES = {
    "dark": dict(bg="#161720", border="#2b2d3e", ink="#f0f4f8", sub="#b5bfcd",
                 accent="#b7a2fb", line="#e5dffa", tint="#2b2945"),
    "light": dict(bg="#faf9fc", border="#e0dfe8", ink="#1f2328", sub="#535e6d",
                  accent="#7254b5", line="#413660", tint="#eee9fa"),
}
FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Arial, sans-serif"
# The GitHub sidebar narrows the README again at tablet widths.
COMPACT = ("(max-width: 639px)", "(min-width: 768px) and (max-width: 903px)")
ICONS = REPO / "Resources/UsefulLinkIcons"
OUT = REPO / "docs/assets/readme"


def logo(asset, color, x, y, size):
    svg = (ICONS / f"{asset}.svg").read_text()
    svg = re.sub(r"<title>.*?</title>", "", svg, flags=re.S)
    svg = re.sub(r"[ \t]+(?=\n)", "", svg)
    svg = re.sub(r"#(?:111111|000000)", color, svg)
    if 'fill="' not in svg.split(">", 1)[0]:
        svg = svg.replace("<svg ", f'<svg fill="{color}" ', 1)
    head, rest = svg.split(">", 1)  # drop the mark's own size so ours is the only one
    head = re.sub(r'\s(?:width|height)="[^"]*"', "", head)
    return (head + ">" + rest).replace("<svg ", f'<svg x="{x}" y="{y}" width="{size}" height="{size}" ', 1)


def short(cadence):
    return cadence[5:] if cadence.startswith("free ") else cadence


def linked_box(w, h, c, body):
    """Carry the Features grid's outward arrow onto every clickable offer."""
    arrow = (f'<path transform="translate({w-24} 14)" d="M0 9 9 0M1 0h8v8" fill="none" '
             f'stroke="{c["accent"]}" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>')
    return _box(w, h, c, "\n".join([arrow, *body]))


def card(o, theme, wide=False):
    c = THEMES[theme]
    # On phones use a single row per provider so the allowance stays legible.
    w, h = (221, 143) if wide else (300, 86)
    left, size = 16, 18
    name = _text(left+size+6, 32, 15, c["ink"], o["provider"], 600)
    amount = _text(left if wide else w-16, 74 if wide else 47, 28 if wide else 23, c["accent"],
                   o["allowance"], 600, "start" if wide else "end")
    cadence = _text(left if wide else w-16, 95 if wide else 68, 13 if wide else 12, c["sub"],
                    short(o["cadence"]), anchor="start" if wide else "end")
    category = _text(left, 125 if wide else 68, 13 if wide else 12.5, c["line"], CATEGORY[o["category"]], 500)
    return linked_box(w, h, c, [logo(o["assetName"], c["line"], left, 17, size),
                                name, amount, cadence, category])


# Typical yearly cost of the paid Mac apps Whytap stands in for: dictation ~$12,
# meeting notes ~$15, AI launcher ~$16 and secrets vault ~$10 a month (the
# README's earlier per-tool comparison), about $636 a year. An estimate, shown
# as approximate; Maxim chose the figure on 2026-11-21.
PAID_YEARLY = "$600"  # shown struck through; the caption and alt say it is approximate
WIDTH = {"wide": 796, "phone": 338}  # shown 100% wide, like the code blocks
# The app is free; usage is not. Whytap is for people who already have
# provider keys, API credits from a ChatGPT or Claude plan, or their own
# servers: the free tiers below are for trying it, not a promise that
# everyday use stays free (the earlier "Everyday use fits in the free quotas"
# was removed on 2026-11-22).
# WHY: .project-docs/decisions/2026-11-21-free-api-report.md
QUOTAS = "Whytap is free. Your providers bill your own keys."
QUOTAS_PHONE = "Whytap is free. Providers bill your keys."
# Distinguish on-device processing from custom servers.
WAYS = [
    dict(title="Your own keys", sub="BYOK, billed by the provider"),
    dict(title="On this Mac", sub="Speech · Drop Smart and Edit in 3.0"),
    dict(title="Self-hosted", sub="OpenAI-compatible servers"),
]


def facts(checked):
    """The banner's footer: what the free tier covers and how fresh the offers are."""
    return ["No card needed", "Reviewed monthly", f"Last checked {display(checked)}"]


def _text(x, y, size, fill, body, weight=400, anchor="start"):
    return (f'  <text x="{x}" y="{y}" text-anchor="{anchor}" font-family="{FONT}" font-size="{size}" '
            f'font-weight="{weight}" fill="{fill}">{html.escape(body, quote=False)}</text>')


def _box(w, h, c, body):
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
  <rect x=".5" y=".5" width="{w-1}" height="{h-1}" rx="16" fill="{c['bg']}" stroke="{c['border']}"/>
{body}
</svg>
'''


# Engraved key, processor and server stack. Each drawing uses a 48pt square.
MARKS = (
    ('M19 22a13 13 0 1 1 7 7l-4 4h-5v5h-5v5H4v-6Z'
     ' M33 11a3.5 3.5 0 1 0 .1 0Z',
     'M7 39 21 25M22 20a10 10 0 0 1 9-13'),
    ('M10 10h28v28H10Z M15 15h18v18H15Z'
     + ''.join(f'M{n} 6v4M{n} 38v4M6 {n}h4M38 {n}h4' for n in range(14, 37, 5)),
     'M17 19l2-2M17 24l7-7M17 29l12-12M20 31l11-11M25 31l6-6M30 31l1-1'),
    ('M5 16 17 8h26v10l-12 8H5ZM5 16h26l12-8M31 16v10M13 26l-8 6v9h26l12-8V23l-12 9H5M31 32v9M37 22h6'
     ' M10 21h2m4 0h2M10 36h2m4 0h2',
     'M34 18l6-4M34 21l6-4M34 34l6-4M34 37l6-4'),
)


def engraving(i, c, x, y):
    contour, hatch = MARKS[i]
    return (f'<g transform="translate({x-24} {y-24})" fill="none" stroke-linecap="round" stroke-linejoin="round">'
            f'<circle cx="24" cy="24" r="28" fill="url(#halo)"/>'
            f'<path d="{contour}" stroke="{c["line"]}" stroke-width="1.35"/>'
            f'<path d="{hatch}" stroke="{c["accent"]}" stroke-width="1.1"/></g>')


def banner(theme, layout, checked):
    # Keep the annual comparison at the bottom of the same block.
    c = THEMES[theme]
    w = WIDTH[layout]
    wide = layout == "wide"
    mid = w / 2
    rows = [f'<defs><radialGradient id="halo"><stop stop-color="{c["tint"]}"/>'
            f'<stop offset="1" stop-color="{c["tint"]}" stop-opacity="0"/></radialGradient></defs>']
    for i, way in enumerate(WAYS):
        x = (i + .5) * w / 3 if wide else 79
        y = 86 if wide else 33 + i * 61
        anchor = "middle" if wide else "start"
        rows += [
            engraving(i, c, x if wide else 42, 42 if wide else y + 5),
            _text(x, y, 17 if wide else 15, c["ink"], way["title"], 600, anchor),
            _text(x, y + 21, 14 if wide else 13, c["sub"], way["sub"], anchor=anchor),
        ]
    y = 132 if wide else 204
    items = facts(checked)
    lines = [" · ".join(items)] if wide else [" · ".join(items[:2]), items[2]]
    rule = lambda y: f'<path d="M20 {y}H{w-20}" stroke="{c["border"]}"/>'
    rows += [rule(y), _text(mid, y+30, 16 if wide else 14, c["line"], QUOTAS if wide else QUOTAS_PHONE, 600, "middle")]
    rows += [_text(mid, y+53+i*19, 14 if wide else 13, c["sub"], line, anchor="middle")
             for i, line in enumerate(lines)]
    y += 76 if wide else 92
    rows.append(rule(y))
    large, small = (40, 15) if wide else (30, 12)
    left, right = w * .28, w * .72
    y += 54 if wide else 43
    rows += [
        _text(left, y, large, c["sub"], PAID_YEARLY, 600, "middle"),
        f'<path d="M{left-1.25*large} {y-large*.3}l{2.5*large} -4" stroke="{c["line"]}" stroke-width="2"/>',
        _text(left, y + 24, small, c["sub"], "≈ paid apps per year", anchor="middle"),
        f'<path transform="translate({mid} {y-.35*large})" d="M-18 0h36m-7-7 7 7-7 7" fill="none" '
        f'stroke="{c["accent"]}" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>',
        _text(right, y, large, c["accent"], "$0", 600, "middle"),
        _text(right, y + 24, small, c["ink"], "Whytap", 600, "middle"),
    ]
    return _box(w, y+46, c, "\n".join(rows))


def responsive(kind, alt, width, compact_suffix="-phone"):
    base = f"docs/assets/readme/free-api-{kind}"
    small = ", ".join(COMPACT)
    dark_small = ", ".join(f"{query} and (prefers-color-scheme: dark)" for query in COMPACT)
    return (
        "<picture>"
        f'<source media="{dark_small}" srcset="{base}{compact_suffix}-dark.svg" width="100%">'
        f'<source media="{small}" srcset="{base}{compact_suffix}-light.svg" width="100%">'
        f'<source media="(prefers-color-scheme: dark)" srcset="{base}-wide-dark.svg">'
        f'<source media="(prefers-color-scheme: light)" srcset="{base}-wide-light.svg">'
        f'<img alt="{html.escape(alt)}" src="{base}-wide-dark.svg" width="{width}">'
        "</picture>"
    )


# Eligible projects have different quotas. Link to the active limits rather
# than advertising a request count from one account as a universal allowance.
GEMINI = dict(provider="Google Gemini", category="models", assetName="model-google",
              allowance="Free tier", cadence="limits vary by model",
              url="https://aistudio.google.com/rate-limit", checked="2027-01-02")
SETUP_TITLE = "free2use setup"
API_TITLE = "Best free APIs for daily use"
SETUP_DETAIL = "No billing required"
SETUP_CHECKED = "2027-01-02"
SETUP_KEYS = [("elevenlabs", "ElevenLabs"), ("model-google", "Gemini"),
              ("deepgram", "Deepgram"), ("tavily", "Tavily")]
SPEECH = "Scribe v3 Live"
FLASH = "Gemini 3.5 Flash-Lite"
HELIUM = "Gemini Helium"
MEETING_SPEECH = "Deepgram Nova-3"
SEARCH = "Tavily"
SETUP_ROWS = (  # Feature, speech, language model
    ("Drop Fast", SPEECH, None),
    ("Drop Smart", SPEECH, FLASH),
    ("Edit", SPEECH, FLASH),
    ("Meetings", MEETING_SPEECH, HELIUM),
    ("Agent", SPEECH, HELIUM),
)
LOCAL_TITLE = "Offline setup"
LOCAL_SPEECH = ("TinyASR", "Cohere Transcribe 2 Nano")
LOCAL_MODEL = "Qwen3.5-4B"
SMART_ADAPTER = "Smart adapter"
EDIT_ADAPTER = "Edit adapter"


def setup_svg(theme, layout, *, offline=False):
    c = THEMES[theme]
    wide = layout == "wide"
    w = WIDTH[layout]
    x0, x1, x2 = (26, 211, 465) if wide else (12, 103, 218)
    size = 16 if wide else 13
    title = LOCAL_TITLE if offline else API_TITLE
    out = [_text(x0, 30, 18 if wide else 15, c["ink"], title, 600)]
    if offline or wide:
        detail = "Apple Silicon" if offline else display(SETUP_CHECKED)
        out.append(_text(w-x0, 30, 14 if wide else 12, c["sub"], detail, anchor="end"))

    def heading(y):
        out.append(f'<rect x="1" y="{y}" width="{w-2}" height="34" fill="{c["tint"]}" opacity=".65"/>')
        for x, label in zip((x0, x1, x2), ("Feature", "Speech", "Language model")):
            out.append(_text(x, y+22, 14 if wide else 12, c["accent"], label, 600))
        return y+34

    def rule(y):
        out.append(f'<path d="M{x0} {y}H{w-x0}" stroke="{c["border"]}"/>')

    def row(y, feature, speech, model, badge=None):
        wrap = (MEETING_SPEECH, FLASH)
        extra = not wide and (badge or model in wrap or speech in wrap)
        height = 42 if wide else (52 if extra else 38)
        baseline = y + height//2 + 5
        out.append(_text(x0, baseline, size, c["ink"], feature, 600))
        for x, value in ((x1, speech), (x2, model)):
            if not wide and value in wrap:
                first, second = value.rsplit(" ", 1)
                out.extend([_text(x, baseline-9, size, c["sub"], first),
                            _text(x, baseline+8, size, c["sub"], second)])
            else:
                shift = 9 if not wide and badge and x == x2 else 0
                out.append(_text(x, baseline-shift, size, c["sub"], value))
        if badge and wide:
            out.append(f'<rect x="{w-x0-138}" y="{baseline-17}" width="138" height="24" rx="7" fill="{c["tint"]}"/>')
            out.append(_text(w-x0-69, baseline, 13, c["accent"], badge, 600, "middle"))
        elif badge:
            out.append(_text(x2, baseline+8, 12, c["accent"], badge, 600))
        return y+height

    if offline:
        tiny, nano = LOCAL_SPEECH
        speech = f"Drop selects {tiny} or {nano}"
        condition = "based on your input language."
        lines = [f"{speech} {condition}"] if wide else [speech, condition]
        for i, line in enumerate(lines):
            out.append(_text(x0, 52+i*17, 14 if wide else 12.5, c["sub"], line))
        y = heading(70 if wide else 86)
        y = row(y, "Drop Fast", "By language", "—")
        rule(y)
        y = row(y, "Drop Smart", "By language", LOCAL_MODEL, SMART_ADAPTER)
        rule(y)
        y = row(y, "Edit", "Via Drop", LOCAL_MODEL, EDIT_ADAPTER)
    else:
        for i, (asset, name) in enumerate(SETUP_KEYS):
            x = (26, 192, 324, 480)[i] if wide else (14, 177)[i % 2]
            y = 48 if wide else 45 + i//2 * 30
            mark = 20 if wide else 17
            out += [logo(asset, c["line"], x, y, mark),
                    _text(x+mark+7, y+mark-4, 17 if wide else 15, c["ink"], name, 600)]
        y = heading(86 if wide else 108)
        for i, (feature, speech, model) in enumerate(SETUP_ROWS):
            if i:
                rule(y)
            search = f"{SEARCH} web search" if feature == "Agent" else None
            y = row(y, feature, speech, model or "—", search)
        if not wide:
            y += 26
            out.append(_text(w/2, y-6, 12, c["sub"], display(SETUP_CHECKED), anchor="middle"))
    return _box(w, y+10, c, "\n".join(out))


def setup_alt():
    parts = [f"{API_TITLE}. {SETUP_DETAIL}. {display(SETUP_CHECKED)}."]
    for name, speech, model in SETUP_ROWS:
        speech = f"ElevenLabs {speech}" if speech == SPEECH else speech
        parts.append(f"{name} — {speech}" + (f" and {model}." if model else "."))
    parts.append(f"Web search — {SEARCH}.")
    return " ".join(parts)


def offline_alt():
    return (f"{LOCAL_TITLE} on Apple Silicon. "
            f"Drop Fast and Drop Smart use {LOCAL_SPEECH[0]} or {LOCAL_SPEECH[1]} based on the input language. "
            "Edit uses the active Drop speech model. "
            f"One {LOCAL_MODEL} model uses a {SMART_ADAPTER} for Drop Smart and an {EDIT_ADAPTER} for Edit.")


# "Already paying?": the paid-plan offers in APIHintsView.hints (Claude Max &
# Ultra, ChatGPT Pro) include monthly API credit, and Whytap spends exactly that
# credit with the user's own key. Maxim asked for it on 2026-11-21 and then for
# the plain form: one line and two linked cards (logo, plan, credit), each to
# the provider's own page about the offer, no other text and no competing apps.
# The cards sit side by side on desktop and stack in narrow columns.
# WHY: .project-docs/decisions/2026-11-21-free-api-report.md
PLANS_TITLE = "API credits with your plan"
PLAN_ORDER = ["model-openai", "claude-code"]  # as the title names them
PLAN_MARK = {"model-openai": "openai"}  # the app renamed this asset; the card keeps its published mark
PLAN_LOGO = {"claude-code": "#d97757"}  # Anthropic's mark
PLAN_SIZE = {"wide": (410, 100), "phone": (328, 96)}


def paid_plans():
    plans = [o for o in offers() if o["access"] == "paidPlan" and o["category"] == "models"]
    plans.sort(key=lambda o: PLAN_ORDER.index(o["assetName"]))
    return plans


def plan_card(o, theme, layout):
    c = THEMES[theme]
    w, h = PLAN_SIZE[layout]
    wide = layout == "wide"
    color = PLAN_LOGO.get(o["assetName"], c["line"])
    mark = PLAN_MARK.get(o["assetName"], o["assetName"])
    pad = 20 if wide else 14
    return linked_box(w, h, c, [
        logo(mark, color, pad, 16, 20),
        _text(pad+28, 32, 17 if wide else 16, c["ink"], o["provider"], 600),
        _text(pad, 77, 27 if wide else 24, c["accent"], o["allowance"], 600),
        _text(w-pad, 77, 15 if wide else 13, c["sub"], o["cadence"], anchor="end"),
    ])


def plan_html(o):
    from readme_panels import emit

    slug = re.sub(r"[^a-z0-9]+", "-", o["provider"].lower()).strip("-")
    for lay in PLAN_SIZE:
        for t in THEMES:
            emit(f"free-api-plan-{slug}-{lay}-{t}", plan_card(o, t, lay), OUT)
    alt = f"{o['provider']}: {o['allowance']} {o['cadence']}"
    return f'<a href="{o["url"]}">' + responsive(f"plan-{slug}", alt, "49%") + "</a>"


def section():
    from readme_examples import linked_note
    from readme_panels import disclosure, emit, usage

    rows = [o for o in offers() if o["access"] == "noCard"]
    order = list(CATEGORY)
    rows.sort(key=lambda o: order.index(o["category"]))  # stable: Swift order within a category
    rows.append(GEMINI)
    newest = max(o["checked"] for o in rows)
    allowances = {o["provider"]: o["allowance"] for o in rows}
    if "--check" not in sys.argv:
        for old in OUT.glob("free-api-*.svg"):
            old.unlink()
    cards = []
    for o in rows:
        slug = re.sub(r"[^a-z0-9]+", "-", o["provider"].lower()).strip("-")
        for t in THEMES:
            emit(f"free-api-{slug}-{t}", card(o, t), OUT)
            emit(f"free-api-{slug}-wide-{t}", card(o, t, wide=True), OUT)
        alt = f"{o['provider']}: {o['allowance']} {o['cadence']} ({CATEGORY[o['category']]})"
        cards.append(f'<a href="{o["url"]}">' + responsive(slug, alt, "24.25%", compact_suffix="") + "</a>")
    plans = [plan_html(o) for o in paid_plans()]
    agent = linked_note("archive-agent", "docs/agent.md#connect", "agent", "Built-in Agent", 120,
                        ("Choose a model that supports tools.",))
    codex = linked_note("archive-codex", "#plugins", "plug", "Codex plugin", 111,
                        ("Connect Codex to Whytap.",))
    for lay in WIDTH:
        for t in THEMES:
            emit(f"free-api-summary-{lay}-{t}", banner(t, lay, newest), OUT)
            emit(f"free-api-setup-{lay}-{t}", setup_svg(t, lay), OUT)
            emit(f"free-api-offline-{lay}-{t}", setup_svg(t, lay, offline=True), OUT)
    alt = ("; ".join(f"{way['title']} ({way['sub']})" for way in WAYS) + f". {QUOTAS} "
           + ", ".join(facts(newest)) + f". Similar paid apps cost about {PAID_YEARLY} a year; Whytap is $0.")
    return "\n".join([
        HEADING,
        "",
        usage(),
        "",
        "<details>",
        disclosure("credits", "Free quotas", f"Checked {display(newest)}"),
        "",
        f"<p align=\"center\">{responsive('summary', alt, '100%')}</p>",
        "",
        "<p align=\"center\">",
        "\n".join(cards),
        "</p>",
        "",
        f"<h3 align=\"center\">{PLANS_TITLE}</h3>",
        "",
        "<p align=\"center\">",
        "\n".join(plans),
        "</p>",
        "",
        "</details>",
        "",
        "<details>",
        disclosure("archive", SETUP_TITLE, SETUP_DETAIL),
        "",
        f'<p align="center">{agent}{codex}</p>',
        "",
        f"<p align=\"center\">{responsive('setup', setup_alt(), '100%')}</p>",
        "",
        f"> **Free quotas apply.** ElevenLabs includes {allowances['ElevenLabs']} credits a month and "
        f"[Tavily](https://www.tavily.com/pricing) includes 1,000. Deepgram’s {allowances['Deepgram']} credit is a one-time offer. "
        f"Agent and meeting summaries share [Helium’s project quota]({GEMINI['url']}). "
        "Check [Gemini free-tier eligibility](https://aistudio.google.com/docs/billing) before you start.",
        "",
        f'<p align="center">{responsive("offline", offline_alt(), "100%")}</p>',
        "",
        "</details>",
    ]) + "\n"


def updated(readme):
    new = section()
    found = next((h for h in [HEADING, *OLD_HEADINGS] if h in readme), None)
    if found:
        start = readme.index(found)
        nxt = re.search(r"^## ", readme[start + len(found):], re.M)
        end = start + len(found) + nxt.start() if nxt else len(readme)
        tail = "\n" + readme[end:] if nxt else ""
        return readme[:start] + new + tail
    return readme.rstrip("\n") + "\n\n" + new


if __name__ == "__main__":
    current = README.read_text()
    result = updated(current)
    if "--check" in sys.argv:
        if result != current:
            sys.exit("README.md Free to use section is out of date: run scripts/readme-free-apis.py")
        print("README.md Free to use section is current")
    else:
        README.write_text(result)
        print("ok")
