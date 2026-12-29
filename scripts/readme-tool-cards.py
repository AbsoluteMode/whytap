#!/usr/bin/env python3
"""Build the expandable feature cards in README.md."""
# WHY: .project-docs/decisions/2026-11-20-readme-tool-accordion.md#edge-release
from __future__ import annotations

import argparse
import html
from dataclasses import dataclass
from pathlib import Path

from readme_figures import figure
from readme_panels import picture_summary

ROOT = Path(__file__).resolve().parents[1]
ASSETS = Path("docs/assets/readme/edge")
# GitHub's repository sidebar narrows the README again at 768 and 1012 px.
COMPACT = "(max-width: 639px), (min-width: 768px) and (max-width: 903px)"


@dataclass(frozen=True)
class Story:
    key: str
    title: str
    subtitle: str
    body: str
    alt: str
    chapter: str
    link: str
    related: tuple[str, str] | None = None


# Each key identifies a pair of local preview images. Chapter IDs match
# desktop/mac/edge/cases.js in the landing project, including capitalization.
STORIES = (
    Story(
        "agent", "Agent", "Give your Mac a task by voice or text",
        "Tap **Right Command** to type or hold it to speak. Use connectors to search Gmail, "
        "read Slack threads or check GitHub issues. With **Computer Use** enabled, Agent can click "
        "and type in your apps to fill out forms and handle other quick tasks.",
        "Agent fills in a hotel expense report using the dates, booking ID and $486 total from a Gmail receipt.",
        "agent/form", "Computer Use",
        ("Connectors", "agent/custom"),
    ),
    Story(
        "meetings", "Meeting Notes", "Turn calls and recordings into notes",
        "Whytap detects a supported call and offers to record it. Once everyone agrees, click **Take notes**. "
        "After the call, open the notification for a summary, decisions, tasks and a transcript. "
        "Already have a recording? Drag an audio or video file to Edge and choose **Note** or **Transcribe**.",
        "Alex promises to send the timetable by April 8. The notes capture the deadline and the task goes into To Do.",
        "notes/save", "Meeting notes",
        ("Import a file", "record/import"),
    ),
    Story(
        "drop", "Drop", "Dictate wherever you type",
        "Click in a text field, hold **Space** and speak. Release to insert your words at the cursor. "
        "Choose **Fast** for a quick transcript or **Smart** to clean up hesitations and corrections.",
        "Say “Check slide twelve, actually slide fourteen.” Drop Smart writes “Check slide fourteen.”",
        "drop/correction", "Try voice typing",
    ),
    Story(
        "edit", "Edit", "Revise your last dictation by voice",
        "With **Edit** enabled, leave the cursor at the end of your dictation. Hold **Space** again "
        "within ten seconds and say what to change. You can rephrase a sentence, change a date or add a detail.",
        "“Move it to Friday. Keep it at three.” The draft changes the day and keeps the time.",
        "edit/date", "Try a voice edit",
    ),
    Story(
        "translate", "Translate", "Read and write in another language",
        "Type or paste a message into **Translate**, then click the translation to copy it. "
        "To dictate in one language and write in another, choose an output language in **Drop Smart**.",
        "Ask for the final deck in English. Drop Smart writes the request in German in the email draft.",
        "outputLang/german", "Dictation",
        ("Text translation", "translate/read"),
    ),
    Story(
        "type-helper", "Type Helper", "Fix typos and keyboard layout slips",
        "Choose which fixes you want for keyboard layout, typos and punctuation. Whytap checks "
        "each word when you press Space. Press **Backspace** while the undo hint is visible to keep your original.",
        "Typing Sounds with the Russian keyboard layout produces Ыщгтвы. Type Helper restores Sounds and switches to English.",
        "layoutSwitch/layout", "See Type Helper in action",
    ),
    Story(
        "subtitles", "Subtitles", "Follow a call or video in two languages",
        "Choose the spoken language and your translation language, then click **Start**. "
        "Whytap captions audio playing on your Mac and shows the translation alongside it. "
        "Scroll back to reread a line without pausing the video.",
        "An astronomy talk plays in English with live French captions.",
        "subtitles/live", "See live subtitles",
    ),
    Story(
        "calendar", "Calendar", "See your day across calendars",
        "Open **Calendar** in Edge, click **Connect** and choose which calendars to show. "
        "Check your schedule across accounts or hover over an event to see its location and guests.",
        "Hovering over the 10:30 API latency review reveals Room 3 and two attendees.",
        "calendar/place", "Explore Calendar",
    ),
    Story(
        "notes", "To Do", "Keep track of follow-ups",
        "Open **To Do** in Edge, type a task and press Return. You can also send an action item "
        "straight from a meeting with **Add to To Do**. Check it off when you finish or restore it from History.",
        "The call sheet is sent. Booking the studio and picking up the backdrop are still on the list.",
        "tasks/done", "Explore To Do",
    ),
    Story(
        "history", "History", "Find something you copied or dictated",
        "Open **History** to revisit clipboard items, past dictations and Agent conversations. "
        "To paste something you copied earlier, click in the destination field, select it under "
        "**Clipboard** and press Return.",
        "An address copied earlier is selected for pasting into Messages.",
        "history/reuse", "See clipboard history",
    ),
    Story(
        "shot", "Shot", "Capture, annotate and redact screenshots",
        "Capture an area, the whole screen or a scrolling page. Add arrows and shapes to point out "
        "a detail, then use **Redact** to cover anything private before you copy the image.",
        "A train ticket shows the departure time with an arrow and the booking code covered.",
        "screenshot/redact", "Explore screenshots",
    ),
    Story(
        "notify", "Notify", "Get alerts from your scripts and builds",
        "Copy the setup prompt from **Notifications** and give it to your coding agent to connect a script. "
        "When a job finishes, its alert appears beside Edge. Click to open the attached link or find it later in History.",
        "A build notification in Edge opens the Pacific Rail preview after 212 tests pass.",
        "notifs/preview", "See build alerts",
    ),
    Story(
        "dash", "Dash", "Track live metrics in Edge",
        "Tell your coding agent what to track and where to get the data. It can build a custom dashboard "
        "for your project. Open **Dash** to check live charts and expand a board for a closer look.",
        "The API dashboard shows a latency spike at 642 ms and the current reading of 124 ms.",
        "monitor/latency", "Explore Dash",
    ),
    Story(
        "case", "Case", "Control which keys your agents can use",
        "Save API keys by project in a local vault. Your agent can request a key by name. "
        "Review the command and choose **Allow once** to run it without pasting the key into chat.",
        "The Kiln House project lists two keys by name. You can grant access to BOOKINGS_READ separately.",
        "caseVault/find", "Explore Case",
    ),
    Story(
        "plugins", "Plugins", "Control Whytap with your own AI agent",
        "Connect your AI agent to Whytap through local **MCP**. Ask it to switch dictation modes, "
        "request a key from Case or, with your permission, turn meeting notes into tasks.",
        "An agent asks to use the BOOKINGS_READ key for one booking check. Whytap lets you approve or deny the request.",
        "caseVault/project", "Key requests",
        ("Plugin setup", "#plugins"),
    ),
)

# Hand-drawn marks share a 36-unit square and two ink colors.
ICONS = {
    "edit": (
        '<path d="M4 32 C7 25 16 16 24 11 M9.5 23 C10 10 22 5 32 4 C31 9 30 12 27 15 L21 17 L25 17.7 C21 22 16 24 9.5 23 Z"/>'
        '<path class="accent" stroke-width="1.7" d="M10 28 Q16 25 20 28 T32 28"/>'
    ),
    "translate": (
        '<path class="accent" stroke-width="1.8" d="M3 9 H21 M12 5 V9 M17 9 Q15.5 19 4 24 M7 13 Q9 18 15 20"/>'
        '<path stroke-linejoin="miter" stroke-width="1.6" d="M15 30 L23.5 12 H24 L31 30 M18 24 H28 M12.5 30 H18 M27 30 H33"/>'
        '<path d="M23 14 L29.4 29.8"/>'
    ),
    "type-helper": (
        '<path stroke-linejoin="miter" d="M4 12 L4.5 7 H22 L22.5 12 M12 7 V28 M14.4 7V28 M8.5 28 H18.5"/>'
        '<path class="accent" stroke-width="1.65" d="M25 5 Q28 5 28 8 V28 Q28 31 25 31 M31 5 Q28 5 28 8 M31 31 Q28 31 28 28 M25 18H31"/>'
    ),
    "calendar": (
        '<path d="M7 7 H29 Q32 7 32 10 V27 Q32 30 29 30 H7 Q4 30 4 27 V10 Q4 7 7 7 Z M4 13 H32 M11 4 V10 M25 4 V10"/>'
        '<path class="accent" stroke-width="1.95" d="M14 19 V17 H22 L17.5 26"/>'
    ),
    "notes": (
        '<path d="M31 17 A13 13 0 1 1 23 6 M6.7 24.2 Q11 32 20 31"/>'
        '<path class="accent" stroke-width="2.1" d="M11.5 16.5 L17.5 23 L31 8"/>'
    ),
    "notify": (
        '<g transform="translate(18 18) rotate(13.18)">'
        '<path d="M-12 7 Q-9 4 -9 -2 C-9 -15 9 -15 9 -2 Q9 4 12 7 Q0 9 -12 7Z M-3 11 Q0 16 3 11 M0 -12V-14"/>'
        '<path class="accent" stroke-width="1.4" d="M-6 -3 Q-6 -7 -2 -8 M11 -10 Q14 -7 14 -3 M-14 -3 Q-14 -7 -11 -10"/></g>'
    ),
    "shot": (
        '<path d="M4 12 V5 H11 M25 5 H32 V12 M4 24 V31 H11 M25 31 H32 V24"/>'
        '<g class="accent" transform="translate(18 18)" stroke-width="1.4"><circle r="9"/>'
        + ''.join(f'<path transform="rotate({angle})" d="M-9 0 L-1 -4.62"/>' for angle in range(0, 360, 60))
        + '</g>'
    ),
    "subtitles": (
        '<path d="M8 6H28 Q32 6 32 10 V23 Q32 27 28 27 H17 L10 32 V27 H8 Q4 27 4 23 V10 Q4 6 8 6Z"/>'
        '<path class="accent" stroke-width="1.85" d="M9 15 H15 M19 15H26 M9 20H21 M25 20H26"/>'
    ),
    "history": (
        '<path d="M5 6 V13 H12 M5 13 A13 13 0 1 1 9 27 M5 18h.1 M6.6 23h.1"/>'
        '<path class="accent" stroke-width="1.8" d="M18 10 V18 L24 22"/>'
    ),
    "case": (
        '<rect x="5" y="10" width="26" height="20" rx="3"/><path d="M12 10V7 Q12 5 14 5 H22 Q24 5 24 7 V10"/>'
        '<g class="accent"><circle cx="18" cy="18.5" r="3"/><path stroke-width="2" d="M18 21.5 V25"/></g>'
    ),
    "dash": (
        '<path stroke-width="1.95" d="M5 29 H32 M8 25 V20 M14.7 25 V15 M21.3 25V17 M28 25V10"/>'
        '<path class="accent" stroke-width="1.65" d="M5 14 L14 9 L21 11 L30 4"/>'
    ),
    "plugins": (
        '<g transform="translate(18 18) rotate(41.25)"><path d="M-5 -7 V-14 M5 -7 V-14 M-9 -7 H9 V-3 Q9 6 0 6 Q-9 6 -9 -3 Z M0 6 V15"/>'
        '<path class="accent" stroke-width="1.4" d="M-6 -3 H6 M-5 0 H5"/></g>'
    ),
}


STYLE = """<style>
  svg { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Arial,sans-serif }
  .panel { fill:#faf9fc; stroke:#e0dfe8 }
  .name { fill:#1f2328; font-weight:600; letter-spacing:-.3px }
  .desc { fill:#535e6d; letter-spacing:-.1px }
  .mark { stroke:#38304f }
  .accent { stroke:#8168b9 }
  .beta { fill:#eee8fb }
  .badge { fill:#6543ce }
  @media (prefers-color-scheme:dark) {
    .panel { fill:#161720; stroke:#2b2d3e }
    .name { fill:#f0f4f8 }
    .desc { fill:#afb9c8 }
    .mark { stroke:#e7e2fa }
    .accent { stroke:#aea5dc }
    .beta { fill:#2d2941 }
    .badge { fill:#c6b4fb }
  }
</style>"""


def story_label(slug, title, description, phone):
    w, h = (318, 58) if phone else (678, 48)
    if slug in ICONS:
        mark = (f'<g transform="translate(5 {h/2-14}) scale(.78)" class="mark" fill="none" '
                f'stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">{ICONS[slug]}</g>')
    else:
        mark = (f'<svg x="3" y="{h/2-16}" width="32" height="32" viewBox="64 0 128 128">'
                f'{figure(slug)}</svg>')
    badge = ""
    if slug == "type-helper":
        x, y = (136, 13) if phone else (141, 19)
        badge = (f'<g transform="translate({x} {y})"><rect class="beta" width="31" height="14" rx="4"/>'
                 '<text class="badge" font-size="10" font-weight="600" text-anchor="middle" x="15.5" y="10.5">beta</text></g>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
{STYLE}
  {mark}
  <text class="name" font-size="{15 if phone else 16}" x="45" y="{24 if phone else 30}">{html.escape(title)}</text>{badge}
  <text class="desc" font-size="{12 if phone else 14}" x="{45 if phone else 190}" y="{43 if phone else 29}">{html.escape(description)}</text>
  <path d="M1 {h-.5}H{w}" class="panel" fill="none"/>
</svg>
'''


def chapter_link(label, chapter):
    if chapter.startswith("#"):
        return f'<a href="{chapter}">{html.escape(label)}&nbsp;↓</a>'
    return f'<a href="https://whytap.ai/#{chapter}">{html.escape(label)}&nbsp;↗</a>'


def generate():
    sections = ["## Features"]
    for story in STORIES:
        name = f"story-{story.key}"
        for layout in ("wide", "phone"):
            path = ASSETS / f"{name}-{layout}"
            if not (ROOT / path.with_suffix(".webp")).is_file():
                raise SystemExit(f"Missing feature still: {path}.webp")
            label = story_label(story.key, story.title, story.subtitle, layout == "phone")
            yield ROOT / path.with_suffix(".svg"), label
        summary = picture_summary(name, f"{story.title} — {story.subtitle}")
        opened = " open" if story.key == "agent" else ""
        links = [chapter_link(story.link, story.chapter)]
        if story.related:
            links.append(chapter_link(*story.related))
        sections.append(
            f'<details{opened}>\n{summary}\n\n{story.body}\n\n'
            f'<p align="center"><a href="https://whytap.ai/#{story.chapter}"><picture>'
            f'<source media="{COMPACT}" srcset="{ASSETS}/{name}-phone.webp">'
            f'<img src="{ASSETS}/{name}-wide.webp" width="100%" alt="{html.escape(story.alt)}">'
            '</picture></a></p>\n\n'
            f'<p align="right">{" · ".join(links)}</p>\n</details>'
        )

    path = ROOT / "README.md"
    text = path.read_text()
    start = text.index("## Features\n")
    end = text.index("\n## ", start)
    yield path, text[:start] + "\n\n".join(sections) + "\n" + text[end:]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Report stale files without rewriting them.")
    args = parser.parse_args()
    for file, content in generate():
        if args.check:
            if not file.exists() or file.read_text() != content:
                raise SystemExit(f"{file.relative_to(ROOT)} is stale. Run python3 scripts/readme-tool-cards.py.")
        else:
            file.write_text(content)
