#!/usr/bin/env python3
"""Refresh the compact project links at the end of README.md."""
from pathlib import Path
import sys

from readme_panels import ink_row

README = Path(__file__).resolve().parents[1] / "README.md"
PROJECTS = [
    ("session-recall", "Session Recall", 101),
    ("flora", "flora", 35),
    ("harness-link", "Harness Link", 97),
    ("whycode", "whycode", 64),
]
MARKER = "<!-- Related projects -->"


def main():
    current = README.read_text()
    intro, marker, footer = current.partition(MARKER)
    if not marker or not footer.startswith('\n<p align="center">'):
        raise SystemExit("Missing related projects marker in README.md")
    _, closing, remainder = footer.partition("</p>")
    if not closing:
        raise SystemExit("Missing end of related projects list")
    links = ink_row([(slug, f"https://github.com/AbsoluteMode/{slug}", title, width)
                     for slug, title, width in PROJECTS])
    updated = f'{intro}{marker}\n<p align="center">{links}{closing}{remainder}'
    if "--check" in sys.argv:
        if updated != current:
            raise SystemExit("Run python3 scripts/readme-project-cards.py to refresh the project links.")
    else:
        README.write_text(updated)


if __name__ == "__main__":
    main()
