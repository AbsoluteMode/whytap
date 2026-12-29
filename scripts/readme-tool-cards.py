#!/usr/bin/env python3
"""Build the expandable feature cards in README.md."""
# WHY: .project-docs/decisions/2026-11-20-readme-tool-accordion.md#edge-release
from __future__ import annotations

import argparse
import html
from dataclasses import dataclass
from pathlib import Path

from readme_examples import example_card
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
    headline: str
    lines: tuple[str, ...]
    example: str | tuple[tuple[str, str, str], ...]
    chapter: str
    link: str

    @property
    def description(self):
        if isinstance(self.example, str):
            return self.example
        return " ".join(f"{topic}. “{request}”" for _, topic, request in self.example)


# One destination per open card. Chapter IDs follow the Edge landing page.
# Line breaks are intentional for the wide and stacked illustrations.
STORIES = (
    Story(
        "agent", "Agent", "Quick questions and everyday tasks",
        "Your AI, one shortcut away.",
        ("Connect your language model and apps.",
         "Tap Right Command to type or hold it to talk."),
        (("question", "Quick questions", "How do I reopen a closed tab in Safari?"),
         ("code", "Project code", "Where in our code do we retry payments?"),
         ("folder", "Files on your Mac", "Find the signed contract in Downloads."),
         ("pointer", "Computer Use", "Fill out this form using the email I have open."),
         ("database", "Your database", "How many people signed up today?"),
         ("mail", "Gmail connector", "Email Sasha that I’ll be ten minutes late.")),
        "agent/team", "Explore Agent",
    ),
    Story(
        "meetings", "Meeting Notes", "Get a transcript, decisions and tasks",
        "Who agreed to do what?",
        ("Whytap detects calls and asks to record.",
         "Choose Take notes with everyone’s consent,",
         "or drop a recording onto Edge. Get a transcript,",
         "decisions and tasks with owners and dates."),
        "Maya says she’ll send the brief by Friday. The notes capture the task, owner and deadline.",
        "record/finish", "See a meeting recap",
    ),
    Story(
        "drop", "Drop", "Dictate wherever you type",
        "Write as you speak.",
        ("Hold Space to speak. Release to insert text.",
         "Smart cleans up false starts. If you keep",
         "correcting a name, Drop can offer to save",
         "your spelling for next time."),
        "Say “Check slide twelve, actually fourteen.” Drop Smart writes “Check slide fourteen.”",
        "drop/correction", "Try voice typing",
    ),
    Story(
        "edit", "Edit", "Revise your last dictation by voice",
        "Say what to change.",
        ("With Edit on, hold Space again within",
         "ten seconds to revise or extend the draft.",
         "Each edit restarts the timer."),
        "Say “Move it to Friday.” Tuesday at 3 PM becomes Friday at 3 PM.",
        "edit/date", "See a voice edit",
    ),
    Story(
        "translate", "Translate", "Read and reply in another language",
        "Reply in their language.",
        ("Select text, press your Translate shortcut",
         "and hit Return. To dictate a reply in another",
         "language, set it as the output in Drop Smart."),
        "Dictate “See you tomorrow.” The message appears in German as “Bis morgen.”",
        "outputLang/german", "See translated dictation",
    ),
    Story(
        "type-helper", "Type Helper", "Fix typos, punctuation and keyboard layout",
        "The next word matters.",
        ("Whytap uses context to fix English and",
         "Russian typos right on your Mac. Choose",
         "which fixes you want for spelling, punctuation",
         "and keyboard layout."),
        "In “I need thi money,” Whytap corrects “thi” to “the.” In “I need thi one,” it chooses “this.”",
        "layoutSwitch/typo", "See typing corrections",
    ),
    Story(
        "subtitles", "Subtitles", "Follow calls and videos in two languages",
        "Catch every line.",
        ("See live captions and a translation side by",
         "side over a call or video. Scroll back to",
         "reread a line without pausing."),
        "An English astronomy talk says “That’s Earth’s shadow.” The live French translation reads “C’est l’ombre de la Terre.”",
        "subtitles/live", "See live subtitles",
    ),
    Story(
        "calendar", "Calendar", "Connect multiple calendars in one place",
        "One day, all your calendars.",
        ("Connect once to see your Mac’s calendars",
         "in Whytap. Mix work and personal calendars",
         "in one schedule and click an event to join."),
        "One agenda combines a Google team sync, an Outlook review and a personal appointment from iCloud.",
        "calendar/connect", "See how to add calendars",
    ),
    Story(
        "notes", "To Do", "Turn meeting follow-ups into tasks",
        "Keep tasks in sight.",
        ("Save a task from Meeting Notes or ask your",
         "agent to add it. Drag the list out of Edge to",
         "keep it above your other windows."),
        "Send the brief is done. Book the studio and confirm the shoot are next.",
        "tasks/add", "See To Do",
    ),
    Story(
        "history", "History", "Find and reuse things you copied or said",
        "Paste it all in one go.",
        ("Find clipboard items, dictations and Agent",
         "replies in History. To combine several clips,",
         "Command-click them in the order you want",
         "and press Return to paste them together."),
        "Combine a time, a venue and a street address into one invitation.",
        "history/combine", "See multi-paste",
    ),
    Story(
        "shot", "Shot", "Capture, annotate and redact screenshots",
        "Hide the booking code.",
        ("Capture a screen or a scrolling page.",
         "Mark it up, hide private details or copy",
         "text straight from the image."),
        "A train ticket has the departure time circled and the booking code hidden.",
        "screenshot/redact", "See screenshot tools",
    ),
    Story(
        "notify", "Notify", "Get alerts from your scripts and builds",
        "Know when it’s ready.",
        ("Ask your coding agent to connect a script",
         "or build to Notify. When the job finishes,",
         "click the alert in Edge to open the result."),
        "A notification tells you that all 212 tests passed and the preview is ready.",
        "notifs/preview", "See a build alert",
    ),
    Story(
        "dash", "Dash", "Track live metrics in Edge",
        "Did the fix work?",
        ("Ask your coding agent to build a dashboard",
         "from your data. Track live metrics in Edge",
         "and expand a chart to see what changed."),
        "A chart shows API latency dropping from a peak of 642 ms to 124 ms.",
        "monitor/latency", "Explore Dash",
    ),
    Story(
        "case", "Case", "Choose which keys your agents can use",
        "Keep API keys out of chat.",
        ("Store keys by project on your Mac. Review",
         "a command and approve it once, or choose",
         "which keys each agent can use."),
        "The booking script requests BOOKINGS_READ by name. The value stays out of the conversation.",
        "caseVault/project", "See a key request",
    ),
    Story(
        "plugins", "Plugins", "Control Whytap with your own AI agent",
        "Use the agent you know.",
        ("Connect your agent to Whytap over local",
         "MCP. Change shortcuts, switch models or",
         "add tasks from the chat you already use."),
        "Tell your agent to switch Drop to Smart. The Plugins section has copyable setup instructions.",
        "#plugins", "Connect your agent",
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


def generate():
    sections = ["## Features"]
    for story in STORIES:
        name = f"story-{story.key}"
        panel = f"example-{story.key}"
        for layout in ("wide", "phone"):
            phone = layout == "phone"
            label = story_label(story.key, story.title, story.subtitle, phone)
            yield ROOT / ASSETS / f"{name}-{layout}.svg", label
            yield ROOT / ASSETS / f"{panel}-{layout}.svg", example_card(story, phone)
        summary = picture_summary(name, f"{story.title} — {story.subtitle}")
        opened = " open" if story.key == "agent" else ""
        url = story.chapter if story.chapter.startswith("#") else f"https://whytap.ai/#{story.chapter}"
        alt = " ".join((*story.lines, story.description, story.link))
        # Start a block with <p>. Otherwise GitHub closes the inline link
        # before <source> and links the orphaned image to its own file.
        sections.append(
            f'<details{opened}>\n{summary}\n\n'
            f'<p align="center"><a href="{url}"><picture>\n'
            f'  <source media="{COMPACT}" srcset="{ASSETS}/{panel}-phone.svg">\n'
            f'  <img src="{ASSETS}/{panel}-wide.svg" width="100%" alt="{html.escape(alt)}">\n'
            '</picture></a></p>\n\n</details>'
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
