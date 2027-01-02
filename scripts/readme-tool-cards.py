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
from readme_panels import dark_rules, picture_summary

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
    cases: tuple[tuple[str, str, str], ...]  # icon, situation, example
    chapter: str
    link: str
    link_width: int  # Caption width in 18px Georgia Italic, shared by both layouts.
    settings: tuple[tuple[str, tuple[str, ...]], ...] = ()

    @property
    def description(self):
        cases = [f"{topic if topic.endswith('?') else topic + '.'} {example}"
                 for _, topic, example in self.cases]
        settings = [f"{title}. {' '.join(lines)}" for title, lines in self.settings]
        return " ".join(cases + settings).replace('\n', ' ')


# One destination per open card. Chapter IDs follow the Edge landing page.
# The same short lines fit one column on phones and two columns on desktop.
STORIES = (
    Story(
        "agent", "Agent", "Ask a question or work across apps",
        "One request, several apps.",
        ("Ask by voice or text. Whytap Agent can search connected",
         "apps in parallel, compare results and act with your permission."),
        (("question", "During a call", "“Did we merge the fix\nfor APP-142?”"),
         ("code", "Slack + GitHub", "“Which fixes from #release\nare still waiting for review?”"),
         ("mail", "Meeting Notes + Gmail", "“Email today’s decisions\nto maya@example.com.”"),
         ("folder", "Files on your Mac", "“Find the signed lease.\nWhen does it expire?”"),
         ("pointer", "Computer Use", "“Fill in this form from the invoice.\nLeave it open for review.”"),
         ("list", "Follow the steps in Edge", "Hover over a step or the dots.\nClick × to stop the remaining steps.")),
        "agent/team", "Explore Agent", 115,
        settings=(
            ("Settings → Overview → Ask Whytap",
             ("Choose a model that supports tools.", "Turn on Ask Whytap. For Computer Use,",
              "pick a model that also supports vision.")),
            ("Settings → Integrations → Connectors",
             ("Click Add connector… to link an app.", "New connections start in Read only.",
              "Choose Off to pause access.")),
            ("Actions on your Mac",
             ("Turn off “Allow file edits and commands”", "for read-only access. To let Agent click",
              "and type, enable it and Computer Use.")),
            ("Sending through connectors",
             ("Use Ask before sending to review", "each action. In Bypass mode, this",
              "becomes Read and send with no review.")),
        ),
    ),
    Story(
        "meetings", "Meeting Notes", "Get a transcript, decisions and tasks",
        "Who agreed to what?",
        ("Whytap detects your call. Once everyone agrees,",
         "click Take notes to record it and get a recap."),
        (("quote", "Interviews", "Check a quote against\nthe transcript."),
         ("calendar", "Decisions", "Did we agree to launch\nMonday or Friday?"),
         ("person", "Action items", "See who’s sending\nthe estimate and when."),
         ("check", "Follow-ups", "Save “Send the estimate”\nto To Do."),
         ("audio", "Missed a call?", "Drag a recording to Note\nin Edge for a recap."),
         ("export", "Share with the team", "Send the notes as\nHTML or Markdown.")),
        "record/finish", "See a meeting recap", 161,
    ),
    Story(
        "drop", "Drop", "Dictate wherever you type",
        "Write as you speak.",
        ("Hold Space to dictate. Fast gives you a transcript.",
         "Smart can clean it up with a local LLM."),
        (("chat", "Quick reply", "Dictate “Start without me”\nright in a chat."),
         ("edit", "Self-correction", "“Tuesday, sorry, Friday”\n→ “Friday”"),
         ("wave", "Hesitations", "“Um, we’re ready.”\n→ “We’re ready.”"),
         ("list", "Checklists", "Dictate three tasks.\nSmart makes a list."),
         ("book", "Product names", "Add “Whytap”\nto your vocabulary."),
         ("repeat", "Repeated edits", "Fix a name twice.\nDrop can offer to save it.")),
        "drop/correction", "Try voice typing", 133,
    ),
    Story(
        "edit", "Edit", "Revise your last dictation by voice",
        "Say what to change.",
        ("Enable “Revise with your voice” and say", "“Let’s meet on Tuesday at three.”",
         "Within ten seconds, hold Space again and say what to change."),
        (("calendar", "Reschedule", "“Move it to Friday\nat the same time.”"),
         ("question", "Ask a question", "“Ask if that works\nfor everyone.”"),
         ("pin", "Add a location", "“Say we’ll meet in the lobby.”"),
         ("greeting", "Add a greeting", "“Say hi to Maya first.”"),
         ("trim", "Remove a detail", "“Leave out the time.”"),
         ("globe", "Translate", "“Write the whole message\nin French.”")),
        "edit/date", "See a voice edit", 122,
        settings=(
            ("Editing on your Mac",
             ("You can choose a local LLM for Edit.", "It handles both takes, even in Fast.")),
        ),
    ),
    Story(
        "translate", "Translate", "Read and reply in another language",
        "Reply in their language.",
        ("Select text, use your Translate shortcut and press Return.",
         "You can also type or dictate."),
        (("mail", "Client email", "“¿Te va bien?”\n→ “Does that work for you?”"),
         ("mic", "Voice reply", "Dictate in English.\nDrop Smart types it in German."),
         ("repeat", "Team update", "Translate one draft into\nFrench and German."),
         ("chat", "Two-way chat", "Read in English\nand reply in Spanish."),
         ("copy", "Travel plans", "Copy one line from\ntranslated directions."),
         ("call", "Live calls", "Write a reply while\nsubtitles stay on.")),
        "outputLang/german", "See translated dictation", 192,
    ),
    Story(
        "type-helper", "Type Helper", "Fix typos, punctuation and keyboard layout",
        "The next word matters.",
        ("Fix English and Russian typos on your Mac.",
         "Choose spelling, punctuation or layout fixes."),
        (("text", "In context", "I need thi money\n→ I need the money"),
         ("repeat", "Same typo", "I need thi one\n→ I need this one"),
         ("edit", "Two typos", "I cnat beleive it\n→ I can’t believe it"),
         ("join", "Extra space", "see you tom orrow\n→ see you tomorrow"),
         ("comma", "Punctuation", "Hello ,Whytap\n→ Hello, Whytap"),
         ("keyboard", "Wrong layout", "ghbdtn\n→ привет")),
        "layoutSwitch/typo", "See typing corrections", 180,
    ),
    Story(
        "subtitles", "Subtitles", "Follow calls and videos in two languages",
        "Two languages, live.",
        ("Choose the spoken language and the translation language.",
         "Press Start to caption audio playing on your Mac."),
        (("call", "Client calls", "They speak French.\nYou read English in real time."),
         ("screen", "Product demos", "Move captions\nclear of the slides."),
         ("rewind", "Missed a date?", "Scroll back while\nthe speaker keeps talking."),
         ("book", "Language practice", "Compare a phrase\nwith its translation."),
         ("globe", "Online courses", "Follow a lecture\nin your own language."),
         ("copy", "Study notes", "Copy recent translations\ninto your notes.")),
        "subtitles/live", "See live subtitles", 132,
    ),
    Story(
        "calendar", "Calendar", "Connect multiple calendars in one place",
        "One day, all your calendars.",
        ("Connect the calendars on your Mac to see",
         "Google, Outlook and iCloud together in Edge."),
        (("calendar", "Work and home", "Spot a call that overlaps\nschool pickup."),
         ("clock", "Free time", "Check if lunch fits\nbetween two meetings."),
         ("filter", "One project", "Show only the calendar\nfor the launch team."),
         ("pin", "Office visits", "Hover to see the room\nand guest list."),
         ("camera", "Video calls", "Click the event to join\nthe Zoom call."),
         ("edit", "Change of plans", "Open the original event\nto move lunch.")),
        "calendar/connect", "See how to add calendars", 205,
    ),
    Story(
        "notes", "To Do", "Keep tasks in sight while you work",
        "Keep the next step handy.",
        ("Add tasks in Edge or pull the list out",
         "to keep it above your other windows."),
        (("edit", "During a call", "Jot down “Ask Maya\nfor the final quote.”"),
         ("list", "Meeting Notes", "Save a follow-up with\nits owner and due date."),
         ("code", "With your agent", "Turn a launch plan\ninto a checklist."),
         ("check", "While writing", "Check off edits without\nlosing your place."),
         ("eye", "Review queue", "See how many tasks\nare ready for review."),
         ("undo", "Closed too soon?", "Reopen a finished task\nfrom History.")),
        "tasks/add", "See To Do", 80,
    ),
    Story(
        "history", "History", "Find and reuse things you copied or said",
        "Paste it all in one go.",
        ("Command-click items across the History tabs.",
         "Press Return to paste them in that order."),
        (("copy", "Clipboard", "Recover a link after\ncopying something else."),
         ("mic", "Dictation", "Reuse a reply you dictated\nin another app."),
         ("code", "Agent answers", "Paste a suggested fix\ninto a bug report."),
         ("image", "Screenshots", "Preview similar screenshots\nbefore pasting."),
         ("join", "Mix sources", "Pair a dictated update\nwith a copied link."),
         ("list", "Invitations", "Paste the time, venue\nand address together.")),
        "history/combine", "See how to paste several clips", 238,
    ),
    Story(
        "shot", "Shot", "Capture, annotate and redact screenshots",
        "Capture what matters.",
        ("Freeze the screen and select an area.",
         "Mark it up, then copy or save the image."),
        (("pointer", "Bug report", "Point to a fleeting error\nwith an arrow."),
         ("list", "How-to guide", "Number each click\nin one screenshot."),
         ("lock", "Travel plans", "Cover the booking code\nbefore sharing."),
         ("text", "Tracking number", "Copy the tracking number\nfrom a photo of the label."),
         ("tack", "Instructions", "Pin a checklist above\nthe app you’re using."),
         ("columns", "Scrolling shots", "Capture a long chat\nor a wide spreadsheet.")),
        "screenshot/redact", "See screenshot tools", 160,
    ),
    Story(
        "notify", "Notify", "Get alerts from your scripts and builds",
        "Know when it’s ready.",
        ("Get alerts for meeting notes and tasks.",
         "Ask your coding agent to add other sources."),
        (("audio", "After a call", "Open the recap\nfrom the notification."),
         ("check", "Task updates", "Jump to work that’s\nready for review."),
         ("screen", "Preview builds", "Open your site as soon\nas the build finishes."),
         ("code", "Failed tests", "Open the log for the test\nthat failed."),
         ("bell", "Agent requests", "Get a sound alert when\nyour agent needs a decision."),
         ("clock", "Missed an alert?", "Find yesterday’s preview link\nin your notification history.")),
        "notifs/preview", "See a build alert", 130,
    ),
    Story(
        "dash", "Dash", "Track live metrics in Edge",
        "What changed today?",
        ("Ask your coding agent to build a dashboard",
         "from your data, then open it in Edge."),
        (("chart", "Sales", "Compare this week’s\nrevenue by channel."),
         ("person", "New signups", "Did the redesign bring in\nmore signups?"),
         ("pulse", "API latency", "Did checkout get faster\nafter the deploy?"),
         ("server", "Server health", "Spot the server running\nlow on memory."),
         ("clock", "Support queue", "How long has the oldest\nticket been open?"),
         ("wallet", "AI budget", "Track API spend against\nyour monthly limit.")),
        "monitor/latency", "Explore Dash", 109,
    ),
    Story(
        "case", "Case", "Choose which keys your agents can use",
        "Keep keys out of chat.",
        ("Save API keys by project on your Mac.",
         "Connected agents can request them by name."),
        (("folder", "Environments", "Keep staging and production\nkeys separate."),
         ("key", "New integration", "Run a script without\npasting its token."),
         ("check", "One-time access", "Review a deploy command\nand allow it once."),
         ("person", "Per-agent access", "Let one agent use only\nthe reporting key."),
         ("repeat", "Key rotation", "Update a key and keep\nits permissions."),
         ("shield", "Case Protect", "Spot saved keys you paste\ninto supported AI chats.")),
        "caseVault/project", "See a key request", 138,
    ),
    Story(
        "plugins", "Plugins", "Control Whytap with your own AI agent",
        "Use the agent you know.",
        ("Connect your agent to Whytap via local MCP.",
         "Ask it to make changes right from your chat."),
        (("mic", "Dictation", "“Switch Drop to Smart.”"),
         ("keyboard", "Shortcuts", "“Reset my Drop shortcut\nto Space.”"),
         ("globe", "Languages", "“Detect the language\nI speak automatically.”"),
         ("grid", "Toolbox", "“Put Calendar first\nin my toolbox.”"),
         ("check", "To Do", "“Add these launch steps\nto To Do.”"),
         ("code", "Models", "“Which model writes\nmy meeting notes?”")),
        "#plugins", "Connect your agent", 158,
        settings=(
            ("Settings → Integrations → Plugins",
             ("Under Coding tools, manage access", "for Claude Code and Codex.")),
        ),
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
"""
DARK_RULES = """
    .panel { fill:#161720; stroke:#2b2d3e }
    .name { fill:#f0f4f8 }
    .desc { fill:#afb9c8 }
    .mark { stroke:#e7e2fa }
    .accent { stroke:#aea5dc }
    .beta { fill:#2d2941 }
    .badge { fill:#c6b4fb }
"""


def story_label(slug, title, description, phone):
    w, h = (318, 58) if phone else (678, 48)
    target_dark = slug not in ICONS
    theme_id = ' id="dark"' if target_dark else ""
    if slug in ICONS:
        mark = (f'<g transform="translate(5 {h/2-14}) scale(.78)" class="mark" fill="none" '
                f'stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round">{ICONS[slug]}</g>')
    else:
        mark = (f'<svg x="3" y="{h/2-16}" width="32" height="32" viewBox="64 0 128 128">'
                f'{figure(slug, backdrop=False, target_dark=True)}</svg>')
    badge = ""
    if slug == "type-helper":
        x, y = (136, 13) if phone else (141, 19)
        badge = (f'<g transform="translate({x} {y})"><rect class="beta" width="31" height="14" rx="4"/>'
                 '<text class="badge" font-size="10" font-weight="600" text-anchor="middle" x="15.5" y="10.5">beta</text></g>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}"{theme_id}>
{STYLE}{dark_rules(DARK_RULES, target_dark=target_dark)}
</style>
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
        summary = picture_summary(name, f"{story.title} — {story.subtitle}", target_dark=story.key not in ICONS)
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
            from readme_text import with_text_readme
            file.write_text(with_text_readme(content) if file == ROOT / "README.md" else content)
