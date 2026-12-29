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
    lines: tuple[str, str]
    cases: tuple[tuple[str, str, str], ...]  # icon, situation, example
    chapter: str
    link: str

    @property
    def description(self):
        return " ".join(f"{topic if topic.endswith('?') else topic + '.'} {example}"
                        for _, topic, example in self.cases)


# One destination per open card. Chapter IDs follow the Edge landing page.
# Line breaks are intentional for the wide and stacked illustrations.
STORIES = (
    Story(
        "agent", "Agent", "Quick questions and everyday tasks",
        "Your AI, one shortcut away.",
        ("Connect your language model and apps.",
         "Tap Right Command to type or hold it to talk."),
        (("question", "Quick questions", "“How do I reopen a closed tab in Safari?”"),
         ("code", "Project code", "“Where in our code do we retry payments?”"),
         ("folder", "Files on your Mac", "“Find the signed contract in Downloads.”"),
         ("pointer", "Computer Use", "“Fill out this form using the email I have open.”"),
         ("database", "Your database", "“How many people signed up today?”"),
         ("mail", "Gmail connector", "“Email Sasha that I’ll be ten minutes late.”")),
        "agent/team", "Explore Agent",
    ),
    Story(
        "meetings", "Meeting Notes", "Get a transcript, decisions and tasks",
        "Who agreed to what?",
        ("Whytap detects a call. Once everyone agrees,",
         "click Take notes to record it and get a recap."),
        (("quote", "Interviews", "Check a quote against the transcript."),
         ("calendar", "Decisions", "Did we agree to launch Monday or Friday?"),
         ("person", "Action items", "See who’s sending the estimate and when."),
         ("check", "Follow-ups", "Save “Send the estimate” to To Do."),
         ("audio", "Missed a call?", "Drag a recording to Note in Edge for a recap."),
         ("export", "Handoffs", "Share the minutes as HTML or Markdown.")),
        "record/finish", "See a meeting recap",
    ),
    Story(
        "drop", "Drop", "Dictate wherever you type",
        "Write as you speak.",
        ("Hold Space in a text field, speak and release.",
         "Use Fast for a transcript or Smart to tidy it up."),
        (("chat", "Quick reply", "Dictate “Start without me” right in a chat."),
         ("edit", "Self-correction", "“Tuesday, sorry, Friday” → “Friday”"),
         ("wave", "Hesitations", "“Um, we’re ready.” → “We’re ready.”"),
         ("list", "Checklists", "Dictate three tasks. Smart makes a list."),
         ("book", "Product names", "Add “Whytap” to your vocabulary."),
         ("repeat", "Repeated edits", "Fix a name twice. Drop can offer to save it.")),
        "drop/correction", "Try voice typing",
    ),
    Story(
        "edit", "Edit", "Revise your last dictation by voice",
        "Say what to change.",
        ("Enable Edit. Dictate “Let’s meet Tuesday at 3.”",
         "Hold Space again within ten seconds."),
        (("calendar", "Reschedule", "“Move it to Friday. Keep the time.”"),
         ("question", "Ask a question", "“Ask if that works for everyone.”"),
         ("pin", "Add a location", "“Say we’ll meet in the lobby.”"),
         ("person", "Add a greeting", "“Say hi to Maya first.”"),
         ("trim", "Leave a detail out", "“Remove the time.”"),
         ("globe", "Translate", "“Write the whole message in French.”")),
        "edit/date", "See a voice edit",
    ),
    Story(
        "translate", "Translate", "Read and reply in another language",
        "Reply in their language.",
        ("Select text, use your Translate shortcut",
         "and press Return. You can also type or dictate."),
        (("mail", "Client email", "“¿Te va bien?” → “Does that work for you?”"),
         ("mic", "Voice reply", "Dictate in English. Drop Smart writes German."),
         ("repeat", "Team update", "Translate one draft into French and German."),
         ("chat", "Two-way chat", "Read in English and reply in Spanish."),
         ("copy", "Travel plans", "Copy one line from translated directions."),
         ("call", "Live calls", "Write a reply while subtitles stay on.")),
        "outputLang/german", "See translated dictation",
    ),
    Story(
        "type-helper", "Type Helper", "Fix typos, punctuation and keyboard layout",
        "The next word matters.",
        ("Fix English and Russian typos on your Mac.",
         "Choose spelling, punctuation or layout fixes."),
        (("text", "In context", "I need thi money → I need the money"),
         ("repeat", "Same typo", "I need thi one → I need this one"),
         ("edit", "Two typos", "I cnat beleive it → I can’t believe it"),
         ("join", "Extra space", "see you tom orrow → see you tomorrow"),
         ("comma", "Punctuation", "Hello ,Whytap → Hello, Whytap"),
         ("keyboard", "Wrong layout", "ghbdtn → привет")),
        "layoutSwitch/typo", "See typing corrections",
    ),
    Story(
        "subtitles", "Subtitles", "Follow calls and videos in two languages",
        "Two languages, live.",
        ("Choose two languages and press Start.",
         "Whytap captions audio playing on your Mac."),
        (("call", "Client calls", "Read a French pitch in English as it happens."),
         ("screen", "Product demos", "Move captions clear of the slides."),
         ("rewind", "Missed a date?", "Scroll back while the speaker keeps talking."),
         ("book", "Language practice", "Compare a phrase with its translation."),
         ("globe", "Online courses", "Follow a lecture in your own language."),
         ("copy", "Study notes", "Copy recent translations into your notes.")),
        "subtitles/live", "See live subtitles",
    ),
    Story(
        "calendar", "Calendar", "Connect multiple calendars in one place",
        "One day, all your calendars.",
        ("Connect the calendars on your Mac to see",
         "Google, Outlook and iCloud together in Edge."),
        (("calendar", "Work and home", "Spot a call that overlaps school pickup."),
         ("clock", "Free time", "Check if lunch fits between two meetings."),
         ("filter", "One project", "Show only the launch team’s calendar."),
         ("pin", "Office visits", "Hover to see the room and guest list."),
         ("camera", "Video calls", "Click the event to join the Zoom call."),
         ("edit", "Change of plans", "Open the original event to move lunch.")),
        "calendar/connect", "See how to add calendars",
    ),
    Story(
        "notes", "To Do", "Keep tasks in sight while you work",
        "Keep the next step handy.",
        ("Add tasks in Edge or pull the list out",
         "to keep it above your other windows."),
        (("edit", "During a call", "Jot down “Ask Maya for the final quote.”"),
         ("list", "Meeting Notes", "Save a follow-up with its owner and due date."),
         ("code", "With your agent", "Turn a launch plan into a checklist."),
         ("check", "While writing", "Tick off edits without losing your cursor."),
         ("eye", "Review queue", "See how many tasks are ready for review."),
         ("undo", "Closed too soon?", "Reopen a finished task from History.")),
        "tasks/add", "See To Do",
    ),
    Story(
        "history", "History", "Find and reuse things you copied or said",
        "Paste it all in one go.",
        ("Command-click items across the History tabs.",
         "Press Return to paste them in that order."),
        (("copy", "Clipboard", "Recover a link after copying something else."),
         ("mic", "Dictation", "Reuse a reply you dictated in another app."),
         ("code", "Agent answers", "Paste a suggested fix into a bug report."),
         ("image", "Screenshots", "Preview similar screenshots before pasting."),
         ("join", "Mix sources", "Pair a dictated update with a copied link."),
         ("list", "Invitations", "Paste the time, venue and address together.")),
        "history/combine", "See how to paste several clips",
    ),
    Story(
        "shot", "Shot", "Capture, annotate and redact screenshots",
        "Capture what matters.",
        ("Freeze the screen and select an area.",
         "Mark it up, then copy or save the image."),
        (("pointer", "Bug report", "Point to a fleeting error with an arrow."),
         ("list", "How-to guide", "Number each click in one screenshot."),
         ("lock", "Travel plans", "Cover the booking code before sharing."),
         ("text", "Tracking number", "Copy text from a photo of a shipping label."),
         ("tack", "Instructions", "Pin a checklist above the app you’re using."),
         ("columns", "Scrolling shots", "Capture a long chat or a wide spreadsheet.")),
        "screenshot/redact", "See screenshot tools",
    ),
    Story(
        "notify", "Notify", "Get alerts from your scripts and builds",
        "Know when it’s ready.",
        ("Get alerts for meeting notes and tasks.",
         "Ask your coding agent to add other sources."),
        (("audio", "After a call", "Open the recap from the notification."),
         ("check", "Task updates", "Jump to work that’s ready for review."),
         ("screen", "Preview builds", "Open your site as soon as the build finishes."),
         ("code", "Failed tests", "Open the log for the test that failed."),
         ("bell", "Agent requests", "Hear when your agent needs a decision."),
         ("clock", "Missed an alert?", "Find yesterday’s preview link in History.")),
        "notifs/preview", "See a build alert",
    ),
    Story(
        "dash", "Dash", "Track live metrics in Edge",
        "What changed today?",
        ("Ask your coding agent to build a dashboard",
         "from your data, then open it in Edge."),
        (("chart", "Sales", "Compare this week’s revenue by channel."),
         ("person", "New signups", "Did the redesign bring in more signups?"),
         ("pulse", "API latency", "Did checkout get faster after the deploy?"),
         ("server", "Server health", "Spot the server running low on memory."),
         ("clock", "Support queue", "See how long the oldest ticket has waited."),
         ("wallet", "AI budget", "Track API spend against your monthly limit.")),
        "monitor/latency", "Explore Dash",
    ),
    Story(
        "case", "Case", "Choose which keys your agents can use",
        "Keep keys out of chat.",
        ("Save API keys by project on your Mac.",
         "Connected agents can request them by name."),
        (("folder", "Environments", "Keep staging and production keys separate."),
         ("key", "New integration", "Run a script without pasting its token."),
         ("check", "One-time access", "Review a deploy command and allow it once."),
         ("person", "Per-agent access", "Let one agent use only the reporting key."),
         ("repeat", "Key rotation", "Update a key and keep its permissions."),
         ("shield", "Case Protect", "Spot saved keys in supported AI chats.")),
        "caseVault/project", "See a key request",
    ),
    Story(
        "plugins", "Plugins", "Control Whytap with your own AI agent",
        "Use the agent you know.",
        ("Connect your agent to Whytap via local MCP.",
         "Ask it to make changes right from your chat."),
        (("mic", "Dictation", "“Switch Drop to Smart.”"),
         ("keyboard", "Shortcuts", "“Reset my Drop shortcut to Space.”"),
         ("globe", "Languages", "“Detect the language I speak automatically.”"),
         ("grid", "Toolbox", "“Put Calendar first in my toolbox.”"),
         ("check", "To Do", "“Add these launch steps to To Do.”"),
         ("code", "Models", "“Which model writes my meeting notes?”")),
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
