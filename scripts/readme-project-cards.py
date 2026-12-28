#!/usr/bin/env python3
"""Refresh the compact project links at the end of README.md."""
from pathlib import Path

README = Path(__file__).resolve().parents[1] / "README.md"
PROJECTS = [
    ("session-recall", "Session Recall"),
    ("flora", "flora"),
    ("harness-link", "Harness Link"),
    ("whycode", "whycode"),
]
MARKER = "<!-- Related projects -->"


def main():
    intro, marker, footer = README.read_text().partition(MARKER)
    if not marker or not footer.startswith('\n<p align="center"><sub>'):
        raise SystemExit("Missing related projects marker in README.md")
    _, closing, remainder = footer.partition("</sub></p>")
    if not closing:
        raise SystemExit("Missing end of related projects list")
    links = " &nbsp;·&nbsp; ".join(
        f'<a href="https://github.com/AbsoluteMode/{slug}">{title}</a>'
        for slug, title in PROJECTS
    )
    README.write_text(f'{intro}{marker}\n<p align="center"><sub>{links}{closing}{remainder}')


if __name__ == "__main__":
    main()
